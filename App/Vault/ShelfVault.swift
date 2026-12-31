import AppKit
import Carbon.HIToolbox
import Combine

/// Routes only the shelf. Protected content never becomes a normal Card or
/// a ClipQuery result. A new tab selection requires fresh authentication.
@MainActor
final class ShelfVault: ObservableObject {
    enum Request: Equatable {
        case protect(Board)
        case open(VaultTab)
        var board: Board {
            switch self {
            case .protect(let board): board
            case .open(let tab): tab.board
            }
        }
    }

    enum Phase: Equatable {
        case inactive
        case confirm(Board)
        case authenticating(Request)
        case returning(Request)
        case moving(Board)
        case locked(VaultTab)
        case open(VaultTab)
        case failed(Request, String)
    }

    @Published private(set) var phase: Phase = .inactive
    @Published private(set) var tabs: [VaultTab] = []
    @Published private(set) var selected: UUID?
    @Published private(set) var expanded = false
    private weak var session: Session?
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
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
        case .confirm(let board), .moving(let board): board.id
        case .authenticating(let request), .returning(let request), .failed(let request, _): request.board.id
        }
    }
    var entries: [VaultEntry] {
        guard case .open(let tab) = phase, let session, session.vault.isUnlocked,
              let board = session.vault.boards.first(where: { $0.id == tab.id && $0.tab == tab }) else { return [] }
        return board.entries
    }

    func attach(_ owner: Session) {
        session = owner
        owner.vault.$tabs.removeDuplicates().sink { [weak self] in self?.tabs = $0 }.store(in: &observers)
        owner.vault.$isUnlocked.removeDuplicates().sink { [weak self] unlocked in
            if !unlocked, let self, self.opened { self.clear() }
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
            workspace.publisher(for: event).sink { [weak self] _ in self?.leave() }.store(in: &observers)
        }
        DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.leave() }.store(in: &observers)
    }

    private func workspaceFocusChanges() {
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] notification in
                guard let self, let session, !session.offline,
                      let other = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      other.processIdentifier != getpid(), other.activationPolicy == .regular,
                      focus.state(session.panel) == .elsewhere else { return }
                if busy && !moving { leave() } else { resign() }
            }.store(in: &observers)
    }

    func confirm(_ board: Board) {
        guard let session, session.model.isPresented, !busy,
              session.model.header.boards.contains(board) else { return }
        leave()
        session.closePreview()
        phase = .confirm(board)
    }

    func proceed() {
        switch phase {
        case .confirm(let board): begin(.protect(board))
        case .locked(let tab): begin(.open(tab))
        case .failed(let request, _): begin(request)
        case .returning:
            if let panel = session?.panel, focus.state(panel) != .ready { focus.activate(panel) }
            resumeIfFocused()
        default: break
        }
    }

    func open(_ tab: VaultTab) {
        if case .open(let current) = phase, current.id == tab.id { return }
        if case .returning = phase, tab.id == tabID { proceed(); return }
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
                try await session.vault.unlock()
                guard generation == token, !Task.isCancelled else { return }
                if case .open(let tab) = request {
                    guard session.vault.boards.contains(where: { $0.tab == tab && $0.id == tab.id }) else {
                        throw VaultError.read
                    }
                }
                // LA and Keychain can return before AppKit delivers key/active
                // notifications. Never show private content behind their sheets.
                phase = .returning(request)
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    if self?.generation == token { self?.leave() }
                }
                if !session.offline { session.observeOutside() }
                if focus.state(session.panel) == .returning { focus.activate(session.panel) }
                resumeIfFocused()
            } catch {
                guard generation == token else { return }
                session.vault.lock()
                if error is CancellationError { leave() }
                else { phase = .failed(request, error.localizedDescription) }
            }
        }
    }

    func resumeIfFocused() {
        guard case .returning(let request) = phase,
              let session, session.model.isPresented, !session.model.masked,
              focus.state(session.panel) == .ready, session.vault.isUnlocked else { return }
        deadline?.cancel()
        deadline = nil
        switch request {
        case .open(let tab):
            phase = .open(tab)
            selected = entries.first?.id
        case .protect(let board):
            phase = .moving(board)
            let token = generation
            task = Task { [weak self, weak session] in
                guard let self, let session else { return }
                do {
                    try await session.transferToVault(board: board)
                    guard self.generation == token else { return }
                    session.vault.lock()
                    guard let tab = self.tabs.first(where: { $0.id == board.id }) else { self.leave(); return }
                    self.phase = .locked(tab)
                } catch {
                    guard self.generation == token else { return }
                    session.vault.lock()
                    self.phase = .failed(request, error.localizedDescription)
                }
            }
        }
    }

    func resign() {
        // Focus changes during LA are expected. After unlock, loss of focus
        // removes both the view and key material, even if the shelf is pinned.
        guard case .open(let tab) = phase else { return }
        leave()
        phase = .locked(tab)
    }

    func leave() {
        guard active else { return }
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
        guard case .open(let tab) = phase, let session, session.vault.isUnlocked else { return }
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
        let code = Int(event.keyCode)
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command {
            let numbers = [kVK_ANSI_1,kVK_ANSI_2,kVK_ANSI_3,kVK_ANSI_4,kVK_ANSI_5,kVK_ANSI_6,kVK_ANSI_7,kVK_ANSI_8,kVK_ANSI_9]
            if let index = numbers.firstIndex(of: code) { session.model.switchTab(index); return true }
            if code == kVK_ANSI_C, let selected { copy(selected); return true }
            if code == kVK_ANSI_N { manage(add: true); return true }
            if code == kVK_ANSI_F { session.model.header.search(""); return true }
            if code == kVK_ANSI_L { resign(); return true }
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
