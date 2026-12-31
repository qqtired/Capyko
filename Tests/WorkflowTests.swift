import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Capyko

@MainActor
final class WorkflowTests: XCTestCase {
    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(18))
        }
        XCTFail("Timed out waiting for the model", file: file, line: line)
    }

    private func press(_ model: ShelfModel, _ code: Int, flags: NSEvent.ModifierFlags = [], text: String = "") throws -> Bool {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                   timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: text, charactersIgnoringModifiers: text,
                                                   isARepeat: false, keyCode: UInt16(code)))
        return model.key(event, preview: false, hidePreview: {})
    }

    func testCopyBeforeNextTimerThenSelectAndCopyAgain() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = try Session(demo: true, testingBoard: board)
        session.start(offline: true)
        defer { session.stop() }
        let first = try await session.library.add(ClipContent(kind: .text, text: "first"), source: nil)
        board.clearContents()
        board.setString("newly copied", forType: .string)
        await session.flushCapture()
        let model = session.model
        model.open()
        try await waitFor { !model.loading && model.cards.count == 2 }
        XCTAssertEqual(model.primary?.excerpt, "newly copied")
        XCTAssertTrue(try press(model, kVK_RightArrow))
        XCTAssertEqual(model.primary?.id, first.id)
        session.options.keepOpen = true
        session.options.directPaste = true
        XCTAssertTrue(try press(model, kVK_ANSI_C, flags: .command))
        await session.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), "first")
        XCTAssertTrue(model.isPresented, "Copy should respect keep-open even with direct paste enabled")
        await session.flushCapture()
        let count = try await session.library.stats().count
        XCTAssertEqual(count, 2)
        XCTAssertTrue(try press(model, kVK_ANSI_C, flags: .control))
        await session.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), "first")
        model.close()
    }

    func testChangeDuringLoadDoesNotOverwriteFreshClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = try Session(demo: true, testingBoard: board)
        defer { session.stop() }
        let original = try await session.library.add(ClipContent(kind: .text, text: "A"), source: nil)
        session.copy([original], plain: false, paste: false)
        board.clearContents()
        board.setString("B", forType: .string)
        await session.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), "B")
    }

    func testPrivateAppToForegroundTransitionAndResume() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = try Session(demo: true, testingBoard: board)
        session.start(offline: true)
        defer { session.stop() }
        let monitor = session.transfer
        monitor.excluded = ["test.hidden"]
        let excluded = ClipSource(name: "Private", bundleID: "test.hidden")
        let publicApp = ClipSource(name: "Public", bundleID: "test.public")
        monitor.activated(excluded)
        func put(_ value: String) {
            board.clearContents()
            board.setString(value, forType: .string)
        }
        put("private")
        monitor.activated(publicApp)
        monitor.captureOnce()
        await session.flushCapture()
        let empty = try await session.library.stats().count
        XCTAssertEqual(empty, 0)
        monitor.paused = true
        put("paused")
        monitor.paused = false
        await session.flushCapture()
        monitor.skipNext()
        put("skipped")
        await session.flushCapture()
        put("public")
        await session.flushCapture()
        let rows = try await session.library.latest(limit: 5)
        XCTAssertEqual(rows.map(\.excerpt), ["public"])
    }

    func testImmediateSearchReturnCommitsOnlyTheCurrentResult() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = try Session(demo: true, testingBoard: board)
        session.start(offline: true)
        defer { session.stop() }
        let library = session.library, model = session.model
        try await library.add(ClipContent(kind: .text, text: "капибара"), source: nil)
        try await library.add(ClipContent(kind: .text, text: "выдра"), source: nil)
        model.open()
        try await waitFor { !model.loading }
        model.header.search("капиб")
        XCTAssertTrue(model.loading)
        XCTAssertTrue(try press(model, kVK_Return))
        model.header.type("выдра")
        try await waitFor { !model.loading }
        XCTAssertNil(session.copyTask)
        XCTAssertTrue(model.isPresented)
        model.header.type("нетсовпадений")
        XCTAssertTrue(try press(model, kVK_Return))
        try await waitFor { !model.loading }
        XCTAssertNil(session.copyTask)
        XCTAssertTrue(model.isPresented)
        model.header.type("КАПИБ")
        XCTAssertTrue(try press(model, kVK_ANSI_KeypadEnter, flags: .option))
        try await waitFor { session.copyTask != nil }
        await session.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), "капибара")
        XCTAssertFalse(model.isPresented)
    }

    func testSelectionBeyondFirstPageAndHistoryReturn() async throws {
        let library = try ClipLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let board = Board(name: "Pinned")
        try await library.save(board)
        let oldest = try await library.add(ClipContent(kind: .text, text: "микроскоп"), source: nil, board: board.id)
        for i in 0..<125 { try await library.add(ClipContent(kind: .text, text: "photo \(i)"), source: nil) }
        let model = ShelfModel(library: library)
        model.open()
        try await waitFor { !model.loading }
        XCTAssertEqual(model.cards.count, 100)
        XCTAssertTrue(try press(model, kVK_ANSI_A, flags: .command))
        try await waitFor { model.selected.count == 126 }
        model.switchTab(1)
        model.header.search("МИКР")
        try await waitFor { !model.loading && model.cards.count == 1 }
        XCTAssertFalse(try press(model, kVK_ANSI_C, flags: .command), "Search owns native copy")
        model.header.blur()
        XCTAssertTrue(try press(model, kVK_ANSI_G, flags: .command))
        try await waitFor { !model.loading && model.primary?.id == oldest.id }
        XCTAssertEqual(model.query, ClipQuery())
        XCTAssertTrue(model.hasReturn)
        XCTAssertTrue(try press(model, kVK_ANSI_LeftBracket, flags: .command))
        try await waitFor { !model.loading }
        XCTAssertEqual(model.query.search, "МИКР")
        XCTAssertEqual(model.query.board, board.id)
        XCTAssertEqual(model.primary?.id, oldest.id)
        model.close()
        model.open()
        try await waitFor { !model.loading }
        XCTAssertEqual(model.query, ClipQuery(board: board.id))
        model.close()
    }

    func testSelectAllUpdatesTheOpenPreview() async throws {
        let session = try Session(demo: true)
        session.start(offline: true)
        let model = session.model
        defer { session.closePreview(); model.close(); session.stop() }
        let oldest = try await session.library.add(.init(kind: .text, text: "Older"), source: nil)
        for i in 0..<125 { try await session.library.add(.init(kind: .text, text: "Newer \(i)"), source: nil) }
        model.open()
        try await waitFor { !model.loading }
        session.action(.preview)
        await session.previewTask?.value
        XCTAssertNotNil(session.preview)
        XCTAssertEqual(session.previewID, model.cards.first?.id)
        let previousScroll = model.scrollRequest
        XCTAssertTrue(try press(model, kVK_ANSI_A, flags: .command))
        try await waitFor { model.selected.count == 126 }
        await session.previewTask?.value
        XCTAssertGreaterThan(model.scrollRequest, previousScroll)
        XCTAssertEqual(model.primary?.id, oldest.id)
        XCTAssertEqual(session.previewID, oldest.id)
    }

    func testHistoryReturnKeepsTheSelectionAcrossPagesAndDropsDeletedCards() async throws {
        let library = try ClipLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for i in 0..<126 { try await library.add(.init(kind: .text, text: "match \(i)"), source: nil) }
        let model = ShelfModel(library: library)
        defer { model.close() }
        model.open()
        model.header.search("match")
        model.header.blur()
        try await waitFor { !model.loading && model.cards.count == 100 }
        model.reached(try XCTUnwrap(model.cards.last))
        try await waitFor { model.cards.count == 126 }
        let oldest = try XCTUnwrap(model.cards.last)
        let newest = try XCTUnwrap(model.cards.first)
        model.focus(oldest)
        model.click(newest, modifiers: .command, count: 1, singleClick: false)
        let saved = model.selection
        XCTAssertEqual(saved.ids, [oldest.id, newest.id])
        XCTAssertTrue(try press(model, kVK_ANSI_G, flags: .command))
        try await waitFor { !model.loading }
        XCTAssertEqual(model.selection.ids, [newest.id])
        try await library.add(.init(kind: .text, text: "new match"), source: nil)
        XCTAssertTrue(try press(model, kVK_ANSI_LeftBracket, flags: .command))
        try await waitFor { !model.loading }
        XCTAssertEqual(model.selection, saved)

        model.showInHistory()
        try await waitFor { !model.loading }
        try await library.delete([newest.id])
        model.goBack()
        try await waitFor { !model.loading }
        XCTAssertEqual(model.selection.ids, [oldest.id])
        XCTAssertEqual(model.primary?.id, oldest.id)

        let nextOldest = try XCTUnwrap(model.cards.dropLast().last)
        model.click(nextOldest, modifiers: .command, count: 1, singleClick: false)
        model.showInHistory()
        try await waitFor { !model.loading }
        try await library.delete([oldest.id])
        model.goBack()
        try await waitFor { !model.loading }
        XCTAssertEqual(model.selection.ids, [nextOldest.id])
        XCTAssertEqual(model.primary?.id, nextOldest.id)
    }

    func testRecapturedUndoStillKnowsOriginalBoard() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = try ClipLibrary(directory: dir)
        let board = Board(name: "board")
        let value = ClipContent(kind: .text, text: "x")
        try await library.save(board)
        let first = try await library.add(value, source: nil, board: board.id)
        try await library.favorite([first.id], in: board.id, value: true)
        try await library.file([first.id], in: board.id, value: false)
        try await library.delete([first.id])
        let second = try await library.add(value, source: nil)
        _ = try await library.undoDelete()
        _ = try await library.undoDelete()
        let reopened = try ClipLibrary(directory: dir)
        let card = try await reopened.card(second.id)
        XCTAssertEqual(card.boards, [board.id])
        XCTAssertTrue(card.isFavorite(in: board.id))
    }

    func testCleanupDoesNotActOnStaleConfirmation() async throws {
        let db = try ClipLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try await db.add(ClipContent(kind: .text, text: "a"), source: nil)
        let seen = try await db.historyUsage()
        try await db.add(ClipContent(kind: .text, text: "b"), source: nil)
        do {
            _ = try await db.clearConfirmed(.text, changeNumber: seen.changeNumber)
            XCTFail("Stale snapshot confirmed")
        } catch HistoryConflict.changed {}
        let fresh = try await db.historyUsage()
        XCTAssertEqual(fresh.clearable.count, 2)
        let removed = try await db.clearConfirmed(.text, changeNumber: fresh.changeNumber)
        XCTAssertEqual(removed, 2)
    }
}

