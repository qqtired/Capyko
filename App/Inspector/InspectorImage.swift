import SwiftUI
import ImageIO
import VisionKit

enum InspectorImageError: LocalizedError {
    case unreadable, rotationFailed

    var errorDescription: String? {
        switch self {
        case .unreadable: tr("Не удалось прочитать изображение.", "The image couldn’t be read.")
        case .rotationFailed: tr("Не удалось повернуть изображение без потери качества.", "The image couldn’t be rotated losslessly.")
        }
    }
}

struct InspectorBitmap {
    let preview: CGImage
    let width: Int
    let height: Int

    init(data: Data?) throws {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw InspectorImageError.unreadable }
        self.preview = preview
        self.width = width
        self.height = height
    }

    /// Transpose the actual pixel samples once, on Save. Drawing through an
    /// NSGraphicsContext could resample the image or round transparent colors.
    static func rotate(_ data: Data, clockwise turns: Int) throws -> Data {
        let rotation = turns & 3
        guard rotation != 0 else { return data }
        guard let image = NSBitmapImageRep(data: data), let source = image.bitmapData else {
            throw InspectorImageError.unreadable
        }
        let width = image.pixelsWide
        let height = image.pixelsHigh
        let exchange = rotation != 2
        guard !image.isPlanar, image.bitsPerPixel.isMultiple(of: 8),
              let output = NSBitmapImageRep(bitmapDataPlanes: nil,
                                            pixelsWide: exchange ? height : width,
                                            pixelsHigh: exchange ? width : height,
                                            bitsPerSample: image.bitsPerSample,
                                            samplesPerPixel: image.samplesPerPixel,
                                            hasAlpha: image.hasAlpha, isPlanar: false,
                                            colorSpaceName: image.colorSpaceName,
                                            bitmapFormat: image.bitmapFormat,
                                            bytesPerRow: 0, bitsPerPixel: image.bitsPerPixel),
              let destination = output.bitmapData else { throw InspectorImageError.rotationFailed }
        if let profile = image.value(forProperty: .colorSyncProfileData) {
            output.setProperty(.colorSyncProfileData, withValue: profile)
        }
        output.size = exchange ? NSSize(width: image.size.height, height: image.size.width) : image.size
        let stride = image.bitsPerPixel / 8
        let row = output.bytesPerRow
        let step = rotation == 1 ? row : (rotation == 2 ? -stride : -row)
        for y in 0..<height {
            let start: Int
            switch rotation {
            case 1: start = (height - 1 - y) * stride
            case 2: start = (height - 1 - y) * row + (width - 1) * stride
            default: start = (width - 1) * row + y * stride
            }
            let line = source + y * image.bytesPerRow
            for x in 0..<width {
                memcpy(destination + (start + step * x), line + stride * x, stride)
            }
        }
        guard let png = output.representation(using: .png, properties: [:]) else {
            throw InspectorImageError.rotationFailed
        }
        return png
    }
}

struct InspectorImage: View {
    let data: Data?
    var turns: Int = 0
    var liveText = false

    @State private var bitmap: InspectorBitmap?
    @State private var error: String?
    @State private var analysis: ImageAnalysis?
    @State private var recognizing = false
    @State private var recognitionFailed = false
    @State private var attempt = 0
    @State private var quickText = false

    var body: some View {
        Group {
            if let bitmap {
                let exchange = turns & 1 == 1
                VStack(spacing: 8) {
                    GeometryReader { proxy in
                        let size = proxy.size
                        Image(decorative: bitmap.preview, scale: 1)
                            .resizable().scaledToFit()
                            .overlay {
                                if let analysis {
                                    LiveTextOverlay(analysis: analysis)
                                }
                            }
                            .frame(width: exchange ? size.height : size.width,
                                   height: exchange ? size.width : size.height)
                            .rotationEffect(.degrees(Double(turns) * 90))
                            .position(x: size.width / 2, y: size.height / 2)
                    }
                    HStack(spacing: 12) {
                        Text("\(exchange ? bitmap.height : bitmap.width) × \(exchange ? bitmap.width : bitmap.height) px")
                            .monospacedDigit()
                        if recognizing {
                            ProgressView().controlSize(.mini)
                            Text(tr("Распознаём текст…", "Recognizing text…"))
                        } else if recognitionFailed {
                            Button { attempt += 1 } label: {
                                Label(tr("Повторить распознавание", "Retry text recognition"), systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless)
                        } else if analysis != nil {
                            Label(tr("Можно выделить текст", "Select text in the image"), systemImage: "text.viewfinder")
                        }
                        if liveText && analysis == nil && (recognitionFailed || !ImageAnalyzer.isSupported) {
                            Button(tr("Латиница и цифры", "Latin text and numbers")) { quickText = true }
                                .buttonStyle(.borderless)
                                .popover(isPresented: $quickText) { QuickTextPanel(image: bitmap.preview) }
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .padding(12)
                .task(id: attempt) {
                    guard liveText, ImageAnalyzer.isSupported, analysis == nil else { return }
                    recognizing = true
                    recognitionFailed = false
                    let token = attempt
                    let timeout = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(10))
                        guard !Task.isCancelled, attempt == token, analysis == nil else { return }
                        recognizing = false
                        recognitionFailed = true
                    }
                    defer {
                        timeout.cancel()
                        if token == attempt { recognizing = false }
                    }
                    do {
                        let result = try await ImageAnalyzer().analyze(
                            bitmap.preview, orientation: .up, configuration: .init(.text)
                        )
                        guard !Task.isCancelled, token == attempt else { return }
                        recognitionFailed = false
                        if result.hasResults(for: .text) { analysis = result }
                    } catch {
                        if !Task.isCancelled && token == attempt { recognitionFailed = true }
                    }
                }
            } else if let error {
                ContentUnavailableView(error, systemImage: "photo.badge.exclamationmark")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do {
                let data = data
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try InspectorBitmap(data: data)
                }.value
                guard !Task.isCancelled else { return }
                bitmap = loaded
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct LiveTextOverlay: NSViewRepresentable {
    let analysis: ImageAnalysis

    func makeNSView(context: Context) -> ImageAnalysisOverlayView {
        let overlay = ImageAnalysisOverlayView(frame: .zero)
        overlay.preferredInteractionTypes = .textSelection
        overlay.analysis = analysis
        return overlay
    }

    func updateNSView(_ view: ImageAnalysisOverlayView, context: Context) {
        if view.analysis !== analysis { view.analysis = analysis }
    }
}
