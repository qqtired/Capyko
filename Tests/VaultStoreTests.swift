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
        for marker in ["private-name", "fake-private-title", sample.text, "fake-rtf", "fake-html", path, one.uuidString] {
            XCTAssertNil(bytes.range(of: Data(marker.utf8)))
        }
        XCTAssertNil(bytes.range(of: key.withUnsafeBytes { Data($0) }))

        store.lock()
        XCTAssertTrue(store.boards.isEmpty)
        XCTAssertFalse(store.isUnlocked)
        XCTAssertThrowsError(try store.renameBoard(one, name: "Locked"))
        XCTAssertThrowsError(try store.removeBoard(one))
        XCTAssertThrowsError(try store.add(sample, to: one))
        XCTAssertThrowsError(try store.removeEntry(first, from: one))
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        let reopened = makeStore()
        try await reopened.unlock()
        XCTAssertEqual(reopened.boards, expected)
        XCTAssertThrowsError(try reopened.removeEntry(first, from: two))
        try reopened.removeEntry(second, from: one)
        try reopened.removeBoard(two)
        reopened.lock()
        try await reopened.unlock()
        XCTAssertEqual(reopened.boards.map(\.id), [one])
        XCTAssertEqual(reopened.boards.first?.entries.map(\.id), [first])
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
        try await b.unlock()
        XCTAssertEqual(b.boards, a.boards)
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