extension WorkflowTests {
    func testNativeTextViewRoundTripAndPlainFallback() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = try Session(demo: true, testingBoard: board)
        session.start(offline: true)
        defer { session.stop() }
        let source = NSTextView()
        source.isRichText = true
        let sample = "Привет, Capyko 👋\nSecond line"
        source.textStorage?.setAttributedString(NSAttributedString(string: sample, attributes: [
            .font: NSFont.boldSystemFont(ofSize: 17),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]))
        source.selectAll(nil)
        board.clearContents()
        XCTAssertTrue(source.writeSelection(to: board, types: source.writablePasteboardTypes))
        await session.flushCapture()
        let values = try await session.library.latest(limit: 1)
        let saved = try XCTUnwrap(values.first)
        let content = try await session.library.content(saved.id)
        XCTAssertNotNil(content.rtf)
        XCTAssertEqual(content.text, sample)
        session.copy([saved], plain: false, paste: false)
        await session.copyTask?.value
        let target = NSTextView()
        target.isRichText = true
        XCTAssertTrue(target.readSelection(from: board, type: .rtf))
        XCTAssertEqual(target.string, sample)
        let font = try XCTUnwrap(target.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
        session.copy([saved], plain: true, paste: false)
        await session.copyTask?.value
        XCTAssertNil(board.data(forType: .rtf))
        let plain = NSTextView()
        XCTAssertTrue(plain.readSelection(from: board, type: .string))
        XCTAssertEqual(plain.string, sample)
    }

