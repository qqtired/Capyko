import AppKit
import Carbon.HIToolbox
import Quartz
import SwiftUI
import XCTest
import CryptoKit
@testable import Capyko

/// AppKit renders only synthetic clips into offscreen windows. No accessibility
/// requests, screen capture, global input dispatch or general pasteboard.
@MainActor
final class WindowTests: XCTestCase {
    private func settle(_ root: NSView) async throws {
        for _ in 0..<6 {
            root.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func save(_ view: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] else { return }
        let destination = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let bytes = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try bytes.write(to: destination.appendingPathComponent("\(name).png"))
    }

    private func surfaces(_ view: NSView) -> [CardInput.Surface] {
        if let surface = view as? CardInput.Surface { return [surface] }
        return view.subviews.flatMap { surfaces($0) }
    }

    func testPanelIntegration() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = try Session(demo: true, testingBoard: board)
        let originalLanguage = AppLanguage.current
        session.options.language = .ru
        defer { AppLanguage.current = originalLanguage }
        defer { session.stop() }
        session.start(offline: true)
        session.options.keepOpen = true
        try await DemoLibrary.populate(session.library)
        let shelf = session.panel
        let model = session.model
        let view = try XCTUnwrap(shelf.contentView)
        shelf.setFrame(CGRect(x: 0, y: 0, width: 1390, height: 302), display: false)
        shelf.appearance = .init(named: .darkAqua)
        model.open()
        try await settle(view)
        XCTAssertEqual(model.cards.count, 8)
        XCTAssertEqual(model.header.boards.count, 2)
        try save(view, name: "shelf-dark")
        let inputs = surfaces(view).sorted { $0.convert($0.bounds, to: view).minX < $1.convert($1.bounds, to: view).minX }
        XCTAssertGreaterThanOrEqual(inputs.count, 5)
        let card = try XCTUnwrap(inputs.dropFirst(2).first)
        let box = card.convert(card.bounds, to: view)
        XCTAssertEqual(box.width, 196, accuracy: 1)
        XCTAssertEqual(box.height, 196, accuracy: 1)
        let point = CGPoint(x: box.midX, y: box.midY)
        let hit = try XCTUnwrap(view.hitTest(point))
        XCTAssertTrue(hit === card, "Card body hit \(type(of: hit))")
        func click(_ count: Int, flags: NSEvent.ModifierFlags = []) throws {
            for type: NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                    modifierFlags: flags, timestamp: 0, windowNumber: shelf.windowNumber, context: nil,
                    eventNumber: 1, clickCount: count, pressure: 0))
                if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
            }
        }
        let expected = card.input.card
        try click(1)
        XCTAssertEqual(model.primary?.id, expected.id)
        XCTAssertNil(board.string(forType: .string))
        try click(2)
        await session.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), expected.excerpt)
        try await settle(view)
        model.header.search("design")
        try await settle(view)
        XCTAssertEqual(model.cards.first?.kind, .link)
        try save(view, name: "shelf-search")
        model.header.reset()
        session.options.shelfHeight = 266
        shelf.appearance = .init(named: .aqua)
        shelf.setFrame(CGRect(x: 0, y: 0, width: 1100, height: 266), display: false)
        try await settle(view)
        XCTAssertEqual(try XCTUnwrap(surfaces(view).first).bounds.size.width, 164, accuracy: 1)
        try save(view, name: "shelf-light")
        model.masked = true
        try await settle(view)
        XCTAssertTrue(surfaces(view).isEmpty)
        try save(view, name: "shelf-mask")
        model.close()
    }
}

extension WindowTests {
    private func render<Content: View>(_ root: Content, size: CGSize, dark: Bool, name: String) async throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light))
        window.contentView = host
        try await settle(host)
        XCTAssertEqual(host.frame.size.width, size.width, accuracy: 1)
        try save(host, name: name)
        window.close()
    }

    func testSettingsAndOtherWindowsInBothLanguages() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        app.options.language = .ru
        defer { AppLanguage.current = old }
        try await DemoLibrary.populate(app.library)
        for i in 0..<75 {
            try await app.library.add(ClipContent(kind: .text, text: "entry \(i)" + String(repeating: "sample ", count: 80 + i)), source: nil)
            if i.isMultiple(of: 4) {
                try await app.library.add(ClipContent(kind: .link, text: "https://example.org/page/\(i)"), source: nil)
            }
        }
        let fullSet = ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] != nil
        for (language, dark) in [(AppLanguage.ru, false), (.en, true), (.ru, true)] {
            if !fullSet && language == .ru && dark { continue }
            app.options.language = language
            let name = language.rawValue + ((language == .ru && dark) ? "-dark-" : "-")
            let pages: [PreferencesPage] = ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] == nil
                ? [.history, .about] : PreferencesPage.allCases
            for page in pages {
                let preferences = PreferencesView(options: app.options, center: app.shortcuts, library: app.library, imageText: app.imageText,
                    revision: 0, onClear: { _,_ in XCTFail("Unexpected clear"); return 0 },
                    onSizeLimit: { _ in XCTFail("Unexpected size change") },
                    onImport: {}, onExport: {}, onWelcome: {}, page: .constant(page))
                try await render(preferences, size: dark ? CGSize(width: 940, height: 690) : CGSize(width: 850, height: 650),
                                 dark: dark, name: name + page.rawValue)
            }
            let welcome = Welcome(options: app.options, center: app.shortcuts, done: {})
            try await render(welcome, size: .init(width: 568, height: 436), dark: dark, name: name + "welcome")
            let editor = ClipEditor(content: .init(kind: .text, text: tr("Макет для печати\n\nПроверить поля и цвета перед отправкой в типографию.", "Preparing for print\n\nCheck the margins and colors before sending the file.")), onSave: { _ in }, onCancel: {})
            try await render(editor, size: .init(width: 640, height: 480), dark: dark, name: name + "edit")
            let paths = ["/missing/Design/Project notes.txt", "/missing/Design/Project brief.pdf"]
            let fileEditor = ClipEditor(content: .init(kind: .files, paths: paths), onSave: { _ in }, onCancel: {})
            try await render(fileEditor, size: .init(width: 640, height: 480), dark: dark, name: name + "files")
            let selection = [ClipContent(kind: .text, text: tr("Кофе в зёрнах", "Coffee beans")),
                             ClipContent(kind: .text, text: tr("Овсяное молоко", "Oat milk")),
                             ClipContent(kind: .text, text: tr("Апельсиновый сок", "Orange juice"))]
            let merged = CombineClipsView(contents: selection, onCopy: { _ in }, onCancel: {})
            try await render(merged, size: .init(width: 700, height: 500), dark: dark, name: name + "combine")
        }
    }
}

extension WindowTests {
    func testKeyboardRevealsSelectionPastViewport() async throws {
        let session = try Session(demo: true)
        let model = session.model
        let view = try XCTUnwrap(session.panel.contentView)
        for i in 0..<42 { try await session.library.add(ClipContent(kind: .text, text: "line \(i)"), source: nil) }
        session.panel.setFrame(.init(x: 0, y: 0, width: 890, height: 302), display: false)
        model.open()
        try await settle(view)
        for _ in 0..<12 {
            model.move(1, extend: false)
            try await Task.sleep(for: .milliseconds(22))
        }
        try await settle(view)
        let active = try XCTUnwrap(surfaces(view).first(where: { $0.input.card.id == model.selection.primary }))
        let visible = active.convert(active.bounds, to: view)
        XCTAssertGreaterThan(visible.midX, 0)
        XCTAssertLessThan(visible.midX, view.bounds.maxX)
        XCTAssertEqual(active.input.card.excerpt, "line 29")
        model.close()
    }
}

