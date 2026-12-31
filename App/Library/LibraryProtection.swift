import Foundation

/// Snapshot only after the owner has unlocked the destination and confirmed
/// the move. Check it again before removing anything from the normal library.
struct ProtectionBatch: Sendable {
    let board: Board?
    let cards: [Card]
    let contents: [ClipContent]
}

struct BoardRestoration: Sendable {
    let board: Board
    let created: [UUID]
    let originalOrder: [UUID]
    let change: Int64
}

extension ClipLibrary {
    // Keep new items board-only. A matching public card keeps its existing
    // identity, position, favorites and memberships. Never overwrite a conflict.
    func restoreBoard(_ saved: VaultBoard, position: Int) throws -> BoardRestoration {
        let (board, inserted, original) = try db.transaction {
            try Task.checkCancellation()
            let original = try boards().map(\.id)
            guard let board = saved.tab?.board, board.id == saved.id, board.name == saved.name,
                  !original.contains(board.id) else { throw LibraryError.invalidBoard }
            try save(board)
            var order = original
            order.insert(board.id, at: min(max(0, position), order.count))
            try positionBoards(order)
            var inserted: [UUID] = []
            for entry in saved.entries.reversed() {
                try Task.checkCancellation()
                let clip = try StoredClip(entry.content)
                let id: UUID
                if let existing = try card(matching: clip.fingerprint) {
                    guard try content(existing.id) == clip.content,
                          entry.title == nil || entry.title == existing.title else { throw BoardMoveError.conflict }
                    id = existing.id
                } else {
                    id = UUID()
                    try insert(clip, id: id, date: entry.date, source: entry.source, title: entry.title)
                    try db.run("UPDATE clips SET boardOnly = 1 WHERE id = ?", [.id(id)])
                    inserted.append(id)
                }
                try db.run("""
                    INSERT INTO pins(clip, board, starred) VALUES (?, ?, ?)
                    ON CONFLICT(clip, board) DO UPDATE SET starred = MAX(starred, excluded.starred)
                    """, [.id(id), .id(board.id), .flag(entry.starred == true)])
            }
            try Task.checkCancellation()
            return (board, inserted, original)
        }
        // FTS can update its own tables at commit. Read the counter afterwards.
        return BoardRestoration(board: board, created: inserted, originalOrder: original, change: db.changeNumber)
    }

    // An encrypted write can still fail after SQLite commits. Undo just our
    // inserts, never an existing public card or a newer user edit.
    func undoRestoration(_ result: BoardRestoration) throws {
        try db.transaction {
            guard db.changeNumber == result.change else { throw LibraryError.write }
            try db.run("DELETE FROM boards WHERE id = ?", [.id(result.board.id)])
            try eachBatch(result.created) { marks, values in
                try db.run("DELETE FROM clips WHERE id IN (\(marks))", values)
            }
            try positionBoards(result.originalOrder)
        }
    }

    func protectionBatch(card id: UUID) throws -> ProtectionBatch {
        try ProtectionBatch(board: nil, cards: [card(id)], contents: [content(id)])
    }

    func protectionBatch(board id: UUID) throws -> ProtectionBatch {
        guard let board = try boards().first(where: { $0.id == id }) else { throw LibraryError.missingBoard }
        let items = try cards(ClipQuery(board: id), offset: 0, limit: .max)
        guard items.reduce(0, { $0 + $1.byteCount }) <= 128 * 1024 * 1024 else { throw BoardMoveError.largeBoard }
        return try ProtectionBatch(board: board, cards: items, contents: items.map { try content($0.id) })
    }

    /// The vault must have durably saved the batch before this transaction.
    /// Ordinary deletion would leave pins, undo payloads and searchable cards.
    func removeProtected(_ batch: ProtectionBatch) throws {
        try db.transaction {
            try Task.checkCancellation()
            if let board = batch.board {
                guard try boards().contains(board),
                      try cards(ClipQuery(board: board.id), offset: 0, limit: .max) == batch.cards
                else { throw LibraryError.missingBoard }
            }
            guard batch.cards.count == batch.contents.count else { throw LibraryError.invalidClip }
            for (record, saved) in zip(batch.cards, batch.contents) {
                guard try card(record.id) == record, try content(record.id) == saved else {
                    throw LibraryError.missingClip
                }
            }
            try eachBatch(batch.cards.map(\.id)) { marks, values in
                try db.run("DELETE FROM undo WHERE id IN (\(marks))", values)
                // Foreign keys and FTS triggers cover payloads, board membership,
                // image fingerprints, text search and screenshot OCR.
                try db.run("DELETE FROM clips WHERE id IN (\(marks))", values)
            }
            if let id = batch.board?.id {
                try db.run("DELETE FROM undo WHERE board = ?", [.id(id)])
                try db.run("DELETE FROM boards WHERE id = ?", [.id(id)])
            }
        }
        // Keep WAL files short when there are no other readers. The transfer
        // has already committed even if a concurrent reader blocks a checkpoint.
        try? db.script("PRAGMA wal_checkpoint(TRUNCATE);")
    }
}


private enum BoardMoveError: LocalizedError {
    case largeBoard, conflict

    var errorDescription: String? {
        switch self {
        case .largeBoard:
            tr("На доске больше 128 МБ. Переносите карточки по одной.", "This board exceeds 128 MB. Move individual cards instead.")
        case .conflict:
            tr("В истории есть карточка с другим оформлением или названием. Защита сохранена.",
               "A history item has a different format or title. This board is still protected.")
        }
    }
}
