import Darwin
import Foundation
import UniformTypeIdentifiers

private enum LegacyImportError: LocalizedError {
    case recordSize

    var errorDescription: String? {
        tr("Одна запись в JSON превышает 320 МБ. Импорт отменён.",
           "A JSON record exceeds 320 MB. The import was cancelled.")
    }
}

/// Locate dictionary boundaries in fixed-size chunks. Foundation decodes each
/// record separately, so the whole base64 archive never becomes a String or Data.
/// Offsets also allow version checking before any writes, in any root key order.
private final class LegacyJSON {
    private let file: FileHandle
    private let decoder = JSONDecoder()
    private var buffer = [UInt8]()
    private var index = 0
    private var base = 0
    private var offset: Int { base + index }

    private(set) var items = [Range<Int>]()
    private(set) var pinboards = [Range<Int>]()

    init(_ url: URL) throws {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: url) else { throw LibraryError.read }
        self.file = file
        decoder.dateDecodingStrategy = .iso8601

        var keys = Set<String>()
        if try refill(), buffer.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        try expect(0x7B) // {
        repeat {
            let key = try decode(String.self, at: value())
            guard keys.insert(key).inserted else { throw LibraryError.badArchive }
            try expect(0x3A) // :
            switch key {
            case "version":
                guard try decode(Int.self, at: value()) == 1 else { throw LibraryError.archiveVersion }
            case "exportedAt":
                _ = try decode(Date.self, at: value())
            case "items":
                items = try records()
            case "pinboards":
                pinboards = try records()
            default:
                let bytes = try read(value())
                guard (try? JSONSerialization.jsonObject(with: bytes, options: .fragmentsAllowed)) != nil else {
                    throw LibraryError.badArchive
                }
            }
        } while try accept(0x2C) // ,
        try expect(0x7D) // }
        guard try next() == nil, keys.isSuperset(of: ["version", "exportedAt", "items", "pinboards"]) else {
            throw LibraryError.badArchive
        }
    }

    deinit { try? file.close() }

    private func refill() throws -> Bool {
        if index < buffer.count { return true }
        try Task.checkCancellation()
        base += index
        index = 0
        do {
            buffer = try autoreleasepool {
                Array(try file.read(upToCount: 1_048_576) ?? Data())
            }
        } catch { throw LibraryError.read }
        return !buffer.isEmpty
    }

    private func next() throws -> UInt8? {
        while try refill() {
            switch buffer[index] {
            case 9, 10, 13, 32: index += 1
            default: return buffer[index]
            }
        }
        return nil
    }

    private func accept(_ byte: UInt8) throws -> Bool {
        guard try next() == byte else { return false }
        index += 1
        return true
    }

    private func expect(_ byte: UInt8) throws {
        guard try accept(byte) else { throw LibraryError.badArchive }
    }

    private func records() throws -> [Range<Int>] {
        try expect(0x5B) // [
        if try accept(0x5D) { return [] }
        var ranges = [Range<Int>]()
        repeat {
            guard try next() == 0x7B else { throw LibraryError.badArchive }
            ranges.append(try value())
        } while try accept(0x2C)
        try expect(0x5D) // ]
        return ranges
    }

    private func value() throws -> Range<Int> {
        guard let first = try next() else { throw LibraryError.badArchive }
        let start = offset
        let simple = first != 0x22 && first != 0x7B && first != 0x5B
        var depth = 0
        var quoted = false
        var escaped = false
        while try refill() {
            let end = try buffer.withUnsafeBufferPointer { bytes -> Int? in
                var i = index
                while i < bytes.count {
                    let b = bytes[i]
                    if simple && (b == 0x2C || b == 0x7D || b == 0x5D || b <= 32) { return i }
                    i += 1
                    if escaped {
                        escaped = false
                    } else if quoted {
                        if b == 0x5C { escaped = true } // backslash
                        if b == 0x22 {
                            quoted = false
                            if depth == 0 { return i }
                        }
                    } else if b == 0x22 {
                        quoted = true
                    } else if b == 0x7B || b == 0x5B {
                        depth += 1
                        guard depth <= 512 else { throw LibraryError.badArchive }
                    } else if b == 0x7D || b == 0x5D {
                        depth -= 1
                        if depth == 0 { return i }
                    }
                }
                return nil
            }
            index = end ?? buffer.count
            guard offset - start <= 320 * 1024 * 1024 else { throw LegacyImportError.recordSize }
            if end != nil, offset > start { return start..<offset }
            if end != nil { throw LibraryError.badArchive }
        }
        throw LibraryError.badArchive
    }

    /// pread leaves the framing cursor unchanged and catches truncation instead
    /// of faulting on a memory-mapped page if the selected file changes.
    private func read(_ range: Range<Int>) throws -> Data {
        var data = Data(count: range.count)
        try data.withUnsafeMutableBytes { bytes in
            guard let start = bytes.baseAddress else { throw LibraryError.badArchive }
            var done = 0
            while done < range.count {
                let count = pread(file.fileDescriptor, start.advanced(by: done), range.count - done,
                                  off_t(range.lowerBound + done))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw LibraryError.read }
                done += count
            }
        }
        return data
    }

    func decode<T: Decodable>(_ type: T.Type, at range: Range<Int>) throws -> T {
        let bytes = try read(range)
        do { return try decoder.decode(type, from: bytes) }
        catch { throw LibraryError.badArchive }
    }
}