extension WindowTests {
    func testPreviewFollowsArrowsAndClicksAcrossTheViewport() async throws {
        let session = try Session(demo: true)
        session.start(offline: true)
        defer { session.stop() }
        let shelf = session.panel, model = session.model
        let root = try XCTUnwrap(shelf.contentView)
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let width = min(screen.width - 20, 1160)
        shelf.setFrame(.init(x: screen.midX - width / 2, y: screen.minY + 10,
                             width: width, height: 302), display: false)
        for index in 0..<22 {
            try await session.library.add(.init(kind: .text, text: "item \(index)"), source: nil)
        }
        model.open()
        try await settle(root)
        session.action(.preview)
        XCTAssertNotNil(session.previewID)
        session.action(.preview)
        XCTAssertNil(session.previewID)
        session.action(.preview)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: shelf.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Escape)))
        XCTAssertTrue(session.handle(escape))
        XCTAssertNil(session.previewID)
        XCTAssertTrue(model.isPresented)
        session.action(.preview)
        defer { session.closePreview(); model.close() }
        for delta in [0, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1] {
            if delta != 0 { model.move(delta, extend: false) }
            await session.previewTask?.value
            try await settle(root)
            let face = try XCTUnwrap(surfaces(root).first { $0.input.card.id == model.selection.primary })
            let midX = shelf.convertToScreen(face.convert(face.bounds, to: nil)).midX
            let preview = try XCTUnwrap(session.preview)
            let half = preview.frame.width / 2
            let target = min(max(screen.minX + 10 + half, midX), screen.maxX - 10 - half)
            XCTAssertEqual(preview.frame.midX, target, accuracy: 1)
            XCTAssertEqual(session.previewID, model.selection.primary)
        }
        let card = try XCTUnwrap(model.primary)
        model.move(1, extend: false)
        model.click(card, modifiers: [], count: 1, singleClick: false)
        await session.previewTask?.value
        try await settle(root)
        XCTAssertEqual(session.previewID, card.id)
        XCTAssertEqual(model.primaryPosition?.id, card.id)
    }

    func testAppearanceKeepsTheShelfVisibleAndRestoresPreviousLayout() async throws {
        let app = try Session(demo: true)
        app.options.reduceMotion = true
        app.options.shelfHeight = 266
        app.start(offline: true)
        defer { app.stop() }
        let window = UtilityWindow("Settings", content: EmptyView(), size: .init(width: 940, height: 718),
                                   options: app.options, resizable: true)
        app.settings = window
        defer { window.close() }
        let original = window.frame
        app.settingsPage = .appearance
        XCTAssertTrue(app.model.isPresented)
        XCTAssertFalse(window.frame.intersects(app.panel.frame))
        XCTAssertEqual(app.panel.frame.height, 266)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        XCTAssertFalse(app.handle(click))
        XCTAssertTrue(app.model.isPresented)
        app.options.shelfHeight = 0
        app.options.appearance = .dark
        XCTAssertEqual(app.panel.frame.height, 302)
        XCTAssertFalse(window.frame.intersects(app.panel.frame))
        XCTAssertEqual(app.panel.appearance?.name, .darkAqua)
        app.settingsPage = .history
        XCTAssertFalse(app.model.isPresented)
        XCTAssertEqual(window.frame, original)
        app.model.open()
        app.settingsPage = .appearance
        app.settingsPage = .general
        XCTAssertTrue(app.model.isPresented)
        app.model.close()
        for visible in [CGRect(x: 0, y: 0, width: 1280, height: 700),
                        CGRect(x: -1728, y: 42, width: 1728, height: 1042)] {
            for height: CGFloat in [202, 266, 302, 510] {
                let panel = FloatingShelf.placement(visible: visible, height: height)
                let frame = AppearanceLayout.frame(original, above: panel, in: visible)
                XCTAssertTrue(visible.contains(frame))
                XCTAssertGreaterThanOrEqual(frame.minY, panel.maxY + 12)
            }
        }
    }

    func testPracticeShelfSpaceArrowSearchAndExitUseSyntheticContent() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = try Session(demo: true, testingBoard: board)
        let language = AppLanguage.current
        defer { session.stop(); AppLanguage.current = language }
        session.options.language = .ru
        session.start(offline: true)
        let model = session.model
        let root = try XCTUnwrap(session.panel.contentView)
        session.panel.setFrame(.init(x: 0, y: 0, width: 1340, height: 302), display: false)
        let before = board.changeCount
        try await DemoLibrary.populateTour(session.library)
        model.lesson = .space
        var done = false
        model.finishLesson = { done = true }
        model.open()
        try await settle(root)
        try save(root, name: "tour-space")
        let initial = try XCTUnwrap(model.primary)
        func press(_ key: Int) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: session.panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key)))
            XCTAssertTrue(model.key(event, preview: session.preview != nil) { session.closePreview() })
        }
        try press(kVK_Space)
        await session.previewTask?.value
        XCTAssertEqual(model.lesson, .browse)
        XCTAssertEqual(session.previewID, initial.id)
        try press(kVK_RightArrow)
        await session.previewTask?.value
        XCTAssertNotEqual(session.previewID, initial.id)
        try press(kVK_Space)
        XCTAssertEqual(model.lesson, .search)
        XCTAssertNil(session.preview)
        for text in ["изображение", "Капибара", ".png"] {
            model.header.reset()
            model.header.search(text)
            model.header.dismissSuggestions()
            try await settle(root)
            XCTAssertEqual(model.cards.first?.kind, .image)
        }
        try save(root, name: "tour-search")
        try press(kVK_Escape)
        XCTAssertTrue(done)
        XCTAssertEqual(board.changeCount, before)
        model.close()
    }
}

extension WindowTests {
    func testAnimatedTourRunsPausesReplaysAndLeavesClipboardAlone() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: board)
        let oldLanguage = AppLanguage.current
        defer { app.stop(); AppLanguage.current = oldLanguage }
        let model = app.model, player = model.playback
        let before = board.changeCount
        app.options.language = .ru
        app.options.appearance = .dark
        app.options.shelfHeight = 266
        app.start(offline: true)
        let root = try XCTUnwrap(app.panel.contentView)
        app.panel.setFrame(.init(x: 0, y: 0, width: 1340, height: 266), display: false)
        try await DemoLibrary.populateTour(app.library)
        model.lesson = .space
        var exits = 0
        model.finishLesson = { exits += 1 }
        model.open()
        try await settle(root)
        let snapshots = ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] != nil
        player.start(app, speed: snapshots ? 3 : 8)
        player.togglePause()
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(player.cue, .enter)
        player.togglePause()
        var seen = Set<TourPlayback.Cue>()
        var previewed = Set<UUID>()
        var matches: [String] = []
        let deadline = Date().addingTimeInterval(snapshots ? 30 : 12)
        while exits == 0, Date() < deadline {
            root.layoutSubtreeIfNeeded()
            if let id = app.previewID { previewed.insert(id) }
            let cue = player.cue
            let ready = cue.example.isEmpty || player.found
            if ready, seen.insert(cue).inserted {
                if !cue.example.isEmpty {
                    matches.append(model.query.search)
                    XCTAssertFalse(model.cards.isEmpty)
                }
                if snapshots && cue != .enter {
                    player.togglePause()
                    try await Task.sleep(for: .milliseconds(460))
                    try await settle(root)
                    try save(root, name: "auto-\(cue)")
                    player.togglePause()
                }
            }
            try await Task.sleep(for: .milliseconds(12))
        }
        XCTAssertEqual(exits, 1)
        XCTAssertEqual(seen, Set(TourPlayback.Cue.allCases))
        XCTAssertGreaterThanOrEqual(previewed.count, 3)
        XCTAssertEqual(matches, ["изображение", "Расчёты", ".png"])
        XCTAssertEqual(board.changeCount, before)
        player.replay()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(player.cue, .enter)
        player.takeControl()
        XCTAssertTrue(player.manual)
        try await Task.sleep(for: .milliseconds(370))
        XCTAssertNil(app.preview)
        XCTAssertEqual(exits, 1)
        XCTAssertEqual(board.changeCount, before)
        model.close()
    }
}