    func testShortcutStateAndLocalSettingsSurviveRestart() async throws {
        let name = "test.\(UUID().uuidString)"
        let first = Options(store: try XCTUnwrap(UserDefaults(suiteName: name)))
        let original = AppLanguage.current
        defer { AppLanguage.current = original }
        first.language = .ru
        XCTAssertEqual(ClipType.text.label, "Текст")
        first.language = .en
        XCTAssertEqual(ClipType.text.label, "Text")
        first.shelfHeight = 246
        first.expiry = .month
        first.hideDuringScreenSharing = true
        first.ignoredTypes = [.image, .files]
        first.excluded = ["test.private"]
        first.paused = true
        first.controlKeys = true
        first.showTime = false
        let second = Options(store: try XCTUnwrap(UserDefaults(suiteName: name)))
        XCTAssertEqual(second.language, .en)
        XCTAssertEqual(second.shelfHeight, 246)
        XCTAssertTrue(second.hideDuringScreenSharing)
        XCTAssertEqual(second.expiry, .month)
        XCTAssertEqual(second.ignoredTypes, [.image, .files])
        XCTAssertEqual(second.excluded, ["test.private"])
        XCTAssertTrue(second.paused)
        XCTAssertTrue(second.controlKeys)
        XCTAssertFalse(second.showTime)
    }

