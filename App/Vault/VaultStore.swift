import Combine
import CryptoKit
import Foundation
import LocalAuthentication
import os

struct VaultEntry: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let content: ClipContent
    var title: String? = nil
    var date = Date()
    var source: ClipSource? = nil
    var starred: Bool? = nil

    // Display metadata lives only in the open shelf. No library insertion,
    // fingerprinting, image decoding or lookups during a selection change.
    func displayCard(on board: UUID) -> Card {
        Card(id: id, kind: content.kind, excerpt: StoredClip.excerpt(for: content),
             title: title, source: source, date: date, boards: [board],
             starredIn: starred == true ? [board] : [], fileCount: content.paths.count,
             boardOnly: true, isTemplate: content.isTemplate)
    }
}

struct VaultBoard: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var entries: [VaultEntry]
    // Absent on Beta 15 boards until the user explicitly renames one.
    var tab: VaultTab? = nil
}

/// Public shelf routing only. Never include a card, excerpt or count here.
struct VaultTab: Identifiable, Codable, Equatable, Sendable {
    var board: Board
    var position: Int? = nil
    var id: UUID { board.id }
}

/// A separate encrypted document. No card metadata or search index goes to ClipLibrary.
@MainActor
final class VaultStore: ObservableObject {
    @Published private var contents: [VaultBoard] = []
    private(set) var scope: UUID?
    private(set) var removalTarget: UUID?
    var boards: [VaultBoard] {
        guard let scope else { return contents }
        return contents.filter { $0.id == scope }
    }
    @Published private(set) var tabs: [VaultTab] = []
    @Published private(set) var isUnlocked = false
    @Published private(set) var isUnlocking = false

    private struct Access {
        let account: UUID
        let key: SymmetricKey
        var revision: SHA256.Digest?
        func header(index: Data?) -> Data {
            guard let index else { return Data("Capyko.Vault.1.\(account.uuidString)".utf8) }
            return Data("Capyko.Vault.2.\(account.uuidString)".utf8) + index
        }
    }

    private struct Document: Codable {
        let account: UUID
        let sealed: Data
        // Store the exact bytes covered by the authentication tag. Re-encoding
        // a property list need not produce identical bytes on every OS version.
        let index: Data?
    }

    private let file: URL
    private let authenticate: (Bool) async throws -> LAContext?
    private let loadKey: (UUID, Bool) async throws -> SymmetricKey
    private var access: Access?
    private var envelope: VaultSessionEnvelope?
    private let useSessionEnvelope: Bool
    private var pending: Task<Void, Error>?
    private var attempt: UUID?
    private var deviceFile: URL { file.deletingLastPathComponent().appendingPathComponent("Vault.device") }
    @Published private(set) var deadlines: [UUID: ContinuousClock.Instant] = [:]
    private var grantAccount: UUID?
    private var fallbackKey: SymmetricKey?
    private var expiry: Task<Void, Never>?
    private let lifetime: Duration

    init(directory: URL) {
        file = directory.appendingPathComponent("Vault.bin")
        authenticate = { try await VaultAuth.authenticate(removingProtection: $0) }
        lifetime = .seconds(300)
        useSessionEnvelope = true
        loadKey = VaultAuth.loadKey
        tabs = Self.preview(file)
    }

    // Inject both services together so a test double never reaches the login keychain.
    init(directory: URL, authenticate: @escaping () async throws -> Void,
         useSessionEnvelope: Bool = false, lifetime: Duration = .seconds(300),
         loadKey: @escaping (Bool) async throws -> SymmetricKey) {
        self.lifetime = lifetime
        self.useSessionEnvelope = useSessionEnvelope
        file = directory.appendingPathComponent("Vault.bin")
        self.authenticate = { _ in try await authenticate(); return nil }
        self.loadKey = { _, create in try await loadKey(create) }
        tabs = Self.preview(file)
    }

    // These are unverified labels until unlock. Only the authenticated boards
    // may supply content. Read just the index, avoiding a copy of the ciphertext.
    private static func preview(_ file: URL) -> [VaultTab] {
        struct Preview: Decodable { let index: Data? }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              let preview = try? PropertyListDecoder().decode(Preview.self, from: data),
              let tabs = try? decodeTabs(preview.index) else { return [] }
        return tabs
    }

    private static func decodeTabs(_ index: Data?) throws -> [VaultTab] {
        guard let index else { return [] }
        let tabs = try PropertyListDecoder().decode([VaultTab].self, from: index)
        guard Set(tabs.map(\.id)).count == tabs.count else { throw VaultError.read }
        for tab in tabs {
            guard try ClipLibrary.validated(tab.board) == tab.board, (tab.position ?? 0) >= 0 else {
                throw VaultError.read
            }
        }
        return tabs
    }