extension WindowTests {
    func testWelcomeShowsSamplesThroughTourUntilFirstRealClip() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: board)
        let language = AppLanguage.current
        defer { app.stop(); AppLanguage.current = language }
        app.options.language = .ru
        app.options.appearance = .dark
        app.options.reduceMotion = true
        app.start(offline: true)
        let welcome = UtilityWindow("Welcome", content: EmptyView(), size: .init(width: 568, height: 476),
                                    options: app.options)
        app.welcome = welcome
        defer { welcome.close() }
        let before = board.changeCount
        app.presentSamples(.welcome)
        await app.tourStart?.value
        let sample = try XCTUnwrap(app.tour)
        let host = try XCTUnwrap(sample.panel.contentView)
        try await settle(host)
        XCTAssertEqual(sample.model.lesson, .examples)
        XCTAssertTrue(sample.panel.previewOnly)
        XCTAssertFalse(sample.panel.frame.intersects(welcome.frame))
        XCTAssertTrue(sample.model.isPresented)
        XCTAssertGreaterThanOrEqual(sample.model.cards.count, 8)
        XCTAssertEqual(sample.model.header.boards.count, 2)
        try save(host, name: "welcome-samples")
        let realCount = try await app.library.stats().count
        XCTAssertEqual(realCount, 0)
        app.options.wasWelcomed = true
        app.options.showExamplesWhileEmpty = true
        app.welcome = nil
        app.presentSamples(.lesson)
        XCTAssertTrue(app.tour === sample)
        XCTAssertEqual(sample.model.lesson, .space)
        app.endTour(openHistory: true)
        XCTAssertEqual(app.samplePurpose, .empty)
        XCTAssertEqual(sample.model.lesson, .examples)
        XCTAssertFalse(sample.panel.previewOnly)
        app.hotkey(.shelf)
        XCTAssertNil(app.tour)
        app.presentSamples(.empty)
        try await settle(host)
        XCTAssertTrue(app.tour === sample)
        XCTAssertFalse(sample.model.cards.isEmpty)
        XCTAssertEqual(board.changeCount, before)
        board.clearContents()
        board.setString("My first copy", forType: .string)
        await app.flushCapture()
        for _ in 0..<100 where app.options.showExamplesWhileEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(app.samplePurpose)
        XCTAssertNil(app.tour)
        XCTAssertFalse(app.options.showExamplesWhileEmpty)
        let real = try await app.library.latest(limit: 20)
        let boards = try await app.library.boards()
        XCTAssertEqual(real.map(\.excerpt), ["My first copy"])
        XCTAssertTrue(boards.isEmpty)
    }

    func testExampleCopyByDoubleClickAndCommandCDoesNotEnterEitherHistory() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let app = try Session(demo: true, testingBoard: board)
        let second = try Session(demo: true, testingBoard: board)
        app.start(offline: true)
        second.start(offline: true)
        defer { app.stop(); second.stop() }
        let welcome = UtilityWindow("Welcome", content: EmptyView(), size: .init(width: 568, height: 476),
                                    options: app.options)
        app.welcome = welcome
        defer { welcome.close() }
        app.presentSamples(.welcome)
        await app.tourStart?.value
        let sample = try XCTUnwrap(app.tour)
        try await settle(try XCTUnwrap(sample.panel.contentView))
        let cards = sample.model.cards.filter { $0.kind == .text }
        let first = try XCTUnwrap(cards.first)
        let last = try XCTUnwrap(cards.last)
        XCTAssertNotEqual(first.id, last.id)
        sample.model.click(first, modifiers: [], count: 2, singleClick: false)
        await sample.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), first.excerpt)
        await second.flushCapture()
        sample.model.click(last, modifiers: [], count: 1, singleClick: false)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: welcome.windowNumber, context: nil, characters: "c",
            charactersIgnoringModifiers: "c", isARepeat: false, keyCode: UInt16(kVK_ANSI_C)))
        XCTAssertTrue(app.handle(event))
        await sample.copyTask?.value
        XCTAssertEqual(board.string(forType: .string), last.excerpt)
        let field = NSTextView()
        XCTAssertTrue(field.readSelection(from: board, type: .string))
        XCTAssertEqual(field.string, last.excerpt)
        await app.flushCapture()
        await second.flushCapture()
        let counts = (try await app.library.stats().count, try await second.library.stats().count)
        XCTAssertEqual(counts.0, 0)
        XCTAssertEqual(counts.1, 0)
        XCTAssertTrue(sample.model.isPresented)
        XCTAssertEqual(app.samplePurpose, .welcome)
    }

    func testOnboardingCopyAndShortcutLayout() async throws {
        let app = try Session(demo: true)
        let originalLanguage = AppLanguage.current
        defer { app.stop(); AppLanguage.current = originalLanguage }
        let store = try XCTUnwrap(UserDefaults(suiteName: "tour-\(UUID())"))
        let center = ShortcutCenter(defaults: store, registrar: FakeShortcuts())
        center.start()
        defer { center.stop() }
        try center.assign(.init(kVK_ANSI_X, .option), to: .shelf)
        for lang in [AppLanguage.ru, .en] {
            app.options.language = lang
            let longRun = ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] != nil
            for step in [0, 2, 3] {
                if !longRun && lang == .en { continue }
                let view = Welcome(options: app.options, center: center, done: {}, step: step)
                try await render(view, size: .init(width: 568, height: 436), dark: lang == .ru,
                                 name: "welcome-\(lang.rawValue)-\(step)")
            }
        }
    }
}

extension WindowTests {
    func testExampleRemovalNeedsConfirmationAndSurvivesRelaunch() async throws {
        let app = try Session(demo: true)
        let oldLanguage = AppLanguage.current
        defer { app.stop(); AppLanguage.current = oldLanguage }
        app.options.language = .ru
        app.options.appearance = .dark
        app.options.showExamplesWhileEmpty = true
        app.options.wasWelcomed = true
        app.start(offline: true)
        let realBoard = Board(name: "Personal")
        try await app.library.save(realBoard)
        let real = try await app.library.add(.init(kind: .text, text: "Private fixture"), source: nil, board: realBoard.id)
        try await app.library.favorite([real.id], in: realBoard.id, value: true)
        app.presentSamples(.empty)
        await app.tourStart?.value
        let demo = try XCTUnwrap(app.tour)
        let model = demo.model
        let root = try XCTUnwrap(demo.panel.contentView)
        demo.panel.setFrame(.init(x: 0, y: 0, width: 1120, height: 302), display: false)
        try await settle(root)
        let initial = model.cards
        let first = try XCTUnwrap(initial.first)
        try save(root, name: "example-remove")
        model.confirmExampleRemoval()
        XCTAssertFalse(app.options.examplesDismissed)
        model.requestExampleRemoval()
        XCTAssertEqual(model.confirmation, .removeExamples)
        try await settle(root)
        try save(root, name: "example-confirm")
        func key(_ code: Int) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: demo.panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
            return model.key(event, preview: false, hidePreview: {})
        }
        XCTAssertTrue(try key(kVK_Escape))
        XCTAssertNil(model.confirmation)
        XCTAssertEqual(model.cards, initial)
        XCTAssertTrue(try key(kVK_Delete))
        XCTAssertEqual(model.confirmation, .removeExamples)
        XCTAssertTrue(try key(kVK_Escape))
        let menu = model.menu(for: first)
        let index = menu.indexOfItem(withTitle: "Удалить")
        XCTAssertGreaterThanOrEqual(index, 0)
        if index >= 0 { menu.performActionForItem(at: index) }
        XCTAssertEqual(model.confirmation, .removeExamples)
        model.confirmation = nil
        model.remove([first.id])
        XCTAssertEqual(model.confirmation, .removeExamples)
        model.confirmExampleRemoval()
        XCTAssertTrue(app.options.examplesDismissed)
        XCTAssertFalse(app.options.showExamplesWhileEmpty)
        XCTAssertNil(app.tour)
        XCTAssertNil(app.preparedSample)
        app.presentSamples(.empty)
        XCTAssertNil(app.tour)
        let current = try await app.library.latest(limit: 10)
        XCTAssertEqual(current.map(\.id), [real.id])
        XCTAssertEqual(current.first?.starredIn, [realBoard.id])
        app.presentSamples(.lesson)
        await app.tourStart?.value
        XCTAssertEqual(app.tour?.model.lesson, .space)
    }

    func testDismissedExamplesDoNotReturnWhenReadingTheSamePreferences() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: "samples-\(UUID())"))
        let options = Options(store: store)
        options.examplesDismissed = true
        XCTAssertTrue(Options(store: store).examplesDismissed)
    }
}

extension WindowTests {
    private func resizeHandle(in view: NSView) -> ShelfResizeEdge.Handle? {
        if let h = view as? ShelfResizeEdge.Handle { return h }
        for child in view.subviews {
            if let h = resizeHandle(in: child) { return h }
        }
        return nil
    }