    func testRelocatingMissingFileKeepsBoardStarAndAllowsRetryAfterReopen() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: pasteboard)
        app.start(offline: true)
        defer { app.stop() }
        let folder = await app.library.databaseURL.deletingLastPathComponent()
        let actual = folder.appendingPathComponent("Реальный файл.txt")
        try Data("Test".utf8).write(to: actual)
        let board = Board(name: "Work")
        try await app.library.save(board)
        let missing = ClipContent(kind: .files, paths: [folder.appendingPathComponent("old.txt").path])
        let card = try await app.library.add(missing, source: nil, board: board.id)
        try await app.library.favorite([card.id], in: board.id, value: true)
        pasteboard.clearContents()
        pasteboard.setString("keep", forType: .string)
        app.copy([card], plain: false, paste: false)
        await app.copyTask?.value
        XCTAssertEqual(pasteboard.string(forType: .string), "keep")

        try await app.save(ClipContent(kind: .files, paths: [actual.path]), replacing: card, board: nil)
        let reopened = try ClipLibrary(directory: folder)
        let records = try await reopened.cards(ClipQuery(board: board.id, favoritesOnly: true), offset: 0, limit: 10)
        let count = try await reopened.stats().count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(records.map(\.id), [card.id])
        app.copy(records, plain: false, paste: false)
        await app.copyTask?.value
        let text = try XCTUnwrap(pasteboard.string(forType: .fileURL))
        XCTAssertEqual(URL(string: text)?.path, actual.path)
    }

    func testRichSelectionUsesDisplayOrderAndRetryKeepsTheClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: board)
        app.start(offline: true)
        defer { app.stop() }
        let first = try await app.library.add(ClipContent(kind: .text, text: "A"), source: nil)
        let second = try await app.library.add(ClipContent(kind: .text, text: "B"), source: nil)
        let missing = try await app.library.add(ClipContent(kind: .files, paths: ["/tmp/\(UUID())"]), source: nil)
        app.model.open()
        try await waitFor { !app.model.loading }
        app.options.keepOpen = true
        app.model.click(first, modifiers: [], count: 1, singleClick: false)
        app.model.click(second, modifiers: .command, count: 1, singleClick: false)
        app.action(.copy(plain: false))
        await app.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), "B\nA")
        let before = board.changeCount
        app.copy([first, missing], plain: false, paste: false)
        await app.copyTask?.value
        XCTAssertEqual(board.changeCount, before)
        XCTAssertTrue(app.model.isPresented)
        app.copy([first, missing], plain: true, paste: false)
        await app.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), "A")
        app.model.close()
    }
}

