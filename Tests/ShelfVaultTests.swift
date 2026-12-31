import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import Capyko

@MainActor
final class ShelfVaultTests: XCTestCase {
    final class Identity {
        var requests = 0
        var cancel = false
        var waiting = false
        var keyAvailable = true
        var focus = VaultWindow.Focus.State.ready
        let key = SymmetricKey(size: .bits256)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        @MainActor func store() -> VaultStore {
            VaultStore(directory: directory, authenticate: { [self] in
                requests += 1
                while waiting { try await Task.sleep(for: .milliseconds(5)) }
                if cancel { throw CancellationError() }
            }, loadKey: { [self] _ in
                guard keyAvailable else { throw VaultError.key }
                return key
            })
        }
    }

    private func testSession(_ user: Identity, pasteboard: NSPasteboard? = nil) throws -> Session {
        let session = try Session(demo: true, testingBoard: pasteboard, testingVault: user.store())
        session.start(offline: true)
        session.options.wasWelcomed = true
        session.options.reduceMotion = true
        session.model.isPresented = true
        session.model.protection.focus = .init(state: { _ in user.focus }, activate: { _ in })
        return session
    }

    private func wait(for condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected shelf state did not arrive", line: line)
        throw CancellationError()
    }

    func testProtectInPlaceThenOpenAfterDelayedSystemFocusAndCopy() async throws {
        let user = Identity()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = try testSession(user, pasteboard: pasteboard)
        defer { app.stop() }
        let model = app.model, header = model.header, route = model.protection
        let boards = [Board(name: "Travel"), Board(name: "Car", color: "#337788", emoji: "🚘"), Board(name: "Files")]
        for board in boards { try await app.library.save(board) }
        let car = boards[1]
        let note = try await app.library.add(.init(kind: .text, text: "Synthetic MOT note"), source: nil, board: car.id)
        header.boards = boards
        header.switchBoard(car.id)
        route.confirm(car)
        XCTAssertEqual(user.requests, 0)
        route.proceed()
        app.resigned()
        app.outsideMouseDown(at: NSPoint(x: -1, y: -1))
        try await wait { if case .locked = route.phase { true } else { false } }
        XCTAssertFalse(app.vault.isUnlocked)
        XCTAssertEqual(header.displayBoards, boards)
        XCTAssertEqual(header.privateTab(car.id)?.position, 1)
        XCTAssertEqual(header.boards, [boards[0], boards[2]])
        XCTAssertTrue(model.isPresented)
        XCTAssertFalse(model.cards.contains(where: { $0.id == note.id }))
        let publicMatches = try await app.library.cards(ClipQuery(search: "MOT"), offset: 0, limit: 5)
        XCTAssertTrue(publicMatches.isEmpty)

        user.focus = .returning
        header.switchBoard(car.id)
        try await wait { if case .returning = route.phase { true } else { false } }
        app.resigned()
        app.outsideMouseDown(at: NSPoint(x: -1, y: -1))
        try await Task.sleep(for: .milliseconds(430))
        XCTAssertTrue(model.isPresented)
        XCTAssertTrue(route.entries.isEmpty)
        user.focus = .ready
        route.resumeIfFocused()
        XCTAssertTrue(route.opened)
        XCTAssertEqual(user.requests, 2)
        XCTAssertEqual(route.entries.first?.content.text, "Synthetic MOT note")
        app.options.shelfPinned = true
        route.copy(try XCTUnwrap(route.selected))
        XCTAssertEqual(pasteboard.string(forType: .string), "Synthetic MOT note")
        XCTAssertNil(ClipTransfer.plainText(from: pasteboard))
        app.transfer.captureOnce()
        await app.flushCapture()
        let count = try await app.library.stats().count
        XCTAssertEqual(count, 0)
        app.outsideMouseDown(at: .init(x: -50, y: -50))
        XCTAssertTrue(model.isPresented)
        XCTAssertTrue(route.entries.isEmpty)
        XCTAssertFalse(app.vault.isUnlocked)
        model.switchTab(2)
        try await wait { route.opened }
        XCTAssertEqual(user.requests, 3)
        model.nextTab()
        XCTAssertFalse(app.vault.isUnlocked)
        XCTAssertEqual(header.selectedTab, boards[2].id)
        XCTAssertFalse(route.active)

        let reopened = try testSession(user)
        defer { reopened.stop() }
        reopened.model.header.boards = try await app.library.boards()
        XCTAssertEqual(reopened.model.header.displayBoards, boards)
        XCTAssertTrue(reopened.model.protection.entries.isEmpty)
        XCTAssertEqual(user.requests, 3)
    }

    func testCancelFailedKeyAndRetryDoNotDropTheShelfOrExposeThePreviousTab() async throws {
        let user = Identity()
        let app = try testSession(user)
        defer { app.stop() }
        try await app.vault.unlock()
        let a = try app.vault.createBoard(name: "Car", contents: [.init(kind: .text, text: "A")])
        let b = try app.vault.createBoard(name: "Work", contents: [.init(kind: .text, text: "B")])
        app.vault.lock()
        let model = app.model, header = model.header, route = model.protection
        user.cancel = true
        header.switchBoard(a)
        try await wait { !route.busy }
        XCTAssertFalse(route.active)
        XCTAssertTrue(model.isPresented)
        user.cancel = false
        user.keyAvailable = false
        header.switchBoard(a)
        try await wait { if case .failed = route.phase { true } else { false } }
        XCTAssertTrue(route.entries.isEmpty)
        user.keyAvailable = true
        route.proceed()
        try await wait { route.opened }
        XCTAssertEqual(route.entries.first?.content.text, "A")
        user.waiting = true
        header.switchBoard(b)
        XCTAssertTrue(route.entries.isEmpty)
        try await wait { app.vault.isUnlocking }
        header.switchBoard(nil)
        user.waiting = false
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(app.vault.isUnlocked)
        XCTAssertFalse(route.active)
        model.switchTab(2)
        try await wait { route.opened }
        XCTAssertEqual(route.entries.first?.content.text, "B")
        header.search("A")
        XCTAssertFalse(route.active)
        XCTAssertFalse(app.vault.isUnlocked)
        header.switchBoard(a)
        try await wait { route.opened }
        app.hideShelf(immediate: true)
        XCTAssertFalse(app.vault.isUnlocked)
        XCTAssertFalse(route.active)
    }

    func testPublicSelectionDoesNotLoseContentWhenAuthenticationIsCancelled() async throws {
        let user = Identity()
        let app = try testSession(user)
        defer { app.stop() }
        let car = Board(name: "Car")
        try await app.library.save(car)
        let item = try await app.library.add(.init(kind: .text, text: "ordinary"), source: nil, board: car.id)
        app.model.header.boards = [car]
        app.model.protection.confirm(car)
        user.cancel = true
        app.model.protection.proceed()
        try await wait { !app.model.protection.busy }
        let board = try await app.library.boards()
        let original = try await app.library.card(item.id)
        XCTAssertEqual(board, [car])
        XCTAssertTrue(original.boards.contains(car.id))
        XCTAssertTrue(app.model.header.protection.tabs.isEmpty)
        XCTAssertTrue(app.model.isPresented)
    }
}
