import AppKit
import ImageIO
import UniformTypeIdentifiers

enum TransferFailure: LocalizedError {
    case empty, noText, tooLarge, image, write, changed, denied, staging

    var errorDescription: String? {
        switch self {
        case .empty: tr("Нет данных для копирования", "Nothing to copy")
        case .noText: tr("В выбранных карточках нет текста", "The selected clips contain no text")
        case .tooLarge: tr("Слишком большой объект для истории", "This item is too large for history")
        case .image: tr("Не удалось прочитать изображение", "Couldn’t read the image")
        case .write: tr("Не удалось записать данные в буфер", "Couldn’t write to the clipboard")
        case .changed: tr("Буфер обмена изменился. Повторите попытку.", "Clipboard changed. Try again.")
        case .denied:
            tr("Разрешите доступ к буферу обмена в Системных настройках.",
               "Allow clipboard access in System Settings.")
        case .staging: tr("Не удалось подготовить вложения", "Couldn’t prepare the attachments")
        }
    }
}

enum ClipCodec {
    static let maxBytes = 100 * 1024 * 1024

    static func imageSource(_ data: Data, type: UTType) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == type.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 64_000_000 / height else { return nil }
        return source
    }

    static func convert(_ data: Data, from: UTType, to: UTType) throws -> Data {
        guard let source = imageSource(data, type: from),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw TransferFailure.image }
        return try encode(to == .png ? stablePNGSource(image) : image, as: to)
    }

    private static func encode(_ image: CGImage, as type: UTType) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { throw TransferFailure.image }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw TransferFailure.image }
        return output as Data
    }

    // ImageIO can synthesize a new ICC profile with the current time for an undated
    // TIFF. Probe one pixel to get the profile ImageIO would use, without rendering
    // the full image twice. Keep the actual color transform and pixel data intact.
    private static func stablePNGSource(_ image: CGImage) -> CGImage {
        guard let original = image.colorSpace?.copyICCData() as Data?,
              original.count >= 128, original[24..<36].allSatisfy({ $0 == 0 }),
              let pixel = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
              let data = try? encode(pixel, as: .png),
              let source = imageSource(data, type: .png),
              let sample = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let profile = sample.colorSpace?.copyICCData() as Data?,
              let stable = stableGeneratedProfile(profile),
              let space = CGColorSpace(iccData: stable as CFData),
              let copy = image.copy(colorSpace: space) else { return image }
        return copy
    }

    static func stableGeneratedProfile(_ profile: Data) -> Data? {
        // ICC.1 header, table 17. Never change a profile carrying a profile ID.
        guard profile.count >= 128, profile[36..<40].elementsEqual("acsp".utf8),
              profile[84..<100].allSatisfy({ $0 == 0 }) else { return nil }
        var result = profile
        // Stable UTC placeholder for a missing creation date (2000-01-01).
        result.replaceSubrange(24..<36, with: [7, 208, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0])
        return result
    }

    static func hexColor(_ data: Data) -> String? {
        guard let value = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data),
              let color = value.usingColorSpace(.sRGB) else { return nil }
        var components = [color.redComponent, color.greenComponent, color.blueComponent]
        if color.alphaComponent < 1 { components.append(color.alphaComponent) }
        guard components.allSatisfy(\.isFinite) else { return nil }
        return "#" + components.map { String(format: "%02X", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }

    static func plainFallback(rtf: Data?, html: Data?) -> String? {
        if let rtf, let string = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string,
           !string.isEmpty { return string }
        // Avoid the WebKit-backed HTML importer. Clip markup must never fetch remote resources.
        guard let html, let markup = String(data: html, encoding: .utf8) ?? String(data: html, encoding: .utf16),
              markup.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
              let root = try? XMLDocument(xmlString: markup,
                  options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]).rootElement() else { return nil }
        var result = ""
        func append(_ node: XMLNode) {
            let tag = node.name?.lowercased()
            switch tag {
            case "head", "style", "script", "noscript", "template": return
            case "br": result += "\n"
            default:
                if node.kind == .text { result += node.stringValue ?? "" }
                for child in node.children ?? [] { append(child) }
                if let tag, ["div", "p", "li", "tr"].contains(tag), !result.hasSuffix("\n") { result += "\n" }
            }
        }
        append(root)
        if result.hasSuffix("\n") { result.removeLast() }
        return result.isEmpty ? nil : result
    }
}