    func testTopEdgeReflowsCardsKeepsBottomAndResetsWithDoubleClick() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        defer { app.stop(); AppLanguage.current = old }
        app.options.language = .ru
        app.options.reduceMotion = true
        app.options.appearance = .dark
        app.start(offline: true)
        try await DemoLibrary.populate(app.library)
        let panel = app.panel, model = app.model
        let host = try XCTUnwrap(panel.contentView)
        let screen = try XCTUnwrap(NSScreen.main)
        panel.align(options: app.options, on: screen)
        model.open()
        try await settle(host)
        let handle = try XCTUnwrap(resizeHandle(in: host))
        let bottom = panel.frame.minY
        XCTAssertGreaterThan(handle.frame.width, panel.frame.width - 60)
        for x: CGFloat in [0.1, 0.5, 0.92] {
            // NSView.hitTest takes a point in its superview's coordinate system.
            let point = handle.convert(.init(x: handle.bounds.width * x, y: 6), to: host.superview)
            let hit = host.hitTest(point)
            XCTAssertTrue(hit === handle, "missed at \(x), point \(point), hit \(String(describing: hit))")
        }
        func event(_ type: NSEvent.EventType, y: CGFloat, clicks: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: 75, y: y), modifierFlags: [],
               timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        let original = try XCTUnwrap(model.primary)
        app.showPreview(original)
        await app.previewTask?.value
        let preview = try XCTUnwrap(app.preview)
        for height: CGFloat in [202, 230, 266, 302, 380, 510] {
            let previous = app.options.shelfHeight
            handle.mouseDown(with: try event(.leftMouseDown, y: panel.frame.height - 5))
            handle.mouseDragged(with: try event(.leftMouseDragged, y: height - 5))
            XCTAssertEqual(app.options.shelfHeight, previous)
            let target = FloatingShelf.placement(visible: screen.visibleFrame, height: height)
            XCTAssertEqual(panel.frame.minY, bottom)
            XCTAssertEqual(panel.frame.height, target.height)
            handle.mouseUp(with: try event(.leftMouseUp, y: height - 5))
            try await settle(host)
            let selected = try XCTUnwrap(surfaces(host).first { $0.input.card.id == original.id })
            let rect = selected.convert(selected.bounds, to: host)
            let metrics = ShelfMetrics(height: target.height)
            XCTAssertEqual(rect.width, metrics.side, accuracy: 1)
            XCTAssertTrue(host.bounds.contains(rect))
            let next = try XCTUnwrap(surfaces(host).first { $0.input.card.id == model.cards[1].id })
            let nextRect = next.convert(next.bounds, to: host)
            XCTAssertEqual(nextRect.minX - rect.maxX, metrics.favoritesGap, accuracy: 1)
            XCTAssertGreaterThanOrEqual(metrics.favoritesGap, 36)
            XCTAssertEqual(app.options.shelfHeight, target.height, accuracy: 1)
            XCTAssertGreaterThanOrEqual(preview.frame.minY, panel.frame.maxY)
            try save(host, name: "resize-\(Int(height))")
        }
        app.closePreview()
        handle.mouseDown(with: try event(.leftMouseDown, y: panel.frame.height - 6, clicks: 2))
        XCTAssertEqual(app.options.shelfHeight, 0)
        XCTAssertEqual(panel.frame.height, 302)
        XCTAssertEqual(panel.frame.minY, bottom)
        app.options.shelfHeight = 266
        panel.setUserHeight(368, commit: true)
        panel.setUserHeight(0, commit: true)
        XCTAssertEqual(panel.frame.height, 302)
        model.close()
    }

    func testUserHeightPersistsAndFitsSmallDisplays() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: "resize-\(UUID())"))
        let a = Options(store: store)
        a.shelfHeight = 436
        let b = Options(store: store)
        XCTAssertEqual(b.shelfHeight, 436)
        let area = CGRect(x: -1280, y: 35, width: 1280, height: 742)
        let short = FloatingShelf.placement(visible: area, height: b.shelfHeight, reserved: 476)
        XCTAssertLessThanOrEqual(short.maxY + 476 + 20, area.maxY)
        XCTAssertTrue(area.contains(short))
        XCTAssertEqual(b.shelfHeight, 436)
        b.shelfHeight = 0
        XCTAssertEqual(Options(store: store).shelfHeight, 0)
    }
}

extension WindowTests {
    func testBoardBadgeAtShelfSizesAndContextRemoval() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        defer { app.stop(); AppLanguage.current = old }
        app.options.language = .ru
        app.options.reduceMotion = true
        app.start(offline: true)
        let db = app.library, model = app.model, window = app.panel
        let view = try XCTUnwrap(window.contentView)
        let other = Board(name: "Проекты", emoji: "🍊")
        let board = Board(name: "Важное", color: "#4A9CFF")
        try await db.save(other)
        try await db.save(board)
        for item in [ClipContent(kind: .files, paths: ["/System/Applications/Calculator.app"]),
                     ClipContent(kind: .color, text: "#26B9B0"),
                     ClipContent(kind: .link, text: "https://example.org"),
                     ClipContent(kind: .text, text: "План на понедельник")] {
            try await db.add(item, source: nil, board: board.id)
        }
        let shared = try await db.add(.init(kind: .text, text: "Встреча у фонтана в 12 часов."), source: nil, board: board.id)
        try await db.file([shared.id], in: other.id, value: true)
        let example = try await db.add(.init(kind: .text, text: "Купить билеты в театр"), source: nil, board: board.id)
        try await db.favorite([example.id, shared.id], in: board.id, value: true)
        model.open()
        for (height, theme) in [(202, NSAppearance.Name.darkAqua), (266, .aqua), (302, .darkAqua), (510, .darkAqua)] {
            window.appearance = NSAppearance(named: theme)
            window.setFrame(CGRect(x: 0, y: 0, width: 1420, height: CGFloat(height)), display: false)
            try await settle(view)
            let first = try XCTUnwrap(surfaces(view).first { $0.input.card.id == example.id })
            let spot = first.convert(CGPoint(x: first.bounds.midX, y: 15), to: view.superview)
            XCTAssertTrue(view.hitTest(spot) === first)
            try save(view, name: "board-badge-\(height)")
        }
        let menu = model.menu(for: try XCTUnwrap(model.primary))
        let item = try XCTUnwrap(menu.item(withTitle: "Убрать из истории"))
        menu.performActionForItem(at: menu.index(of: item))
        try await settle(view)
        XCTAssertFalse(model.order.contains(example.id))
        model.header.switchBoard(board.id)
        try await settle(view)
        let saved = try XCTUnwrap(model.primary)
        XCTAssertEqual(saved.id, example.id)
        XCTAssertTrue(saved.isFavorite(in: board.id))
        let boardMenu = model.menu(for: saved)
        XCTAssertNotNil(boardMenu.item(withTitle: "Удалить последнюю копию"))
        model.focus(try XCTUnwrap(model.cards.first { $0.id == shared.id }))
        let sharedMenu = model.menu(for: try XCTUnwrap(model.primary))
        XCTAssertNotNil(sharedMenu.item(withTitle: "Убрать с доски"))
        XCTAssertNil(boardMenu.item(withTitle: "Убрать из истории"))
        model.close()
    }
}

extension WindowTests {
    func testWindowlessMouseDownInShelfDoesNotDismiss() async throws {
        let app = try Session(demo: true)
        app.start(offline: true)
        defer { app.stop() }
        app.options.reduceMotion = true
        let shelf = app.panel
        app.model.open()
        let mouse = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: CGPoint(x: shelf.frame.midX, y: shelf.frame.maxY - 30),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, eventNumber: 5, clickCount: 1, pressure: 1))
        XCTAssertNil(mouse.window)
        XCTAssertFalse(app.handle(mouse))
        XCTAssertTrue(app.model.isPresented, "A click without a window is not a click in Settings")
    }
}

extension WindowTests {
    func testShelfClicksAndTimedPause() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        defer { app.stop(); AppLanguage.current = old }
        app.options.language = .ru
        app.options.reduceMotion = true
        app.start(offline: true)
        try await DemoLibrary.populate(app.library)
        let window = app.panel, model = app.model
        app.syncOptions()
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.setFrame(CGRect(x: 81, y: 27, width: 1390, height: 302), display: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let view = try XCTUnwrap(window.contentView)
        model.open()
        try await settle(view)
        func tap(_ x: CGFloat) async throws {
            let pt = NSPoint(x: x, y: 270)
            let screenPoint = window.convertPoint(toScreen: pt)
            app.resigned()
            app.outsideMouseDown(at: screenPoint)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let e = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                _ = app.handle(e)
                NSApp.sendEvent(e)
            }
            try await settle(view)
            XCTAssertTrue(model.isPresented)
        }
        try await tap(125)
        try await tap(725)
        XCTAssertEqual(model.query.board, model.header.boards.first?.id)
        try await tap(502)
        XCTAssertTrue(model.header.searching)
        model.header.reset()
        try await settle(view)
        try await tap(window.frame.width - 134)
        XCTAssertTrue(app.options.paused)
        XCTAssertTrue(app.transfer.paused)
        XCTAssertNil(app.options.pauseUntil)
        try save(view, name: "recording-paused")
        app.options.pauseRecording(for: 30 * 60)
        try await settle(view)
        try save(view, name: "recording-timed")
        XCTAssertTrue(app.transfer.paused)
        app.options.pauseRecording(for: 0.12)
        try await Task.sleep(for: .milliseconds(290))
        XCTAssertFalse(app.transfer.paused)
        XCTAssertNil(app.options.pauseUntil)
        app.outsideMouseDown(at: NSPoint(x: 12, y: window.frame.maxY + 100))
        XCTAssertFalse(model.isPresented)
    }
}

