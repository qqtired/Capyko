import Foundation
import IOKit.ps
import Vision

enum ImageTextReader {
    static func read(_ data: Data) async throws -> String {
        guard let image = await CardArtwork.thumbnail(data, pixels: 2_560) else { throw LibraryError.invalidClip }
        try Task.checkCancellation()
        return try autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.preferBackgroundProcessing = true
            let available = try request.supportedRecognitionLanguages()
            let languages = ["ru-RU", "en-US"].filter(available.contains)
            if !languages.isEmpty { request.recognitionLanguages = languages }
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
    }

    static func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSBatteryPowerValue
    }
}

/// One background recognition request at a time. A search never starts Vision.
@MainActor
final class ImageTextIndex: ObservableObject {
    @Published private(set) var progress = ImageTextProgress()
    @Published private(set) var waitingForPower = false
    @Published private(set) var failed = false
    private let library: ClipLibrary
    private let recognize: (Data) async throws -> String
    private let onBattery: () -> Bool
    private var enabled: Bool?
    private var newSince = Date()
    private var task: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private var changedWhileRunning = false
    var onChange: (() -> Void)?

    init(library: ClipLibrary, onBattery: @escaping () -> Bool = ImageTextReader.onBattery,
         recognize: @escaping (Data) async throws -> String = ImageTextReader.read) {
        self.library = library
        self.onBattery = onBattery
        self.recognize = recognize
    }

    func configure(enabled value: Bool) {
        guard enabled != value else { return }
        enabled = value
        newSince = Date()
        stop()
        run(configure: true)
    }

    func stop() {
        task?.cancel()
        task = nil
        wake?.cancel()
        wake = nil
    }

    func changed() {
        guard enabled == true else { return }
        if task != nil { changedWhileRunning = true }
        else { run() }
    }

    func retry() {
        guard failed || progress.failed > 0 else { return }
        stop()
        run(configure: true, retry: true)
    }

    private func run(configure: Bool = false, retry: Bool = false) {
        wake?.cancel()
        wake = nil
        guard let enabled else { return }
        task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    task = nil
                    if changedWhileRunning && !failed { changed() }
                }
            }
            do {
                failed = false
                waitingForPower = false
                changedWhileRunning = false
                if configure {
                    try await library.configureImageText(enabled: enabled)
                    try Task.checkCancellation()
                    onChange?()
                }
                guard enabled else { progress = .init(); return }
                if retry { try await library.retryFailedImageText() }
                repeat {
                    changedWhileRunning = false
                    waitingForPower = false
                    let current = try await library.imageTextProgress()
                    try Task.checkCancellation()
                    progress = current
                    while progress.remaining > 0 {
                        let battery = onBattery()
                        guard let item = try await library.nextImageText(since: battery ? newSince : nil) else {
                            waitingForPower = battery
                            break
                        }
                        try Task.checkCancellation()
                        let text: String?
                        do {
                            guard let png = try await library.content(item.id).png else { throw LibraryError.invalidClip }
                            text = try await recognize(png)
                        } catch is CancellationError { throw CancellationError() }
                        catch { text = nil }
                        try Task.checkCancellation()
                        if try await library.saveImageText(text, for: item) {
                            try Task.checkCancellation()
                            if text == nil { progress.failed += 1 } else { progress.indexed += 1 }
                            if let text, !text.isEmpty { onChange?() }
                        }
                        try await Task.sleep(for: .milliseconds(250))
                    }
                } while changedWhileRunning
                let latest = try await library.imageTextProgress()
                try Task.checkCancellation()
                progress = latest
                if waitingForPower {
                    wake = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(30)) } catch { return }
                        self?.changed()
                    }
                }
            } catch is CancellationError {}
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}
