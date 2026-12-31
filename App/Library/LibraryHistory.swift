import Foundation

extension ClipLibrary {
    func nextUndoBatch() throws -> Int {
        let row = try db.query("SELECT COALESCE(MAX(batch), 0) + 1 FROM undo")
        _ = try row.step()
        return row.int(0)
    }

    func trimUndo() throws {
        try db.run("DELETE FROM undo WHERE batch <= (SELECT MAX(batch) - 25 FROM undo)")
    }

    /// Remove only from the current scope. Return IDs that have no remaining
    /// home so the paste queue never drops a card still available on a board.
    @discardableResult
    func delete(_ ids: [UUID], from board: UUID? = nil) throws -> [UUID] {
        try db.transaction {
            if let board { try checkBoard(board) }
            try db.run("""
                CREATE INDEX IF NOT EXISTS temp.undoPins ON undo(id, batch DESC)
                WHERE board IS NOT NULL AND kind IS NULL
                """)
            let batch = try nextUndoBatch()
            try eachBatch(ids) { marks, values in
                // Only a last reference needs a payload snapshot for Undo.
                let last = board == nil
                    ? "c.boardOnly = 0 AND NOT EXISTS (SELECT 1 FROM pins WHERE clip = c.id)"
                    : """
                      c.boardOnly = 1 AND EXISTS (SELECT 1 FROM pins WHERE clip = c.id AND board = ?)
                      AND NOT EXISTS (SELECT 1 FROM pins WHERE clip = c.id AND board != ?)
                      """
                let scope: [SQLValue] = board.map { [.id($0), .id($0)] } ?? []
                try db.run("""
                    INSERT INTO undo SELECT ?, NULL, 0, \(Self.fields), p.data
                    FROM clips c JOIN payloads p ON p.id = c.id WHERE c.id IN (\(marks)) AND \(last)
                    """, [.int(batch)] + values + scope)
                if let board {
                    try db.run("""
                        INSERT INTO undo(batch, board, starred, id)
                        SELECT ?, board, starred, clip FROM pins WHERE board = ? AND clip IN (\(marks))
                        AND clip NOT IN (SELECT id FROM undo WHERE batch = ? AND kind IS NOT NULL)
                        """, [.int(batch), .id(board)] + values + [.int(batch)])
                    try db.run("DELETE FROM pins WHERE board = ? AND clip IN (\(marks))", [.id(board)] + values)
                } else {
                    // A row with no board and no payload records just history membership.
                    try db.run("""
                        INSERT INTO undo(batch, id, starred)
                        SELECT ?, id, favorite FROM clips WHERE id IN (\(marks)) AND boardOnly = 0
                        AND EXISTS (SELECT 1 FROM pins WHERE clip = clips.id)
                        """, [.int(batch)] + values)
                }
            }
            if board == nil {
                try db.run("""
                    UPDATE clips SET boardOnly = 1, favorite = 0
                    WHERE id IN (SELECT id FROM undo WHERE batch = ? AND kind IS NULL)
                    """, [.int(batch)])
            }
            let removed = try db.query("""
                DELETE FROM clips WHERE id IN (SELECT id FROM undo WHERE batch = ? AND kind IS NOT NULL)
                RETURNING id
                """, [.int(batch)])
            var gone = [UUID]()
            while try removed.step() {
                if let id = removed.text(0).flatMap(UUID.init(uuidString:)) { gone.append(id) }
            }
            try trimUndo()
            return gone
        }
    }

