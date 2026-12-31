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

    @MainActor private final class Fixture {
        var state = VaultWindow.Focus.State.ready
        var activations = 0
        var attempts = 0
        var authenticate: () async throws -> Void = {}
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = SymmetricKey(size: .bits256)
        lazy var store = VaultStore(directory: directory, authenticate: { [unowned self] in
            self.attempts += 1
            try await self.authenticate()
        }, loadKey: { [key] _ in key })
        lazy var window = VaultWindow(store: store, focus: .init(state: { [unowned self] _ in self.state },
                                                               activate: { [unowned self] _ in self.activations += 1 }),
                                      copy: { _ in XCTFail("Unexpected copy"); return false })

        func wait(for phase: VaultWindow.Phase) async throws {
            for _ in 0..<200 {
                if window.phase == phase { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(window.phase, phase)
        }

        func becomeKey() {
            state = .ready
            window.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        }
    }

    func testDelayedActivationNeverExposesBoardsBeforeFocusOrRepeatsAuthentication() async throws {
        let f = Fixture()
        f.state = .returning
        f.window.showForMove { _ in XCTFail("Must wait for explicit confirmation") }
        f.window.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        try await f.wait(for: .awaitingFocus)
        // The old fixed 300 ms deadline would discard the authenticated move.
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(f.window.phase, .awaitingFocus)
        XCTAssertTrue(f.window.contentView is NSHostingView<VaultGate>)
        XCTAssertEqual(f.activations, 2)
        f.becomeKey()
        let host = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultPage>)
        XCTAssertNotNil(host.rootView.move)
        XCTAssertEqual(f.attempts, 1)
        XCTAssertEqual(f.window.phase, .open)
        f.window.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(host.isHidden)
        XCTAssertFalse(f.window.contentView === host)
        XCTAssertFalse(f.store.isUnlocked)
    }

    func testCancelKeepsRetryAndCardDestinationRequest() async throws {
        let f = Fixture()
        f.state = .returning
        f.authenticate = { throw CancellationError() }
        f.window.showForMove { _ in XCTFail("Unexpected move") }
        try await f.wait(for: .locked)
        XCTAssertFalse(f.store.isUnlocked)
        XCTAssertEqual(f.activations, 2)
        let gate = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultGate>)
        XCTAssertNotNil(gate.rootView.error)
        f.authenticate = {}
        f.becomeKey()
        gate.rootView.proceed()
        try await f.wait(for: .open)
        let page = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultPage>)
        XCTAssertNotNil(page.rootView.move)
        XCTAssertEqual(f.attempts, 2)
        f.window.lock()
    }

    func testAmbiguousForegroundRequestsFocusButWaitsForKeyWindow() async throws {
        let f = Fixture()
        f.state = .elsewhere
        f.window.show()
        try await f.wait(for: .awaitingFocus)
        XCTAssertEqual(f.activations, 2)
        XCTAssertTrue(f.window.contentView is NSHostingView<VaultGate>)
        f.becomeKey()
        XCTAssertEqual(f.window.phase, .open)
        XCTAssertEqual(f.attempts, 1)
        f.window.lock()
    }

    func testClosingWhileAwaitingFocusDoesNotActivateOrRevealWindow() async throws {
        let f = Fixture()
        f.state = .elsewhere
        f.window.show()
        try await f.wait(for: .awaitingFocus)
        XCTAssertTrue(f.window.contentView is NSHostingView<VaultGate>)
        f.window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        try await f.wait(for: .locked)
        XCTAssertFalse(f.store.isUnlocked)
        XCTAssertEqual(f.activations, 2)
        XCTAssertTrue(f.window.contentView is NSHostingView<VaultGate>)
        f.becomeKey()
        XCTAssertEqual(f.window.phase, .locked)
        XCTAssertEqual(f.attempts, 1)
    }

    func testCloseDuringAuthenticationCannotReopenOrCancelALaterShelfSession() async throws {
        let f = Fixture()
        f.authenticate = { try await Task.sleep(for: .seconds(30)) }
        f.window.show()
        for _ in 0..<200 {
            if f.store.isUnlocking { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(f.store.isUnlocking)
        f.window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        f.authenticate = {}
        try await f.store.unlock()
        f.becomeKey()
        f.window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertEqual(f.window.phase, .locked)
        XCTAssertTrue(f.store.isUnlocked)
        f.store.lock()
    }

    func testAuthorizedShelfHandoffUsesRequestedBoardAndClosesSecurely() async throws {
        let f = Fixture()
        XCTAssertFalse(f.window.isRestorable)
        XCTAssertFalse(f.window.isVisible)
        XCTAssertEqual(f.window.sharingType, .none)
        let title = f.window.title
        try await f.store.unlock()
        try f.store.createBoard(name: "First")
        let id = try f.store.createBoard(name: "Second")
        f.window.show(board: id, addText: true)
        let host = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultPage>)
        func editor(in view: NSView) -> VaultTextView? {
            if let editor = view as? VaultTextView { return editor }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(try XCTUnwrap(editor(in: host)).accessibilityLabel()?.contains("Second") == true)
        XCTAssertEqual(f.attempts, 1)
        XCTAssertEqual(f.window.title, title)
        f.window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertFalse(f.store.isUnlocked)
        XCTAssertTrue(host.isHidden)
        XCTAssertTrue(f.store.boards.isEmpty)
        try await f.store.unlock()
        f.window.show(board: UUID(), addText: true)
        let stale = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultPage>)
        stale.layoutSubtreeIfNeeded()
        XCTAssertNil(editor(in: stale), "A removed destination must never fall back to a different board.")
        f.window.lock()
    }

    func testScopedEditorReturnsToSameBoardAndManualLockRevokesItsTimer() async throws {
        let f = Fixture()
        try await f.store.unlock()
        try f.store.createBoard(name: "Other")
        let id = try f.store.createBoard(name: "Car")
        let tab = try XCTUnwrap(f.store.tabs.first { $0.id == id })
        f.store.lock()
        try await f.store.unlock(tab: tab)
        let deadline = try XCTUnwrap(f.store.deadlines[id])
        f.window.show(board: id, addText: true)
        f.window.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        let gate = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultGate>)
        gate.rootView.proceed()
        try await f.wait(for: .open)
        XCTAssertEqual(f.store.deadlines[id], deadline)
        XCTAssertEqual(f.store.boards.map(\.id), [id])
        XCTAssertEqual(f.attempts, 2)
        let page = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultPage>)
        page.rootView.lock()
        XCTAssertNil(f.store.deadlines[id])
        XCTAssertFalse(f.store.isUnlocked)
        let again = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultGate>)
        again.rootView.proceed()
        try await f.wait(for: .open)
        XCTAssertEqual(f.attempts, 3)
        XCTAssertEqual(f.store.boards.map(\.id), [id])
        try f.store.removeBoard(id)
        XCTAssertEqual(f.window.phase, .locked)
        XCTAssertFalse(f.store.isUnlocked)
        f.window.show()
        try await f.wait(for: .open)
        XCTAssertEqual(f.store.boards.map(\.name), ["Other"])
        f.window.lock()
    }

    func testManagerCannotInheritOneTabsSessionAndManualLockClearsAllTimers() async throws {
        let f = Fixture()
        try await f.store.unlock()
        try f.store.createBoard(name: "First")
        try f.store.createBoard(name: "Second")
        let tab = try XCTUnwrap(f.store.tabs.first)
        f.store.lock()
        try await f.store.unlock(tab: tab)
        f.window.show()
        try await f.wait(for: .open)
        XCTAssertEqual(f.attempts, 3)
        XCTAssertEqual(f.store.boards.count, 2)
        XCTAssertTrue(f.store.hasGrant(for: tab.id))
        let page = try XCTUnwrap(f.window.contentView as? NSHostingView<VaultPage>)
        page.rootView.lock()
        XCTAssertTrue(f.store.deadlines.isEmpty)
    }
}