extension WorkflowTests {
    func testCopyStarFromBoardDeleteInHistoryAndCopyAgain() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: pasteboard)
        app.start(offline: true)
        defer { app.stop() }
        app.options.keepOpen = true
        let library = app.library, model = app.model
        let board = Board(name: "Важное")
        try await library.save(board)
        let card = try await library.add(ClipContent(kind: .text, text: "Practice"), source: nil, board: board.id)
        try await library.favorite([card.id], in: board.id, value: true)
        let normal = try await library.add(ClipContent(kind: .text, text: "Normal"), source: nil)
        model.open()
        try await waitFor { !model.loading && model.header.boards.count == 1 && model.primary?.id == normal.id }
        model.switchTab(1)
        try await waitFor { !model.loading && model.primary?.id == card.id }
        XCTAssertTrue(try press(model, kVK_ANSI_C, flags: .command))
        await app.copyTask?.value
        XCTAssertEqual(pasteboard.string(forType: .string), "Practice")
        model.switchTab(0)
        try await waitFor { !model.loading && model.cards.first?.id == card.id }
        XCTAssertEqual(model.primary?.starredIn, [board.id])
        XCTAssertFalse(try XCTUnwrap(model.primary).favorite)
        XCTAssertTrue(try press(model, kVK_Delete))
        try await waitFor { !model.loading && model.order == [normal.id] }
        model.switchTab(1)
        try await waitFor { !model.loading && model.primary?.id == card.id }
        let hidden = try XCTUnwrap(model.primary)
        XCTAssertTrue(hidden.isFavorite(in: board.id))
        XCTAssertTrue(hidden.boardOnly == true)
        XCTAssertTrue(try press(model, kVK_ANSI_G, flags: .command))
        XCTAssertEqual(model.query.board, board.id)
        app.options.promote = false
        model.click(hidden, modifiers: [], count: 2, singleClick: false)
        await app.copyTask?.value
        try await waitFor { !model.loading && model.primary?.boardOnly == nil && model.primary?.id == card.id }
        model.switchTab(0)
        try await waitFor { !model.loading && model.cards.count == 2 }
        XCTAssertEqual(model.primary?.starredIn, [board.id])
        model.switchTab(1)
        try await waitFor { !model.loading && model.primary?.id == card.id }
        XCTAssertTrue(try press(model, kVK_ForwardDelete))
        try await waitFor { !model.loading && model.cards.isEmpty }
        let after = try await library.cards(ClipQuery(), offset: 0, limit: 5)
        XCTAssertEqual(after.map(\.id), [card.id, normal.id])
        XCTAssertTrue(try press(model, kVK_ANSI_Z, flags: .command))
        try await waitFor { !model.loading && model.primary?.starredIn == [board.id] }
        model.close()
    }
}