extension WindowTests {
    func testSizeLimitPresentation() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        defer { app.stop(); AppLanguage.current = old }
        app.options.language = .ru
        try await DemoLibrary.populate(app.library)
        let editor = HistorySizeEditor(library: app.library, revision: 0, current: 0,
                                       confirm: { _ in XCTFail("Unexpected change") }, disable: {})
        try await render(editor, size: CGSize(width: 490, height: 340), dark: true, name: "space-editor")
        let usage = HistoryUsage(total: (15, 3_100_000_000), byType: [.image: (10, 2_000_000_000)])
        let plan = HistorySizePlan(limit: 500_000_000, usage: usage, otherChanges: 0, removal: usage.clearable)
        try await render(SizePreview(plan: plan), size: CGSize(width: 446, height: 180), dark: false, name: "space-over")
    }
}

extension WindowTests {
    func testReplyFormAndEditorRender() async throws {
        let old = AppLanguage.current
        defer { AppLanguage.current = old }
        for (language, dark) in [(AppLanguage.ru, true), (.en, false)] {
            AppLanguage.current = language
            let text = tr("Здравствуйте, {имя}! Ваша заявка №{номер} принята.",
                          "Hello, {name}! We received your request #{number}.")
            let source = ClipContent(kind: .text, text: text, isTemplate: true)
            let draft = try TemplateDraft(content: source, title: nil, plain: false, paste: !dark)
            draft.values = [tr("имя", "name"): tr("Ирина", "Emma"), tr("номер", "number"): "042"]
            try await render(TemplateEntry(draft: draft), size: CGSize(width: 536, height: 434),
                             dark: dark, name: "reply-" + language.rawValue)
            let editor = ClipEditor(content: source, onSave: { _ in }, onCancel: {})
            try await render(editor, size: CGSize(width: 640, height: 466),
                             dark: dark, name: "template-" + language.rawValue)
        }
    }
}

extension WindowTests {
    func testImageCardsFitAgainstCachedColors() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        defer { app.stop(); AppLanguage.current = old }
        app.options.language = .ru
        app.start(offline: true)
        let window = app.panel, model = app.model
        let view = try XCTUnwrap(window.contentView)
        for (width, height, dark) in [(300, 720, false), (750, 386, false), (860, 414, true)] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let fixture = VStack(alignment: .leading, spacing: 14) {
                Text(dark ? "Заметка" : "Прогулка у моря").font(.largeTitle.bold())
                Divider()
                ForEach(0..<4) { i in
                    Text(["Собрать вещи в дорогу", "Проверить расписание", "Купить билеты", "Встречаемся на набережной"][i])
                        .font(.title)
                }
            }
            .foregroundStyle(.white).padding(20).frame(width: bounds.width, height: bounds.height, alignment: .leading)
            .background(LinearGradient(colors: dark ? [Color(white: 0.27), Color(white: 0.1)] :
                [.indigo, .blue, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
            let renderer = ImageRenderer(content: fixture)
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try await app.library.add(.init(kind: .image, png: png), source: nil)
        }
        model.open()
        for height in [202, 302, 380] {
            window.setFrame(CGRect(x: 0, y: 0, width: 960, height: height), display: false)
            window.appearance = NSAppearance(named: height == 380 ? .aqua : .darkAqua)
            try await settle(view)
            XCTAssertEqual(model.cards.count, 3)
            try save(view, name: "image-fill-\(height)")
        }
        model.close()
    }
}

extension WindowTests {
    func testLegacyCompactHeightMigratesOnceAndKeepsUserResize() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: "migrate-height-\(UUID())"))
        store.set(true, forKey: "compact")
        store.set(0, forKey: "shelfHeight")
        let initial = Options(store: store)
        XCTAssertEqual(initial.shelfHeight, 266)
        XCTAssertEqual(Options(store: store).shelfHeight, 266)
        initial.shelfHeight = 0
        XCTAssertEqual(Options(store: store).shelfHeight, 0)
        store.set(true, forKey: "compact")
        store.set(202.0, forKey: "shelfHeight")
        let resized = Options(store: store)
        resized.appearance = .dark
        resized.showTime.toggle()
        XCTAssertEqual(resized.shelfHeight, 202)
        XCTAssertEqual(Options(store: store).shelfHeight, 202)
    }

    func testShelfSettingsAndQuitRequireExplicitChoice() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        defer { app.stop(); AppLanguage.current = old }
        app.options.language = .ru
        app.options.reduceMotion = true
        app.start(offline: true)
        try await DemoLibrary.populate(app.library)
        app.syncOptions()
        let window = app.panel, model = app.model
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.setFrame(CGRect(x: 60, y: 26, width: 1040, height: 202), display: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let view = try XCTUnwrap(window.contentView)
        var opens = 0, quits = 0
        model.perform = { if case .settings = $0 { opens += 1 } }
        model.quitApplication = { quits += 1 }
        model.open()
        try await settle(view)
        func tap(_ x: CGFloat, _ y: CGFloat) async throws {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let e = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                _ = app.handle(e)
                NSApp.sendEvent(e)
            }
            try await settle(view)
        }
        let right = window.frame.width
        try save(view, name: "header-actions")
        try await tap(right - 78, 176)
        XCTAssertEqual(opens, 1)
        XCTAssertNil(model.confirmation)
        try await tap(right - 40, 176)
        XCTAssertEqual(model.confirmation, .quit)
        XCTAssertEqual(quits, 0)
        try save(view, name: "quit-confirmation")
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Escape)))
        XCTAssertTrue(app.handle(escape))
        XCTAssertNil(model.confirmation)
        XCTAssertTrue(model.isPresented)
        try await settle(view)
        try await tap(right - 40, 176)
        try await tap(right / 2 - 82, 71)
        XCTAssertNil(model.confirmation)
        XCTAssertEqual(quits, 0)
        try await tap(right - 40, 176)
        XCTAssertEqual(model.confirmation, .quit)
        try await tap(right / 2 + 82, 71)
        XCTAssertEqual(quits, 1)
        XCTAssertNil(model.confirmation)
        model.confirmQuit()
        XCTAssertEqual(quits, 1)
        model.requestQuit()
        model.close()
        XCTAssertNil(model.confirmation)
    }
}

extension WindowTests {
    func testFavoriteDividerRespondsToClicksOnStarAndCounter() async throws {
        let app = try Session(demo: true)
        defer { app.stop() }
        app.start(offline: true)
        app.syncOptions()
        app.options.reduceMotion = true
        try await DemoLibrary.populate(app.library)
        let shelf = app.panel, model = app.model
        shelf.alphaValue = 0
        shelf.orderFront(nil)
        defer { shelf.orderOut(nil) }
        let view = try XCTUnwrap(shelf.contentView)
        model.open()
        for h: CGFloat in [202, 302, 510] {
            let metrics = ShelfMetrics(height: h)
            shelf.setFrame(CGRect(x: 50, y: 50, width: 1100, height: h), display: false)
            try await settle(view)
            let favorite = try XCTUnwrap(model.cards.first)
            let first = try XCTUnwrap(surfaces(view).first { $0.input.card.id == favorite.id })
            let frame = first.convert(first.bounds, to: nil)
            func tap(_ point: NSPoint) async throws {
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point,
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: shelf.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    _ = app.handle(event)
                    NSApp.sendEvent(event)
                }
                try await settle(view)
            }
            try await tap(NSPoint(x: frame.maxX + metrics.favoritesGap / 2, y: frame.maxY - 12))
            XCTAssertTrue(model.favoritesCollapsed)
            XCTAssertFalse(model.order.contains(favorite.id))
            try save(view, name: "folded-\(Int(h))")
            try await tap(NSPoint(x: metrics.edge + metrics.favoritesGap / 2, y: frame.midY))
            XCTAssertFalse(model.favoritesCollapsed)
            XCTAssertEqual(model.primary?.id, favorite.id)
        }
        model.close()
    }
}