private struct LegacyBoard: Decodable {
    let name, symbol, tint: String
    let emoji: String?
    let itemHashes: [String]
    let favoriteItemHashes: [String]?

    var board: Board {
        var result = Board(name: name.trimmingCharacters(in: .whitespacesAndNewlines), emoji: emoji)
        let hex = tint.hasPrefix("#") ? String(tint.dropFirst()) : tint
        if hex.utf8.count == 6, hex.allSatisfy(\.isHexDigit) { result.color = "#" + hex }
        return result
    }
}

/// Unknown kinds can have a different payload schema. Skip them without
/// weakening validation of any of the known record types.
private struct LegacyRecord: Decodable {
    private enum Keys: String, CodingKey { case kind }
    let item: LegacyItem?

    init(from decoder: Decoder) throws {
        let tag = try decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .kind)
        item = LegacyItem.Kind(rawValue: tag) == nil ? nil : try LegacyItem(from: decoder)
    }
}

private struct LegacyItem: Decodable {
    enum Kind: String, Decodable { case text, richText, link, color, image, file }

    struct Representation: Decodable {
        let uti, dataBase64: String

        func bytes() throws -> Data? {
            guard dataBase64.utf8.count <= ((ClipCodec.maxBytes + 2) / 3) * 4 else { throw LibraryError.tooLarge }
            guard let data = Data(base64Encoded: dataBase64), !data.isEmpty else { return nil }
            guard data.count <= ClipCodec.maxBytes else { throw LibraryError.tooLarge }
            return data
        }
    }

    let kind: Kind
    let contentHash: String
    let createdAt, lastUsedAt: Date
    let isFavorite: Bool
    let representations: [Representation]
    let plainText, title, linkTitle, appName, appBundleID: String?

    private func first(_ uti: String) throws -> Data? {
        for format in representations where format.uti == uti {
            if let data = try format.bytes() { return data }
        }
        return nil
    }

    private func image() throws -> ClipContent? {
        // Keep original PNG bytes when available. Other encodings are converted
        // locally because Capyko stores one PNG representation per image.
        for type in [UTType.png, .tiff, .jpeg] {
            for format in representations where format.uti == type.identifier {
                guard let data = try format.bytes() else { continue }
                if type == .png {
                    if ClipCodec.imageSource(data, type: .png) != nil {
                        return ClipContent(kind: .image, png: data)
                    }
                } else if let png = try? ClipCodec.convert(data, from: type, to: .png) {
                    return ClipContent(kind: .image, png: png)
                }
            }
        }
        return nil
    }

    private func files() throws -> ClipContent? {
        var paths = [String]()
        for format in representations where format.uti == UTType.fileURL.identifier {
            guard let data = try format.bytes(), let text = String(data: data, encoding: .utf8),
                  let url = URL(string: text), url.isFileURL,
                  url.host?.isEmpty != false || url.host?.lowercased() == "localhost" else { continue }
            let path = url.path(percentEncoded: false)
            if path.hasPrefix("/"), !path.contains("\0") { paths.append(path) }
        }
        return paths.isEmpty ? nil : ClipContent(kind: .files, paths: paths)
    }

