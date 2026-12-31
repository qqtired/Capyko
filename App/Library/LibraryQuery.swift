import Foundation

extension ClipLibrary {
    /// Shared projection for pages, individual cards and the temporary undo rows.
    static let fields = """
        c.id, c.kind, c.excerpt, c.title, c.source, c.bundle, c.date, c.favorite, c.bytes, c.files, c.revision,
        (SELECT group_concat(board) FROM pins WHERE clip = c.id) AS memberships,
        (SELECT group_concat(board) FROM pins WHERE clip = c.id AND starred = 1) AS stars, c.boardOnly, c.isTemplate
        """

    // The payload follows the projection in both the archive and the undo table.
    static let fieldCount: Int32 = 15

    static func readCard(_ row: LibraryStatement, start: Int32 = 0) throws -> Card {
        guard let id = row.text(start).flatMap(UUID.init(uuidString:)),
              let kind = row.text(start + 1).flatMap(ClipType.init(rawValue:)) else {
            throw LibraryError.invalidClip
        }

        func boardIDs(_ index: Int32) -> Set<UUID> {
            let list = (row.text(start + index) ?? "").split(separator: ",")
            return Set(list.compactMap { UUID(uuidString: String($0)) })
        }

        return Card(
            id: id, kind: kind, excerpt: row.text(start + 2) ?? "", title: row.text(start + 3),
            source: row.text(start + 4).map { ClipSource(name: $0, bundleID: row.text(start + 5)) },
            date: Date(timeIntervalSince1970: row.real(start + 6)), boards: boardIDs(11),
            favorite: row.int(start + 7) != 0, starredIn: boardIDs(12),
            byteCount: row.int(start + 8), fileCount: row.int(start + 9), revision: row.int(start + 10),
            boardOnly: row.int(start + 13) == 1 ? true : nil,
            isTemplate: row.int(start + 14) == 1 ? true : nil
        )
    }

    func card(_ id: UUID) throws -> Card {
        let row = try db.query("SELECT \(Self.fields) FROM clips c WHERE c.id = ?", [.id(id)])
        guard try row.step() else { throw LibraryError.missingClip }
        return try Self.readCard(row)
    }

    func card(matching fingerprint: Data) throws -> Card? {
        let row = try db.query("SELECT \(Self.fields) FROM clips c WHERE c.fingerprint = ?", [.blob(fingerprint)])
        return try row.step() ? Self.readCard(row) : nil
    }

    private struct Filter {
        var from = "FROM clips c"
        var order: String
        var values = [SQLValue]()