    func unlock(tab: VaultTab? = nil, removingProtectionFrom target: VaultTab? = nil) async throws {
        try Task.checkCancellation()
        let removingProtection = target != nil
        guard !removingProtection || tab == nil else { throw VaultError.locked }
        if isUnlocked {
            if !removingProtection, removalTarget == nil, scope == tab?.id, scope.map(hasGrant(for:)) ?? true { return }
            lock()
        }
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
            let reuse = !removingProtection && tab.map { hasGrant(for: $0.id) } == true
            let context = reuse ? nil : try await authenticate(removingProtection)
            defer { context?.invalidate() }
            try Task.checkCancellation()
            let data = try read()
            let document: Document?
            do {
                document = try data.map { try PropertyListDecoder().decode(Document.self, from: $0) }
            } catch {
                tabs = []
                throw VaultError.read
            }
            // Never replace a missing key for an existing document.
            let account = document?.account ?? UUID()
            var readLegacy = false
            let key: SymmetricKey
            if reuse {
                guard let tab, document != nil, grantAccount == account, hasGrant(for: tab.id),
                      let cached = envelope?.unwrap(for: account) ?? fallbackKey else {
                    if let tab { revoke(tab.id) }
                    throw VaultError.locked
                }
                key = cached
            } else if document != nil, let unwrapped = envelope?.unwrap(for: account) {
                key = unwrapped
            } else if document != nil, let context,
                      let restored = await VaultDeviceEnvelope.restore(at: deviceFile, account: account, context: context) {
                Logger(subsystem: "solutions.tired.Capyko", category: "BoardAccess").debug("device-envelope-opened")
                key = restored
            } else {
                envelope = nil
                readLegacy = true
                Logger(subsystem: "solutions.tired.Capyko", category: "BoardAccess").debug("keychain-read")
                key = try await loadKey(account, document == nil)
            }
            try Task.checkCancellation()
            guard attempt == id else { throw CancellationError() }
            guard key.bitCount == 256 else { throw VaultError.key }
            var session = Access(account: account, key: key, revision: data.map { SHA256.hash(data: $0) })
            let contents: [VaultBoard]
            if let document {
                try checkRevision(session)
                do {
                    let box = try AES.GCM.SealedBox(combined: document.sealed)
                    let plain = try AES.GCM.open(box, using: key, authenticating: session.header(index: document.index))
                    contents = try PropertyListDecoder().decode([VaultBoard].self, from: plain)
                    guard Set(contents.map(\.id)).count == contents.count,
                          try Self.decodeTabs(document.index) == contents.compactMap(\.tab) else {
                        throw VaultError.read
                    }
                    for board in contents {
                        if let tab = board.tab, tab.id != board.id || tab.board.name != board.name {
                            throw VaultError.read
                        }
                    }
                } catch {
                    tabs = []
                    throw VaultError.read
                }
            } else {
                contents = []
                try save(contents, using: &session)
            }
            if let requested = tab ?? target,
               !contents.contains(where: { $0.id == requested.id && $0.tab == requested }) { throw VaultError.read }
            try Task.checkCancellation()
            if readLegacy, let context, SecureEnclave.isAvailable {
                await VaultDeviceEnvelope.save(at: deviceFile, account: account, key: key, context: context)
                try Task.checkCancellation()
                guard attempt == id else { throw CancellationError() }
                try checkRevision(session)
            }
            if useSessionEnvelope, envelope == nil {
                envelope = VaultSessionEnvelope(account: account, key: key)
            }
            if let tab, reuse, !hasGrant(for: tab.id) { throw VaultError.locked }
            if grantAccount != account { resetGrants() }
            access = session
            removalTarget = target?.id
            self.contents = contents
            let verified = contents.compactMap(\.tab)
            if tabs != verified { tabs = verified }
            if let tab { try authorizeTab(tab) }
            isUnlocked = true
        }
        pending = task
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func hasGrant(for id: UUID) -> Bool {
        guard let end = deadlines[id] else { return false }
        return ContinuousClock.now < end
    }

    // Restrict even the editor to the selected board. A second tab, the
    // all-boards manager and removal of protection need their own approval.
    func authorizeTab(_ tab: VaultTab) throws {
        guard let access, scope == nil || scope == tab.id,
              contents.contains(where: { $0.id == tab.id && $0.tab == tab }) else { throw VaultError.locked }
        scope = tab.id
        guard !hasGrant(for: tab.id) else { return }
        grantAccount = access.account
        if envelope == nil { fallbackKey = access.key }
        deadlines[tab.id] = ContinuousClock.now.advanced(by: lifetime)
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard let next = deadlines.values.min() else { resetGrants(); return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled else { return }
            deadlines = deadlines.filter { $0.value > ContinuousClock.now }
            if let scope, !hasGrant(for: scope) { lock() }
            scheduleExpiry()
        }
    }

