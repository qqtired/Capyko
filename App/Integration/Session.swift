import Combine
import SwiftUI
import Carbon.HIToolbox

@MainActor
final class Session: NSObject, ObservableObject {
    static weak var active: Session?
    let demo: Bool
    let options: Options
    let library: ClipLibrary
    let snippets: SnippetController
    let vault: VaultStore
    var snippetWindow: UtilityWindow?
    var protectedWindow: VaultWindow?
    let imageText: ImageTextIndex
    let transfer: ClipTransfer
    let shortcuts: ShortcutCenter
    let control = ControlKeys()
    let queue = PasteQueue()
    let model: ShelfModel
    let panel: FloatingShelf
    let feedback = Notice()
    @Published var revision = 0
    var settings: UtilityWindow?
    @Published var settingsPage: PreferencesPage = .general {
        didSet {
            if oldValue != settingsPage { updateAppearancePreview() }
        }
    }
    var appearanceLayout: AppearanceLayout?
    var tour: Session?
    var preparedSample: Session?
    var samplePurpose: SamplePurpose?
    private(set) var offline = false
    var tourStart: Task<Void, Never>?
    var welcome: UtilityWindow?
    var tool: UtilityWindow?
    weak var templateDraft: TemplateDraft?
    var preview: NSPanel?
    var previewTask: Task<Void, Never>?
    var previewID: UUID?
    var previewPendingOrVisible: Bool { previewID != nil || preview != nil }
    var destination: NSRunningApplication?
    var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    var latest: [Card] = []
    var archiveTask: Task<Void, Never>?
    var progressWindow: NSPanel?
    var pendingPaste: Task<Void, Never>?
    var copyTask: Task<Void, Never>?
    private var observers = Set<AnyCancellable>()
    private var localKeys: Any?
    private var outside: Any?
    private var deactivation: Task<Void, Never>?
    private var pauseTimer: Timer?
    private var retention: Timer?
    private var oldExpiry: Expiry?
    private var oldCount = 0
    private var previousLanguage: AppLanguage?
    private var oldExtent: CGFloat?
    private var oldPosition: ShelfPosition?
    private var started = false
    private var running = false
    private var lastRecord: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var lastContentUpdate: Task<Void, Never>?
    private var imageIndex: Task<Void, Never>?

