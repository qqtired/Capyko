import Combine
import SwiftUI

@MainActor
final class VaultWindow: NSWindow, NSWindowDelegate {
    typealias Move = (UUID) async throws -> Void
    enum Phase { case locked, authenticating, awaitingFocus, open }
    private(set) var phase: Phase = .locked

    // A system authentication panel can resign the key window and deactivate
    // the app. A visible document in a different app or window is a real switch.
    struct Focus {
        enum State { case ready, returning, elsewhere }
        let state: @MainActor (NSWindow) -> State
        let activate: @MainActor (NSWindow) -> Void

        var sameVisibleShelf: @MainActor (NSWindow, pid_t?) -> Bool = { _, _ in false }

        static let live = Focus(state: { window in
            guard window.isVisible, !NSApp.isHidden else { return .elsewhere }
            if NSApp.isActive, window.isKeyWindow { return .ready }
            if let key = NSApp.keyWindow, key !== window, key.isVisible, !(key is NSPanel) {
                return .elsewhere
            }
            if let front = NSWorkspace.shared.frontmostApplication,
               front.processIdentifier != getpid(), front.activationPolicy == .regular {
                return .elsewhere
            }
            return .returning
        }, activate: { window in
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }, sameVisibleShelf: { window, origin in
            guard window is FloatingShelf, window.isVisible, window.isOnActiveSpace,
                  !window.isMiniaturized, !NSApp.isHidden, NSApp.modalWindow == nil else { return false }
            if let key = NSApp.keyWindow, key !== window, key.isVisible, !(key is NSPanel) { return false }
            // Only the app that was underneath the shelf when the user chose
            // this tab can still be in front. Never reveal over a third app.
            guard let front = NSWorkspace.shared.frontmostApplication,
                  front.activationPolicy == .regular else { return true }
            return front.processIdentifier == getpid() || front.processIdentifier == origin
        })
    }

    private let store: VaultStore
    private let copyClip: (ClipContent) -> Bool
    private let focus: Focus
    private struct Request {
        var move: Move?
        var board: UUID?
        var addText = false
    }
    private var request = Request()
    private var editorBoard: UUID?
    private var authentication: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var lockObserver: AnyCancellable?

    init(store: VaultStore, focus: Focus = .live, copy: @escaping (ClipContent) -> Bool) {
        self.store = store
        self.focus = focus
        copyClip = copy
        let size = CGSize(width: 780, height: 500)
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        delegate = self
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed
        sharingType = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = CGSize(width: 680, height: 400)
        showGate()
        center()
        lockObserver = store.$isUnlocked.removeDuplicates().sink { [weak self] unlocked in
            guard let self, !unlocked, phase == .open || phase == .awaitingFocus else { return }
            // The board timer also covers a scoped editor and its draft.
            phase = .locked
            contentView?.isHidden = true
            if let editorBoard, !store.tabs.contains(where: { $0.id == editorBoard }) {
                self.editorBoard = nil
                orderOut(nil)
            }
            request = Request(board: editorBoard)
            expiry?.cancel()
            showGate()
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(forceLock), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(applicationChanged),
                              name: NSWorkspace.didActivateApplicationNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(forceLock),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(deactivate),
                           name: NSApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(activate),
                           name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(forceLock),
                           name: NSApplication.didHideNotification, object: nil)
    }

    func showForMove(_ move: @escaping Move) { show(Request(move: move)) }
    func show(board: UUID, addText: Bool = false) { show(Request(board: board, addText: addText)) }
    func show() { show(Request()) }

    private func show(_ next: Request) {
        if phase == .authenticating { focus.activate(self); return }
        if let scope = store.scope, scope != next.board { lock() }
        editorBoard = next.board
        request = next
        let waiting = phase == .awaitingFocus
        focus.activate(self)
        guard phase != .authenticating, !(waiting && phase == .open) else { return }
        if store.isUnlocked {
            if phase == .open, next.board == nil, next.move == nil { return }
            awaitFocus()
        } else {
            unlock()
        }
    }

    func lock() {
        request = Request(board: editorBoard)
        reset()
    }

    private func reset(error: String? = nil) {
        authentication?.cancel()
        authentication = nil
        expiry?.cancel()
        expiry = nil
        phase = .locked
        contentView?.isHidden = true
        store.lock()
        showGate(error: error)
    }

