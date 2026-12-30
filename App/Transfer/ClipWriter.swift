import AppKit

/// Most destinations accept PNG directly. Only pay to generate TIFF if a reader asks for it.
private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    let png: Data

    init(_ png: Data) { self.png = png }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .tiff, let data = try? ClipCodec.convert(png, from: .png, to: .tiff) {
            item.setData(data, forType: .tiff)
        }
    }
}

extension ClipTransfer {
    static func items(_ contents: [ClipContent], plain: Bool) throws -> [NSPasteboardItem] {
        try prepare(contents, plain: plain, dragging: true)
    }

    static func prepare(_ contents: [ClipContent], plain: Bool, dragging: Bool) throws -> [NSPasteboardItem] {
        guard !contents.isEmpty else { throw TransferFailure.empty }
        let texts = contents.filter { $0.kind != .files && $0.kind != .image && !$0.text.isEmpty }
        if plain || texts.count == contents.count {
            guard !texts.isEmpty else { throw TransferFailure.noText }
            let single = texts.count == 1 ? texts[0] : ClipContent(kind: .text, text: texts.map(\.text).joined(separator: "\n"))
            return [try textItem(single, plain: plain)]
        }

        // Validate the entire request before creating temporary files or claiming the clipboard.
        for content in contents {
            switch content.kind {
            case .files:
                guard !content.paths.isEmpty, content.paths.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") })
                else { throw TransferFailure.empty }
            case .image:
                guard let png = content.png, ClipCodec.imageSource(png, type: .png) != nil
                else { throw TransferFailure.image }
            default:
                guard !content.text.isEmpty else { throw TransferFailure.noText }
            }
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Capyko-\(UUID())", isDirectory: true)
        var items: [NSPasteboardItem] = []
        for (index, content) in contents.enumerated() {
            switch content.kind {
            case .files:
                for path in content.paths {
                    items.append(try fileItem(URL(fileURLWithPath: path, isDirectory: false)))
                }
            case .image:
                guard let png = content.png else { throw TransferFailure.image }
                if contents.count > 1 || dragging {
                    // File-based paste targets need stable URLs, including after Capyko exits.
                    let file = folder.appendingPathComponent("Capyko \(index + 1).png", isDirectory: false)
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                                attributes: [.posixPermissions: 0o700])
                        try png.write(to: file, options: .withoutOverwriting)
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                    } catch { throw TransferFailure.staging }
                    items.append(try fileItem(file))
                } else {
                    let item = NSPasteboardItem()
                    guard item.setData(png, forType: .png),
                          item.setDataProvider(TIFFProvider(png), forTypes: [.tiff]) else { throw TransferFailure.write }
                    items.append(item)
                }
            default:
                items.append(try textItem(content, plain: false))
            }
        }
        return items
    }

    private static func fileItem(_ url: URL) throws -> NSPasteboardItem {
        let item = NSPasteboardItem()
        guard item.setString(url.absoluteString, forType: .fileURL) else { throw TransferFailure.write }
        return item
    }

    private static func textItem(_ content: ClipContent, plain: Bool) throws -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if !plain {
            if let rtf = content.rtf, !item.setData(rtf, forType: .rtf) { throw TransferFailure.write }
            if let html = content.html, !item.setData(html, forType: .html) { throw TransferFailure.write }
            if content.kind == .link, let url = ClipClassifier.link(content.text),
               !item.setString(url.absoluteString, forType: .URL) { throw TransferFailure.write }
            if content.kind == .color, let color = ClipClassifier.color(content.text),
               let data = color.pasteboardPropertyList(forType: .color) as? Data,
               !item.setData(data, forType: .color) { throw TransferFailure.write }
        }
        guard item.setString(content.text, forType: .string) else { throw TransferFailure.write }
        return item
    }
}