    func content() throws -> ClipContent? {
        switch kind {
        case .image: return try image()
        case .file: return try files()
        case .text, .richText, .link, .color: break
        }
        let utf8 = try first(UTType.utf8PlainText.identifier).flatMap { String(data: $0, encoding: .utf8) }
        if kind == .color {
            let native = try first("com.apple.cocoa.pasteboard.color").flatMap { String(data: $0, encoding: .utf8) }
            for value in [utf8, native, plainText].compactMap({ $0 }) {
                if ClipClassifier.color(value) != nil { return ClipContent(kind: .color, text: value) }
                if value.utf8.count == 6, value.allSatisfy(\.isHexDigit) {
                    return ClipContent(kind: .color, text: "#" + value)
                }
            }
            return nil
        }
        let rtf = try first(UTType.rtf.identifier)
        let html = try first(UTType.html.identifier)
        let text = utf8 ?? plainText.flatMap { $0.isEmpty ? nil : $0 } ?? ClipCodec.plainFallback(rtf: rtf, html: html)
        guard let text, !text.isEmpty else { return nil }
        // Copy may have classified a custom URI as a link. Keep the text and pins
        // without making a non-web URL actionable in Capyko.
        let isWebLink = kind == .link && ClipClassifier.link(text) != nil
        return ClipContent(kind: isWebLink ? .link : .text, text: text, rtf: rtf, html: html)
    }

    func metadata(for type: ClipType) -> Card {
        let source = (appName ?? appBundleID).map { ClipSource(name: $0, bundleID: appBundleID) }
        return Card(kind: type, excerpt: "", title: title ?? (kind == .link ? linkTitle : nil),
                    source: source, date: lastUsedAt, favorite: isFavorite)
    }
}

extension ClipLibrary {
    /// Explicit, local import only. Hashes are opaque relationship keys, never
    /// recomputed from converted PNG bytes, normalized paths, or styled text.
    func importLegacy(from url: URL) throws -> (added: Int, skipped: Int, missing: Int) {
        let archive = try LegacyJSON(url)
        return try db.transaction {
            try db.script("CREATE TEMP TABLE legacyIDs(hash TEXT PRIMARY KEY, clip TEXT NOT NULL) WITHOUT ROWID")
            var added = 0, skipped = 0, missing = 0
            // The export is newest-first with whole-second dates. Insert in
            // reverse so SQLite's descending row-number tiebreaker keeps that order.
            for range in archive.items.reversed() {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let item = try archive.decode(LegacyRecord.self, at: range).item else {
                        skipped += 1
                        return
                    }
                    guard !item.contentHash.isEmpty else { throw LibraryError.badArchive }
                    let hash = SQLValue.text(item.contentHash)
                    if try db.query("SELECT 1 FROM legacyIDs WHERE hash = ?", [hash]).step() { return }
                    guard let content = try item.content() else {
                        skipped += 1
                        return
                    }
                    let saved = try merge(item.metadata(for: content.kind), content: content)
                    if saved.added { added += 1 }
                    try db.run("INSERT INTO legacyIDs(hash, clip) VALUES (?, ?)", [hash, .id(saved.id)])
                }
            }

            var byName = Dictionary(try boards().map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
            for range in archive.pinboards {
                try Task.checkCancellation()
                try autoreleasepool {
                    let incoming = try archive.decode(LegacyBoard.self, at: range)
                    let board = incoming.board
                    let id = byName[board.name] ?? board.id
                    if byName[board.name] == nil {
                        try save(board)
                        byName[board.name] = id
                    }
                    let stars = Set(incoming.favoriteItemHashes ?? [])
                    for hash in Set(incoming.itemHashes) {
                        try Task.checkCancellation()
                        let changed = try db.run("""
                            INSERT INTO pins(clip, board, starred)
                            SELECT clip, ?, ? FROM legacyIDs WHERE hash = ?
                            ON CONFLICT(clip, board) DO UPDATE SET starred = MAX(pins.starred, excluded.starred)
                            """, [.id(id), .flag(stars.contains(hash)), .text(hash)])
                        if changed == 0 { missing += 1 }
                    }
                }
            }
            try Task.checkCancellation()
            try db.script("DROP TABLE temp.legacyIDs")
            return (added, skipped, missing)
        }
    }
}