extension WorkflowTests {
    func testPauseExpiryReplacementAndManualOverride() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: "capyko-pause-\(UUID())"))
        let now = Date()
        let a = Options(store: store)
        a.pauseRecording(for: 300, now: now)
        let b = Options(store: store)
        XCTAssertTrue(b.paused)
        XCTAssertEqual(try XCTUnwrap(b.pauseUntil).timeIntervalSince(now), 300, accuracy: 0.01)
        b.pauseRecording(for: 1800, now: now)
        b.resumeIfDue(at: now.addingTimeInterval(301))
        XCTAssertTrue(b.paused)
        b.resumeIfDue(at: now.addingTimeInterval(1800))
        XCTAssertFalse(b.paused)
        b.pauseRecording(for: 300, now: now.addingTimeInterval(-400))
        XCTAssertFalse(Options(store: store).paused)
        b.pauseRecording(for: 300)
        b.pauseRecording()
        b.resumeIfDue(at: now.addingTimeInterval(2000))
        let reopened = Options(store: store)
        XCTAssertTrue(reopened.paused)
        XCTAssertNil(reopened.pauseUntil)
        reopened.paused = false
        XCTAssertFalse(Options(store: store).paused)
    }
}

extension WorkflowTests {
    func testSpaceLimitPersistsOnlyAfterConfirmation() async throws {
        let app = try Session(demo: true)
        app.start(offline: true)
        defer { app.stop() }
        let db = app.library
        try await db.add(.init(kind: .text, text: "old"), source: nil)
        let stale = try await db.previewSizeLimit(4)
        try await db.add(.init(kind: .text, text: "next"), source: nil)
        do {
            try await app.applySizeLimit(stale)
            XCTFail("Accepted stale space estimate")
        } catch HistoryConflict.changed {}
        XCTAssertEqual(app.options.maxBytes, 0)
        let plan = try await db.previewSizeLimit(4)
        try await app.applySizeLimit(plan)
        XCTAssertEqual(app.options.maxBytes, 4)
        let latest = try await db.add(.init(kind: .text, text: "last"), source: nil)
        let count = try await app.enforceRetention()
        XCTAssertEqual(count, 1)
        let stored = try await db.latest(limit: 2)
        XCTAssertEqual(stored.map(\.id), [latest.id])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "limit-\(UUID())"))
        Options(store: defaults).maxBytes = 10_000_000_000
        XCTAssertEqual(Options(store: defaults).maxBytes, 10_000_000_000)
    }
}