        init(_ query: ClipQuery, imageText: Bool, excludingTemplates: Bool = false) {
            var conditions = [String]()
            if excludingTemplates { conditions.append("c.isTemplate = 0") }
            var star = "c.favorite"
            if let board = query.board {
                from += " JOIN pins scope ON scope.clip = c.id AND scope.board = ?"
                values.append(.id(board))
                star = "scope.starred"
            } else {
                conditions.append("c.boardOnly = 0")
            }
            order = "\(star) DESC, c.date DESC, c.number DESC"
            if query.favoritesOnly { conditions.append("\(star) = 1") }
            if query.excludingFavorites { conditions.append("\(star) = 0") }
            if let kind = query.kind {
                conditions.append("c.kind = ?")
                values.append(.text(kind.rawValue))
            }
            if !query.types.isEmpty {
                conditions.append("c.kind IN (\(marks(query.types.count)))")
                values += query.types.map { .text($0.rawValue) }
            }
            if !query.boards.isEmpty {
                conditions.append("c.id IN (SELECT clip FROM pins WHERE board IN (\(marks(query.boards.count))))")
                values += query.boards.map { .id($0) }
            }
            if let name = query.app, !name.isEmpty {
                conditions.append("(c.appKey = ? OR c.bundle = ? COLLATE NOCASE)")
                values += [.text(StoredClip.normalize(name)), .text(name)]
            }
            if let after = query.after {
                conditions.append("c.date >= ?")
                values.append(.real(after.timeIntervalSince1970))
            }
            if let before = query.before {
                conditions.append("c.date < ?")
                values.append(.real(before.timeIntervalSince1970))
            }
            let text = StoredClip.normalize(query.search.trimmingCharacters(in: .whitespacesAndNewlines))
            if query.kind == nil, query.types.isEmpty, let kind = ClipType.named(text) {
                conditions.append("c.kind = ?")
                values.append(.text(kind.rawValue))
            } else if text.first == ".", text.count > 1,
                      text.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber }) {
                // Each stored file path is a separate line. Match the whole suffix,
                // not a folder name, a longer extension or a mention in copied text.
                let files = """
                    (c.kind = 'files' AND c.number IN
                        (SELECT rowid FROM search WHERE instr(body || char(10), ? || char(10)) > 0))
                    """
                conditions.append(text == ".png" ? "(c.kind = 'image' OR \(files))" : files)
                values.append(.text(text))
            } else if !text.isEmpty {
                // Quote every prefix so FTS operators and punctuation in pasted text are harmless.
                let words = text.unicodeScalars.split { !CharacterSet.alphanumerics.contains($0) }
                if words.isEmpty {
                    let images = imageText ? " UNION SELECT rowid FROM imageText WHERE instr(body, ?)" : ""
                    conditions.append("c.number IN (SELECT rowid FROM search WHERE instr(body, ?) OR instr(title, ?)\(images))")
                    values += [.text(text), .text(text)]
                    if imageText { values.append(.text(text)) }
                } else {
                    let match = words.map { "\"\(String($0))\"*" }.joined(separator: " AND ")
                    let images = imageText ? " UNION SELECT rowid FROM imageText WHERE imageText MATCH ?" : ""
                    conditions.append("c.number IN (SELECT rowid FROM search WHERE search MATCH ?\(images))")
                    values.append(.text(match))
                    if imageText { values.append(.text(match)) }
                }
            }
            if !conditions.isEmpty { from += " WHERE " + conditions.joined(separator: " AND ") }
        }
    }

    static func marks(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    func cards(_ query: ClipQuery, offset: Int, limit: Int, excludingTemplates: Bool = false) throws -> [Card] {
        guard limit > 0 else { return [] }
        let filter = Filter(query, imageText: imageSearchEnabled, excludingTemplates: excludingTemplates)
        let rows = try db.query("""
            SELECT \(Self.fields) \(filter.from) ORDER BY \(filter.order) LIMIT ? OFFSET ?
            """, filter.values + [.int(limit), .int(max(0, offset))])
        var result = [Card]()
        while try rows.step() { result.append(try Self.readCard(rows)) }
        return result
    }

    func count(_ query: ClipQuery) throws -> Int {
        let filter = Filter(query, imageText: imageSearchEnabled)
        let row = try db.query("SELECT COUNT(*) \(filter.from)", filter.values)
        _ = try row.step()
        return row.int(0)
    }

    func position(of id: UUID, in query: ClipQuery) throws -> Int? {
        if query == ClipQuery() {
            // The focused card and its predecessors must share the same history scope.
            let row = try db.query("""
                SELECT (SELECT COUNT(*) FROM clips c
                        WHERE c.boardOnly = 0 AND (c.favorite, c.date, c.number) > (focus.favorite, focus.date, focus.number))
                FROM clips focus WHERE focus.id = ? AND focus.boardOnly = 0
                """, [.id(id)])
            return try row.step() ? row.int(0) : nil
        }
        let filter = Filter(query, imageText: imageSearchEnabled)
        let row = try db.query("""
            SELECT position FROM (
                SELECT c.id, row_number() OVER (ORDER BY \(filter.order)) - 1 AS position \(filter.from)
            ) WHERE id = ?
            """, filter.values + [.id(id)])
        return try row.step() ? row.int(0) : nil
    }

    func latest(limit: Int) throws -> [Card] {
        let rows = try db.query("""
            SELECT \(Self.fields) FROM clips c WHERE c.boardOnly = 0 ORDER BY c.date DESC, c.number DESC LIMIT ?
            """, [.int(max(0, limit))])
        var result = [Card]()
        while try rows.step() { result.append(try Self.readCard(rows)) }
        return result
    }

    func sourceNames() throws -> [String] {
        let rows = try db.query("SELECT DISTINCT source FROM clips WHERE source IS NOT NULL AND source != ''")
        var names = [String]()
        while try rows.step() {
            if let name = rows.text(0) { names.append(name) }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
