import AppKit
import CryptoKit
import XCTest
@testable import Capyko

@MainActor
final class ProtectedTransferTests: XCTestCase {
    func testProtectedCopyWorksForPasteButNeverEntersAnyCapturePath() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let transfer = ClipTransfer(board: board)
        let other = ClipTransfer(board: board)
        var captured: [String] = []
        transfer.onCapture = { clip, _ in captured.append(clip.text) }
        other.onCapture = transfer.onCapture
        try transfer.writeProtected(.init(kind: .text, text: "private example"))
        XCTAssertEqual(board.string(forType: .string), "private example")
        XCTAssertNil(ClipTransfer.plainText(from: board))
        let items = try XCTUnwrap(board.pasteboardItems)
        XCTAssertFalse(items.isEmpty)
        for item in items {
            XCTAssertTrue(item.types.contains(.init("org.nspasteboard.ConcealedType")))
            XCTAssertTrue(item.types.contains(.init("org.nspasteboard.TransientType")))
        }
        transfer.captureOnce()
        other.poll(source: nil)
        other.captureOnce()
        await transfer.flush()
        await other.flush()
        XCTAssertTrue(captured.isEmpty)
        board.clearContents()
        board.setString("normal", forType: .string)
        await transfer.flush()
        XCTAssertEqual(captured, ["normal"])
    }

    func testMoveExistingBoardPurgesHistoryPinsMenuAndUndo() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        let key = SymmetricKey(size: .bits256)
        let vault = VaultStore(directory: temp, authenticate: {}, loadKey: { _ in key })
        let session = try Session(demo: true, testingVault: vault)
        session.start(offline: true)
        defer { session.stop() }
        let library = session.library
        let board = Board(name: "Travel")
        let publicBoard = Board(name: "Public")
        try await library.save(board)
        try await library.save(publicBoard)
        let regular = try await library.add(.init(kind: .text, text: "ordinary"), source: nil)
        let secret = try await library.add(.init(kind: .text, text: "protected fixture"), source: nil, board: board.id)
        try await library.file([secret.id], in: publicBoard.id, value: true)
        try await library.rename(secret.id, title: "Test title")
        try await library.favorite([secret.id], in: nil, value: true)
        try await library.delete([secret.id])
        session.latest = [secret, regular]
        do {
            try await session.transferToVault(board: board)
            XCTFail("Locked transfer should fail")
        } catch { }
        let original = try await library.content(secret.id)
        try await vault.unlock()
        try await session.transferToVault(board: board)
        let entry = try XCTUnwrap(vault.boards.first?.entries.first)
        XCTAssertEqual(entry.content, original)
        XCTAssertEqual(entry.title, "Test title")
        XCTAssertFalse(session.latest.contains(where: { $0.id == secret.id }))
        let restored = try await library.undoDelete()
        let visible = try await library.latest(limit: 30)
        let pins = try await library.cards(ClipQuery(board: publicBoard.id), offset: 0, limit: 20)
        let results = try await library.cards(ClipQuery(search: "protected"), offset: 0, limit: 20)
        let boards = try await library.boards()
        XCTAssertTrue(restored.isEmpty)
        XCTAssertTrue(pins.isEmpty)
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(visible.map(\.id), [regular.id])
        XCTAssertEqual(boards, [publicBoard])
        try await session.transferToVault(card: regular.id, destination: vault.boards[0].id)
        vault.lock()
        let left = try await library.stats().count
        XCTAssertEqual(left, 0)
        let archive = temp.appendingPathComponent("baseline.archive")
        try await library.exportArchive(to: archive)
        let target = try ClipLibrary(directory: temp.appendingPathComponent("restored"))
        _ = try await target.importArchive(from: archive)
        let restoredCount = try await target.stats().count
        XCTAssertEqual(restoredCount, 0)
        try await vault.unlock()
        XCTAssertEqual(vault.boards.first?.entries.count, 2)
    }

    func testStaleProtectionBatchCannotEraseNewerContentOrOverwriteVaultWithExport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = try ClipLibrary(directory: folder)
        let card = try await library.add(.init(kind: .text, text: "before"), source: nil)
        let snapshot = try await library.protectionBatch(card: card.id)
        try await library.edit(card.id, content: .init(kind: .text, text: "after"))
        do { try await library.removeProtected(snapshot); XCTFail("Stale transfer") } catch { }
        let current = try await library.content(card.id)
        XCTAssertEqual(current.text, "after")
        do {
            try await library.exportArchive(to: folder.appendingPathComponent("Vault.bin"))
            XCTFail("Cannot export over the vault")
        } catch LibraryError.write { }
    }
}
