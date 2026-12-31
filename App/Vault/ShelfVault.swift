import AppKit
import Carbon.HIToolbox
import Combine
import os

/// Routes only the shelf. Protected content never becomes a normal Card or
/// a ClipQuery result. Each tab gets its own fixed five-minute authorization.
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
        case returning(Request)
        case moving(Request)
        case locked(VaultTab)
        case open(VaultTab)
        case failed(Request, String)
    }

    @Published private(set) var phase: Phase = .inactive
    @Published private(set) var tabs: [VaultTab] = []
    @Published private(set) var deadlines: [UUID: ContinuousClock.Instant] = [:]
    @Published private(set) var selected: UUID?
    @Published private(set) var expanded = false
    private weak var session: Session?
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    // Diagnostics are constant event names only, never clipboard data, board
    // names, authentication results from the OS, owner IDs, or key bytes.
    private let log = Logger(subsystem: "solutions.tired.Capyko", category: "BoardAccess")
    private var generation = UUID()
    private var observers = Set<AnyCancellable>()
    var focus: VaultWindow.Focus = .live

    var active: Bool { phase != .inactive }
    var busy: Bool {
        switch phase {
        case .authenticating, .returning, .moving: true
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
        case .moving(let request), .authenticating(let request), .returning(let request), .failed(let request, _): request.board.id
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
        for event in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification] {
            center.publisher(for: event, object: event == NSWindow.didBecomeKeyNotification ? owner.panel : nil)
                .sink { [weak self] _ in self?.resumeIfFocused() }.store(in: &observers)
        }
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
        // SecurityAgent can post the final activation change after Keychain
        // has already returned success. Keep the opaque gate until the app
        // AND its shelf actually have focus. No progress timer can reveal it.
        if case .returning = phase { return }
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
                // LA and Keychain can return before AppKit delivers key/active
                // notifications. Allow the last activation change to settle,
                // then request focus even if macOS selected the previous app.
                if !reuse, !session.offline { try await Task.sleep(for: .milliseconds(90)) }
                guard generation == token, session.model.isPresented, session.vault.hasGrant(for: target.id) else {
                    if generation == token { leave(force: true) }
                    return
                }
                phase = .returning(.open(target))
                if !session.offline { session.observeOutside() }
                restoreAfterPrompt()
                guard case .returning = phase else { return }
                deadline = Task { [weak self] in
                    // Activation is asynchronous. A later key notification can
                    // also finish this request. A timer alone never reveals data.
                    for delay in [80, 200, 400] {
                        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                        guard self?.generation == token, case .returning = self?.phase else { return }
                        self?.restoreAfterPrompt()
                    }
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    if self?.generation == token { self?.lockPending() }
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

    private func restoreAfterPrompt() {
        // AppKit sometimes sends the previous app’s activation 20 ms *after*
        // Keychain returns. A late transition must not dismiss the current tab.
        guard case .returning = phase, let session, session.model.isPresented else { return }
        if focus.state(session.panel) != .ready { focus.activate(session.panel) }
        resumeIfFocused()
    }

    private func lockPending() {
        let id = tabID
        leave(force: true)
        if let tab = tabs.first(where: { $0.id == id }) { phase = .locked(tab) }
    }

    func resumeIfFocused() {
        guard case .returning(let request) = phase,
              let session, session.model.isPresented, !session.model.masked,
              focus.state(session.panel) == .ready, session.vault.isUnlocked else { return }
        deadline?.cancel()
        deadline = nil
        guard case .open(let tab) = request, session.vault.scope == tab.id, session.vault.hasGrant(for: tab.id)
        else { lockPending(); return }
        log.debug("tab-opened")
        phase = .open(tab)
        selected = entries.first?.id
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
        deadline?.cancel()
        deadline = nil
        phase = .inactive
        expanded = false
        selected = nil
        if let session { session.panel.sharingType = session.options.hideDuringScreenSharing ? .none : .readOnly }
    }

    func closePreview() { expanded = false }

    func returnToHistory() {
        leave()
        session?.model.header.switchBoard(nil)
    }

    func manage(add: Bool) {
        guard case .open(let tab) = phase, let session, session.vault.isUnlocked,
              session.vault.hasGrant(for: tab.id) else { return }
        // Hand the authenticated session to the dedicated editor. Leaving
        // ordinary shelf navigation never implicitly authorizes this path.
        clear()
        session.privateBoards().show(board: tab.id, addText: add)
    }

    func select(_ id: UUID) {
        guard entries.contains(where: { $0.id == id }) else { return }
        selected = id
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
        if flags == .command {
            let numbers = [kVK_ANSI_1,kVK_ANSI_2,kVK_ANSI_3,kVK_ANSI_4,kVK_ANSI_5,kVK_ANSI_6,kVK_ANSI_7,kVK_ANSI_8,kVK_ANSI_9]
            if let index = numbers.firstIndex(of: code) { session.model.switchTab(index); return true }
            if code == kVK_ANSI_C, let selected { copy(selected); return true }
            if code == kVK_ANSI_N { manage(add: true); return true }
            if code == kVK_ANSI_F { session.model.header.search(""); return true }
            if code == kVK_ANSI_L, let tabID, !moving { lock(tabID); return true }
            return false
        }
        guard flags.isEmpty else { return false }
        switch code {
        case kVK_Escape:
            if expanded { expanded = false } else { leave() }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if event.isARepeat { return true }
            if let selected { copy(selected) } else { proceed() }
        case kVK_Space:
            if selected != nil && !event.isARepeat { expanded.toggle() }
        case kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow:
            let list = entries
            if let index = list.firstIndex(where: { $0.id == selected }) {
                let step = (code == kVK_UpArrow || code == kVK_LeftArrow) ? -1 : 1
                selected = list[min(max(0, index + step), list.count - 1)].id
            }
        default: return false
        }
        return true
    }
}
