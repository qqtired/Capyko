import CryptoKit
import XCTest
@testable import Capyko

@MainActor
final class VaultStoreTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { directory.appendingPathComponent("Vault.bin") }
    private let key = SymmetricKey(size: .bits256)
    private let sample = ClipContent(kind: .text, text: "fake-private-value", rtf: Data("fake-rtf".utf8),
                                     html: Data("fake-html".utf8))

    private struct Envelope: Codable {
        var account: UUID
        var sealed: Data
        var index: Data?
    }

    private func makeStore() -> VaultStore {
        VaultStore(directory: directory, authenticate: {}, loadKey: { [key] _ in key })
    }

    private func assertFailsClosed(_ store: VaultStore) async {
        do {
            try await store.unlock()
            XCTFail("Unlock should fail")
        } catch {}
        XCTAssertFalse(store.isUnlocking)
        XCTAssertFalse(store.isUnlocked)
        XCTAssertTrue(store.boards.isEmpty)
        XCTAssertThrowsError(try store.createBoard(name: "Untitled"))
    }

    func testEncryptedRoundTripAcrossBoardsAndExplicitLock() async throws {
        let store = makeStore()
        XCTAssertThrowsError(try store.createBoard(name: "No access"))
        try await store.unlock()
        let one = try store.createBoard(name: "First")
        let two = try store.createBoard(name: "  another-private-name  ")
        try store.renameBoard(one, name: "private-name")
        let first = try store.add(sample, to: one, title: "fake-private-title", date: Date(timeIntervalSince1970: 123))
        let path = "/tmp/fake-private-path"
        let second = try store.add(.init(kind: .files, paths: [path]), to: one)
        let expected = store.boards
        XCTAssertEqual(expected.map(\.name), ["private-name", "another-private-name"])
        XCTAssertEqual(expected[0].entries.map(\.id), [second, first])
        XCTAssertEqual(expected[0].entries.last?.content, sample)
        XCTAssertEqual(expected[0].entries.last?.title, "fake-private-title")
        XCTAssertEqual(expected[0].entries.last?.date, Date(timeIntervalSince1970: 123))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Vault.bin"])
        let bytes = try Data(contentsOf: file)
        for marker in ["fake-private-title", sample.text, "fake-rtf", "fake-html", path, first.uuidString, second.uuidString] {
            XCTAssertNil(bytes.range(of: Data(marker.utf8)))
        }
        XCTAssertNil(bytes.range(of: key.withUnsafeBytes { Data($0) }))

        store.lock()
        XCTAssertTrue(store.boards.isEmpty)
        XCTAssertEqual(store.tabs.map(\.board.name), ["private-name", "another-private-name"])
        XCTAssertFalse(store.isUnlocked)
        XCTAssertThrowsError(try store.renameBoard(one, name: "Locked"))
        XCTAssertThrowsError(try store.removeBoard(one))
        XCTAssertThrowsError(try store.add(sample, to: one))
        XCTAssertThrowsError(try store.removeEntry(first, from: one))
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        let reopened = makeStore()
        XCTAssertEqual(reopened.tabs, store.tabs)
        XCTAssertTrue(reopened.boards.isEmpty)
        try await reopened.unlock()
        XCTAssertEqual(reopened.boards, expected)
        XCTAssertThrowsError(try reopened.removeEntry(first, from: two))
        try reopened.removeEntry(second, from: one)
        try reopened.removeBoard(two)
        reopened.lock()
        XCTAssertEqual(reopened.tabs.map(\.id), [one])
        XCTAssertEqual(makeStore().tabs, reopened.tabs)
        try await reopened.unlock()
        XCTAssertEqual(reopened.boards.map(\.id), [one])
        XCTAssertEqual(reopened.boards.first?.entries.map(\.id), [first])
    }

    func testLockedShelfKeepsBoardIdentityAppearanceAndPositionWithoutKeyAccess() async throws {
        let store = makeStore()
        try await store.unlock()
        let source = Board(name: "Previous name", color: "#8822AA", emoji: "🚘")
        let id = try store.createBoard(name: "Car", contents: [sample], tab: VaultTab(board: source, position: 3))
        var tab = VaultTab(board: Board(id: source.id, name: "Car", color: "#8822AA", emoji: "🚘"), position: 3)
        XCTAssertEqual(id, source.id)
        XCTAssertEqual(store.tabs, [tab])
        XCTAssertEqual(store.boards.first?.tab, tab)

        let original = try Data(contentsOf: file)
        XCTAssertNil(original.range(of: Data("Previous name".utf8)))
        XCTAssertThrowsError(try store.createBoard(name: "Collision", tab: tab))
        XCTAssertThrowsError(try store.createBoard(name: "Bad order", tab: .init(board: Board(name: "X"), position: -1)))
        XCTAssertThrowsError(try store.createBoard(name: "Bad color", tab: .init(board: Board(name: "X", color: "red"))))
        XCTAssertEqual(store.tabs, [tab])
        XCTAssertEqual(try Data(contentsOf: file), original)

        try store.renameBoard(id, name: "  Auto  ")
        tab.board.name = "Auto"
        store.lock()
        let locked = VaultStore(directory: directory, authenticate: { XCTFail("Unexpected authentication") },
                                loadKey: { _ in XCTFail("Unexpected Keychain access"); throw VaultError.key })
        XCTAssertEqual(locked.tabs, [tab])
        XCTAssertTrue(locked.boards.isEmpty)
        XCTAssertThrowsError(try locked.add(sample, to: id))
        XCTAssertThrowsError(try locked.renameBoard(id, name: "No access"))
        try await store.unlock()
        XCTAssertEqual(store.boards.first?.tab, tab)
        XCTAssertEqual(store.boards.first?.entries.first?.content, sample)
        try store.removeBoard(id)
        XCTAssertTrue(makeStore().tabs.isEmpty)
    }

    func testBeta15NamesStayEncryptedUntilExplicitRename() async throws {
        // Encode the old layout independently, without a tab field or a public index.
        struct LegacyBoard: Encodable {
            let id: UUID
            let name: String
            let entries: [VaultEntry]
        }
        let account = UUID()
        let hidden = LegacyBoard(id: UUID(), name: "never-expose-me", entries: [VaultEntry(content: sample)])
        let other = LegacyBoard(id: UUID(), name: "other-private-name", entries: [])
        let encoder = PropertyListEncoder()
        let plain = try encoder.encode([hidden, other])
        let box = try AES.GCM.seal(plain, using: key, authenticating: Data("Capyko.Vault.1.\(account.uuidString)".utf8))
        let data = try encoder.encode(Envelope(account: account, sealed: XCTUnwrap(box.combined), index: nil))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file)
        let store = makeStore()
        XCTAssertTrue(store.tabs.isEmpty)
        try await store.unlock()
        XCTAssertTrue(store.tabs.isEmpty)
        XCTAssertEqual(store.boards.map(\.name), [hidden.name, other.name])
        XCTAssertEqual(try Data(contentsOf: file), data)
        try store.add(sample, to: other.id)
        try store.createBoard(name: "Visible")
        XCTAssertThrowsError(try store.createBoard(name: "Collision", tab: .init(board: Board(id: hidden.id, name: "X"))))
        store.lock()
        XCTAssertEqual(makeStore().tabs.map(\.board.name), ["Visible"])
        try await store.unlock()
        XCTAssertEqual(store.boards.first?.entries.first?.content, sample)
        try store.renameBoard(hidden.id, name: "Now public")
        store.lock()
        let reopened = makeStore()
        XCTAssertEqual(reopened.tabs.map(\.board.name), ["Now public", "Visible"])
        XCTAssertEqual(reopened.tabs.first?.id, hidden.id)
        let bytes = try Data(contentsOf: file)
        for marker in [hidden.name, other.name, other.id.uuidString, sample.text] {
            XCTAssertNil(bytes.range(of: Data(marker.utf8)))
        }
        try await reopened.unlock()
        XCTAssertEqual(reopened.boards.map(\.name), ["Now public", other.name, "Visible"])
        XCTAssertNil(reopened.boards[1].tab)
    }

    func testReplacedRemovedOrDuplicatedIndexCannotAuthorizeContent() async throws {
        let store = makeStore()
        try await store.unlock()
        let id = try store.createBoard(name: "Before", contents: [sample])
        let decoder = PropertyListDecoder()
        let previous = try decoder.decode(Envelope.self, from: Data(contentsOf: file))
        try store.renameBoard(id, name: "After")
        let tab = try XCTUnwrap(store.tabs.first)
        store.lock()
        let current = try Data(contentsOf: file)
        let encoder = PropertyListEncoder()
        let duplicate = try encoder.encode([tab, tab])
        for index in [previous.index, nil, duplicate, Data()] {
            var envelope = try decoder.decode(Envelope.self, from: current)
            envelope.index = index
            let modified = try encoder.encode(envelope)
            try modified.write(to: file)
            let damaged = makeStore()
            if index != previous.index { XCTAssertTrue(damaged.tabs.isEmpty) }
            await assertFailsClosed(damaged)
            XCTAssertTrue(damaged.tabs.isEmpty)
            XCTAssertEqual(try Data(contentsOf: file), modified)
        }
        try current.write(to: file)
        try await store.unlock()
        XCTAssertEqual(store.tabs, [tab])
        XCTAssertEqual(store.boards.first?.entries.first?.content, sample)
    }

    func testOpenVaultIsAbsentFromHistorySearchAndExport() async throws {
        let library = try ClipLibrary(directory: directory)
        let visible = try await library.add(.init(kind: .text, text: "Public"), source: nil)
        let store = makeStore()
        try await store.unlock()
        try store.createBoard(name: "Private", contents: [sample])

        let history = try await library.latest(limit: 30)
        let matches = try await library.cards(ClipQuery(search: "private"), offset: 0, limit: 30)
        let boards = try await library.boards()
        XCTAssertEqual(history.map(\.id), [visible.id])
        XCTAssertTrue(matches.isEmpty)
        XCTAssertTrue(boards.isEmpty)

        let archive = directory.appendingPathComponent("Public.capyko")
        try await library.exportArchive(to: archive)
        let bytes = try Data(contentsOf: archive)
        XCTAssertNil(bytes.range(of: Data(sample.text.utf8)))
        XCTAssertNil(bytes.range(of: Data("Private".utf8)))
        let restored = try ClipLibrary(directory: directory.appendingPathComponent("Restored"))
        let count = try await restored.importArchive(from: archive)
        let copies = try await restored.latest(limit: 30)
        let restoredBoards = try await restored.boards()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(copies.map(\.excerpt), ["Public"])
        XCTAssertTrue(restoredBoards.isEmpty)
    }

    func testBatchValidationCommitsAllOrNothing() async throws {
        let store = makeStore()
        try await store.unlock()
        let contents = [sample, ClipContent(kind: .code, text: "let test = 0")]
        let metadata = [Card(kind: .text, excerpt: "Ignored", title: "Alpha", date: Date(timeIntervalSince1970: 42)),
                        Card(kind: .code, excerpt: "Ignored", title: "Beta", date: Date(timeIntervalSince1970: 20))]
        try store.createBoard(name: "Valid", contents: contents, metadata: metadata)
        let bytes = try Data(contentsOf: file)
        XCTAssertThrowsError(try store.createBoard(name: "   "))
        XCTAssertThrowsError(try store.createBoard(name: "Partial", contents: contents, metadata: [metadata[0]]))
        XCTAssertThrowsError(try store.createBoard(name: "Invalid", contents: contents + [.init(kind: .text)]))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(store.boards.map(\.name), ["Valid"])
        store.lock()
        try await store.unlock()
        XCTAssertEqual(store.boards.first?.entries.map(\.content), contents)
        XCTAssertEqual(store.boards.first?.entries.map(\.date), metadata.map(\.date))
        XCTAssertEqual(store.boards.first?.entries.map(\.title), metadata.map(\.title))
    }

    func testAuthenticationRequiredBeforeAnyKeyOrFileAccess() async {
        let store = VaultStore(directory: directory, authenticate: { throw VaultError.authentication },
                               loadKey: { _ in XCTFail("Key requested before auth"); throw VaultError.key })
        await assertFailsClosed(store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let denied = VaultStore(directory: directory, authenticate: {}, loadKey: { create in
            XCTAssertTrue(create)
            throw VaultError.key
        })
        await assertFailsClosed(denied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testUnavailableWrongOrTruncatedKeyNeverReplacesDocument() async throws {
        let store = makeStore()
        try await store.unlock()
        try store.createBoard(name: "Private", contents: [sample])
        store.lock()
        let bytes = try Data(contentsOf: file)
        for candidate in [nil, SymmetricKey(size: .bits128), SymmetricKey(size: .bits256)] {
            let other = VaultStore(directory: directory, authenticate: {}, loadKey: { create in
                XCTAssertFalse(create)
                guard let candidate else { throw VaultError.key }
                return candidate
            })
            await assertFailsClosed(other)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
        try await store.unlock()
        XCTAssertEqual(store.boards.first?.entries.first?.content, sample)
    }

    func testTamperingAndUnreadableDocumentFailClosed() async throws {
        let store = makeStore()
        try await store.unlock()
        try store.createBoard(name: "Private", contents: [sample])
        store.lock()
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 0x80
        for damaged in [bytes, Data()] {
            try damaged.write(to: file)
            await assertFailsClosed(store)
            XCTAssertEqual(try Data(contentsOf: file), damaged)
        }
    }

    func testStaleSessionCannotOverwriteNewerChanges() async throws {
        let a = makeStore()
        let b = makeStore()
        try await a.unlock()
        try await b.unlock()
        try a.createBoard(name: "Current")
        XCTAssertThrowsError(try b.createBoard(name: "Stale"))
        XCTAssertFalse(b.isUnlocked)
        XCTAssertEqual(b.tabs, a.tabs)
        try await b.unlock()
        XCTAssertEqual(b.boards, a.boards)
    }

    func testDocumentChangedDuringKeyLookupNeedsFreshUnlock() async throws {
        let writer = makeStore()
        try await writer.unlock()
        let id = try writer.createBoard(name: "Before")
        let waiting = expectation(description: "Lookup started")
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let reader = VaultStore(directory: directory, authenticate: {}, loadKey: { [key] _ in
            waiting.fulfill()
            for await _ in stream { break }
            return key
        })
        let first = Task { try await reader.unlock() }
        await fulfillment(of: [waiting], timeout: 2)
        try writer.renameBoard(id, name: "After")
        continuation.finish()
        do {
            try await first.value
            XCTFail("Stale content must never become visible")
        } catch VaultError.read {}
        XCTAssertFalse(reader.isUnlocked)
        XCTAssertTrue(reader.boards.isEmpty)
        XCTAssertEqual(reader.tabs, writer.tabs)
        let fresh = makeStore()
        try await fresh.unlock()
        XCTAssertEqual(fresh.boards, writer.boards)
    }

    func testLockCancelsAuthenticationAndRetryKeepsItsOwnState() async throws {
        actor Gate {
            var suspended: CheckedContinuation<Void, Never>?

            func authenticate(started: XCTestExpectation) async {
                guard suspended == nil else { return }
                await withCheckedContinuation { continuation in
                    suspended = continuation
                    started.fulfill()
                }
            }

            func finish() {
                suspended?.resume()
                suspended = nil
            }
        }

        let started = expectation(description: "Authentication in progress")
        let gate = Gate()
        let store = VaultStore(directory: directory, authenticate: {
            await gate.authenticate(started: started)
        }, loadKey: { [key] _ in key })
        let first = Task { try await store.unlock() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(store.isUnlocking)
        do {
            try await store.unlock()
            XCTFail("Two prompts must never overlap")
        } catch is CancellationError {}
        store.lock()
        XCTAssertFalse(store.isUnlocking)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try await store.unlock()
        try store.createBoard(name: "New session")
        await gate.finish()
        do {
            try await first.value
            XCTFail("Late authentication must be discarded")
        } catch is CancellationError {}
        XCTAssertTrue(store.isUnlocked)
        XCTAssertFalse(store.isUnlocking)
        XCTAssertEqual(store.boards.map(\.name), ["New session"])
    }

    func testLockDuringKeyLookupDiscardsLateResult() async throws {
        let reached = expectation(description: "Waiting for Keychain")
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let store = VaultStore(directory: directory, authenticate: {}, loadKey: { [key] _ in
            reached.fulfill()
            for await _ in stream { break }
            return key
        })
        let task = Task { try await store.unlock() }
        await fulfillment(of: [reached], timeout: 2)
        XCTAssertTrue(store.isUnlocking)
        store.lock()
        let retry = makeStore()
        try await retry.unlock()
        try retry.createBoard(name: "Second attempt")
        continuation.finish()
        do {
            try await task.value
            XCTFail("A cancelled request must never reopen the vault")
        } catch is CancellationError {}
        XCTAssertFalse(store.isUnlocked)
        XCTAssertFalse(store.isUnlocking)
        XCTAssertTrue(store.boards.isEmpty)
        let check = makeStore()
        try await check.unlock()
        XCTAssertEqual(check.boards, retry.boards)
    }
}
