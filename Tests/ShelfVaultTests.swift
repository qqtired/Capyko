import AppKit
import CryptoKit
import LocalAuthentication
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
        XCTAssertEqual(user.requests, 0)
        route.confirm(car)
        app.resigned()
        app.outsideMouseDown(at: NSPoint(x: -1, y: -1))
        try await wait { route.opened }
        XCTAssertTrue(app.vault.isUnlocked)
        XCTAssertEqual(user.requests, 1)
        XCTAssertEqual(route.entries.count, 1)
        let expires = try XCTUnwrap(route.deadlines[car.id])
        XCTAssertTrue((299...300).contains(ContinuousClock.now.duration(to: expires).components.seconds))
        XCTAssertEqual(header.displayBoards, boards)
        XCTAssertEqual(header.privateTab(car.id)?.position, 1)
        XCTAssertEqual(header.boards, [boards[0], boards[2]])
        XCTAssertTrue(model.isPresented)
        XCTAssertFalse(model.cards.contains(where: { $0.id == note.id }))
        let publicMatches = try await app.library.cards(ClipQuery(search: "MOT"), offset: 0, limit: 5)
        XCTAssertTrue(publicMatches.isEmpty)

        header.switchBoard(boards[0].id)
        XCTAssertTrue(route.entries.isEmpty)
        user.focus = .returning
        route.focus.sameVisibleShelf = { _, _ in true }
        header.switchBoard(car.id)
        try await wait { route.opened }
        XCTAssertTrue(model.isPresented)
        user.focus = .ready
        XCTAssertTrue(route.opened)
        XCTAssertEqual(user.requests, 1)
        XCTAssertEqual(route.deadlines[car.id], expires)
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
        XCTAssertEqual(user.requests, 1)
        model.nextTab()
        XCTAssertFalse(app.vault.isUnlocked)
        XCTAssertEqual(header.selectedTab, boards[2].id)
        XCTAssertFalse(route.active)

        let reopened = try testSession(user)
        defer { reopened.stop() }
        reopened.model.header.boards = try await app.library.boards()
        XCTAssertEqual(reopened.model.header.displayBoards, boards)
        XCTAssertTrue(reopened.model.protection.entries.isEmpty)
        XCTAssertEqual(user.requests, 1)
        XCTAssertTrue(reopened.model.protection.deadlines.isEmpty)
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
        XCTAssertEqual(route.tabID, a)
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
        user.cancel = true
        app.model.protection.confirm(car)
        try await wait { !app.model.protection.busy }
        let board = try await app.library.boards()
        let original = try await app.library.card(item.id)
        XCTAssertEqual(board, [car])
        XCTAssertTrue(original.boards.contains(car.id))
        XCTAssertTrue(app.model.header.protection.tabs.isEmpty)
        XCTAssertTrue(app.model.isPresented)
    }
}

extension ShelfVaultTests {
    func testProtectFinishesWhileKeychainPromptTemporarilyOwnsFocus() async throws {
        let user = Identity()
        let key = user.key
        var waitingForKeychain = false
        var accepted = false
        let vault = VaultStore(directory: user.directory, authenticate: { }, loadKey: { _ in
            waitingForKeychain = true
            while !accepted { try await Task.sleep(for: .milliseconds(5)) }
            return key
        })
        let app = try Session(demo: true, testingVault: vault)
        app.start(offline: true)
        defer { app.stop() }
        let model = app.model, route = model.protection
        model.isPresented = true
        var restorations = 0
        route.focus = .init(state: { _ in user.focus }, activate: { _ in
            restorations += 1
        }, sameVisibleShelf: { _, _ in true })
        let car = Board(name: "Car")
        try await app.library.save(car)
        for i in 0..<4 {
            try await app.library.add(.init(kind: .text, text: "private example \(i)"), source: nil, board: car.id)
        }
        model.header.boards = [car]
        model.header.switchBoard(car.id)
        route.confirm(car)
        try await wait { waitingForKeychain }
        user.focus = .elsewhere
        route.workspaceDidSwitch()
        app.resigned()
        app.outsideMouseDown(at: NSPoint(x: -1, y: -1))
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertTrue(model.isPresented)
        XCTAssertTrue(route.busy)
        accepted = true
        try await wait { route.opened }
        XCTAssertTrue(vault.isUnlocked)
        XCTAssertEqual(model.header.privateTab(car.id)?.board, car)
        let count = try await app.library.stats().count
        XCTAssertEqual(count, 0)
        XCTAssertEqual(restorations, 1)
        XCTAssertEqual(route.tabID, car.id)
        XCTAssertEqual(route.entries.count, 4)
    }
}

