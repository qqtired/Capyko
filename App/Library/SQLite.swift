import Foundation
import SQLite3

enum LibraryError: LocalizedError {
    case database(Int32), version, invalidClip, tooLarge, missingClip, duplicate
    case invalidBoard, missingBoard, badArchive, archiveVersion, read, write

    var errorDescription: String? {
        switch self {
        case .database(SQLITE_FULL): tr("Для записи истории не хватает места на диске.", "There is not enough disk space to save the history.")
        case .database(SQLITE_BUSY), .database(SQLITE_LOCKED): tr("История занята. Попробуйте ещё раз.", "History is busy. Please try again.")
        case .database(let code): tr("Не удалось открыть или обновить историю (SQLite \(code)).", "Could not open or update the history (SQLite \(code)).")
        case .version: tr("Эта история создана в более новой версии приложения.", "This history was created with a newer version of the app.")
        case .invalidClip: tr("Фрагмент пуст или повреждён.", "The item is empty or damaged.")
        case .tooLarge:
            tr("Лимит размера — 100 МБ на каждый формат и 256 МБ на весь фрагмент.",
               "The size limit is 100 MB per format and 256 MB per item.")
        case .missingClip: tr("Фрагмент больше не доступен.", "This item is no longer available.")
        case .duplicate: tr("Такой фрагмент уже есть в истории.", "This item is already in your history.")
        case .invalidBoard: tr("Проверьте название и цвет доски.", "Check the board name and color.")
        case .missingBoard: tr("Доска больше не доступна.", "This board is no longer available.")
        case .badArchive: tr("Архив повреждён или имеет неверный формат.", "This archive is damaged or has an invalid format.")
        case .archiveVersion: tr("Эта версия архива не поддерживается.", "This archive version is not supported.")
        case .read: tr("Не удалось прочитать архив.", "Could not read the archive.")
        case .write: tr("Не удалось сохранить архив.", "Could not save the archive.")
        }
    }
}

enum SQLValue {
    case text(String), int(Int), real(Double), blob(Data), null

    static func optional(_ text: String?) -> Self { text.map(Self.text) ?? .null }
    static func id(_ id: UUID) -> Self { .text(id.uuidString) }
    static func flag(_ value: Bool) -> Self { .int(value ? 1 : 0) }
}

/// The connection and its statements stay on ClipLibrary's executor.
final class LibraryDatabase {
    private let handle: OpaquePointer
    private var derivedChanges: Int64 = 0
    var changeNumber: Int64 { sqlite3_total_changes64(handle) - derivedChanges }

    // Updating the derived text index cannot change which cards a cleanup will remove.
    func updateImageIndex(_ update: () throws -> Void) rethrows {
        let before = sqlite3_total_changes64(handle)
        defer { derivedChanges += sqlite3_total_changes64(handle) - before }
        try update()
    }

    init(url: URL) throws {
        var pointer: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw LibraryError.database(status)
        }
        handle = pointer
        sqlite3_busy_timeout(handle, 3_000)
    }

    deinit { sqlite3_close_v2(handle) }

    func script(_ sql: String) throws {
        let status = sqlite3_exec(handle, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw LibraryError.database(status) }
    }

    func query(_ sql: String, _ bindings: [SQLValue] = []) throws -> LibraryStatement {
        let statement = try LibraryStatement(handle, sql: sql)
        try statement.bind(bindings)
        return statement
    }

    @discardableResult
    func run(_ sql: String, _ bindings: [SQLValue] = []) throws -> Int {
        _ = try query(sql, bindings).step()
        return Int(sqlite3_changes(handle))
    }

    func transaction<T>(readOnly: Bool = false, _ body: () throws -> T) throws -> T {
        try script(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        do {
            let result = try body()
            try script("COMMIT")
            return result
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }
}

final class LibraryStatement {
    private let handle: OpaquePointer

    init(_ database: OpaquePointer, sql: String) throws {
        var pointer: OpaquePointer?
        let status = sqlite3_prepare_v2(database, sql, -1, &pointer, nil)
        guard status == SQLITE_OK, let pointer else { throw LibraryError.database(status) }
        handle = pointer
    }

    deinit { sqlite3_finalize(handle) }

    func bind(_ values: [SQLValue]) throws {
        guard sqlite3_bind_parameter_count(handle) == values.count else {
            throw LibraryError.database(SQLITE_MISUSE)
        }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            let status: Int32
            switch value {
            case .null: status = sqlite3_bind_null(handle, i)
            case .int(let number): status = sqlite3_bind_int64(handle, i, Int64(number))
            case .real(let number): status = sqlite3_bind_double(handle, i, number)
            case .text(let text):
                let size = Int32(text.utf8.count)
                status = text.withCString { sqlite3_bind_text(handle, i, $0, size, copy) }
            case .blob(let data):
                status = data.withUnsafeBytes {
                    sqlite3_bind_blob(handle, i, $0.baseAddress, Int32($0.count), copy)
                }
            }
            guard status == SQLITE_OK else { throw LibraryError.database(status) }
        }
    }

    func step() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case let status: throw LibraryError.database(status)
        }
    }

    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(handle, i)) }
    func real(_ i: Int32) -> Double { sqlite3_column_double(handle, i) }

    func text(_ i: Int32) -> String? {
        guard let bytes = sqlite3_column_text(handle, i) else { return nil }
        let size = Int(sqlite3_column_bytes(handle, i))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: size), as: UTF8.self)
    }

    func data(_ i: Int32) throws -> Data {
        guard let bytes = sqlite3_column_blob(handle, i) else { throw LibraryError.invalidClip }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(handle, i)))
    }
}
