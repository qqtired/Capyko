import AppKit
import CoreImage
import SwiftUI

struct ColorValues {
    let hex: String
    let rgb: String
    let hsl: String

    init?(_ value: String) {
        guard let color = ClipClassifier.color(value)?.usingColorSpace(.sRGB) else { return nil }
        let r = Double(color.redComponent), g = Double(color.greenComponent), b = Double(color.blueComponent)
        let a = Double(color.alphaComponent)
        func channel(_ value: Double) -> Int { Int((255 * max(0, min(1, value))).rounded()) }
        let list = [r, g, b] + (a < 1 ? [a] : [])
        hex = "#" + list.map { String(format: "%02X", channel($0)) }.joined()
        let alpha = a < 1 ? " / " + String(format: "%.3g", locale: Locale(identifier: "en_US_POSIX"), a) : ""
        rgb = "rgb(\(channel(r)) \(channel(g)) \(channel(b))\(alpha))"
        let hi = max(r, g, b), lo = min(r, g, b)
        let delta = hi - lo
        let light = (hi + lo) / 2
        let saturation = delta == 0 ? 0 : delta / (1 - abs(2 * light - 1))
        var hue = 0.0
        if delta > 0 {
            if hi == r { hue = (g - b) / delta }
            else if hi == g { hue = (b - r) / delta + 2 }
            else { hue = (r - g) / delta + 4 }
        }
        let degrees = (Int((hue * 60).rounded()) + 360) % 360
        hsl = "hsl(\(degrees) \(Int((100 * saturation).rounded()))% \(Int((100 * light).rounded()))%\(alpha))"
    }
}

enum QRText {
    static func read(_ data: Data) throws -> [String] {
        guard let source = ClipCodec.imageSource(data, type: .png),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4096,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        else { throw InspectorImageError.unreadable }
        var seen = Set<String>()
        let image = CIImage(cgImage: cg)
        return detector.features(in: image).compactMap { feature in
            guard let text = (feature as? CIQRCodeFeature)?.messageString,
                  !text.isEmpty, seen.insert(text).inserted else { return nil }
            return text
        }
    }
}

struct QRResult: View {
    let codes: [String]
    let copy: (String) throws -> Void
    let cancel: () -> Void
    @State private var selected = 0
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(tr("Содержимое QR-кода", "QR code contents"), systemImage: "qrcode").font(.title3.bold())
                Spacer()
                if codes.count > 1 {
                    Picker(tr("Код", "Code"), selection: $selected) {
                        ForEach(codes.indices, id: \.self) { Text("\($0 + 1) / \(codes.count)").tag($0) }
                    }.frame(width: 142)
                }
            }
            ScrollView {
                Text(verbatim: codes[selected]).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .frame(maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            Text(error.isEmpty ? tr("Распознано на этом Mac. Ссылки автоматически не открываются.",
                                   "Decoded on this Mac. Links won’t open automatically.") : error)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(tr("Закрыть", "Close"), action: cancel).keyboardShortcut(.cancelAction)
                Button(tr("Копировать текст", "Copy text")) {
                    do { try copy(codes[selected]) } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22)
    }
}