extension ShelfVaultTests {
    func testOneKeychainAccessPerSupportedDeviceSessionStillRequiresEveryOwnerCheck() async throws {
        let user = Identity()
        guard VaultSessionEnvelope(account: UUID(), key: user.key) != nil else {
            throw XCTSkip("No supported Secure Enclave on the test Mac")
        }
        var lookups = 0
        let vault = VaultStore(directory: user.directory, authenticate: {
            user.requests += 1
            if user.cancel { throw CancellationError() }
        }, useSessionEnvelope: true, loadKey: { _ in
            lookups += 1
            return user.key
        })
        try await vault.unlock()
        let id = try vault.createBoard(name: "Travel")
        vault.lock()
        user.cancel = true
        do {
            try await vault.unlock()
            XCTFail("Owner approval required even when an envelope is available")
        } catch is CancellationError {}
        XCTAssertTrue(vault.boards.isEmpty)
        user.cancel = false
        try await vault.unlock()
        XCTAssertEqual(user.requests, 3)
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(vault.boards.first?.id, id)
        vault.endDeviceSession()
        XCTAssertFalse(vault.isUnlocked)
        try await vault.unlock()
        XCTAssertEqual(user.requests, 4)
        XCTAssertEqual(lookups, 2)
        vault.endDeviceSession()
    }
}

extension ShelfVaultTests {
    func testFixedDeadlineScopedToOneTabSurvivesNavigationButNotLockOrExpiry() async throws {
        let user = Identity()
        var reads = 0
        let realTime = ProcessInfo.processInfo.environment["CAPYKO_TEST_REAL_TIMEOUT"] == "1"
        let vault = VaultStore(directory: user.directory, authenticate: { user.requests += 1 },
                               lifetime: realTime ? .seconds(300) : .milliseconds(650),
                               loadKey: { _ in reads += 1; return user.key })
        let app = try Session(demo: true, testingVault: vault)
        app.start(offline: true)
        defer { app.stop() }
        let route = app.model.protection
        app.model.isPresented = true
        route.focus = .init(state: { _ in .ready }, activate: { _ in })
        try await vault.unlock()
        let a = try vault.createBoard(name: "First", contents: [.init(kind: .text, text: "one")])
        let b = try vault.createBoard(name: "Second", contents: [.init(kind: .text, text: "two")])
        vault.lock()
        app.model.header.switchBoard(a)
        try await wait { route.opened }
        let original = try XCTUnwrap(route.deadlines[a])
        XCTAssertEqual(user.requests, 2)
        XCTAssertEqual(vault.boards.map(\.id), [a])
        app.model.header.switchBoard(b)
        try await wait { route.opened }
        XCTAssertEqual(vault.boards.map(\.id), [b])
        XCTAssertEqual(route.deadlines.count, 2)
        XCTAssertEqual(user.requests, 3)
        XCTAssertThrowsError(try vault.add(.init(kind: .text, text: "unrelated"), to: a))
        app.hideShelf(immediate: true)
        XCTAssertFalse(vault.isUnlocked)
        app.model.isPresented = true
        app.model.header.switchBoard(a)
        try await wait { route.opened }
        XCTAssertEqual(user.requests, 3)
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(route.deadlines[a], original)
        route.togglePreview()
        XCTAssertNotNil(app.preview)
        if realTime {
            try await Task.sleep(until: original.advanced(by: .seconds(-1)), clock: .continuous)
            XCTAssertTrue(route.opened)
            XCTAssertEqual(route.entries.count, 1)
            XCTAssertEqual(user.requests, 3)
        }
        try await wait { route.deadlines.isEmpty }
        XCTAssertNil(app.preview)
        XCTAssertNil(app.previewID)
        XCTAssertTrue(route.cards.isEmpty)
        XCTAssertFalse(vault.isUnlocked)
        XCTAssertTrue(route.entries.isEmpty)
        XCTAssertNil(route.selected)
        XCTAssertEqual(route.tabID, a)
        app.model.header.switchBoard(a)
        try await wait { route.opened }
        XCTAssertEqual(user.requests, 4)
        route.lock(a)
        XCTAssertFalse(vault.hasGrant(for: a))
        app.model.header.switchBoard(a)
        try await wait { route.opened }
        XCTAssertEqual(user.requests, 5)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertFalse(vault.isUnlocked)
        XCTAssertTrue(route.deadlines.isEmpty)
        XCTAssertEqual(BoardCountdown.label(seconds: 300), "5:00")
        XCTAssertEqual(BoardCountdown.label(seconds: 8), "0:08")
    }

