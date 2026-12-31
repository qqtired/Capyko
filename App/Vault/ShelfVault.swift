import AppKit
import Carbon.HIToolbox
import Combine
import os

/// Only the open shelf has temporary card metadata. Protected content never
/// enters the public library, selection, queue, search or paste history.
@MainActor
final class ShelfVault: ObservableObject {
    enum Request: Equatable {
        case protect(Board)
        case open(VaultTab)
        case unprotect(VaultTab)
        var board: Board {
            switch self {
            case .protect(let board): board
            case .open(let tab), .unprotect(let tab): tab.board
            }
        }
    }

    enum Phase: Equatable {
        case inactive
        case authenticating(Request)
        case moving(Request)
        case locked(VaultTab)
        case open(VaultTab)
        case failed(Request, String)
    }

    @Published private(set) var phase: Phase = .inactive
    @Published private(set) var tabs: [VaultTab] = []
    @Published private(set) var deadlines: [UUID: ContinuousClock.Instant] = [:]
    @Published private(set) var selected: UUID?
    @Published private(set) var cards: [Card] = []
    var anchor: (id: UUID, center: CGPoint)?
    enum Editor: Equatable { case text, title(UUID) }
    @Published private(set) var editor: Editor?
    @Published var draft = ""
    @Published private(set) var editError: String?
    private weak var session: Session?
    private var task: Task<Void, Never>?
    // Diagnostics are constant event names only, never clipboard data, board
    // names, authentication results from the OS, owner IDs, or key bytes.
    private let log = Logger(subsystem: "solutions.tired.Capyko", category: "BoardAccess")
    private var generation = UUID()
    private var observers = Set<AnyCancellable>()
    var focus: VaultWindow.Focus = .live

    var active: Bool { phase != .inactive }
    var busy: Bool {
        switch phase {
        case .authenticating, .moving: true
        default: false
        }
    }
    var moving: Bool {
        if case .moving = phase { return true }
        return false
    }
    var opened: Bool {
        if case .open = phase { return true }
        return false
    }
    var tabID: UUID? {
        switch phase {
        case .inactive: nil
        case .open(let tab), .locked(let tab): tab.id
        case .moving(let request), .authenticating(let request), .failed(let request, _): request.board.id
        }
    }
    var entries: [VaultEntry] {
        guard case .open(let tab) = phase, let session, session.vault.isUnlocked, session.vault.hasGrant(for: tab.id),
              let board = session.vault.boards.first(where: { $0.id == tab.id && $0.tab == tab }) else { return [] }
        return board.entries
    }