    func undoDelete() throws -> [UUID] {
        try db.transaction {
            let batch = try nextUndoBatch() - 1
            guard batch > 0 else { return [] }
            let rows = try db.query("SELECT * FROM undo WHERE batch = ?", [.int(batch)])
            let available = Set(try boards().map(\.id))
            var restored = [UUID]()
            while try rows.step() {
                let board = rows.text(1).flatMap(UUID.init(uuidString:))
                if let board, rows.text(4) == nil {
                    guard let id = rows.text(3).flatMap(UUID.init(uuidString:)), available.contains(board),
                          try db.query("SELECT 1 FROM clips WHERE id = ?", [.id(id)]).step() else { continue }
                    try pin(id, in: board, starred: rows.int(2) != 0)
                    restored.append(id)
                } else if rows.text(4) == nil {
                    guard let id = rows.text(3).flatMap(UUID.init(uuidString:)) else { continue }
                    let changed = try db.run("""
                        UPDATE clips SET boardOnly = 0, favorite = MAX(favorite, ?) WHERE id = ?
                        """, [.int(rows.int(2)), .id(id)])
                    if changed > 0 { restored.append(id) }
                } else {
                    var card = try Self.readCard(rows, start: 3)
                    if let board {
                        card.boards.insert(board)
                        if rows.int(2) != 0 { card.starredIn.insert(board) }
                    }
                    card.boards.formIntersection(available)
                    card.starredIn.formIntersection(available)
                    let content = try StoredClip.decode(rows.data(3 + Self.fieldCount))
                    let id = try merge(card, content: content).id
                    if id != card.id {
                        try db.run("UPDATE undo SET id = ? WHERE id = ? AND batch < ? AND kind IS NULL",
                                   [.id(id), .id(card.id), .int(batch)])
                    }
                    restored.append(id)
                }
            }
            try db.run("DELETE FROM undo WHERE batch = ?", [.int(batch)])
            return restored
        }
    }

    private func pin(_ id: UUID, in board: UUID, starred: Bool) throws {
        try db.run("""
            INSERT INTO pins(clip, board, starred) VALUES (?, ?, ?)
            ON CONFLICT(clip, board) DO UPDATE SET starred = MAX(pins.starred, excluded.starred)
            """, [.id(id), .id(board), .flag(starred)])
    }

    /// Both import and undo can meet a freshly captured duplicate. Local metadata
    /// wins conflicts, but restored pins and stars must never be silently lost.
    func merge(_ card: Card, content: ClipContent) throws -> (id: UUID, added: Bool) {
        let value = try StoredClip(content)
        var id = card.id
        let existing = try self.card(matching: value.fingerprint)
        if let existing {
            id = existing.id
            if existing.title == nil, let title = card.title { try setTitle(id, title: title) }
            if !existing.favorite && card.favorite {
                try db.run("UPDATE clips SET favorite = 1 WHERE id = ?", [.id(id)])
            }
        } else {
            if try db.query("SELECT 1 FROM clips WHERE id = ?", [.id(id)]).step() { id = UUID() }
            try insert(value, id: id, date: card.date, source: card.source, title: card.title,
                       favorite: card.favorite, revision: card.revision)
            if card.boardOnly == true && !card.boards.isEmpty {
                try db.run("UPDATE clips SET boardOnly = 1 WHERE id = ?", [.id(id)])
            }
        }
        for board in card.boards {
            try pin(id, in: board, starred: card.starredIn.contains(board))
        }
        return (id, existing == nil)
    }

    private static let clearable = "favorite = 0 AND NOT EXISTS (SELECT 1 FROM pins WHERE clip = clips.id)"

    func stats() throws -> (count: Int, bytes: Int) {
        let row = try db.query("SELECT COUNT(*), COALESCE(SUM(bytes), 0) FROM clips")
        _ = try row.step()
        return (row.int(0), row.int(1))
    }

    func usage() throws -> [ClipType: (count: Int, bytes: Int)] {
        let rows = try db.query("SELECT kind, COUNT(*), SUM(bytes) FROM clips WHERE \(Self.clearable) GROUP BY kind")
        var result = [ClipType: (count: Int, bytes: Int)]()
        while try rows.step() {
            guard let kind = rows.text(0).flatMap(ClipType.init(rawValue:)) else { continue }
            result[kind] = (rows.int(1), rows.int(2))
        }
        return result
    }

    @discardableResult
    func clearUnprotected() throws -> Int {
        try db.run("DELETE FROM clips WHERE \(Self.clearable)")
    }