    func testVisibleShelfOpensWithoutAnyKeyOrActivationCallback() async throws {
        let user = Identity()
        let app = try testSession(user)
        defer { app.stop() }
        try await app.vault.unlock()
        let car = try app.vault.createBoard(name: "Car", contents: [.init(kind: .text, text: "private")])
        app.vault.lock()
        let route = app.model.protection
        var activations = 0
        user.focus = .elsewhere
        route.focus = .init(state: { _ in .elsewhere }, activate: { _ in activations += 1 },
                            sameVisibleShelf: { _, _ in true })
        app.model.header.switchBoard(car)
        try await wait { !route.busy }
        XCTAssertTrue(route.opened)
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(route.entries.count, 1)
        XCTAssertEqual(user.requests, 2)
        route.workspaceDidSwitch()
        XCTAssertTrue(route.entries.isEmpty)
        route.focus.sameVisibleShelf = { _, _ in false }
        app.model.header.switchBoard(car)
        try await wait { !route.busy }
        XCTAssertFalse(route.opened)
        XCTAssertFalse(app.vault.isUnlocked)
        XCTAssertEqual(activations, 1)
        XCTAssertTrue(route.entries.isEmpty)
    }

    func testHiddenOrMaskedPanelCannotRevealAfterAnOwnerCheck() async throws {
        let user = Identity()
        let app = try testSession(user)
        defer { app.stop() }
        try await app.vault.unlock()
        let car = try app.vault.createBoard(name: "Car")
        app.vault.lock()
        let route = app.model.protection
        user.waiting = true
        route.focus.sameVisibleShelf = { _, _ in true }
        app.model.header.switchBoard(car)
        try await wait { user.requests == 2 }
        app.model.masked = true
        user.waiting = false
        try await wait { !route.busy }
        XCTAssertFalse(app.vault.isUnlocked)
        XCTAssertFalse(route.active)
    }

