import CryptoKit
import Darwin
import Foundation

/// Version 1 is a header, a length-prefixed manifest, one length-prefixed
/// binary plist per clip, then SHA-256 of all preceding bytes. No encryption.
private struct ArchiveManifest: Codable {
    let boards: [Board]
    let count: Int
}

private struct ArchiveItem: Codable {
    let card: Card
    let content: ClipContent
}

private final class ArchiveStream {
    static let magic = Data("Capyko\n".utf8)
    static let version: UInt32 = 1
    // A binary plist may encode a mixed-script string as UTF-16.
    private static let maxFrameSize = 384 * 1024 * 1024
    let file: FileHandle
    private var digest = SHA256()

    init(_ file: FileHandle) { self.file = file }

    func write(_ data: Data) throws {
        digest.update(data: data)
        try file.write(contentsOf: data)
    }

    func writeNumber(_ value: UInt32) throws {
        var number = value.bigEndian
        try withUnsafeBytes(of: &number) { try write(Data($0)) }
    }

    func encode<T: Encodable>(_ value: T) throws {
        let data = try PropertyListEncoder().encode(value)
        guard data.count <= Self.maxFrameSize else { throw LibraryError.tooLarge }
        try writeNumber(UInt32(data.count))
        try write(data)
    }

    func finish() throws {
        try file.write(contentsOf: Data(digest.finalize()))
        try file.synchronize()
    }

    func read(_ count: Int, hashed: Bool = true) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            guard let part = try file.read(upToCount: min(count - bytes.count, 1024 * 1024)),
                  !part.isEmpty else { throw LibraryError.badArchive }
            bytes.append(part)
        }
        if hashed { digest.update(data: bytes) }
        return bytes
    }

    func readNumber() throws -> UInt32 {
        try read(4).withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) }
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let size = try Int(readNumber())
        guard (1...Self.maxFrameSize).contains(size) else { throw LibraryError.badArchive }
        let bytes = try read(size)
        do { return try PropertyListDecoder().decode(type, from: bytes) }
        catch { throw LibraryError.badArchive }
    }

    func verify() throws {
        let expected = Data(digest.finalize())
        guard try read(expected.count, hashed: false) == expected,
              try file.read(upToCount: 1)?.isEmpty != false else { throw LibraryError.badArchive }
    }
}

extension ClipLibrary {
    func exportArchive(to url: URL) throws {
        let target = url.resolvingSymlinksInPath().standardizedFileURL.path
        let database = databaseURL.resolvingSymlinksInPath().standardizedFileURL.path
        let vault = databaseURL.deletingLastPathComponent().appendingPathComponent("Vault.bin")
            .resolvingSymlinksInPath().standardizedFileURL.path
        let device = databaseURL.deletingLastPathComponent().appendingPathComponent("Vault.device")
            .resolvingSymlinksInPath().standardizedFileURL.path
        guard url.isFileURL, ![database, database + "-wal", database + "-shm", vault, device].contains(where: {
            $0.caseInsensitiveCompare(target) == .orderedSame
        }) else {
            throw LibraryError.write
        }

        // Write a private sibling so an interrupted export leaves a previous backup intact.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw LibraryError.write }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            let stream = ArchiveStream(file)
            try db.transaction(readOnly: true) {
                try stream.write(ArchiveStream.magic)
                try stream.writeNumber(ArchiveStream.version)
                try stream.encode(ArchiveManifest(boards: boards(), count: stats().count))
                let rows = try db.query("""
                    SELECT \(Self.fields), p.data FROM clips c JOIN payloads p ON p.id = c.id ORDER BY c.number
                    """)
                while try rows.step() {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let item = try ArchiveItem(card: Self.readCard(rows), content: StoredClip.decode(rows.data(Self.fieldCount)))
                        try stream.encode(item)
                    }
                }
            }
            try Task.checkCancellation()
            try stream.finish()
            try file.close()
            guard Darwin.rename(temp.path, url.path) == 0 else { throw LibraryError.write }
        } catch {
            try? file.close()
            _ = Darwin.unlink(temp.path)
            throw error as? LibraryError ?? LibraryError.write
        }
    }

    @discardableResult
    func importArchive(from url: URL, reservedBoards: Set<UUID> = []) throws -> Int {
        guard url.isFileURL, let file = try? FileHandle(forReadingFrom: url) else { throw LibraryError.read }
        defer { try? file.close() }
        do {
            let stream = ArchiveStream(file)
            guard try stream.read(ArchiveStream.magic.count) == ArchiveStream.magic else {
                throw LibraryError.badArchive
            }
            guard try stream.readNumber() == ArchiveStream.version else { throw LibraryError.archiveVersion }
            let manifest = try stream.decode(ArchiveManifest.self)
            guard manifest.count >= 0 else { throw LibraryError.badArchive }
            // A malformed record, trailing data or bad final checksum rolls back
            // new boards, metadata merges, payloads and the full-text index together.
            return try db.transaction {
                let boardIDs = try mergeBoards(manifest.boards, reserved: reservedBoards)
                var seen = Set<UUID>()
                var added = 0
                for _ in 0..<manifest.count {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let item = try stream.decode(ArchiveItem.self)
                        var card = item.card
                        guard seen.insert(card.id).inserted, card.kind == item.content.kind,
                              card.date.timeIntervalSince1970.isFinite, (0..<Int.max).contains(card.revision),
                              card.starredIn.isSubset(of: card.boards),
                              card.boards.allSatisfy({ boardIDs[$0] != nil }) else {
                            throw LibraryError.badArchive
                        }
                        card.boards = Set(card.boards.compactMap { boardIDs[$0] })
                        card.starredIn = Set(card.starredIn.compactMap { boardIDs[$0] })
                        if try merge(card, content: item.content).added { added += 1 }
                    }
                }
                try stream.verify()
                try Task.checkCancellation()
                return added
            }
        } catch { throw error as? LibraryError ?? LibraryError.read }
    }

    private func mergeBoards(_ incoming: [Board], reserved: Set<UUID>) throws -> [UUID: UUID] {
        let existing = try boards()
        let localIDs = Set(existing.map(\.id))
        // Match one-to-one. Two same-named boards in a valid backup must
        // still round-trip as separate boards when restored into an empty library.
        let incomingIDs = Set(incoming.map(\.id))
        var byName = Dictionary(grouping: existing.filter { !incomingIDs.contains($0.id) }.reversed(),
                                by: \.name)
        var mapping = [UUID: UUID]()
        for value in incoming {
            let board = try Self.validated(value)
            guard mapping[board.id] == nil else { throw LibraryError.badArchive }
            if localIDs.contains(board.id) {
                mapping[board.id] = board.id
            } else if let local = byName[board.name]?.popLast() {
                mapping[board.id] = local.id
            } else {
                var target = board
                if reserved.contains(board.id) { target.id = UUID() }
                try save(target)
                mapping[board.id] = target.id
            }
        }
        return mapping
    }
}