extension WorkflowTests {
    func testTemplateCopyCancelRetryRichTextAndPrivateResult() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: pasteboard)
        let other = try Session(demo: true, testingBoard: pasteboard)
        app.start(offline: true)
        other.start(offline: true)
        defer { app.stop(); other.stop() }
        app.options.keepOpen = true
        let source = "Привет, {имя}! №{номер}. Спасибо, {имя}."
        let attributed = NSAttributedString(string: source, attributes: [.font: NSFont.boldSystemFont(ofSize: 16)])
        let style = try XCTUnwrap(attributed.rtf(from: NSRange(location: 0, length: attributed.length),
                                                  documentAttributes: [:]))
        let content = ClipContent(kind: .text, text: source, rtf: style, isTemplate: true)
        let model = app.model
        model.open()
        try await app.save(content, replacing: nil, board: nil)
        try await waitFor { !model.loading && model.primary?.isTemplate == true }
        let card = try XCTUnwrap(model.primary)
        let previous = pasteboard.changeCount
        model.click(card, modifiers: [], count: 2, singleClick: false)
        await app.copyTask?.value
        let first = try XCTUnwrap(app.templateDraft)
        XCTAssertEqual(first.template.fields, ["имя", "номер"])
        first.values = ["имя": "Ирина", "номер": "   "]
        first.submit()
        XCTAssertNotNil(first.failure)
        XCTAssertEqual(pasteboard.changeCount, previous)
        first.onCancel?()
        XCTAssertNil(app.templateDraft)
        XCTAssertNil(app.tool)
        XCTAssertEqual(pasteboard.changeCount, previous)
        XCTAssertTrue(try press(model, kVK_ANSI_C, flags: .command))
        await app.copyTask?.value
        let retry = try XCTUnwrap(app.templateDraft)
        XCTAssertTrue(retry.values.isEmpty)
        retry.values = ["имя": "Анна {номер}", "номер": "042"]
        retry.submit()
        XCTAssertNil(app.tool)
        let expected = "Привет, Анна {номер}! №042. Спасибо, Анна {номер}."
        XCTAssertEqual(pasteboard.string(forType: .string), expected)
        let rich = try XCTUnwrap(pasteboard.data(forType: .rtf))
        XCTAssertEqual(NSAttributedString(rtf: rich, documentAttributes: nil)?.string, expected)
        await app.flushCapture()
        await other.flushCapture()
        let untouched = try await app.library.content(card.id)
        let n = try await app.library.stats().count
        let m = try await other.library.stats().count
        XCTAssertEqual(untouched, content)
        XCTAssertEqual(n, 1)
        XCTAssertEqual(m, 0)
        let literal = try await app.library.add(.init(kind: .text, text: source), source: nil)
        XCTAssertEqual(literal.id, card.id)
        XCTAssertTrue(literal.isTemplate == true)
        let folder = await app.library.databaseURL.deletingLastPathComponent()
        let reopened = try ClipLibrary(directory: folder)
        let restored = try await reopened.card(card.id)
        XCTAssertTrue(restored.isTemplate == true)
        app.copy([restored], plain: true, paste: true)
        await app.copyTask?.value
        let direct = try XCTUnwrap(app.templateDraft)
        XCTAssertTrue(direct.paste)
        XCTAssertNil(direct.richText)
        direct.onCancel?()
        try await app.save(.init(kind: .text, text: source), replacing: restored, board: nil)
        let ordinary = try await app.library.card(card.id)
        XCTAssertNil(ordinary.isTemplate)
        app.copy([ordinary], plain: true, paste: false)
        await app.copyTask?.value
        XCTAssertNil(app.templateDraft)
        XCTAssertEqual(pasteboard.string(forType: .string), source)
    }

    func testEditorCanStartTemplateAndInsertAFieldInSelection() throws {
        let doc = InspectorDocument()
        let text = NSTextView()
        doc.attach(text)
        doc.startTemplate()
        let reply = try ReplyTemplate(text.string)
        XCTAssertEqual(reply.fields.count, 2)
        text.string = "Добрый день, клиент"
        text.setSelectedRange((text.string as NSString).range(of: "клиент"))
        doc.insertField()
        XCTAssertEqual(text.string, "Добрый день, {клиент}")
        XCTAssertEqual(try ReplyTemplate(text.string).render(["клиент": "Маша"]), "Добрый день, Маша")
        XCTAssertThrowsError(try ReplyTemplate("Обычный текст"))
        XCTAssertThrowsError(try StoredClip(.init(kind: .text, text: "Без полей", isTemplate: true)))
    }

    func testPauseDeadlineSkipsAllCopiesMadeDuringPause() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: pasteboard)
        app.start(offline: true)
        defer { app.stop() }
        app.options.pauseRecording(for: 300)
        pasteboard.clearContents()
        pasteboard.setString("skipped", forType: .string)
        app.options.resumeIfDue(at: Date().addingTimeInterval(301))
        await app.flushCapture()
        let n = try await app.library.stats().count
        XCTAssertEqual(n, 0)
        pasteboard.clearContents()
        pasteboard.setString("visible", forType: .string)
        await app.flushCapture()
        let saved = try await app.library.latest(limit: 10)
        XCTAssertEqual(saved.map(\.excerpt), ["visible"])
    }
}