    func testUnprotectOpenAndLockedTabsRequireANewApprovalAndKeepOrderOnDisk() async throws {
        for locked in [false, true] {
            let user = Identity()
            let app = try testSession(user)
            defer { app.stop() }
            let header = app.model.header, route = app.model.protection
            let car = Board(name: "Car", color: "#883399", emoji: "🚘")
            let boards = [Board(name: "Other"), car, Board(name: "Last")]
            for board in boards { try await app.library.save(board) }
            header.boards = boards
            let source = ClipSource(name: "Test", bundleID: nil)
            let sample = ClipContent(kind: .text, text: "Sample note")
            let note = try await app.library.add(sample, source: source, board: car.id)
            try await app.library.favorite([note.id], in: car.id, value: true)
            try await app.library.rename(note.id, title: "Test")
            header.switchBoard(boards[0].id)
            route.confirm(car)
            try await wait { route.opened }
            let tab = try XCTUnwrap(header.privateTab(car.id))
            XCTAssertEqual(user.requests, 1)
            if locked { route.lock(car.id) }
            user.cancel = true
            route.unprotect(tab)
            try await wait { !route.busy }
            XCTAssertEqual(user.requests, 2)
            XCTAssertTrue(route.entries.isEmpty)
            XCTAssertEqual(header.privateTab(car.id), tab)
            let before = try await app.library.stats()
            XCTAssertEqual(before.count, 0)
            user.cancel = false
            if !locked {
                header.switchBoard(car.id)
                try await wait { route.opened }
                XCTAssertEqual(user.requests, 2)
            }
            route.unprotect(tab)
            try await wait { !route.busy }
            XCTAssertEqual(user.requests, 3)
            XCTAssertNil(header.privateTab(car.id))
            XCTAssertEqual(header.selectedTab, car.id)
            XCTAssertFalse(route.active)
            XCTAssertNil(route.deadlines[car.id])
            XCTAssertTrue(user.store().tabs.isEmpty)
            let directory = await app.library.databaseURL.deletingLastPathComponent()
            let db = try ClipLibrary(directory: directory)
            let again = try await db.boards()
            let cards = try await db.cards(.init(board: car.id), offset: 0, limit: 10)
            let recent = try await db.latest(limit: 10)
            XCTAssertEqual(again, boards)
            XCTAssertEqual(cards.count, 1)
            XCTAssertEqual(cards.first?.source, source)
            XCTAssertEqual(cards.first?.title, "Test")
            XCTAssertEqual(cards.first?.starredIn, [car.id])
            XCTAssertTrue(recent.isEmpty)
            let value = try await db.content(XCTUnwrap(cards.first).id)
            XCTAssertEqual(value, sample)
            try await wait { app.model.cards.count == 1 }
            route.unprotect(tab)
            XCTAssertFalse(route.busy)
            XCTAssertEqual(user.requests, 3)
        }
    }

    func testUnprotectFailureRollsBackOnlyNewRowsAndKeepsPriorPins() async throws {
        let user = Identity()
        let library = try ClipLibrary(directory: user.directory)
        let a = Board(name: "Existing")
        let b = Board(name: "Restore")
        try await library.save(a)
        let value = ClipContent(kind: .text, text: "shared")
        let original = try await library.add(value, source: nil, board: a.id)
        let fresh = VaultEntry(content: .init(kind: .text, text: "only here"))
        let shared = VaultEntry(content: value)
        var saved = VaultBoard(id: b.id, name: b.name, entries: [fresh, shared], tab: VaultTab(board: b))
        let receipt = try await library.restoreBoard(saved, position: 0)
        let restored = try await library.stats().count
        XCTAssertEqual(restored, 2)
        try await library.undoRestoration(receipt)
        let remaining = try await library.boards()
        let after = try await library.card(original.id)
        let total = try await library.stats().count
        XCTAssertEqual(total, 1)
        XCTAssertEqual(remaining, [a])
        XCTAssertEqual(after, original)
        saved.entries = [.init(content: value, title: "conflicting title"), fresh]
        do { _ = try await library.restoreBoard(saved, position: 0); XCTFail("Missing conflict") } catch { }
        let failed = try await library.stats().count
        XCTAssertEqual(failed, 1)
        saved.entries = [shared, shared, fresh]
        _ = try await library.restoreBoard(saved, position: 0)
        let retried = try await library.stats().count
        let merged = try await library.card(original.id)
        XCTAssertEqual(retried, 2)
        XCTAssertEqual(merged.boards, [a.id, b.id])
    }

    func testReimportingAnOldArchiveDoesNotHideTheProtectedTab() async throws {
        let user = Identity()
        let app = try testSession(user)
        defer { app.stop() }
        let board = Board(name: "Saved")
        try await app.library.save(board)
        app.model.header.boards = [board]
        let url = user.directory.appendingPathComponent("prior.capyko")
        try FileManager.default.createDirectory(at: user.directory, withIntermediateDirectories: true)
        try await app.library.exportArchive(to: url)
        app.model.protection.confirm(board)
        try await wait { app.model.protection.opened }
        app.model.header.switchBoard(nil)
        _ = try await app.restoreArchive(url)
        _ = try await app.restoreArchive(url)
        let boards = try await app.library.boards()
        XCTAssertEqual(boards.count, 1)
        XCTAssertNotEqual(boards[0].id, board.id)
        XCTAssertNotNil(app.model.header.privateTab(board.id))
        XCTAssertEqual(app.vault.tabs.count, 1)
    }