extension WindowTests {
    private func screenshotFixture(russian: Bool) throws -> Data {
        let capture = VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "tram.fill")
                Text(russian ? "Расписание" : "Alpine Express").fontWeight(.bold)
                Spacer()
                Text("09:40").monospacedDigit()
            }.font(.system(size: 42))
            Divider().overlay(.white.opacity(0.5))
            Text(russian ? "Цветовая проба" : "Platform 4")
                .font(.system(size: 76, weight: .bold, design: .rounded))
            Text(russian ? "Morning departure" : "Zurich to Lucerne")
                .font(.system(size: 44, weight: .medium))
        }
        .padding(52)
        .frame(width: 900, height: 468)
        .foregroundStyle(.white)
        .background(LinearGradient(colors: [Color(red: 0.11, green: 0.27, blue: 0.56),
                                            Color(red: 0.15, green: 0.46, blue: 0.54)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: capture).cgImage))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testVisionSearchesActualBilingualScreenshotLocally() async throws {
        let source = try screenshotFixture(russian: true)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = try ClipLibrary(directory: dir)
        let card = try await db.add(.init(kind: .image, png: source), source: nil)
        try await db.configureImageText(enabled: true)
        let candidate = try await db.nextImageText(since: nil)
        let item = try XCTUnwrap(candidate)
        let text = try await ImageTextReader.read(source)
        try await db.saveImageText(text, for: item)
        let reopened = try ClipLibrary(directory: dir)
        try await reopened.configureImageText(enabled: true)
        for word in ["цветовая проба", "ПРОБ", "Morning departure"] {
            let matches = try await reopened.cards(ClipQuery(search: word), offset: 0, limit: 10)
            XCTAssertEqual(matches.map(\.id), [card.id], "Missing \(word) in synthetic recognition: \(text)")
        }
        let saved = try await reopened.content(card.id)
        XCTAssertEqual(saved.png, source)
        let filtered = try await reopened.count(ClipQuery(search: "проба", types: [.text]))
        XCTAssertEqual(filtered, 0)
    }

    func testRecognitionDefersOlderImagesOnBatteryAndRetriesFailure() async throws {
        let db = try ClipLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let older = try await db.add(.init(kind: .image, png: try screenshotFixture(russian: true)), source: nil)
        var battery = true, attempts = 0
        let index = ImageTextIndex(library: db, onBattery: { battery }, recognize: { _ in
            attempts += 1
            if attempts == 1 { throw LibraryError.invalidClip }
            return "Train station"
        })
        defer { index.stop() }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<170 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("Index did not reach the expected state")
        }
        index.configure(enabled: true)
        try await wait { index.waitingForPower }
        XCTAssertEqual(attempts, 0)
        let fresh = try await db.add(.init(kind: .image, png: try screenshotFixture(russian: false)), source: nil)
        index.changed()
        try await wait { index.progress.failed == 1 && index.waitingForPower }
        battery = false
        index.retry()
        try await wait { index.progress.indexed == 2 && index.progress.failed == 0 }
        XCTAssertEqual(attempts, 3)
        let found = try await db.cards(ClipQuery(search: "train"), offset: 0, limit: 5)
        XCTAssertEqual(found.map(\.id), [fresh.id, older.id])
        index.configure(enabled: false)
        try await wait { index.progress.total == 0 }
        let after = try await db.count(ClipQuery(search: "train"))
        let stored = try await db.stats()
        XCTAssertEqual(after, 0)
        XCTAssertEqual(stored.count, 2)
    }
}

extension WindowTests {
    /// Reproducible English screenshots for the public README. Use only generated
    /// fixtures, a private database, and an off-screen window.
    func testReadmeShelfAndImageSearch() async throws {
        let old = AppLanguage.current
        let app = try Session(demo: true)
        app.options.language = .en
        app.options.appearance = .dark
        app.options.reduceMotion = true
        app.options.showTime = false
        app.start(offline: true)
        defer { app.stop(); AppLanguage.current = old }
        let db = app.library, model = app.model
        let travel = Board(name: "Travel", color: "#50C9BC")
        let studio = Board(name: "Studio", color: "#8284F5")
        let replies = Board(name: "Replies", color: "#F6AA51")
        for board in [travel, studio, replies] { try await db.save(board) }
        let notes = ClipSource(name: "Notes", bundleID: "com.apple.Notes")
        let messages = ClipSource(name: "Messages", bundleID: "com.apple.MobileSMS")
        let code = ClipSource(name: "Xcode", bundleID: "com.apple.dt.Xcode")
        let icon = try XCTUnwrap(NSImage(named: "Capybara")?.tiffRepresentation)
        let mark = try XCTUnwrap(NSBitmapImageRep(data: icon)?.representation(using: .png, properties: [:]))
        _ = try await db.add(.init(kind: .image, png: mark), source: nil, board: studio.id)
        let reply = ClipContent(kind: .text, text: "Hi {name},\n\nYour photos are ready. See you on {day}!", isTemplate: true)
        try await db.add(reply, source: messages, board: replies.id)
        try await db.add(.init(kind: .code, text: "let stops = [\n  \"Zurich\",\n  \"Lucerne\"\n]\n\nprint(stops)"), source: code)
        try await db.add(.init(kind: .color, text: "#26B9B0"), source: nil, board: studio.id)
        let ticket = try screenshotFixture(russian: false)
        let train = try await db.add(.init(kind: .image, png: ticket), source: nil, board: travel.id)
        let note = try await db.add(.init(kind: .text, text: "Meet by the clock at the main station.\n\nBring your camera!"), source: notes, board: travel.id)
        try await db.favorite([note.id], in: nil, value: true)
        // Off-screen glass has no desktop to sample. Give it a dark backing so
        // white controls stay readable in both light and dark GitHub themes.
        let shelf = ShelfView(model: model, options: app.options).background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.18, blue: 0.21),
                                              Color(red: 0.13, green: 0.14, blue: 0.19)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        let view = NSHostingView(rootView: shelf)
        view.sizingOptions = []
        app.panel.contentView = view
        app.panel.appearance = NSAppearance(named: .darkAqua)
        app.panel.setFrame(CGRect(x: 0, y: 0, width: 1410, height: 302), display: false)
        model.open()
        try await settle(view)
        XCTAssertEqual(model.order.count, 6)
        try save(view, name: "readme-shelf")
        try await db.configureImageText(enabled: true)
        let candidate = try await db.nextImageText(since: nil)
        let item = try XCTUnwrap(candidate)
        XCTAssertEqual(item.id, train.id)
        let text = try await ImageTextReader.read(ticket)
        try await db.saveImageText(text, for: item)
        app.panel.setFrame(CGRect(x: 0, y: 0, width: 748, height: 302), display: false)
        model.header.search("platform")
        model.header.blur()
        try await settle(view)
        XCTAssertEqual(model.order, [train.id])
        try save(view, name: "readme-search")
        let draft = try TemplateDraft(content: reply, title: "Photo pickup", plain: true, paste: false)
        draft.values = ["name": "Ellis", "day": "Saturday"]
        try await render(TemplateEntry(draft: draft), size: CGSize(width: 520, height: 390), dark: true, name: "readme-reply")
        model.close()
    }
}

extension WindowTests {
    func testToolsFitAlongsideThePinnedShelf() async throws {
        let session = try Session(demo: true)
        let language = AppLanguage.current
        let active = Session.active
        session.start(offline: true)
        defer { session.stop(); AppLanguage.current = language; Session.active = active }
        session.options.language = .ru
        session.options.wasWelcomed = true
        session.options.shelfPinned = true
        Session.active = session
        let vault = VaultStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                               authenticate: {}, loadKey: { _ in SymmetricKey(size: .bits256) })
        try await vault.unlock()
        let id = try vault.createBoard(name: "Личное")
        try vault.add(.init(kind: .text, text: "Синий дом у маяка"), to: id, title: "Заметка о поездке")
        let page = VaultPage(store: vault, copy: { _ in false }, lock: {}, move: nil)
        try await render(page, size: .init(width: 720, height: 440), dark: false, name: "protected")
        vault.lock()
        try session.snippets.save(.example)
        try await render(SnippetPage(controller: session.snippets, options: session.options),
                         size: .init(width: 715, height: 480), dark: false, name: "snippets")
        session.model.header.boards = [Board(name: "Проекты"), Board(name: "Идеи")]
        for edge in [ShelfPosition.right, .bottom] {
            session.options.shelfPosition = edge
            let content = ShelfView(model: session.model, options: session.options)
            let size: CGSize = edge.isSide ? .init(width: 274, height: 700) : .init(width: 1014, height: 300)
            try await render(content, size: size, dark: true, name: "tools-" + edge.rawValue)
        }
    }
}

