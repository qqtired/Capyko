import SwiftUI

enum DisplayMode: String, CaseIterable {
    case system, light, dark
    var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
    var dark: Bool? { scheme.map { $0 == .dark } }
}

enum ShelfPosition: String, CaseIterable {
    case bottom, left, right

    var isSide: Bool { self != .bottom }
    var title: String {
        switch self {
        case .bottom: tr("Снизу", "Bottom")
        case .left: tr("Слева", "Left")
        case .right: tr("Справа", "Right")
        }
    }

    func resizeCoordinate(_ point: CGPoint) -> CGFloat {
        switch self {
        case .bottom: point.y
        case .left: point.x
        case .right: -point.x
        }
    }

    func shifted(_ frame: CGRect, outward points: CGFloat) -> CGPoint {
        switch self {
        case .bottom: CGPoint(x: frame.minX, y: frame.minY - points)
        case .left: CGPoint(x: frame.minX - points, y: frame.minY)
        case .right: CGPoint(x: frame.minX + points, y: frame.minY)
        }
    }
}

enum Expiry: String, CaseIterable {
    case day, week, month, quarter, forever

    func cutoff(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .day: calendar.date(byAdding: .day, value: -1, to: now)
        case .week: calendar.date(byAdding: .day, value: -7, to: now)
        case .month: calendar.date(byAdding: .month, value: -1, to: now)
        case .quarter: calendar.date(byAdding: .month, value: -3, to: now)
        case .forever: nil
        }
    }
}

@MainActor
final class Options: ObservableObject {
    private let store: UserDefaults
    var onChange: (() -> Void)?
    private func set(_ key: String, _ value: Any) {
        store.set(value, forKey: key)
        onChange?()
    }

    @Published var language: AppLanguage { didSet { AppLanguage.current = language; set("language", language.rawValue) } }
    @Published var appearance: DisplayMode { didSet { set("appearance", appearance.rawValue) } }
    // The empty string follows the standard macOS material. A color well
    // can publish several changes per frame, so only update the live sample.
    @Published var shelfTint: String {
        didSet {
            guard shelfTint != oldValue else { return }
            store.set(shelfTint, forKey: "shelfTint")
            onTintChange?()
        }
    }
    var onTintChange: (() -> Void)?
    @Published var shelfPosition: ShelfPosition { didSet { set("shelfPosition", shelfPosition.rawValue) } }
    @Published var shelfPinned: Bool { didSet { set("shelfPinned", shelfPinned) } }
    @Published var shelfWidth: CGFloat { didSet { set("shelfWidth", Double(shelfWidth)) } }
    var shelfExtent: CGFloat {
        get { shelfPosition.isSide ? shelfWidth : shelfHeight }
        set {
            if shelfPosition.isSide { shelfWidth = newValue }
            else { shelfHeight = newValue }
        }
    }
    /// Zero uses the default height. Smaller screens constrain the window, not this preference.
    @Published var shelfHeight: CGFloat { didSet { set("shelfHeight", Double(shelfHeight)) } }
    @Published var showSource: Bool { didSet { set("showSource", showSource) } }
    @Published var showTime: Bool { didSet { set("showTime", showTime) } }
    @Published var keepOpen: Bool { didSet { set("keepOpen", keepOpen) } }
    @Published var hideIcon: Bool { didSet { set("hideIcon", hideIcon) } }
    @Published var directPaste: Bool { didSet { set("directPaste", directPaste) } }
    @Published var singleClick: Bool { didSet { set("singleClick", singleClick) } }
    @Published var controlKeys: Bool { didSet { set("controlKeys", controlKeys) } }
    @Published var showHints: Bool { didSet { set("showHints", showHints) } }
    @Published var fetchLinks: Bool { didSet { set("fetchLinks", fetchLinks) } }
    @Published var hideDuringScreenSharing: Bool { didSet { set("hideDuringScreenSharing", hideDuringScreenSharing) } }
    @Published var excluded: Set<String> { didSet { set("excluded", excluded.sorted()) } }
    @Published var ignoredTypes: Set<ClipType> { didSet { set("ignoredTypes", ignoredTypes.map(\.rawValue).sorted()) } }
    @Published var expiry: Expiry { didSet { set("expiry", expiry.rawValue) } }
    @Published var searchImageText: Bool { didSet { set("searchImageText", searchImageText) } }
    @Published var maxBytes: Int { didSet { set("maxBytes", maxBytes) } }
    @Published var maxCount: Int { didSet { set("maxCount", maxCount) } }
    @Published private(set) var pauseUntil: Date?
    @Published var paused: Bool {
        didSet {
            if !paused { pauseUntil = nil }
            store.set(pauseUntil?.timeIntervalSince1970 ?? 0, forKey: "pauseUntil")
            set("paused", paused)
        }
    }

