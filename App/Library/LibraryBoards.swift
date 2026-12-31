import Foundation

extension ClipLibrary {
    func boards() throws -> [Board] {
        let rows = try db.query("SELECT id, name, color, emoji FROM boards ORDER BY position, rowid")
        var result = [Board]()
        while try rows.step() {
            guard let id = rows.text(0).flatMap(UUID.init(uuidString:)), let name = rows.text(1),
                  let color = rows.text(2) else { throw LibraryError.invalidBoard }
            result.append(Board(id: id, name: name, color: color, emoji: rows.text(3)))
        }
        return result
    }

    func checkBoard(_ id: UUID) throws {
        guard try db.query("SELECT 1 FROM boards WHERE id = ?", [.id(id)]).step() else {
            throw LibraryError.missingBoard
        }
    }

    static func validated(_ board: Board) throws -> Board {
        var result = board
        result.name = board.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.name.isEmpty,
              board.color.first == "#", board.color.utf8.count == 7,
              board.color.dropFirst().allSatisfy(\.isHexDigit) else { throw LibraryError.invalidBoard }
        return result
    }

    func save(_ board: Board) throws {
        let value = try Self.validated(board)
        try db.run("""
            INSERT INTO boards(id, name, color, emoji, position)
            VALUES(?, ?, ?, ?, (SELECT COALESCE(MAX(position), -1) + 1 FROM boards))
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, color = excluded.color, emoji = excluded.emoji
            """, [.id(value.id), .text(value.name), .text(value.color), .optional(value.emoji)])
    }

    func reorder(_ ids: [UUID]) throws {
        try db.transaction {
            let existing = try boards()
            guard ids.count == existing.count, Set(ids) == Set(existing.map(\.id)) else {
                throw LibraryError.missingBoard
            }
            try positionBoards(ids)
        }
    }

    func positionBoards(_ ids: [UUID]) throws {
        for (index, id) in ids.enumerated() {
            try db.run("UPDATE boards SET position = ? WHERE id = ?", [.int(index), .id(id)])
        }
    }

    func removeBoard(_ id: UUID) throws {
        try db.transaction {
            // Deleting a board promises to keep its cards. Make a last, otherwise
            // orphaned membership visible in history, without affecting other boards.
            try db.run("""
                UPDATE clips SET boardOnly = 0 WHERE boardOnly = 1
                AND id IN (SELECT clip FROM pins WHERE board = ?)
                AND NOT EXISTS (SELECT 1 FROM pins WHERE clip = clips.id AND board != ?)
                """, [.id(id), .id(id)])
            try db.run("DELETE FROM boards WHERE id = ?", [.id(id)])
            try db.run("DELETE FROM undo WHERE board = ?", [.id(id)])
        }
    }

    /// Bound the number of parameters independently of the user's batch size.
    func eachBatch(_ ids: [UUID], _ body: (String, [SQLValue]) throws -> Void) rethrows {
        let unique = Array(Set(ids))
        for start in stride(from: 0, to: unique.count, by: 500) {
            let chunk = unique[start..<min(start + 500, unique.count)]
            try body(Self.marks(chunk.count), chunk.map(SQLValue.id))
        }
    }

    func favorite(_ ids: [UUID], in board: UUID?, value: Bool) throws {
        try db.transaction {
            if let board { try checkBoard(board) }
            try eachBatch(ids) { marks, values in
                if let board {
                    try db.run("UPDATE pins SET starred = ? WHERE board = ? AND clip IN (\(marks))",
                               [.flag(value), .id(board)] + values)
                } else {
                    try db.run("UPDATE clips SET favorite = ? WHERE id IN (\(marks))", [.flag(value)] + values)
                }
            }
        }
    }

    func file(_ ids: [UUID], in board: UUID, value: Bool) throws {
        guard value else { try delete(ids, from: board); return }
        try db.transaction {
            try checkBoard(board)
            try eachBatch(ids) { marks, values in
                try db.run("INSERT OR IGNORE INTO pins(clip, board) SELECT id, ? FROM clips WHERE id IN (\(marks))",
                           [.id(board)] + values)
            }
        }
    }
}
