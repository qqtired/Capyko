import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import Capyko

@MainActor
final class VaultUITests: XCTestCase {
    func testEditorCannotExportSelectionToPasteboardOrServices() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = VaultTextView()
        editor.string = "synthetic example"
        editor.selectAll(nil)
        XCTAssertTrue(editor.writablePasteboardTypes.isEmpty)
        XCTAssertFalse(editor.writeSelection(to: board, type: .string))
        XCTAssertFalse(editor.writeSelection(to: board, types: [.string, .rtf]))
        XCTAssertNil(editor.validRequestor(forSendType: .string, returnType: nil))
        editor.copy(nil)
        editor.cut(nil)
        XCTAssertEqual(editor.string, "synthetic example")
        XCTAssertNil(board.string(forType: .string))
    }

    func testHiddenWindowDropsBoardHierarchyAndReopensLocked() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = SymmetricKey(size: .bits256)
        let store = VaultStore(directory: directory, authenticate: {}, loadKey: { _ in key })
        let window = VaultWindow(store: store, copy: { _ in XCTFail("Unexpected copy"); return false })
        XCTAssertFalse(window.isRestorable)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.sharingType, .none)
        let title = window.title

        try await store.unlock()
        let id = try store.createBoard(name: "Synthetic board")
        try store.add(ClipContent(kind: .text, text: "Synthetic card"), to: id)
        let page = VaultPage(store: store, copy: { _ in false }, lock: {}, move: nil)
        let host = NSHostingView(rootView: page)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(host.isHidden)
        XCTAssertFalse(window.contentView === host)
        XCTAssertFalse(store.isUnlocked)
        XCTAssertTrue(store.boards.isEmpty)
        XCTAssertEqual(window.title, title)

        try await store.unlock()
        XCTAssertEqual(store.boards.first?.entries.count, 1)
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertFalse(store.isUnlocked)
        XCTAssertTrue(store.boards.isEmpty)
    }
}