extension WindowTests {
    func testProtectedShelfRendersInPlace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = SymmetricKey(size: .bits256)
        let store = VaultStore(directory: directory, authenticate: {}, loadKey: { _ in key })
        let app = try Session(demo: true, testingVault: store)
        let old = AppLanguage.current
        let active = Session.active
        app.start(offline: true)
        defer { app.stop(); AppLanguage.current = old; Session.active = active }
        app.options.wasWelcomed = true
        app.options.language = .ru
        app.options.reduceMotion = true
        Session.active = app
        app.model.protection.focus = .init(state: { _ in .ready }, activate: { _ in })
        let boards = [Board(name: "Поездка", emoji: "🏔️"), Board(name: "Car"), Board(name: "Студия", emoji: "🎨")]
        for board in boards { try await app.library.save(board) }
        let car = boards[1]
        try await app.library.add(.init(kind: .text, text: "Запись на шиномонтаж в пятницу в 10:30."), source: nil, board: car.id)
        try await app.library.add(.init(kind: .text, text: "Давление в шинах — проверить перед поездкой."), source: nil, board: car.id)
        let view = try XCTUnwrap(app.panel.contentView)
        app.panel.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 300), display: false)
        app.panel.appearance = NSAppearance(named: .darkAqua)
        app.model.open()
        try await settle(view)
        app.model.header.switchBoard(car.id)
        try await render(ProtectBoardPrompt(name: car.name, cancel: {}, protect: {}),
                         size: .init(width: 320, height: 210), dark: true, name: "confirm-board")
        try await render(UnprotectBoardPrompt(name: car.name, cancel: {}, confirm: {}),
                         size: .init(width: 320, height: 210), dark: true, name: "remove-protection")
        app.model.protection.confirm(car)
        try await settle(view)
        let id = try XCTUnwrap(app.model.header.privateTab(car.id)?.id)
        XCTAssertTrue(app.model.protection.opened)
        app.model.protection.lock(id)
        try await settle(view)
        try save(view, name: "locked-board")
        app.model.header.switchBoard(id)
        try await settle(view)
        XCTAssertTrue(app.model.protection.opened)
        XCTAssertEqual(app.model.protection.entries.count, 2)
        try save(view, name: "unlocked-board")
        let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: app.panel.windowNumber, context: nil, characters: " ",
            charactersIgnoringModifiers: " ", isARepeat: false, keyCode: UInt16(kVK_Space)))
        XCTAssertTrue(app.handle(space))
        let floating = try XCTUnwrap(app.preview)
        let detail = try XCTUnwrap(floating.contentView)
        try await settle(detail)
        try save(detail, name: "car-preview")
        XCTAssertTrue(app.handle(space))
        XCTAssertNil(app.preview)
        app.options.shelfTint = "#3673EF"
        try await settle(view)
        try save(view, name: "tint-blue")
        app.options.shelfTint = "#009D92"
        try await settle(view)
        try save(view, name: "tint-mint")
        app.options.shelfTint = ""
        app.options.shelfPosition = .right
        app.panel.setFrame(NSRect(x: 0, y: 0, width: 288, height: 740), display: false)
        try await settle(view)
        try save(view, name: "private-side")
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        app.panel.setFrame(NSRect(x: screen.maxX - 298, y: screen.minY + 10, width: 288, height: 740), display: false)
        try await settle(view)
        XCTAssertTrue(app.handle(space))
        let sidePreview = try XCTUnwrap(app.preview)
        XCTAssertLessThanOrEqual(sidePreview.frame.maxX, app.panel.frame.minX)
        app.model.protection.select(try XCTUnwrap(app.model.protection.cards.last?.id))
        try await settle(view)
        XCTAssertEqual(app.previewID, app.model.protection.cards.last?.id)
        XCTAssertLessThanOrEqual(sidePreview.frame.maxX, app.panel.frame.minX)
        app.model.header.switchBoard(nil)
        XCTAssertNil(app.preview)
        try await settle(view)
        XCTAssertFalse(store.isUnlocked)
        try save(view, name: "return-history")
    }
}

extension WindowTests {
    func testProtectedFilesUseQuickLookOnSpaceAndReleaseOnLock() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let pdf = directory.appendingPathComponent("Маршрут.pdf")
        let note = directory.appendingPathComponent("Список.txt")
        let missing = directory.appendingPathComponent("Билеты.txt")
        let title = NSTextField(labelWithString: "Luzern   →   Zürich\n09:15    •    Gleis 4")
        title.font = .systemFont(ofSize: 24, weight: .medium)
        title.alignment = .center
        title.textColor = .black
        title.frame = CGRect(x: 0, y: 0, width: 360, height: 140)
        try title.dataWithPDF(inside: title.bounds).write(to: pdf)
        try Data("Train schedule".utf8).write(to: note)

        let key = SymmetricKey(size: .bits256)
        var approvals = 0
        let store = VaultStore(directory: directory, authenticate: { approvals += 1 }, loadKey: { _ in key })
        try await store.unlock()
        let id = try store.createBoard(name: "Travel", contents: [
            .init(kind: .files, paths: [pdf.path]),
            .init(kind: .files, paths: [note.path, pdf.path]),
            .init(kind: .files, paths: [missing.path])
        ])
        store.lock()
        let board = NSPasteboard.withUniqueName()
        let app = try Session(demo: true, testingBoard: board, testingVault: store)
        let language = AppLanguage.current
        app.start(offline: true)
        defer { app.stop(); board.releaseGlobally(); AppLanguage.current = language }
        app.options.wasWelcomed = true
        app.options.appearance = .dark
        app.options.language = .ru
        let route = app.model.protection
        route.focus = .init(state: { _ in .ready }, activate: { _ in })
        let shelf = try XCTUnwrap(app.panel.contentView)
        app.model.open()
        app.model.header.switchBoard(id)
        try await settle(shelf)
        XCTAssertTrue(route.opened)
        XCTAssertNil(app.preview)
        let before = board.changeCount