    func attach(_ owner: Session) {
        session = owner
        owner.vault.$tabs.removeDuplicates().sink { [weak self] in self?.tabs = $0 }.store(in: &observers)
        owner.vault.$deadlines.removeDuplicates().sink { [weak self] in self?.deadlines = $0 }.store(in: &observers)
        owner.vault.$isUnlocked.removeDuplicates().sink { [weak self] unlocked in
            guard !unlocked, let self, case .open(let tab) = phase else { return }
            clear()
            if tabs.contains(tab) { phase = .locked(tab) }
        }.store(in: &observers)
        let center = NotificationCenter.default
        workspaceFocusChanges()
        center.publisher(for: NSWindow.didResignKeyNotification, object: owner.panel)
            .sink { [weak self] _ in self?.resign() }.store(in: &observers)
        center.publisher(for: NSApplication.didHideNotification)
            .sink { [weak self] _ in self?.leave() }.store(in: &observers)
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            workspace.publisher(for: event).sink { [weak self] _ in self?.deviceLocked() }.store(in: &observers)
        }
        DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.deviceLocked() }.store(in: &observers)
    }

    private func deviceLocked() {
        leave(force: true)
        session?.vault.endDeviceSession()
    }

    private func workspaceFocusChanges() {
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] notification in
                guard let self, let session, !session.offline,
                      let other = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      other.processIdentifier != getpid(), other.activationPolicy == .regular,
                      focus.state(session.panel) == .elsewhere else { return }
                workspaceDidSwitch()
            }.store(in: &observers)
    }

    func workspaceDidSwitch() {
        // macOS may activate another process for the login-keychain ACL
        // prompt *after* Touch ID succeeds. A focus event is not a cancellation.
        // Screen lock, explicit navigation and cancellation still invalidate it.
        if case .authenticating = phase {
            log.debug("workspace-change-during-prompt")
            return
        }
        resign()
    }

    func confirm(_ board: Board) {
        guard let session, session.model.isPresented, !busy,
              session.model.header.boards.contains(board) else { return }
        leave()
        session.closePreview()
        begin(.protect(board))
    }

    func unprotect(_ tab: VaultTab) {
        guard let session, !busy, session.model.header.privateTab(tab.id) == tab else { return }
        begin(.unprotect(tab))
    }

    func proceed() {
        switch phase {
        case .locked(let tab): begin(.open(tab))
        case .failed(let request, _): begin(request)
        default: break
        }
    }

    func open(_ tab: VaultTab) {
        if case .open(let current) = phase, current.id == tab.id { return }
        if case .moving = phase { return }
        guard !busy || tabID != tab.id else { return }
        begin(.open(tab))
    }

    private func begin(_ request: Request) {
        guard let session, session.model.isPresented, !session.model.masked else { return }
        if case .moving = phase { return }
        leave()
        session.closePreview()
        if let editor = session.protectedWindow {
            editor.lock()
            editor.orderOut(nil)
        }
        session.vault.lock()
        session.model.header.blur()
        session.panel.sharingType = .none
        let token = generation
        let origin = session.destination?.processIdentifier
        phase = .authenticating(request)
        task = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                try Task.checkCancellation()
                log.debug("request-start")
                let reuse: Bool
                switch request {
                case .open(let tab):
                    reuse = session.vault.hasGrant(for: tab.id)
                    try await session.vault.unlock(tab: tab)
                case .protect:
                    reuse = false
                    try await session.vault.unlock()
                case .unprotect(let tab):
                    reuse = false
                    try await session.vault.unlock(removingProtectionFrom: tab)
                    guard session.model.header.privateTab(tab.id) == tab else { throw LibraryError.missingBoard }
                }
                guard generation == token, !Task.isCancelled else { return }
                if reuse { log.debug("board-access-reused") }
                else { log.debug("store-ready") }
                let target: VaultTab
                switch request {
                case .protect(let board):
                    // The owner confirmed this exact action before LA. Saving a
                    // sealed board never displays contents and needs no key window.
                    phase = .moving(request)
                    try await session.transferToVault(board: board)
                    guard generation == token else { return }
                    guard let tab = tabs.first(where: { $0.id == board.id }) else { throw VaultError.read }
                    try session.vault.authorizeTab(tab)
                    target = tab
                    log.debug("protection-finished")
                case .unprotect(let tab):
                    phase = .moving(request)
                    try await session.restoreFromVault(tab)
                    guard generation == token else { return }
                    session.vault.lock()
                    log.debug("unprotection-finished")
                    clear()
                    if session.model.isPresented {
                        session.model.header.switchBoard(tab.id)
                        session.model.update(first: true)
                        if !session.offline { session.observeOutside(); focus.activate(session.panel) }
                    }
                    return
                case .open(let tab):
                    target = tab
                }
                // LocalAuthentication may reactivate the app underneath a floating
                // shelf. Let its trailing resign-key event pass. There is no
                // requirement that macOS grant this LSUIElement keyboard focus.
                if !reuse, !session.offline { try await Task.sleep(for: .milliseconds(90)) }
                guard generation == token else { return }
                guard session.model.isPresented, !session.model.masked,
                      session.vault.isUnlocked, session.vault.scope == target.id,
                      session.vault.hasGrant(for: target.id), tabID == target.id,
                      session.model.header.privateTab(target.id) == target else {
                    leave(force: true)
                    return
                }
                let hasFocus = focus.state(session.panel) == .ready
                guard hasFocus || focus.sameVisibleShelf(session.panel, origin) else {
                    log.debug("shelf-no-longer-visible")
                    lockPending()
                    return
                }
                if !session.offline { session.observeOutside() }
                phase = .open(target)
                reloadCards()
                log.debug("tab-opened")
                if !hasFocus {
                    focus.activate(session.panel)
                    if !session.offline, !NSApp.isActive { requestKeyboardFocus(for: session.panel, token: token) }
                }
            } catch {
                guard generation == token else { return }
                session.vault.lock()
                if error is CancellationError {
                    log.debug("request-cancelled")
                    if case .protect = request { leave(force: true) } else { lockPending() }
                    if !session.offline, session.model.isPresented { focus.activate(session.panel) }
                } else {
                    if error is VaultError { log.debug("store-error") }
                    else if error is LibraryError { log.debug("library-error") }
                    else { log.debug("transfer-error") }
                    phase = .failed(request, error.localizedDescription)
                    if !session.offline {
                        session.observeOutside()
                        if session.model.isPresented { focus.activate(session.panel) }
                    }
                }
            }
        }
    }

    // An accessory app cannot rely on NSApp.activate() being granted after
    // authentication. Ask Launch Services to foreground this running bundle
    // once, independently of displaying the already authorized tab.
    private func requestKeyboardFocus(for panel: NSPanel, token: UUID) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self, weak panel] app, _ in
            guard app?.processIdentifier == getpid() else { return }
            Task { @MainActor in
                guard let self, self.generation == token, self.opened, let panel, panel.isVisible,
                      self.session?.model.isPresented == true else { return }
                panel.makeKey()
            }
        }
    }

    private func lockPending() {
        let id = tabID
        leave(force: true)
        if let tab = tabs.first(where: { $0.id == id }) { phase = .locked(tab) }
    }

    func resign() {
        // Focus changes during LA are expected. After unlock, loss of focus
        // removes both the view and key material, even if the shelf is pinned.
        guard case .open(let tab) = phase else { return }
        leave()
        phase = .locked(tab)
    }

    func lock(_ id: UUID) {
        if tabID == id { lockPending() }
        session?.vault.revoke(id)
    }

    func leave(force: Bool = false) {
        guard active, force || !moving else { return }
        if busy { log.debug("pending-request-dismissed") }
        clear()
        session?.vault.lock()
    }

    private func clear() {
        generation = UUID()
        task?.cancel()
        task = nil
        if case .deletePrivate = session?.model.confirmation { session?.model.confirmation = nil }
        session?.closePreview()
        cancelEditor()
        anchor = nil
        cards = []
        phase = .inactive
        selected = nil
        if let session { session.panel.sharingType = session.options.hideDuringScreenSharing ? .none : .readOnly }
    }

    func togglePreview() {
        guard let session, opened, editor == nil else { return }
        if session.previewPendingOrVisible { session.closePreview() }
        else { session.showProtectedPreview() }
    }

    private func reloadCards(select id: UUID? = nil) {
        guard let tabID, opened else { return }
        let items = entries
        let ordered = items.filter { $0.starred == true } + items.filter { $0.starred != true }
        cards = ordered.map { $0.displayCard(on: tabID) }
        let target = id ?? selected
        selected = cards.first(where: { $0.id == target })?.id ?? cards.first?.id
    }

    func beginEditor(_ mode: Editor) {
        guard opened, editor == nil else { return }
        session?.closePreview()
        editError = nil
        if case .title(let id) = mode {
            guard let item = entries.first(where: { $0.id == id }) else { return }
            draft = item.title ?? ""
        } else { draft = "" }
        editor = mode
    }

    func cancelEditor() {
        editor = nil
        draft = ""
        editError = nil
    }

    func saveEditor() {
        guard opened, let id = tabID, let session, let editor else { return }
        do {
            switch editor {
            case .text:
                guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                let added = try session.vault.add(.init(kind: .text, text: draft), to: id)
                reloadCards(select: added)
            case .title(let entry):
                let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                try session.vault.updateEntry(entry, on: id) { $0.title = title.isEmpty ? nil : title }
                reloadCards(select: entry)
            }
            cancelEditor()
        } catch { if opened { editError = error.localizedDescription } }
    }

    func favorite(_ id: UUID) {
        guard opened, let session, let tabID else { return }
        do {
            try session.vault.updateEntry(id, on: tabID) { $0.starred = $0.starred != true }
            reloadCards()
        } catch { session.notice(error.localizedDescription) }
    }

    func requestDelete(_ id: UUID) {
        guard let session, entries.contains(where: { $0.id == id }) else { return }
        session.closePreview()
        session.model.confirmation = .deletePrivate(id)
    }

    func confirmDelete(_ id: UUID) {
        guard let session, session.model.confirmation == .deletePrivate(id), let tabID, opened else { return }
        session.model.confirmation = nil
        do {
            try session.vault.removeEntry(id, from: tabID)
            reloadCards()
        } catch { session.notice(error.localizedDescription) }
    }

    func menu(for id: UUID) -> NSMenu? {
        guard let card = cards.first(where: { $0.id == id }), let tabID, opened else { return nil }
        let menu = NSMenu()
        func item(_ title: String, _ symbol: String, _ action: @escaping (ShelfVault) -> Void) {
            menu.addItem(ActionItem(title, symbol: symbol) { [weak self] in
                guard let self, self.opened, self.tabID == tabID else { return }
                action(self)
            })
        }
        item(tr("Копировать", "Copy"), "doc.on.doc") { $0.copy(id) }
        item(tr("Предпросмотр", "Preview"), "eye") { $0.togglePreview() }
        item(tr("Переименовать", "Rename"), "character.cursor.ibeam") { $0.beginEditor(.title(id)) }
        menu.addItem(.separator())
        let star = card.starredIn.contains(tabID)
        item(star ? tr("Убрать из избранного", "Remove from favorites") : tr("В избранное", "Add to favorites"),
             star ? "star.slash" : "star") { $0.favorite(id) }
        item(tr("Удалить", "Delete"), "trash") { $0.requestDelete(id) }
        return menu
    }

    func returnToHistory() {
        leave()
        session?.model.header.switchBoard(nil)
    }

    func select(_ id: UUID) {
        guard id != selected, cards.contains(where: { $0.id == id }) else { return }
        selected = id
        session?.refreshPreview()
    }

    func copy(_ id: UUID) {
        guard let session, focus.state(session.panel) == .ready,
              let entry = entries.first(where: { $0.id == id }) else { return }
        if session.copyPrivate(entry.content) {
            session.notice(tr("Скопировано без записи в историю", "Copied outside history"))
            if !session.options.shelfPinned && !session.options.keepOpen { session.hideShelf() }
        } else { session.notice(tr("Не удалось скопировать", "Couldn’t copy")) }
    }

    func key(_ event: NSEvent) -> Bool {
        guard active, let session else { return false }
        if moving { return true }
        let code = Int(event.keyCode)
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if editor != nil {
            if code == kVK_Escape { cancelEditor(); return true }
            if code == kVK_Return && (flags == .command || editor != .text) { saveEditor(); return true }
            if code == kVK_ANSI_L && flags == .command, let tabID { lock(tabID); return true }
            return false
        }
        if flags == .command {
            let numbers = [kVK_ANSI_1,kVK_ANSI_2,kVK_ANSI_3,kVK_ANSI_4,kVK_ANSI_5,kVK_ANSI_6,kVK_ANSI_7,kVK_ANSI_8,kVK_ANSI_9]
            if let index = numbers.firstIndex(of: code) { session.model.switchTab(index); return true }
            if code == kVK_ANSI_C, let selected { copy(selected); return true }
            if code == kVK_ANSI_N { beginEditor(.text); return true }
            if code == kVK_ANSI_F { session.model.header.search(""); return true }
            if code == kVK_ANSI_L, let tabID, !moving { lock(tabID); return true }
            return false
        }
        guard flags.isEmpty else { return false }
        switch code {
        case kVK_Escape:
            if session.previewPendingOrVisible { session.closePreview() } else { leave() }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if event.isARepeat { return true }
            if let selected { copy(selected) } else { proceed() }
        case kVK_Space:
            if selected != nil && !event.isARepeat { togglePreview() }
        case kVK_Delete, kVK_ForwardDelete:
            if let selected, !event.isARepeat { requestDelete(selected) }
        case kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow:
            let list = cards
            if let index = list.firstIndex(where: { $0.id == selected }) {
                let step = (code == kVK_UpArrow || code == kVK_LeftArrow) ? -1 : 1
                select(list[min(max(0, index + step), list.count - 1)].id)
            }
        default: return false
        }
        return true
    }
}