    func testDeviceEnvelopeCannotOpenWithoutMacOwnerPresence() throws {
        guard SecureEnclave.isAvailable else { throw XCTSkip("No Secure Enclave") }
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }
        let key = SymmetricKey(size: .bits256)
        let account = UUID()
        let box = try VaultDeviceEnvelope(account: account, key: key, context: context)
        let data = try PropertyListEncoder().encode(box)
        XCTAssertNil(data.range(of: key.withUnsafeBytes { Data($0) }))
        let restored = try PropertyListDecoder().decode(VaultDeviceEnvelope.self, from: data)
        XCTAssertThrowsError(try restored.open(account: account, context: context))
    }

    func testProtectedCardActionsAreScopedAndPersistWithoutHistory() async throws {
        let user = Identity()
        let app = try testSession(user)
        defer { app.stop() }
        try await app.vault.unlock()
        let a = try app.vault.createBoard(name: "Travel")
        let b = try app.vault.createBoard(name: "Home")
        let untouched = try app.vault.add(.init(kind: .text, text: "Other"), to: b)
        app.vault.lock()
        app.model.header.switchBoard(a)
        let route = app.model.protection
        try await wait { route.opened }
        route.beginEditor(.text)
        route.draft = "Test"
        route.saveEditor()
        let entry = try XCTUnwrap(route.selected)
        route.favorite(entry)
        route.beginEditor(.title(entry))
        route.draft = "Title"
        route.saveEditor()
        XCTAssertEqual(route.cards.first?.title, "Title")
        XCTAssertTrue(route.cards.first?.starredIn.contains(a) == true)
        route.requestDelete(entry)
        app.model.confirmation = nil
        route.confirmDelete(entry)
        XCTAssertEqual(route.cards.count, 1)
        route.beginEditor(.text)
        route.draft = "Do not retain this draft"
        route.lock(a)
        XCTAssertNil(route.editor)
        XCTAssertEqual(route.draft, "")
        XCTAssertTrue(route.cards.isEmpty)
        app.model.header.switchBoard(a)
        try await wait { route.opened }
        XCTAssertEqual(route.cards.first?.title, "Title")
        XCTAssertEqual(route.entries.first?.starred, true)
        route.requestDelete(entry)
        route.confirmDelete(entry)
        XCTAssertTrue(route.cards.isEmpty)
        XCTAssertNil(route.selected)
        route.leave()
        let saved = user.store()
        try await saved.unlock()
        XCTAssertTrue(saved.boards.first { $0.id == a }?.entries.isEmpty == true)
        XCTAssertEqual(saved.boards.first { $0.id == b }?.entries.first?.id, untouched)
        let count = try await app.library.stats().count
        XCTAssertEqual(count, 0)
    }

    func testPrivateMediaSkipsLinkRequestsAndTheSharedImageCache() async throws {
        let image = ImageRenderer(content: Color.orange.frame(width: 80, height: 40))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let card = Card(kind: .image, excerpt: "")
        let key = CardArtwork.Key(card: card, pixels: 64, fetchLinks: false)
        let secure = await CardArtwork.resolve(key, protected: true) { ClipContent(kind: .image, png: png) }
        XCTAssertNotNil(secure?.image)
        let regular = await CardArtwork.resolve(key) { throw VaultError.locked }
        XCTAssertNil(regular)
        for kind in [ClipType.link, .files] {
            let key = CardArtwork.Key(card: Card(kind: kind, excerpt: ""), pixels: 64, fetchLinks: true)
            let art = await CardArtwork.resolve(key, protected: true) {
                XCTFail("No private URLs or paths may be requested")
                throw VaultError.locked
            }
            XCTAssertNil(art)
        }
    }
}