extension WorkflowTests {
    func testImageMenuOmitsEditingActionsWithoutChangingOtherCardMenus() async throws {
        let app = try Session(demo: true)
        let original = AppLanguage.current
        defer { app.stop(); AppLanguage.current = original }
        app.start(offline: true)
        try await DemoLibrary.populate(app.library)
        let model = app.model
        model.open()
        try await waitFor { !model.loading }
        XCTAssertEqual(Set(model.cards.map(\.kind)), Set(ClipType.allCases))
        for language in [AppLanguage.ru, .en] {
            app.options.language = language
            for card in model.cards {
                model.focus(card)
                let menu = model.menu(for: card)
                let titles = menu.items.map(\.title)
                XCTAssertTrue(titles.contains(tr("Предпросмотр", "Preview")))
                XCTAssertEqual(titles.contains(tr("Изменить…", "Edit…")), card.kind != .image)
                XCTAssertEqual(titles.contains(tr("Переименовать", "Rename")), card.kind != .image)
                if card.kind == .image {
                    XCTAssertFalse(titles.contains(tr("Прочитать QR-код…", "Read QR code…")))
                    XCTAssertFalse(titles.contains(tr("Повернуть влево", "Rotate left")))
                    XCTAssertFalse(titles.contains(tr("Повернуть вправо", "Rotate right")))
                    XCTAssertTrue(titles.contains(tr("Добавить на доску", "Add to board")))
                    XCTAssertTrue(titles.contains(tr("Убрать из истории", "Remove from history")))
                    XCTAssertFalse(zip(menu.items, menu.items.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem })
                }
            }
        }
    }
}

extension WorkflowTests {
    func testFoldingIsPerBoardAndHiddenCardsCannotBeSelected() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = try ClipLibrary(directory: dir)
        let prefs = try XCTUnwrap(UserDefaults(suiteName: "favorites-\(UUID())"))
        let board = Board(name: "Design")
        try await db.save(board)
        let a = try await db.add(.init(kind: .text, text: "First star"), source: nil, board: board.id)
        let b = try await db.add(.init(kind: .text, text: "Second star"), source: nil, board: board.id)
        try await db.favorite([a.id, b.id], in: nil, value: true)
        try await db.favorite([b.id], in: board.id, value: true)
        let model = ShelfModel(library: db, preferences: prefs)
        model.open()
        try await waitFor { !model.loading && model.favoriteCount == 2 }
        model.toggleFavorites()
        try await waitFor { !model.loading }
        XCTAssertTrue(model.favoritesCollapsed)
        XCTAssertNil(model.primary)
        XCTAssertTrue(model.selected.isEmpty)
        for i in 0..<120 { try await db.add(.init(kind: .text, text: "item \(i)"), source: nil) }
        model.update()
        try await waitFor { !model.loading && model.cards.count == 100 }
        XCTAssertEqual(model.primary?.excerpt, "item 119")
        model.selectAll()
        try await waitFor { model.selected.count == 120 }
        XCTAssertFalse(model.selection.ids.contains(a.id))
        model.header.search("star")
        try await waitFor { !model.loading && model.cards.count == 2 }
        XCTAssertFalse(model.favoritesCollapsed)
        XCTAssertEqual(Set(model.order), [a.id, b.id])
        model.header.reset()
        try await waitFor { !model.loading && model.favoritesCollapsed }
        model.header.switchBoard(board.id)
        try await waitFor { !model.loading && model.favoriteCount == 1 }
        XCTAssertFalse(model.favoritesCollapsed)
        XCTAssertEqual(model.order, [b.id, a.id])
        model.toggleFavorites()
        try await waitFor { !model.loading && model.order == [a.id] }
        model.close()
        let reopened = ShelfModel(library: db, preferences: prefs)
        reopened.open()
        try await waitFor { !reopened.loading }
        XCTAssertTrue(reopened.favoritesCollapsed)
        XCTAssertEqual(reopened.favoriteCount, 2)
        reopened.toggleFavorites()
        try await waitFor { !reopened.loading && reopened.primary?.id == b.id }
        reopened.header.switchBoard(board.id)
        try await waitFor { !reopened.loading && reopened.favoritesCollapsed }
        XCTAssertEqual(reopened.order, [a.id])
        reopened.toggleFavorites()
        try await waitFor { !reopened.loading && reopened.order == [b.id, a.id] }
        let stored = try await db.card(b.id)
        XCTAssertTrue(stored.favorite)
        XCTAssertEqual(stored.starredIn, [board.id])
        reopened.close()
    }
}