        func press(_ code: Int) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: app.panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
            XCTAssertTrue(app.handle(event))
        }
        func quickLook(_ view: NSView) -> QLPreviewView? {
            if let preview = view as? QLPreviewView { return preview }
            return view.subviews.lazy.compactMap(quickLook).first
        }
        func currentFile() async throws -> QLPreviewView {
            let root = try XCTUnwrap(app.preview?.contentView)
            for _ in 0..<100 {
                root.layoutSubtreeIfNeeded()
                if let view = quickLook(root), view.previewItem != nil { return view }
                try await Task.sleep(for: .milliseconds(10))
            }
            return try XCTUnwrap(quickLook(root))
        }
        try press(kVK_Space)
        let panel = try XCTUnwrap(app.preview)
        XCTAssertEqual(panel.sharingType, .none)
        if ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] != nil {
            let root = try XCTUnwrap(panel.contentView)
            try await settle(root)
            try await Task.sleep(for: .milliseconds(500))
            try save(root, name: "private-file-space")
        }
        let first = try await currentFile()
        XCTAssertEqual(first.previewItem?.previewItemURL?.path, pdf.path)
        try press(kVK_RightArrow)
        let second = try await currentFile()
        XCTAssertTrue(app.preview === panel)
        XCTAssertEqual(second.previewItem?.previewItemURL?.path, note.path)
        XCTAssertNil(first.previewItem)
        try press(kVK_RightArrow)
        let unavailable = try XCTUnwrap(panel.contentView)
        try await settle(unavailable)
        XCTAssertNil(quickLook(unavailable))
        XCTAssertNil(second.previewItem)
        try Data("Restored file".utf8).write(to: missing)
        try press(kVK_Space)
        XCTAssertNil(app.preview)
        try press(kVK_Space)
        let restored = try await currentFile()
        XCTAssertEqual(restored.previewItem?.previewItemURL?.path, missing.path)
        route.lock(id)
        try await settle(shelf)
        XCTAssertNil(app.preview)
        XCTAssertNil(restored.previewItem)
        try press(kVK_Space)
        XCTAssertNil(app.preview)
        XCTAssertEqual(approvals, 2)
        app.model.header.switchBoard(id)
        try await settle(shelf)
        try press(kVK_Space)
        let reopened = try await currentFile()
        XCTAssertEqual(reopened.previewItem?.previewItemURL?.path, pdf.path)
        app.model.header.switchBoard(nil)
        try await settle(shelf)
        XCTAssertNil(reopened.previewItem)
        XCTAssertNil(app.previewID)
        XCTAssertEqual(approvals, 3)
        XCTAssertEqual(board.changeCount, before)
        let count = try await app.library.stats().count
        XCTAssertEqual(count, 0)
    }

    func testProtectedPreviewUsesCardStripAndTracksClicksAndArrows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = SymmetricKey(size: .bits256)
        var requests = 0
        let store = VaultStore(directory: directory, authenticate: { requests += 1 }, loadKey: { _ in key })
        try await store.unlock()
        let content = (0..<12).map { ClipContent(kind: .text, text: "Тестовая поездка №\($0 + 1)") }
        let car = try store.createBoard(name: "Car", contents: content)
        store.lock()
        let clipboard = NSPasteboard.withUniqueName()
        let app = try Session(demo: true, testingBoard: clipboard, testingVault: store)
        let active = Session.active, old = AppLanguage.current
        defer { app.stop(); clipboard.releaseGlobally(); AppLanguage.current = old; Session.active = active }
        app.start(offline: true)
        app.options.wasWelcomed = true
        app.options.shelfPinned = true
        app.options.language = .ru
        app.options.appearance = .dark
        Session.active = app
        let model = app.model, route = model.protection, shelf = app.panel
        route.focus = .init(state: { _ in .ready }, activate: { _ in })
        let root = try XCTUnwrap(shelf.contentView)
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        shelf.setFrame(.init(x: screen.midX - 600, y: screen.minY + 10, width: 1200, height: 300), display: false)
        model.open()
        model.header.switchBoard(car)
        try await settle(root)
        XCTAssertTrue(route.opened)
        XCTAssertEqual(route.cards.count, 12)
        XCTAssertTrue(model.cards.isEmpty)
        let ids = route.cards.map(\.id)
        func press(_ code: Int, flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: shelf.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
            XCTAssertTrue(app.handle(event))
        }
        func tap(_ id: UUID, count: Int) throws {
            let target = try XCTUnwrap(surfaces(root).first(where: { $0.input.card.id == id }))
            XCTAssertTrue(target.input.protected)
            let frame = target.convert(target.bounds, to: root)
            let point = CGPoint(x: frame.midX, y: frame.midY)
            let hit = try XCTUnwrap(root.hitTest(point))
            XCTAssertTrue(hit === target)
            for type: NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: root.convert(point, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: shelf.windowNumber, context: nil,
                    eventNumber: 1, clickCount: count, pressure: 0))
                if type == .leftMouseDown {
                    hit.mouseDown(with: event)
                    XCTAssertEqual(route.selected, id, "Selection must change on mouse down before a second click")
                } else { hit.mouseUp(with: event) }
            }
        }
        try tap(ids[1], count: 1)
        XCTAssertNil(clipboard.string(forType: .string))
        try press(kVK_Space)
        let window = try XCTUnwrap(app.preview)
        XCTAssertTrue(shelf.childWindows?.contains(window) == true)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.isRestorable)
        XCTAssertEqual(window.sharingType, .none)
        try await settle(root)
        func assertAligned(_ id: UUID) throws {
            let target = try XCTUnwrap(surfaces(root).first { $0.input.card.id == id })
            let midX = shelf.convertToScreen(target.convert(target.bounds, to: nil)).midX
            let expected = min(max(screen.minX + 10 + window.frame.width / 2, midX),
                               screen.maxX - 10 - window.frame.width / 2)
            XCTAssertTrue(app.preview === window)
            XCTAssertEqual(app.previewID, id)
            XCTAssertEqual(route.anchor?.id, id)
            XCTAssertGreaterThanOrEqual(window.frame.minY, shelf.frame.maxY)
            XCTAssertEqual(window.frame.midX, expected, accuracy: 1)
        }
        try assertAligned(ids[1])
        try tap(ids[3], count: 1)
        XCTAssertEqual(app.previewID, ids[3])
        try await settle(root)
        try assertAligned(ids[3])
        try press(kVK_LeftArrow)
        XCTAssertEqual(app.previewID, ids[2])
        try await settle(root)
        try assertAligned(ids[2])
        try save(root, name: "protected-click")
        let detail = try XCTUnwrap(window.contentView)
        try await settle(detail)
        try save(detail, name: "protected-preview")
        for _ in 0..<7 { try press(kVK_RightArrow) }
        try await settle(root)
        try assertAligned(ids[9])
        try press(kVK_Space)
        XCTAssertNil(app.preview)
        XCTAssertNil(window.contentView)
        XCTAssertTrue(route.opened)
        try tap(ids[9], count: 2)
        XCTAssertEqual(clipboard.string(forType: .string), content[9].text)
        XCTAssertNil(ClipTransfer.plainText(from: clipboard))
        try press(kVK_Space)
        try press(kVK_Escape)
        XCTAssertNil(app.preview)
        XCTAssertTrue(route.opened)
        try press(kVK_Space)
        let oldPanel = try XCTUnwrap(app.preview)
        model.header.switchBoard(nil)
        XCTAssertNil(oldPanel.contentView)
        XCTAssertNil(app.preview)
        XCTAssertTrue(route.cards.isEmpty)
        XCTAssertTrue(model.cards.isEmpty)
        model.header.switchBoard(car)
        try await settle(root)
        XCTAssertEqual(requests, 2)
        try press(kVK_Space)
        route.lock(car)
        XCTAssertNil(app.preview)
        XCTAssertNil(app.previewID)
        XCTAssertNil(route.anchor)
        XCTAssertTrue(route.cards.isEmpty)
        XCTAssertTrue(route.entries.isEmpty)
    }
}

extension WindowTests {
    func testAboutUpdateControlsInBothLanguages() async throws {
        let old = AppLanguage.current
        defer { AppLanguage.current = old }
        let next = (Int(Product.build) ?? 0) + 1
        let phases: [(String, AppUpdates.Phase)] = [
            ("idle", .idle), ("ready", .ready(next)), ("current", .current),
            ("checking", .checking), ("download", .downloading(next)),
            ("retry", .failed(.network)), ("integrity", .failed(.integrity)), ("install", .failed(.installation))
        ]
        for (locale, dark) in [(AppLanguage.ru, true), (.ru, false), (.en, false)] {
            AppLanguage.current = locale
            for (name, phase) in phases {
                if name != "idle" && name != "ready" && ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] == nil {
                    continue
                }
                let controls = UpdateSettings(phase: phase, automatic: .constant(name != "idle"),
                                              check: { XCTFail() }, discard: { XCTFail() }, install: { XCTFail() })
                let view = AboutContent(onWelcome: {}, controls: controls)
                let host = NSHostingView(rootView: view)
                XCTAssertLessThanOrEqual(host.fittingSize.height, 590)
                XCTAssertLessThanOrEqual(host.fittingSize.width, 570)
                if ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] != nil {
                    try await render(view, size: .init(width: 600, height: 590), dark: dark,
                                     name: "update-\(locale.rawValue)-\(dark ? "dark" : "light")-\(name)")
                }
            }
        }
    }
}

extension WindowTests {
    func testMenuLanguageSwitchUpdatesExistingWindowsAndRememberedSetting() async throws {
        let app = try Session(demo: true)
        let old = AppLanguage.current
        defer { app.stop(); AppLanguage.current = old }
        app.start(offline: true)
        app.options.language = .ru
        let menu = NSMenu()
        func languageMenu() throws -> NSMenu {
            app.menuNeedsUpdate(menu)
            let parent = try XCTUnwrap(menu.items.first { $0.identifier?.rawValue == "capyko.language" })
            let children = try XCTUnwrap(parent.submenu)
            XCTAssertEqual(children.items.count, 3)
            XCTAssertEqual(children.items.filter { $0.state == .on }.map(\.title), [app.options.language.title])
            return children
        }
        let first = try languageMenu()
        XCTAssertEqual(first.items.map(\.title), ["Как в системе", "Русский", "English"])
        first.performActionForItem(at: 2)
        XCTAssertEqual(app.options.language, .en)
        XCTAssertEqual(PreferencesPage.about.label, "About")
        app.options.wasWelcomed = true
        app.settings = UtilityWindow("Settings", content: EmptyView(), size: .init(width: 940, height: 718),
                                     options: app.options, resizable: true)
        defer { app.settings?.close() }
        app.edit(nil)
        try await settle(try XCTUnwrap(app.panel.contentView))
        let editor = try XCTUnwrap(app.tool)
        defer { editor.close() }
        XCTAssertEqual(editor.title, "New card")
        let english = try languageMenu()
        XCTAssertEqual(english.items.map(\.title), ["System default", "Русский", "English"])
        XCTAssertTrue(menu.items.contains { $0.title == "Open panel" })
        XCTAssertFalse(menu.items.contains { $0.title == "Настройки…" })
        english.performActionForItem(at: 1)
        XCTAssertEqual(app.options.language, .ru)
        XCTAssertEqual(app.settings?.title, "Настройки")
        XCTAssertTrue(editor === app.tool)
        XCTAssertEqual(editor.title, "Новая карточка")
        let russian = try languageMenu()
        XCTAssertTrue(menu.items.contains { $0.title == "Открыть панель" })
        russian.performActionForItem(at: 0)
        XCTAssertEqual(app.options.language, .system)
        _ = try languageMenu()
        let store = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let preferences = Options(store: store)
        preferences.language = .en
        XCTAssertEqual(Options(store: store).language, .en)
        XCTAssertEqual(AppLanguage.current.locale.identifier, "en_US")
    }

    func testAuthorLinksUseTheBundledChannelAvatar() throws {
        XCTAssertEqual(Product.authorChannel.absoluteString, "https://t.me/tiredaboutai")
        XCTAssertEqual(Product.authorWebsite.absoluteString, "https://tired.solutions/")
        let image = try XCTUnwrap(NSImage(named: "AuthorChannel"))
        XCTAssertGreaterThan(image.size.width, 72)
        XCTAssertEqual(image.size.width, image.size.height)
    }
}