    static func directory() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        return root.appendingPathComponent(Bundle.main.bundleIdentifier ?? "solutions.tired.Capyko", isDirectory: true)
    }

    init(demo: Bool, testingBoard: NSPasteboard? = nil, testingVault: VaultStore? = nil) throws {
        self.demo = demo
        let defaults = demo ? UserDefaults(suiteName: "demo-\(UUID().uuidString)")! : .standard
        let directory = demo ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) : try Self.directory()
        options = Options(store: defaults)
        snippets = SnippetController(store: defaults)
        vault = (demo ? testingVault : nil) ?? VaultStore(directory: directory)
        library = try ClipLibrary(directory: directory)
        imageText = ImageTextIndex(library: library)
        model = ShelfModel(library: library, preferences: defaults)
        panel = FloatingShelf(model: model, options: options)
        shortcuts = ShortcutCenter(defaults: defaults)
        transfer = ClipTransfer(board: demo ? (testingBoard ?? NSPasteboard.withUniqueName()) : .general)
        super.init()
        if !demo || testingVault != nil { model.protection.attach(self) }
    }

    func start(offline: Bool = false) {
        self.offline = demo && offline
        started = true
        options.onChange = { [weak self] in self?.syncOptions() }
        options.onTintChange = { [weak self] in self?.syncSamples() }
        model.notice = { [weak self] in self?.notice($0) }
        model.changed = { [weak self] in self?.contentChanged() }
        model.deleted = { [weak self] in self?.queue.forget($0) }
        model.perform = { [weak self] in self?.action($0) }
        model.primaryChanged = { [weak self] in self?.refreshPreview() }
        imageText.onChange = { [weak self] in
            guard let self, model.isPresented, !model.query.search.isEmpty else { return }
            model.update()
        }
        panel.onUserHeight = { [weak self] height, commit in
            self?.shelfResized(height, commit: commit)
        }
        shortcuts.onPress = { [weak self] in self?.hotkey($0) }
        shortcuts.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.syncOptions()
        }.store(in: &observers)
        control.forwardToQueue = { [weak self] in
            guard let self, self.queue.active, self.queue.mode == .automatic else { return false }
            self.queue.pastePressed()
            return true
        }
        control.failed = { [weak self] in
            self?.notice(tr("⌃C или ⌃V заняты. Используйте ⌘C и ⌘V.", "⌃C or ⌃V is in use. Use ⌘C and ⌘V."))
        }
        transfer.onCapture = { [weak self] item, source in
            self?.record(item, source: source)
        }
        transfer.onError = { [weak self] message in self?.notice(message) }
        queue.onNotice = model.notice
        queue.onEdit = { [weak self] card in self?.edit(card) }
        queue.onLatest = { [weak self] in (try? await self?.library.latest(limit: 30)) ?? [] }
        queue.onLoad = { [weak self] card, before in
            guard let self else { throw CancellationError() }
            do {
                let value = try await library.resolve([card.id])
                try Task.checkCancellation()
                guard queue.canWrite(card) else { throw CancellationError() }
                let count = try transfer.write(value, plain: false, expecting: before)
                promote(card.id)
                return count
            } catch LibraryError.missingClip { throw CocoaError(.fileNoSuchFile) }
        }
        queue.onChange = { [weak self] in self?.statusChanged() }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.options.resumeIfDue() }
            .store(in: &observers)
        if self.offline { return }
        // While pinned, each return to the panel can originate in a different app.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] notification in
                guard let self, self.options.shelfPinned, !self.presentingAuthentication,
                      self.model.isPresented || self.samplePurpose == .empty,
                      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.processIdentifier != getpid() else { return }
                self.destination = app
            }.store(in: &observers)
        localKeys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.flagsChanged,.scrollWheel,.leftMouseDown,.rightMouseDown]) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.appearanceLayout != nil { self.arrangeAppearancePreview(); return }
                let session = self.tour ?? self
                guard session.model.isPresented, let screen = session.panel.screen ?? NSScreen.atPointer else { return }
                session.panel.align(options: session.options, on: screen)
                session.refreshPreview()
            }.store(in: &observers)
        if demo {
            installMainMenu()
            Task {
                do {
                    try await DemoLibrary.populate(library)
                    showShelf()
                } catch { notice(error.localizedDescription) }
            }
            return
        }
        shortcuts.start()
        syncOptions()
        if options.wasWelcomed { beginRecording() } else { showWelcome() }
    }

    func beginRecording() {
        guard !running && !demo else { return }
        running = true
        Session.active = self
        installToolObservers(in: &observers)
        snippets.start { [weak self] bundle in
            guard let self else { return true }
            return self.options.paused || self.vault.isUnlocked || self.vault.isUnlocking ||
                ClipTransfer.blocked(bundle, excluded: self.options.excluded)
        }
        transfer.start()
        imageText.configure(enabled: options.searchImageText)
        imageIndex = Task(priority: .utility) { [weak self, library] in
            do { try await library.indexImages() }
            catch { self?.model.report(error) }
        }
        contentChanged()
        retention = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
    }

    func syncOptions() {
        guard started else { return }
        let retranslate = previousLanguage != options.language
        previousLanguage = options.language
        if retranslate && (!demo || localKeys != nil) { installMainMenu() }
        if retranslate, let purpose = samplePurpose, tour?.options.language != options.language {
            endTour(openHistory: false)
            preparedSample?.stop()
            preparedSample = nil
            presentSamples(purpose)
        }
        syncSamples()
        transfer.excluded = options.excluded
        transfer.paused = options.paused
        if running { snippets.refresh() }
        snippetWindow?.apply(options)
        snippetWindow?.title = tr("Сниппеты", "Snippets")
        scheduleResume()
        if running { imageText.configure(enabled: options.searchImageText) }
        if !demo { control.configure(options.controlKeys && options.wasWelcomed) }
        queue.configure(dark: options.appearance.dark, hiddenFromSharing: options.hideDuringScreenSharing,
                        shortcut: shortcuts.isActive(.nextStack) ? shortcuts.label(.nextStack) : "")
        if options.hideIcon && !shortcuts.isActive(.shelf) {
            options.hideIcon = false
            return
        }
        statusChanged()
        for window in [panel, settings, preview, tool, welcome].compactMap({ $0 }) {
            window.apply(options)
        }
        if model.protection.active {
            panel.sharingType = .none
            preview?.sharingType = .none
        }
        if retranslate {
            panel.contentView?.needsDisplay = true
            settings?.title = tr("Настройки", "Settings")
            if let tool, let title = tool.localizedTitle { tool.title = title() }
            protectedWindow?.title = tr("Защищённые доски", "Protected Boards")
            if preview != nil {
                if model.protection.opened { showProtectedPreview() }
                else if let card = model.primary { showPreview(card) }
            }
        }
        let resized = oldExtent != options.shelfExtent || oldPosition != options.shelfPosition
        let toolLevel: NSWindow.Level = options.shelfPinned && model.isPresented ? .floating : .normal
        settings?.level = toolLevel
        protectedWindow?.level = toolLevel
        snippetWindow?.level = toolLevel
        protectedWindow?.appearance = options.appearance.dark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
        if appearanceLayout != nil {
            panel.hidesOnDeactivate = !options.shelfPinned
            if resized { arrangeAppearancePreview(); refreshPreview() }
            if model.hints != options.showHints { model.hints = options.showHints }
        } else if model.isPresented && resized, let screen = panel.screen {
            panel.align(options: options, on: screen)
            refreshPreview()
        }
        oldExtent = options.shelfExtent
        oldPosition = options.shelfPosition
        if oldExpiry != options.expiry || oldCount != options.maxCount {
            oldExpiry = options.expiry
            oldCount = options.maxCount
            if running { prune() }
        }
    }

    func shelfResized(_ height: CGFloat, commit: Bool) {
        let shelf = tour?.panel ?? panel
        if appearanceLayout != nil {
            arrangeAppearancePreview(height: shelf.extent)
        } else if samplePurpose == .welcome, let welcome, let screen = welcome.screen {
            let frame = AppearanceLayout.frame(welcome.frame, above: shelf.frame, in: screen.visibleFrame)
            if frame != welcome.frame { welcome.setFrame(frame, display: true) }
        }
        (tour ?? self).refreshPreview()
        if commit {
            if shelf === tour?.panel && samplePurpose == .welcome { options.shelfHeight = height }
            else if options.shelfExtent != height { options.shelfExtent = height }
        }
    }

    func enforceRetention() async throws -> Int {
        let cap = options.maxCount
        guard options.expiry != .forever || cap > 0 || options.maxBytes > 0 else { return 0 }
        return try await library.prune(olderThan: options.expiry.cutoff(), maxCount: cap > 0 ? cap : nil,
                                       maxBytes: options.maxBytes)
    }

    func prune() {
        guard options.expiry != .forever || options.maxCount > 0 || options.maxBytes > 0 else { return }
        Task {
            do {
                if try await enforceRetention() > 0 {
                    contentChanged(checkPolicy: false)
                    model.update()
                    await refreshQueue()
                }
            } catch { model.report(error) }
        }
    }

    func refreshQueue() async {
        for card in queue.ordered {
            do { queue.updated(try await library.card(card.id)) }
            catch LibraryError.missingClip { queue.forget([card.id]) }
            catch { model.report(error); return }
        }
    }

    private func record(_ item: ClipContent, source: ClipSource?) {
        guard !options.ignoredTypes.contains(item.kind) else { return }
        let manual = options.paused
        let previous = lastRecord
        lastRecord = Task {
            await previous?.value
            do {
                let card = try await library.add(item, source: source)
                queue.captured(card)
                contentChanged()
                if model.isPresented {
                    model.update()
                    model.refreshLists()
                }
                if manual { notice(tr("Сохранено. Запись на паузе.", "Saved. Recording is still paused.")) }
            } catch { model.report(error) }
        }
    }

    func flushCapture() async {
        await transfer.flush()
        await lastRecord?.value
    }

    func contentChanged(checkPolicy: Bool = true) {
        if checkPolicy { prune() }
        imageText.changed()
        revision &+= 1
        lastContentUpdate?.cancel()
        lastContentUpdate = Task {
            do {
                let items = try await library.latest(limit: 10)
                guard !Task.isCancelled else { return }
                latest = items
                if !items.isEmpty { didReceivePersonalHistory() }
            } catch { model.report(error) }
        }
    }

    func didReceivePersonalHistory() {
        guard options.showExamplesWhileEmpty else { return }
        options.showExamplesWhileEmpty = false
        if samplePurpose == .empty {
            endTour(openHistory: !offline && NSApp.isActive)
        } else if samplePurpose == .appearance {
            endTour(openHistory: false)
            model.masked = options.hideDuringScreenSharing
            model.open()
            panel.present(options: options, alongside: settings)
        }
    }

    func notice(_ message: String) {
        guard !demo || panel.isVisible else { return }
        feedback.show(message, above: model.isPresented ? panel : nil)
    }

    func stop() {
        model.playback.stop()
        endTour(openHistory: false)
        preparedSample?.stop()
        preparedSample = nil
        imageIndex?.cancel()
        imageText.stop()
        if Session.active === self { Session.active = nil }
        opening?.cancel()
        started = false
        running = false
        archiveTask?.cancel()
        model.protection.leave(force: true)
        snippets.stop()
        snippetWindow?.close()
        protectedWindow?.lock()
        protectedWindow?.close()
        vault.endDeviceSession()
        transfer.stop()
        shortcuts.stop()
        control.configure(false)
        queue.stop()
        retention?.invalidate()
        pauseTimer?.invalidate()
        pauseTimer = nil
        deactivation?.cancel()
        pendingPaste?.cancel()
        copyTask?.cancel()
        previewTask?.cancel()
        observers.removeAll()
        if let localKeys { NSEvent.removeMonitor(localKeys) }
        removeOutside()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    func reopen() {
        if model.isPresented, model.protection.opened {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        if welcome != nil { showWelcome(); return }
        if samplePurpose == .appearance { settings?.bringForward(); return }
        if let tour { tour.panel.makeKeyAndOrderFront(nil); return }
        if !options.wasWelcomed && !demo { showWelcome(); return }
        if let tool { tool.bringForward() }
        else if let settings { settings.bringForward() }
        else if !model.isPresented { showShelf() }
    }

    private var presentingAuthentication: Bool {
        model.protection.busy || vault.isUnlocking ||
            protectedWindow?.phase == .authenticating || protectedWindow?.phase == .awaitingFocus
    }

    func resigned() {
        deactivation?.cancel()
        guard !presentingAuthentication else { return }
        model.protection.resign()
        guard model.isPresented || tour != nil else { return }
        // A field editor, menu or popover can temporarily take focus during a click.
        // A local mouse event or a new presentation cancels the pending dismissal.
        deactivation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, !presentingAuthentication, !NSApp.isActive, tool == nil, NSApp.modalWindow == nil,
                  appearanceLayout == nil, samplePurpose != .welcome, samplePurpose != .appearance else { return }
            if options.shelfPinned, model.isPresented || samplePurpose == .empty {
                (tour ?? self).closePreview()
                return
            }
            if let tour, tour.panel.isVisible { endTour(openHistory: false) }
            else if model.isPresented { hideShelf(restore: false) }
        }
    }

    func showShelf() {
        guard !model.isPresented, opening == nil, tour == nil else { return }
        if !demo && !options.wasWelcomed { showWelcome(); return }
        if let tool { tool.bringForward(); return }
        if let welcome { welcome.bringForward(); return }
        if !demo && !options.hasSeenTour && !IsSecureEventInputEnabled() { showTour(); return }
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() {
            destination = app
        } else if !NSApp.isActive { destination = nil }
        pendingPaste?.cancel()
        opening = Task {
            await flushCapture()
            if !demo, options.showExamplesWhileEmpty, vault.tabs.isEmpty {
                let empty = (try? await library.stats().count) == 0
                guard !Task.isCancelled else { return }
                if empty {
                    opening = nil
                    presentSamples(.empty)
                    return
                }
                options.showExamplesWhileEmpty = false
            }
            guard !Task.isCancelled else { return }
            opening = nil
            model.masked = options.hideDuringScreenSharing
            model.open()
            panel.present(options: options)
            observeOutside()
        }
    }

    func observeOutside() {
        removeOutside()
        let opened = ProcessInfo.processInfo.systemUptime
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, outside != nil, event.timestamp >= opened else { return }
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            outsideMouseDown(at: point)
        }
    }

    func outsideMouseDown(at point: CGPoint) {
        guard !presentingAuthentication else { return }
        guard model.isPresented, tool == nil, appearanceLayout == nil, NSApp.modalWindow == nil else { return }
        if panel.frame.contains(point) || preview?.frame.contains(point) == true ||
            panel.childWindows?.contains(where: { $0.isVisible && $0.frame.contains(point) }) == true {
            deactivation?.cancel()
            return
        }
        model.protection.resign()
        if options.shelfPinned { closePreview() }
        else { hideShelf(restore: false) }
    }

    private func removeOutside() {
        deactivation?.cancel()
        if let outside { NSEvent.removeMonitor(outside) }
        outside = nil
    }

    func hideShelf(restore: Bool = true, immediate: Bool = false) {
        opening?.cancel()
        opening = nil
        guard model.isPresented else { return }
        removeOutside()
        copyTask?.cancel()
        closePreview()
        let animate = !immediate && !options.reduceMotion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.close(keepFrame: animate)
        panel.dismiss(animated: animate)
        if animate {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(175))
                if self?.panel.isVisible == false { self?.model.releaseCards() }
            }
        }
        if restore, let target = destination, !target.isTerminated,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            NSApp.yieldActivation(to: target)
            target.activate()
        }
        destination = nil
    }

    func hotkey(_ key: HotAction) {
        if !options.wasWelcomed && !demo { showWelcome(); return }
        if let welcome { welcome.bringForward(); return }
        if samplePurpose == .appearance { settings?.bringForward(); return }
        if tour != nil, key == .shelf || key == .alternateShelf {
            endTour(openHistory: samplePurpose == .lesson)
            return
        }
        if let tool { tool.bringForward(); return }
        switch key {
        case .shelf, .alternateShelf:
            if appearanceLayout != nil { settings?.bringForward(); return }
            model.isPresented || opening != nil ? hideShelf() : showShelf()
        case .nextBoard: model.isPresented ? model.nextTab() : showShelf()
        case .stack: queue.toggle()
        case .nextStack: queue.takeNext()
        case .pause: togglePause()
        case .capture: transfer.captureOnce()
        case .latest: pasteLatest()
        case .plain: pasteClipboardText()
        }
    }

    private func scheduleResume() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        guard options.paused, let date = options.pauseUntil else { return }
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.options.resumeIfDue()
                if self.options.paused { self.scheduleResume() }
            }
        }
        pauseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func togglePause() {
        options.paused.toggle()
        notice(options.paused ? tr("Запись приостановлена", "Recording paused") : tr("Запись возобновлена", "Recording resumed"))
    }

    func handle(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown || event.type == .rightMouseDown { deactivation?.cancel() }
        if let tour {
            guard shortcuts.recording == nil else { return false }
            if tour.model.confirmation != nil && event.type == .keyDown {
                if Int(event.keyCode) == kVK_Escape { tour.model.confirmation = nil; return true }
                return [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode))
            }
            if samplePurpose == .welcome, event.type == .keyDown, event.window === welcome,
               [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode)), !(welcome?.firstResponder is NSTextView) {
                if !event.isARepeat { tour.model.requestExampleRemoval() }
                return true
            }
            if samplePurpose == .welcome, event.type == .keyDown, event.window === welcome,
               event.modifierFlags.intersection(ShortcutKey.modifiers) == .command,
               Int(event.keyCode) == kVK_ANSI_C, !(welcome?.firstResponder is NSTextView) {
                if !event.isARepeat { copyExample(tour, plain: false) }
                return true
            }
            guard !tour.panel.previewOnly else { return false }
            return tour.handle(event)
        }
        if event.type == .keyDown, options.controlKeys, shortcuts.recording == nil,
           event.modifierFlags.intersection([.control,.command,.option,.shift]) == .control,
           let responder = (event.window ?? NSApp.keyWindow)?.firstResponder as? NSTextView {
            if Int(event.keyCode) == kVK_ANSI_C { responder.copy(nil); return true }
            if Int(event.keyCode) == kVK_ANSI_V && responder.isEditable { responder.paste(nil); return true }
        }
        guard model.isPresented, tool == nil, NSApp.modalWindow == nil, shortcuts.recording == nil else { return false }
        if event.type == .flagsChanged {
            guard appearanceLayout == nil else { return false }
            let held = event.modifierFlags.contains(.command)
            if model.hints != held { model.hints = held }
            return false
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if let settings, event.window === settings, appearanceLayout == nil, !options.shelfPinned {
                hideShelf(restore: false)
            }
            return false
        }
        if event.type == .scrollWheel { return event.window === panel && panel.horizontalWheel(event) }
        guard event.type == .keyDown, let window = event.window ?? NSApp.keyWindow,
              window === panel || window === preview else { return false }
        if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        // Live Text, selectable preview text and the field editor own copy while focused.
        if model.confirmation != nil {
            return model.key(event, preview: previewPendingOrVisible, vertical: options.shelfPosition.isSide) { self.closePreview() }
        }
        if model.protection.active { return model.protection.key(event) }
        if window === preview {
            if model.lesson != nil { model.playback.takeControl() }
            switch Int(event.keyCode) {
            case kVK_Escape, kVK_Space: closePreview(); return true
            case kVK_UpArrow, kVK_DownArrow:
                if !options.shelfPosition.isSide || !event.modifierFlags.intersection([.command,.option,.shift,.control]).isEmpty { return false }
            case kVK_LeftArrow, kVK_RightArrow:
                if !event.modifierFlags.intersection([.command,.option,.shift,.control]).isEmpty { return false }
            default: return false
            }
        }
        if model.masked {
            if Int(event.keyCode) == kVK_Escape { hideShelf(); return true }
            return false
        }
        return model.key(event, preview: previewPendingOrVisible, vertical: options.shelfPosition.isSide) { self.closePreview() }
    }
}
