import Foundation

struct ImageTextCandidate: Sendable {
    let id: UUID
    let revision: Int
    let fingerprint: Data
}

struct ImageTextProgress: Equatable, Sendable {
    var total = 0
    var indexed = 0
    var failed = 0
    var remaining: Int { max(0, total - indexed - failed) }
}

extension ClipLibrary {
    func configureImageText(enabled: Bool) throws {
        try Task.checkCancellation()
        imageSearchEnabled = enabled
        if !enabled, try db.query("SELECT 1 FROM imageText LIMIT 1").step() {
            try db.updateImageIndex { try db.run("DELETE FROM imageText") }
        }
    }

    func imageTextProgress() throws -> ImageTextProgress {
        let row = try db.query("""
            SELECT (SELECT count(*) FROM clips WHERE kind = 'image'),
                   count(*), COALESCE(sum(failed), 0) FROM imageText
            """)
        _ = try row.step()
        return .init(total: row.int(0), indexed: row.int(1) - row.int(2), failed: row.int(2))
    }

    func retryFailedImageText() throws {
        try db.updateImageIndex { try db.run("DELETE FROM imageText WHERE failed = 1") }
    }

    func nextImageText(since: Date?) throws -> ImageTextCandidate? {
        guard imageSearchEnabled else { return nil }
        let recent = since == nil ? "" : "AND c.date >= ?"
        let row = try db.query("""
            SELECT c.id, c.revision, c.fingerprint FROM clips c
            WHERE c.kind = 'image' \(recent)
            AND NOT EXISTS (SELECT 1 FROM imageText WHERE rowid = c.number)
            ORDER BY c.date DESC, c.number DESC LIMIT 1
            """, since.map { [.real($0.timeIntervalSince1970)] } ?? [])
        guard try row.step(), let id = row.text(0).flatMap(UUID.init(uuidString:)) else { return nil }
        return try .init(id: id, revision: row.int(1), fingerprint: row.data(2))
    }

    /// Vision runs outside the library actor. Recheck identity after the await,
    /// including a possible edit, deletion or reuse of a SQLite row number.
    @discardableResult
    func saveImageText(_ text: String?, for item: ImageTextCandidate) throws -> Bool {
        try Task.checkCancellation()
        guard imageSearchEnabled else { return false }
        let body = StoredClip.normalize(String((text ?? "").prefix(100_000)))
        var inserted = false
        try db.updateImageIndex {
            inserted = try db.run("""
                INSERT INTO imageText(rowid, body, failed)
                SELECT number, ?, ? FROM clips WHERE id = ? AND kind = 'image'
                AND revision = ? AND fingerprint = ?
                AND NOT EXISTS (SELECT 1 FROM imageText WHERE rowid = clips.number)
                """, [.text(body), .flag(text == nil), .id(item.id), .int(item.revision), .blob(item.fingerprint)]) > 0
        }
        return inserted
    }
}
