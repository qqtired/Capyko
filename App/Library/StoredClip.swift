import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Deduplication uses only the primary paste value, so a fresh capture can
/// replace auxiliary formats without losing the card's metadata.
struct StoredClip {
    let content: ClipContent
    let byteCount: Int
    let fingerprint: Data
    let imageKey: Data?

    init(_ value: ClipContent) throws {
        let formats = [value.rtf, value.html, value.png].compactMap { $0 }
        guard value.text.utf8.count <= ClipCodec.maxBytes,
              formats.allSatisfy({ $0.count <= ClipCodec.maxBytes }) else { throw LibraryError.tooLarge }
        let bytes = value.text.utf8.count + value.paths.reduce(0) { $0 + $1.utf8.count }
            + formats.reduce(0) { $0 + $1.count }
        guard bytes <= 256 * 1024 * 1024 else { throw LibraryError.tooLarge }

        if value.isTemplate == true {
            guard value.kind == .text else { throw LibraryError.invalidClip }
            _ = try ReplyTemplate(value.text)
        }
        switch value.kind {
        case .image:
            guard let png = value.png, ClipCodec.imageSource(png, type: .png) != nil else {
                throw LibraryError.invalidClip
            }
        case .files:
            guard !value.paths.isEmpty,
                  value.paths.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else {
                throw LibraryError.invalidClip
            }
        case .link:
            guard ClipClassifier.link(value.text) != nil else { throw LibraryError.invalidClip }
        case .color:
            guard ClipClassifier.color(value.text) != nil else { throw LibraryError.invalidClip }
        case .text, .code:
            guard !value.text.isEmpty else { throw LibraryError.invalidClip }
        }
        guard (value.kind == .files || value.paths.isEmpty),
              (value.kind == .image || value.png == nil) else { throw LibraryError.invalidClip }

        var hash = SHA256()
        func append(_ data: Data?) {
            var length = Int64(data?.count ?? -1).bigEndian
            withUnsafeBytes(of: &length) { hash.update(bufferPointer: $0) }
            if let data { hash.update(data: data) }
        }
        switch value.kind {
        case .image:
            append(Data("image".utf8))
            append(value.png)
        case .files:
            append(Data("files".utf8))
            for path in value.paths { append(Data(path.utf8)) }
        default:
            append(Data("text".utf8))
            append(Data(value.text.utf8))
        }

        content = value
        byteCount = bytes
        fingerprint = Data(hash.finalize())
        imageKey = value.png.flatMap(Self.pixelKey)
    }

    // Only identical samples in the same color space match. Different PNG
    // compression, DPI and timestamp metadata must not create a new card.
    // Animated images still require a byte-for-byte match of every frame.
    static func pixelKey(_ png: Data) -> Data? {
        guard let source = ClipCodec.imageSource(png, type: .png),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = image.colorSpace, space.model == .rgb || space.model == .monochrome,
              let samples = image.dataProvider?.data as Data? else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        let width = (image.width * image.bitsPerPixel + 7) / 8
        guard width > 0, width <= image.bytesPerRow, image.height <= samples.count / image.bytesPerRow else {
            return nil
        }
        var hash = SHA256()
        for field in [image.width, image.height, image.bitsPerComponent, image.bitsPerPixel,
                      Int(image.bitmapInfo.rawValue), orientation, Int(space.model.rawValue)] {
            var number = Int64(field).bigEndian
            withUnsafeBytes(of: &number) { hash.update(bufferPointer: $0) }
        }
        if var profile = space.copyICCData() as Data? {
            if profile.count >= 128 {
                // Profile creation time and ID don't change color rendering.
                profile.resetBytes(in: 24..<36)
                profile.resetBytes(in: 84..<100)
            }
            hash.update(data: profile)
        }
        samples.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for line in 0..<image.height {
                let start = line * image.bytesPerRow
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[start..<(start + width)]))
            }
        }
        return Data(hash.finalize())
    }

    var excerpt: String { Self.excerpt(for: content) }

    static func excerpt(for content: ClipContent) -> String {
        if content.kind == .files {
            return String(content.paths.prefix(32).map { ($0 as NSString).lastPathComponent }
                .joined(separator: "\n").prefix(2400))
        }
        return String(content.text.prefix(2400))
    }

    var searchable: String {
        Self.normalize(([content.text] + content.paths).joined(separator: "\n"))
    }

    static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    static func decode(_ data: Data) throws -> ClipContent {
        do { return try PropertyListDecoder().decode(ClipContent.self, from: data) }
        catch { throw LibraryError.invalidClip }
    }
}