    func pauseRecording(for duration: TimeInterval? = nil, now: Date = Date()) {
        pauseUntil = duration.map { now.addingTimeInterval($0) }
        paused = true
    }

    func resumeIfDue(at now: Date = Date()) {
        if paused, let pauseUntil, pauseUntil <= now { paused = false }
    }
    @Published var wasWelcomed: Bool { didSet { set("wasWelcomed", wasWelcomed) } }
    var showExamplesWhileEmpty: Bool {
        get { store.bool(forKey: "showExamplesWhileEmpty") }
        set { store.set(newValue, forKey: "showExamplesWhileEmpty") }
    }
    @Published var examplesDismissed: Bool { didSet { store.set(examplesDismissed, forKey: "examplesDismissed") } }
    var hasSeenTour: Bool {
        get { store.bool(forKey: "hasSeenAnimatedTour") }
        set { store.set(newValue, forKey: "hasSeenAnimatedTour") }
    }
    @Published var promote: Bool { didSet { set("promote", promote) } }
    @Published var reduceMotion: Bool { didSet { set("reduceMotion", reduceMotion) } }

    init(store: UserDefaults = .standard) {
        self.store = store
        store.register(defaults: ["showSource": true, "showTime": true, "showHints": true, "promote": true])
        language = AppLanguage(rawValue: store.string(forKey: "language") ?? "") ?? .system
        appearance = DisplayMode(rawValue: store.string(forKey: "appearance") ?? "") ?? .system
        shelfTint = BoardTint.normalized(store.string(forKey: "shelfTint") ?? "") ?? ""
        shelfPosition = ShelfPosition(rawValue: store.string(forKey: "shelfPosition") ?? "") ?? .bottom
        shelfPinned = store.bool(forKey: "shelfPinned")
        let width = store.double(forKey: "shelfWidth")
        shelfWidth = width.isFinite && width > 0 ? CGFloat(width) : 0
        let savedHeight = store.double(forKey: "shelfHeight")
        let legacyCompact = store.bool(forKey: "compact")
        let height = savedHeight.isFinite && savedHeight > 0 ? savedHeight : (legacyCompact ? 266 : 0)
        shelfHeight = CGFloat(height)
        if legacyCompact {
            // Convert once so a subsequent explicit reset stays at the default.
            store.set(height, forKey: "shelfHeight")
            store.set(false, forKey: "compact")
        }
        showSource = store.bool(forKey: "showSource")
        showTime = store.bool(forKey: "showTime")
        keepOpen = store.bool(forKey: "keepOpen")
        hideIcon = store.bool(forKey: "hideIcon")
        directPaste = store.bool(forKey: "directPaste")
        singleClick = store.bool(forKey: "singleClick")
        controlKeys = store.bool(forKey: "controlKeys")
        showHints = store.bool(forKey: "showHints")
        fetchLinks = store.bool(forKey: "fetchLinks")
        hideDuringScreenSharing = store.bool(forKey: "hideDuringScreenSharing")
        excluded = Set(store.stringArray(forKey: "excluded") ?? [])
        ignoredTypes = Set((store.stringArray(forKey: "ignoredTypes") ?? []).compactMap(ClipType.init(rawValue:)))
        expiry = Expiry(rawValue: store.string(forKey: "expiry") ?? "") ?? .forever
        maxCount = max(0, store.integer(forKey: "maxCount"))
        maxBytes = max(0, store.integer(forKey: "maxBytes"))
        searchImageText = store.bool(forKey: "searchImageText")
        let deadline = store.double(forKey: "pauseUntil")
        let wasPaused = store.bool(forKey: "paused")
        let expired = deadline > 0 && deadline <= Date().timeIntervalSince1970
        paused = wasPaused && !expired
        pauseUntil = wasPaused && !expired && deadline > 0 ? Date(timeIntervalSince1970: deadline) : nil
        if expired {
            store.set(false, forKey: "paused")
            store.set(0, forKey: "pauseUntil")
        }
        wasWelcomed = store.bool(forKey: "wasWelcomed")
        examplesDismissed = store.bool(forKey: "examplesDismissed")
        promote = store.bool(forKey: "promote")
        reduceMotion = store.bool(forKey: "reduceMotion")
    }
}