    @discardableResult
    func clearUnprotected(kind: ClipType) throws -> Int {
        try db.run("DELETE FROM clips WHERE \(Self.clearable) AND kind = ?", [.text(kind.rawValue)])
    }

    // Calculate and apply the same prefix of the oldest unprotected rows. No
    // payloads or file contents are read to estimate space.
    private func excess(over limit: Int, total: Int) throws -> HistoryAmount {
        guard limit > 0, total > limit else { return HistoryAmount(count: 0, bytes: 0) }
        let rows = try db.query("SELECT bytes FROM clips WHERE \(Self.clearable) ORDER BY date, number")
        var bytes = 0, count = 0
        while bytes < total - limit, try rows.step() {
            bytes += rows.int(0)
            count += 1
        }
        return HistoryAmount(count: count, bytes: bytes)
    }

    // Automatic retention can delete a card immediately after its last pin is
    // removed. Upgrade only the latest pending unpin to a snapshot, keeping
    // earlier pins as separate undo steps. Explicit cleanup stays permanent.
    private func preserveUnpins(beforeRemoving predicate: String, _ values: [SQLValue]) throws {
        guard try db.query("SELECT 1 FROM undo WHERE board IS NOT NULL AND kind IS NULL LIMIT 1").step() else {
            return
        }
        try db.run("""
            UPDATE undo SET (id, kind, excerpt, title, source, bundle, date, favorite, bytes, files,
                             revision, memberships, stars, boardOnly, isTemplate, data) = (
                SELECT \(Self.fields), p.data FROM clips c JOIN payloads p ON p.id = c.id WHERE c.id = undo.id
            ) WHERE rowid IN (
                SELECT (SELECT u.rowid FROM undo u WHERE u.id = clips.id AND u.board IS NOT NULL
                        AND u.kind IS NULL ORDER BY u.batch DESC LIMIT 1)
                FROM clips WHERE \(predicate)
            )
            """, values)
    }

    private func deleteOldest(_ count: Int, automatic: Bool) throws -> Int {
        guard count > 0 else { return 0 }
        let predicate = """
            number IN (
                SELECT number FROM clips WHERE \(Self.clearable) ORDER BY date, number LIMIT ?
            )
            """
        if automatic { try preserveUnpins(beforeRemoving: predicate, [.int(count)]) }
        return try db.run("DELETE FROM clips WHERE \(predicate)", [.int(count)])
    }

    private func sizePlan(_ limit: Int) throws -> HistorySizePlan {
        let usage = try historyUsage()
        let version = try db.query("PRAGMA data_version")
        _ = try version.step()
        return try HistorySizePlan(limit: limit, usage: usage, otherChanges: version.int(0),
                                   removal: excess(over: limit, total: usage.total.bytes))
    }

    func previewSizeLimit(_ limit: Int) throws -> HistorySizePlan {
        try db.transaction(readOnly: true) { try sizePlan(limit) }
    }

    func confirmSizeLimit(_ plan: HistorySizePlan) throws {
        try db.transaction {
            guard plan.limit > 0, try sizePlan(plan.limit) == plan,
                  try deleteOldest(plan.removal.count, automatic: false) == plan.removal.count
            else { throw HistoryConflict.changed }
        }
    }

    @discardableResult
    func prune(olderThan: Date?, maxCount: Int?, maxBytes: Int = 0) throws -> Int {
        try db.transaction {
            var removed = 0
            if let olderThan {
                let predicate = "\(Self.clearable) AND date < ?"
                let values = [SQLValue.real(olderThan.timeIntervalSince1970)]
                try preserveUnpins(beforeRemoving: predicate, values)
                removed += try db.run("DELETE FROM clips WHERE \(predicate)", values)
            }
            if maxCount != nil || maxBytes > 0 {
                let total = try stats()
                let sizeExcess = try excess(over: maxBytes, total: total.bytes)
                let countExcess = total.count - max(0, maxCount ?? total.count)
                // Both policies remove the same oldest-first prefix.
                removed += try deleteOldest(max(sizeExcess.count, countExcess), automatic: true)
            }
            return removed
        }
    }
}