    func revoke(_ id: UUID) {
        deadlines[id] = nil
        if scope == id { lock() }
        scheduleExpiry()
    }

    private func resetGrants() {
        expiry?.cancel()
        expiry = nil
        grantAccount = nil
        fallbackKey = nil
        if !deadlines.isEmpty { deadlines = [:] }
    }

    func endDeviceSession() {
        lockAllBoards()
        envelope = nil
    }

    func lockAllBoards() {
        lock()
        resetGrants()
    }

    func lock() {
        attempt = nil
        pending?.cancel()
        pending = nil
        access = nil
        removalTarget = nil
        scope = nil
        contents = []
        isUnlocked = false
        isUnlocking = false
    }

    @discardableResult
    func createBoard(name: String, contents: [ClipContent] = [], metadata: [Card] = [],
                     tab: VaultTab? = nil) throws -> UUID {
        try edit { boards in
            let name = try checkedName(name)
            let label = tab.map { Board(id: $0.id, name: name, color: $0.board.color, emoji: $0.board.emoji) }
            let route = VaultTab(board: try ClipLibrary.validated(label ?? Board(name: name)), position: tab?.position)
            guard (route.position ?? 0) >= 0, !boards.contains(where: { $0.id == route.id }) else {
                throw LibraryError.invalidBoard
            }
            guard metadata.isEmpty || metadata.count == contents.count else { throw LibraryError.missingClip }
            let entries = try contents.enumerated().map { index, content in
                let card = metadata.isEmpty ? nil : metadata[index]
                return VaultEntry(content: try StoredClip(content).content, title: card?.title, date: card?.date ?? Date(),
                                  source: card?.source, starred: card?.starredIn.contains(route.id))
            }
            let board = VaultBoard(id: route.id, name: name, entries: entries, tab: route)
            boards.append(board)
            return board.id
        }
    }

    func renameBoard(_ id: UUID, name: String) throws {
        try edit { boards in
            guard let index = boards.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingBoard }
            let name = try checkedName(name)
            var tab = boards[index].tab ?? VaultTab(board: Board(id: id, name: name))
            tab.board.name = name
            boards[index].tab = tab
            boards[index].name = name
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

    func updateEntry(_ id: UUID, on board: UUID, change: (inout VaultEntry) -> Void) throws {
        try edit { boards in
            guard let index = boards.firstIndex(where: { $0.id == board }),
                  let entry = boards[index].entries.firstIndex(where: { $0.id == id }) else {
                throw LibraryError.missingClip
            }
            change(&boards[index].entries[entry])
        }
    }

    private func checkedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VaultError.invalidName }
        return trimmed
    }

    private func edit<Result>(_ change: (inout [VaultBoard]) throws -> Result) throws -> Result {
        guard var session = access else { throw VaultError.locked }
        if let scope, !hasGrant(for: scope) { lock(); throw VaultError.locked }
        var copy = contents
        let result = try change(&copy)
        if let scope, copy.filter({ $0.id != scope }) != contents.filter({ $0.id != scope }) {
            throw VaultError.locked
        }
        try save(copy, using: &session)
        access = session
        contents = copy
        let updated = copy.compactMap(\.tab)
        if tabs != updated { tabs = updated }
        for id in deadlines.keys where !updated.contains(where: { $0.id == id }) { revoke(id) }
        return result
    }

    private func read() throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw VaultError.read }
    }

    private func checkRevision(_ session: Access) throws {
        do {
            let revision = try read().map { SHA256.hash(data: $0) }
            guard revision == session.revision else { throw VaultError.read }
        } catch {
            lock()
            tabs = Self.preview(file)
            throw VaultError.read
        }
    }

    private func save(_ contents: [VaultBoard], using session: inout Access) throws {
        // A second instance or restored file must not lose changes to a stale session.
        try checkRevision(session)
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let index = try encoder.encode(contents.compactMap(\.tab))
            let box = try AES.GCM.seal(encoder.encode(contents), using: session.key,
                                       authenticating: session.header(index: index))
            guard let sealed = box.combined else { throw VaultError.write }
            let data = try encoder.encode(Document(account: session.account, sealed: sealed, index: index))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: file, options: .atomic)
            session.revision = SHA256.hash(data: data)
        } catch { throw VaultError.write }
    }
}