    @objc private func forceLock(_ notification: Notification) {
        if phase == .locked { request = Request(board: editorBoard) } else { lock() }
    }

    @objc private func deactivate(_ notification: Notification) {
        if phase == .open { lock() }
    }

    @objc private func activate(_ notification: Notification) {
        if phase == .awaitingFocus, focus.state(self) == .returning { focus.activate(self) }
        presentIfFocused()
    }

    @objc private func applicationChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != getpid(), app.activationPolicy == .regular,
              focus.state(self) == .elsewhere else { return }
        // SecurityAgent may momentarily return to the previous foreground app.
        // Leave the opaque gate in place until the owner returns to this window.
        if phase == .open { lock() }
    }

    func windowDidBecomeKey(_ notification: Notification) { presentIfFocused() }
    func windowDidResignKey(_ notification: Notification) { deactivate(notification) }
    func windowWillClose(_ notification: Notification) {
        // A locked management window can coexist with a new session on the shelf.
        forceLock(notification)
    }

    private func unlock() {
        guard phase == .locked else { return }
        phase = .authenticating
        showGate()
        authentication = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                if let editorBoard {
                    guard let tab = store.tabs.first(where: { $0.id == editorBoard }) else { throw LibraryError.missingBoard }
                    try await store.unlock(tab: tab)
                } else {
                    try await store.unlock()
                }
                guard !Task.isCancelled else { return }
                authentication = nil
                awaitFocus()
                if phase == .awaitingFocus { resume() }
            } catch {
                guard !Task.isCancelled else { return }
                authentication = nil
                let message = error is CancellationError
                    ? tr("Вход отменён. Можно повторить попытку.", "Unlock canceled. You can try again.")
                    : error.localizedDescription
                reset(error: message)
                if focus.state(self) == .returning { focus.activate(self) }
            }
        }
    }

    // Authentication and activation are independent. Wait for both AppKit
    // notifications in either order. Never render private content on a timer.
    private func awaitFocus() {
        phase = .awaitingFocus
        if focus.state(self) == .ready { presentIfFocused(); return }
        showGate()
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, phase == .awaitingFocus else { return }
            reset(error: tr("Сеанс истёк. Войдите снова.", "Session expired. Unlock again."))
        }
    }

    private func resume() {
        guard phase == .awaitingFocus else { return }
        focus.activate(self)
        presentIfFocused()
    }

    private func presentIfFocused() {
        guard phase == .awaitingFocus, focus.state(self) == .ready else { return }
        guard store.isUnlocked else { reset(); return }
        phase = .open
        expiry?.cancel()
        expiry = nil
        let page = VaultPage(store: store, copy: copyClip, lock: { [weak self] in
                                 if let id = self?.store.scope { self?.store.revoke(id) }
                                 else { self?.store.lockAllBoards() }
                                 self?.lock()
                             },
                             move: request.move, board: request.board, addText: request.addText)
        request = Request()
        host(page)
    }

    private func showGate(error: String? = nil) {
        title = tr("Защищённые доски", "Protected Boards")
        host(VaultGate(phase: phase, error: error) { [weak self] in
            guard let self else { return }
            unlock()
        })
    }

    private func host<V: View>(_ view: V) {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        contentView = host
    }
}

struct VaultGate: View {
    let phase: VaultWindow.Phase
    let error: String?
    let proceed: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.rectangle.stack.fill")
                .font(.system(size: 42)).foregroundStyle(.tint)
            Text(tr("Защищённые доски", "Protected Boards")).font(.title2.bold())
            if phase == .authenticating {
                ProgressView().controlSize(.small)
                Text(tr("Подтвердите вход в окне macOS.", "Confirm in the macOS prompt."))
            } else if phase == .awaitingFocus {
                ProgressView().controlSize(.small)
            } else {
                if let error {
                    Text(verbatim: error).foregroundStyle(.secondary)
                } else {
                    Text(tr("Используйте Touch ID или пароль Mac.", "Use Touch ID or your Mac password."))
                        .foregroundStyle(.secondary)
                }
                Button(error == nil ? tr("Разблокировать", "Unlock") : tr("Повторить", "Try Again"), action: proceed)
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
