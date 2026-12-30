import Foundation

actor ClipLibrary {
    let db: LibraryDatabase
    let databaseURL: URL
    private var imageIndexReady = false
    var imageSearchEnabled = false

    init(directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        databaseURL = directory.appendingPathComponent("History.sqlite3")
        db = try LibraryDatabase(url: databaseURL)
        try Self.prepare(db)
    }

    private static func prepare(_ db: LibraryDatabase) throws {
        try db.script("PRAGMA foreign_keys = ON; PRAGMA secure_delete = ON;")
        let version = try db.query("PRAGMA user_version")
        guard try version.step(), version.int(0) <= 1 else { throw LibraryError.version }
        _ = try version.step()
        try db.script("PRAGMA journal_mode = WAL;")
        try db.transaction {
            try db.script("""
                CREATE TABLE IF NOT EXISTS clips(
                    number INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, fingerprint BLOB UNIQUE NOT NULL,
                    kind TEXT NOT NULL, excerpt TEXT NOT NULL, title TEXT, source TEXT, bundle TEXT,
                    appKey TEXT NOT NULL, date REAL NOT NULL, favorite INTEGER NOT NULL DEFAULT 0,
                    bytes INTEGER NOT NULL, files INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 0,
                    boardOnly INTEGER NOT NULL DEFAULT 0, isTemplate INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS history ON clips(favorite DESC, date DESC, number DESC);
                CREATE INDEX IF NOT EXISTS recent ON clips(date DESC, number DESC);
                CREATE INDEX IF NOT EXISTS sources ON clips(source);
                CREATE INDEX IF NOT EXISTS appName ON clips(appKey);
                CREATE INDEX IF NOT EXISTS appBundle ON clips(bundle COLLATE NOCASE);
                CREATE TABLE IF NOT EXISTS payloads(
                    id TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE, data BLOB NOT NULL
                );
                CREATE TABLE IF NOT EXISTS imageMatches(
                    clip TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE,
                    original BLOB NOT NULL, pixels BLOB NOT NULL
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS imagePixels ON imageMatches(pixels);
                CREATE TABLE IF NOT EXISTS boards(
                    id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL, emoji TEXT, position INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS pins(
                    clip TEXT NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                    board TEXT NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
                    starred INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(clip, board)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS boardPins ON pins(board, starred, clip);
                CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(body, title, app);
                CREATE VIRTUAL TABLE IF NOT EXISTS imageText USING fts5(body, failed UNINDEXED);
                CREATE TRIGGER IF NOT EXISTS forgetImageText AFTER DELETE ON clips
                WHEN OLD.kind = 'image' BEGIN
                    DELETE FROM imageText WHERE rowid = OLD.number;
                END;
                CREATE TRIGGER IF NOT EXISTS invalidateImageText AFTER UPDATE OF revision ON clips
                WHEN OLD.kind = 'image' AND OLD.revision != NEW.revision BEGIN
                    DELETE FROM imageText WHERE rowid = OLD.number;
                END;
                CREATE TRIGGER IF NOT EXISTS forgetSearch AFTER DELETE ON clips BEGIN
                    DELETE FROM search WHERE rowid = OLD.number;
                END;
                PRAGMA user_version = 1;
                """)
            // Additive migration. Existing cards stay visible and keep their IDs, payloads and pins.
            if try !db.query("SELECT 1 FROM pragma_table_info('clips') WHERE name = 'boardOnly'").step() {
                try db.run("ALTER TABLE clips ADD COLUMN boardOnly INTEGER NOT NULL DEFAULT 0")
            }
            if try !db.query("SELECT 1 FROM pragma_table_info('clips') WHERE name = 'isTemplate'").step() {
                try db.run("ALTER TABLE clips ADD COLUMN isTemplate INTEGER NOT NULL DEFAULT 0")
            }
        }
        // Undo belongs to this session. SQLite can spill a large batch to its
        // private temporary storage without loading every PNG into memory.
        try db.script("""
            CREATE TEMP TABLE undo AS SELECT 0 AS batch, NULL AS board, 0 AS starred,
                \(fields), p.data FROM clips c JOIN payloads p ON p.id = c.id WHERE 0;
            CREATE INDEX temp.undoBatch ON undo(batch);
            """)
    }

    // Old releases only indexed the encoded PNG. Fill this small secondary
    // index in batches, leaving all existing rows, board links and stars intact.
    func indexImages() async throws {
        while !imageIndexReady {
            try Task.checkCancellation()
            try indexImageBatch()
            await Task.yield()
        }
    }

    private func indexImageBatch() throws {
        let rows = try db.query("""
            SELECT c.id, c.fingerprint FROM clips c
            WHERE c.kind = 'image' AND NOT EXISTS (
                SELECT 1 FROM imageMatches i WHERE i.clip = c.id AND i.original = c.fingerprint
            ) LIMIT 8
            """)
        var batch: [(UUID, Data)] = []
        while try rows.step() {
            guard let id = rows.text(0).flatMap(UUID.init(uuidString:)) else { throw LibraryError.invalidClip }
            batch.append((id, try rows.data(1)))
        }
        if batch.isEmpty { imageIndexReady = true; return }
        for (id, original) in batch {
            try Task.checkCancellation()
            try autoreleasepool {
                let key = try content(id).png.flatMap(StoredClip.pixelKey)
                try indexImage(id, original: original, key: key)
            }
        }
    }

    private func indexImage(_ id: UUID, original: Data, key: Data?) throws {
        try db.run("""
            INSERT INTO imageMatches(clip, original, pixels) VALUES (?, ?, ?)
            ON CONFLICT(clip) DO UPDATE SET original = excluded.original, pixels = excluded.pixels
            """, [.id(id), .blob(original), .blob(key ?? original)])
    }

    private func repeatedCapture(_ value: StoredClip) throws -> Card? {
        if let exact = try card(matching: value.fingerprint) { return exact }
        guard let key = value.imageKey else { return nil }
        let row = try db.query("""
            SELECT \(Self.fields) FROM imageMatches i JOIN clips c ON c.id = i.clip
            WHERE i.pixels = ? AND i.original = c.fingerprint AND c.kind = 'image'
            ORDER BY c.date DESC, c.number DESC LIMIT 1
            """, [.blob(key)])
        return try row.step() ? Self.readCard(row) : nil
    }

    @discardableResult
    func add(_ content: ClipContent, source: ClipSource?, board: UUID? = nil) async throws -> Card {
        let value = try StoredClip(content)
        if value.imageKey != nil && !imageIndexReady { try await indexImages() }
        return try db.transaction {
            if let board { try checkBoard(board) }
            let id: UUID
            if let previous = try repeatedCapture(value) {
                id = previous.id
                // Keep the original PNG, including its metadata, on a visual match.
                // A literal copy of the same text must not turn a saved template into a regular card.
                if content.kind != .image && (previous.isTemplate != true || content.isTemplate == true) {
                    try replace(id, with: value, updateBody: false)
                }
                try db.run("UPDATE clips SET boardOnly = 0, date = ?, source = ?, bundle = ?, appKey = ? WHERE id = ?", [
                    .real(Date().timeIntervalSince1970), .optional(source?.name), .optional(source?.bundleID),
                    .text(Self.appKey(source)), .id(id)
                ])
                if source != previous.source {
                    try db.run("UPDATE search SET app = ? WHERE rowid = (SELECT number FROM clips WHERE id = ?)",
                               [.text(Self.appKey(source)), .id(id)])
                }
            } else {
                id = UUID()
                try insert(value, id: id, date: Date(), source: source)
            }
            if let board {
                try db.run("INSERT OR IGNORE INTO pins(clip, board) VALUES (?, ?)", [.id(id), .id(board)])
            }
            return try card(id)
        }
    }

    private static func appKey(_ source: ClipSource?) -> String {
        StoredClip.normalize(source?.name ?? "")
    }

    func insert(_ value: StoredClip, id: UUID, date: Date, source: ClipSource?,
                title: String? = nil, favorite: Bool = false, revision: Int = 0) throws {
        let app = Self.appKey(source)
        try db.run("""
            INSERT INTO clips(id, fingerprint, kind, excerpt, title, source, bundle, appKey,
                              date, favorite, bytes, files, revision, isTemplate)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.id(id), .blob(value.fingerprint), .text(value.content.kind.rawValue), .text(value.excerpt),
                  .optional(title), .optional(source?.name), .optional(source?.bundleID), .text(app),
                  .real(date.timeIntervalSince1970), .flag(favorite), .int(value.byteCount),
                  .int(value.content.paths.count), .int(revision), .flag(value.content.isTemplate == true)])
        try db.run("INSERT INTO payloads(id, data) VALUES (?, ?)",
                   [.id(id), .blob(try PropertyListEncoder().encode(value.content))])
        if value.content.kind == .image { try indexImage(id, original: value.fingerprint, key: value.imageKey) }
        try db.run("""
            INSERT INTO search(rowid, body, title, app) SELECT number, ?, ?, ? FROM clips WHERE id = ?
            """, [.text(value.searchable), .text(StoredClip.normalize(title ?? "")), .text(app), .id(id)])
    }

    private func replace(_ id: UUID, with value: StoredClip, updateBody: Bool) throws {
        try db.run("""
            UPDATE clips SET fingerprint = ?, kind = ?, excerpt = ?, bytes = ?, files = ?, isTemplate = ?, revision = revision + 1
            WHERE id = ?
            """, [.blob(value.fingerprint), .text(value.content.kind.rawValue), .text(value.excerpt),
                  .int(value.byteCount), .int(value.content.paths.count), .flag(value.content.isTemplate == true), .id(id)])
        try db.run("UPDATE payloads SET data = ? WHERE id = ?",
                   [.blob(try PropertyListEncoder().encode(value.content)), .id(id)])
        if value.content.kind == .image { try indexImage(id, original: value.fingerprint, key: value.imageKey) }
        if updateBody {
            try db.run("UPDATE search SET body = ? WHERE rowid = (SELECT number FROM clips WHERE id = ?)",
                       [.text(value.searchable), .id(id)])
        }
    }

    func edit(_ id: UUID, content: ClipContent) throws {
        let value = try StoredClip(content)
        try db.transaction {
            _ = try card(id)
            if let other = try card(matching: value.fingerprint), other.id != id {
                throw LibraryError.duplicate
            }
            try replace(id, with: value, updateBody: true)
        }
    }

    func touch(_ id: UUID, promote: Bool = true) throws {
        // Explicitly copying a board-only card brings it back even when reordering is off.
        let count = try db.run("""
            UPDATE clips SET boardOnly = 0, date = CASE WHEN ? THEN ? ELSE date END WHERE id = ?
            """, [.flag(promote), .real(Date().timeIntervalSince1970), .id(id)])
        guard count > 0 else { throw LibraryError.missingClip }
    }

    func rename(_ id: UUID, title: String?) throws {
        try db.transaction { try setTitle(id, title: title) }
    }

    func setTitle(_ id: UUID, title: String?) throws {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard try db.run("UPDATE clips SET title = ? WHERE id = ?",
                         [trimmed.isEmpty ? .null : .text(trimmed), .id(id)]) > 0 else {
            throw LibraryError.missingClip
        }
        try db.run("UPDATE search SET title = ? WHERE rowid = (SELECT number FROM clips WHERE id = ?)",
                   [.text(StoredClip.normalize(trimmed)), .id(id)])
    }

    func content(_ id: UUID) throws -> ClipContent {
        let row = try db.query("SELECT data FROM payloads WHERE id = ?", [.id(id)])
        guard try row.step() else { throw LibraryError.missingClip }
        return try StoredClip.decode(row.data(0))
    }
}
