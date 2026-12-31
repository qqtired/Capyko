import Combine
import CryptoKit
import Foundation

struct VaultEntry: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let content: ClipContent
    var title: String? = nil
    var date = Date()
}

struct VaultBoard: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var entries: [VaultEntry]
}

/// A separate encrypted document. No card metadata or search index goes to ClipLibrary.
@MainActor
final class VaultStore: ObservableObject {
    @Published private(set) var boards: [VaultBoard] = []
    @Published private(set) var isUnlocked = false
    @Published private(set) var isUnlocking = false

    private struct Access {
        let account: UUID
        let key: SymmetricKey
        var revision: SHA256.Digest?
        var header: Data { Data("Capyko.Vault.1.\(account.uuidString)".utf8) }
    }

    private struct Document: Codable {
        let account: UUID
        let sealed: Data
    }

    private let file: URL
    private let authenticate: () async throws -> Void
    private let loadKey: (UUID, Bool) async throws -> SymmetricKey
    private var access: Access?
    private var pending: Task<Void, Error>?
    private var attempt: UUID?

    init(directory: URL) {
        file = directory.appendingPathComponent("Vault.bin")
        authenticate = VaultAuth.authenticate
        loadKey = VaultAuth.loadKey
    }

    // Inject both services together so a test double never reaches the login keychain.
    init(directory: URL, authenticate: @escaping () async throws -> Void,
         loadKey: @escaping (Bool) async throws -> SymmetricKey) {
        file = directory.appendingPathComponent("Vault.bin")
        self.authenticate = authenticate
        self.loadKey = { _, create in try await loadKey(create) }
    }

    func unlock() async throws {
        try Task.checkCancellation()
        if isUnlocked { return }
        guard !isUnlocking else { throw CancellationError() }
        let id = UUID()
        attempt = id
        isUnlocking = true
        defer {
            if attempt == id {
                pending = nil
                attempt = nil
                isUnlocking = false
            }
        }

        let task = Task {
            try Task.checkCancellation()
            try await authenticate()
            try Task.checkCancellation()
            let data = try read()
            let document: Document?
            do {
                document = try data.map { try PropertyListDecoder().decode(Document.self, from: $0) }
            } catch { throw VaultError.read }
            // Never replace a missing key for an existing document.
            let account = document?.account ?? UUID()
            let key = try await loadKey(account, document == nil)
            try Task.checkCancellation()
            guard attempt == id else { throw CancellationError() }
            guard key.bitCount == 256 else { throw VaultError.key }
            var session = Access(account: account, key: key, revision: data.map { SHA256.hash(data: $0) })
            let contents: [VaultBoard]
            if let document {
                do {
                    let box = try AES.GCM.SealedBox(combined: document.sealed)
                    let plain = try AES.GCM.open(box, using: key, authenticating: session.header)
                    contents = try PropertyListDecoder().decode([VaultBoard].self, from: plain)
                } catch { throw VaultError.read }
            } else {
                contents = []
                try save(contents, using: &session)
            }
            try Task.checkCancellation()
            access = session
            boards = contents
            isUnlocked = true
        }
        pending = task
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func lock() {
        attempt = nil
        pending?.cancel()
        pending = nil
        access = nil
        boards = []
        isUnlocked = false
        isUnlocking = false
    }

    @discardableResult
    func createBoard(name: String, contents: [ClipContent] = [], metadata: [Card] = []) throws -> UUID {
        try edit { boards in
            let name = try checkedName(name)
            guard metadata.isEmpty || metadata.count == contents.count else { throw LibraryError.missingClip }
            let entries = try contents.enumerated().map { index, content in
                let card = metadata.isEmpty ? nil : metadata[index]
                return VaultEntry(content: try StoredClip(content).content, title: card?.title, date: card?.date ?? Date())
            }
            let board = VaultBoard(name: name, entries: entries)
            boards.append(board)
            return board.id
        }
    }

    func renameBoard(_ id: UUID, name: String) throws {
        try edit { boards in
            guard let index = boards.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingBoard }
            boards[index].name = try checkedName(name)
        }
    }

    func removeBoard(_ id: UUID) throws {
        try edit { boards in
            guard let index = boards.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingBoard }
            boards.remove(at: index)
        }
    }

    @discardableResult
    func add(_ content: ClipContent, to board: UUID, title: String? = nil, date: Date = Date()) throws -> UUID {
        try edit { boards in
            guard let index = boards.firstIndex(where: { $0.id == board }) else { throw LibraryError.missingBoard }
            let entry = VaultEntry(content: try StoredClip(content).content, title: title, date: date)
            boards[index].entries.insert(entry, at: 0)
            return entry.id
        }
    }

    func removeEntry(_ id: UUID, from board: UUID) throws {
        try edit { boards in
            guard let index = boards.firstIndex(where: { $0.id == board }) else { throw LibraryError.missingBoard }
            guard let entry = boards[index].entries.firstIndex(where: { $0.id == id }) else {
                throw LibraryError.missingClip
            }
            boards[index].entries.remove(at: entry)
        }
    }

    private func checkedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VaultError.invalidName }
        return trimmed
    }

    private func edit<Result>(_ change: (inout [VaultBoard]) throws -> Result) throws -> Result {
        guard var session = access else { throw VaultError.locked }
        var copy = boards
        let result = try change(&copy)
        try save(copy, using: &session)
        access = session
        boards = copy
        return result
    }

    private func read() throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw VaultError.read }
    }

    private func save(_ contents: [VaultBoard], using session: inout Access) throws {
        // A second instance or restored file must not lose changes to a stale session.
        guard try read().map({ SHA256.hash(data: $0) }) == session.revision else {
            lock()
            throw VaultError.read
        }
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let box = try AES.GCM.seal(encoder.encode(contents), using: session.key, authenticating: session.header)
            guard let sealed = box.combined else { throw VaultError.write }
            let data = try encoder.encode(Document(account: session.account, sealed: sealed))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: file, options: .atomic)
            session.revision = SHA256.hash(data: data)
        } catch { throw VaultError.write }
    }
}
