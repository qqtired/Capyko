import Foundation

/// Snapshot only after the owner has unlocked the destination and confirmed
/// the move. Check it again before removing anything from the normal library.
struct ProtectionBatch: Sendable {
    let board: Board?
    let cards: [Card]
    let contents: [ClipContent]
}

extension ClipLibrary {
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
    case largeBoard

    var errorDescription: String? {
        tr("На доске больше 128 МБ. Переносите карточки по одной.", "This board exceeds 128 MB. Move individual cards instead.")
    }
}
