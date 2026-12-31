import AppKit

/// Only immutable values leave the main thread. An NSPasteboardItem expires with its owner.
private enum Snapshot: Sendable {
    case files([String])
    case image(Data, tiff: Bool)
    case text(String?, rtf: Data?, html: Data?)

    var byteCount: Int {
        switch self {
        case .files(let paths): paths.reduce(0) { $0 + $1.utf8.count }
        case .image(let data, _): data.count
        case .text(let text, let rtf, let html): (text?.utf8.count ?? 0) + (rtf?.count ?? 0) + (html?.count ?? 0)
        }
    }

    func decode() throws -> ClipContent {
        switch self {
        case .files(let paths):
            return ClipContent(kind: .files, paths: paths)
        case .image(let data, let tiff):
            let png = tiff ? try ClipCodec.convert(data, from: .tiff, to: .png) : data
            guard png.count <= ClipCodec.maxBytes else { throw TransferFailure.tooLarge }
            return ClipContent(kind: .image, png: png)
        case .text(let raw, let rtf, let html):
            guard let text = raw ?? ClipCodec.plainFallback(rtf: rtf, html: html), !text.isEmpty
            else { throw TransferFailure.noText }
            guard text.utf8.count <= ClipCodec.maxBytes else { throw TransferFailure.tooLarge }
            return ClipContent(kind: ClipClassifier.classify(text), text: text, rtf: rtf, html: html)
        }
    }
}

@MainActor
final class ClipTransfer {
    var onCapture: ((ClipContent, ClipSource?) -> Void)?
    var onError: ((String) -> Void)?
    var excluded: Set<String> = []
    var paused = false {
        didSet { if paused != oldValue { resetBaseline() } }
    }

    private let board: NSPasteboard
    var changeCount: Int { board.changeCount }
    private var previousApp: ClipSource?
    private var appObserver: NSObjectProtocol?
    private var lastOwner: ClipSource?
    private var ownerVersion: Int?

    private let worker = DispatchQueue(label: "Capyko.capture", qos: .userInitiated)
    private var timer: Timer?
    private var seen: Int
    private var emptyRead: Int?
    private var ignored: Int?
    private var skip = false
    private var epoch = 0
    private var pendingBytes = 0
    private var warnedDenied = false

    init(board: NSPasteboard = .general) {
        self.board = board
        seen = board.changeCount
    }

    func start() {
        guard timer == nil else { return }
        resetBaseline()
        if board.name == .general {
            previousApp = currentSource()
            appObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.activated(self.currentSource())
                }
            }
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                guard !self.paused else { return }
                let count = self.board.changeCount
                guard count != self.seen else { return }
                self.sample()
            }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        if let appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appObserver)
            self.appObserver = nil
        }
        timer?.invalidate()
        timer = nil
        resetBaseline()
    }

    private func resetBaseline() {
        epoch &+= 1
        seen = board.changeCount
    }

    private func currentSource() -> ClipSource? {
        guard board.name == .general, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return ClipSource(name: app.localizedName ?? app.bundleIdentifier ?? "", bundleID: app.bundleIdentifier)
    }

    /// Poll on app transitions as well as on the timer. At the boundary
    /// fail closed when either possible owner has been excluded.
    func activated(_ current: ClipSource?) {
        let old = previousApp
        previousApp = current
        guard board.changeCount != seen else { return }
        if Self.blocked(old?.bundleID, excluded: excluded) || Self.blocked(current?.bundleID, excluded: excluded) {
            ignored = board.changeCount
            seen = board.changeCount
            skip = false
            return
        }
        lastOwner = old ?? current
        ownerVersion = board.changeCount
        if !paused { poll(source: lastOwner) }
    }

    private func sample() {
        let current = currentSource()
        if current != previousApp { activated(current) }
        else { poll(source: current) }
    }

    /// Do not present an old first item when a shortcut follows Copy
    /// within the polling interval. Wait for any TIFF/RTF conversion in flight.
    func flush() async {
        sample()
        await withCheckedContinuation { continuation in
            worker.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }

    var isSkippingNext: Bool { skip }

    func skipNext() {
        sample()
        seen = board.changeCount
        skip = true
    }

    func cancelSkip() { skip = false }

    func captureOnce() {
        let current = currentSource()
        if board.name == .general && current != previousApp {
            let changed = board.changeCount != seen
            activated(current)
            if changed && !paused { return }
        }
        capture(source: ownerVersion == board.changeCount ? lastOwner : current, manual: true)
    }

    func poll(source: ClipSource?) {
        guard !paused else { return }
        capture(source: source, manual: false)
    }

    private func capture(source: ClipSource?, manual: Bool) {
        let count = board.changeCount
        let changed = count != seen
        guard (manual || changed), count != ignored else { return }
        // A manual save of the current clipboard must leave the next copy protected.
        if (skip && changed) || Self.blocked(source?.bundleID, excluded: excluded) {
            if changed { skip = false }
            ignored = count
            seen = count
            return
        }
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
            seen = count
            if !warnedDenied || manual { onError?(TransferFailure.denied.localizedDescription) }
            warnedDenied = true
            return
        }
        warnedDenied = false
        // clearContents() changes the count before the owner supplies its items.
        guard let items = board.pasteboardItems, !items.isEmpty else {
            if emptyRead == count { seen = count }
            emptyRead = count
            return
        }
        seen = count
        guard Self.allowed(items, excluded: excluded) else { ignored = count; return }
        do {
            guard let snapshot = try Self.snapshot(items), board.changeCount == count else { return }
            enqueue(snapshot, source: source)
        } catch {
            if board.changeCount == count { onError?(error.localizedDescription) }
        }
    }

    private func enqueue(_ snapshot: Snapshot, source: ClipSource?) {
        let bytes = snapshot.byteCount
        guard pendingBytes + bytes <= 256 * 1024 * 1024 else {
            onError?(TransferFailure.tooLarge.localizedDescription)
            return
        }
        let generation = epoch
        pendingBytes += bytes
        // A single FIFO protects copy order even when a large TIFF precedes a short string.
        worker.async { [weak self] in
            let result = autoreleasepool { Result { try snapshot.decode() } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pendingBytes -= bytes
                guard self.epoch == generation, !Self.blocked(source?.bundleID, excluded: self.excluded) else { return }
                switch result {
                case .success(let content): self.onCapture?(content, source)
                case .failure(let error): self.onError?(error.localizedDescription)
                }
            }
        }
    }

    private static let protectedTypes: Set<String> = [
        "org.nspasteboard.transienttype", "org.nspasteboard.concealedtype",
        "org.nspasteboard.autogeneratedtype", "de.petermaurer.transientpasteboardtype",
        "com.typeit4me.clipping", "com.apple.pasteboard.promised-file-content-type"
    ]
    private static let passwordManagers = [
        "com.apple.passwords", "com.agilebits.", "com.1password.", "com.bitwarden.",
        "com.lastpass.", "org.keepassxc.", "com.dashlane.", "me.proton.pass", "com.enpass.",
        "com.sinew.", "com.markmcguill.strongbox"
    ]

    static func blocked(_ bundle: String?, excluded: Set<String>) -> Bool {
        guard let bundle = bundle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return excluded.contains { $0.lowercased() == bundle } || passwordManagers.contains { bundle.hasPrefix($0) }
    }

    private static func allowed(_ items: [NSPasteboardItem], excluded: Set<String>) -> Bool {
        for item in items {
            for type in item.types {
                let name = type.rawValue.lowercased()
                if protectedTypes.contains(name) || name.contains("password") || name.contains("bitwarden") ||
                    name.contains("keepass") { return false }
                if name == "org.nspasteboard.source", blocked(item.string(forType: type), excluded: excluded) {
                    return false
                }
            }
        }
        return true
    }

    private static func snapshot(_ items: [NSPasteboardItem]) throws -> Snapshot? {
        let fileItems = items.filter { $0.types.contains(.fileURL) }
        if !fileItems.isEmpty {
            return .files(try fileItems.map { item in
                guard let string = item.string(forType: .fileURL), let url = URL(string: string),
                      url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0") else {
                    throw TransferFailure.empty
                }
                return url.path
            })
        }
        for item in items {
            let types = item.types
            if types.contains(.png) || types.contains(.tiff) {
                if let png = item.data(forType: .png), png.count <= ClipCodec.maxBytes,
                   ClipCodec.imageSource(png, type: .png) != nil {
                    return .image(png, tiff: false)
                }
                if let tiff = item.data(forType: .tiff) {
                    guard tiff.count <= ClipCodec.maxBytes else { throw TransferFailure.tooLarge }
                    return .image(tiff, tiff: true)
                }
                throw TransferFailure.image
            }
            if let text = try textSnapshot(item) { return text }
        }
        return nil
    }

    private static func textSnapshot(_ item: NSPasteboardItem) throws -> Snapshot? {
        let types = item.types
        func data(_ type: NSPasteboard.PasteboardType) throws -> Data? {
            guard types.contains(type), let data = item.data(forType: type), !data.isEmpty else { return nil }
            guard data.count <= ClipCodec.maxBytes else { throw TransferFailure.tooLarge }
            return data
        }
        let rtf = try data(.rtf)
        let html = try data(.html)
        let raw = [NSPasteboard.PasteboardType.string, .URL, .tabularText].lazy
            .filter { types.contains($0) }.compactMap { item.string(forType: $0) }.first { !$0.isEmpty }
        if let raw, raw.utf8.count > ClipCodec.maxBytes { throw TransferFailure.tooLarge }
        if let native = try data(.color), let hex = ClipCodec.hexColor(native) {
            // Retain the user's spelling and precision on a round trip through our color writer.
            let text = raw.flatMap { ClipClassifier.color($0) == nil ? nil : $0 } ?? hex
            return .text(text, rtf: rtf, html: html)
        }
        guard raw != nil || rtf != nil || html != nil else { return nil }
        return .text(raw, rtf: rtf, html: html)
    }

    static func plainText(from board: NSPasteboard) -> String? {
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny { return nil }
        let count = board.changeCount
        guard let items = board.pasteboardItems, allowed(items, excluded: []) else { return nil }
        var strings: [String] = []
        for item in items where !item.types.contains(.fileURL) && !item.types.contains(.png) && !item.types.contains(.tiff) {
            do {
                if case let .text(raw, rtf, html) = try textSnapshot(item) {
                    guard let text = raw ?? ClipCodec.plainFallback(rtf: rtf, html: html),
                          text.utf8.count <= ClipCodec.maxBytes else { return nil }
                    strings.append(text)
                }
            } catch { return nil }
        }
        guard !strings.isEmpty, board.changeCount == count else { return nil }
        return strings.joined(separator: "\n")
    }

    @discardableResult
    func write(_ contents: [ClipContent], plain: Bool, expecting: Int? = nil, transient: Bool = false) throws -> Int {
        try publish(contents, plain: plain, expecting: expecting, transient: transient, confidential: false)
    }

    /// Keep a normal paste available on this Mac, but never feed it through
    /// history, manual capture, clipboard conversions, or Universal Clipboard.
    @discardableResult
    func writeProtected(_ content: ClipContent) throws -> Int {
        try publish([content], plain: false, expecting: nil, transient: true, confidential: true)
    }

    private func publish(_ contents: [ClipContent], plain: Bool, expecting: Int?,
                         transient: Bool, confidential: Bool) throws -> Int {
        let previous = board.changeCount
        guard expecting == nil || previous == expecting else { throw TransferFailure.changed }
        let items = try Self.prepare(contents, plain: plain, dragging: false)
        if transient {
            for item in items {
                guard item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
                      !confidential || item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) else {
                    throw TransferFailure.write
                }
            }
        }
        guard board.changeCount == previous else { throw TransferFailure.changed }
        let count = confidential ? board.prepareForNewContents(with: [.currentHostOnly]) : board.clearContents()
        guard board.changeCount == count else { throw TransferFailure.changed }
        ignored = count
        seen = count
        guard board.writeObjects(items) else { throw TransferFailure.write }
        guard board.changeCount == count else { throw TransferFailure.changed }
        return count
    }
}
