import SwiftUI

/// The locked window never hosts board views. Authentication may temporarily
/// take key status, so do not mount the unlocked UI until focus has returned.
@MainActor
final class VaultWindow: NSWindow, NSWindowDelegate {
    enum Move {
        case card((UUID) async throws -> Void)
        case board(String, () async throws -> Void)
    }
    private let store: VaultStore
    private let copyClip: (ClipContent) -> Bool
    private var pendingMove: Move?
    private var authentication: Task<Void, Never>?

    init(store: VaultStore, copy: @escaping (ClipContent) -> Bool) {
        self.store = store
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
        showLocked()
        center()

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(forceLock), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(forceLock),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(deactivate),
            name: NSApplication.willResignActiveNotification, object: nil)
    }

    func showForMove(_ move: @escaping (UUID) async throws -> Void) {
        show(request: .card(move))
    }

    func showForBoard(name: String, move: @escaping () async throws -> Void) {
        show(request: .board(name, move))
    }

    func show() { show(request: nil) }

    private func show(request: Move?) {
        pendingMove = request
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        if store.isUnlocked && authentication == nil {
            if pendingMove != nil { presentBoards() }
        } else {
            unlock()
        }
    }

    func lock() {
        authentication?.cancel()
        authentication = nil
        pendingMove = nil
        contentView?.isHidden = true
        store.lock()
        showLocked()
    }

    @objc private func forceLock(_ notification: Notification) { lock() }

    @objc private func deactivate(_ notification: Notification) {
        if store.isUnlocked { lock() }
    }

    func windowDidResignKey(_ notification: Notification) { deactivate(notification) }
    func windowWillClose(_ notification: Notification) { lock() }

    private func unlock() {
        guard authentication == nil else { return }
        showLocked(busy: true)
        authentication = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await store.unlock()
                guard !Task.isCancelled else { return }
                // LocalAuthentication can complete before AppKit reactivates us.
                for _ in 0..<12 where !isKeyWindow || !NSApp.isActive {
                    try await Task.sleep(for: .milliseconds(25))
                }
                authentication = nil
                guard isVisible, isKeyWindow, NSApp.isActive, store.isUnlocked else { lock(); return }
                presentBoards()
            } catch {
                guard !Task.isCancelled else { return }
                authentication = nil
                store.lock()
                if error is CancellationError { pendingMove = nil }
                showLocked(error: error is CancellationError ? nil : error.localizedDescription)
            }
        }
    }

    private func presentBoards() {
        let page = VaultPage(store: store, copy: copyClip, lock: { [weak self] in self?.lock() }, move: pendingMove)
        pendingMove = nil
        host(page)
    }

    private func showLocked(busy: Bool = false, error: String? = nil) {
        title = tr("Защищённые доски", "Protected Boards")
        host(VaultGate(busy: busy, error: error, unlock: { [weak self] in self?.unlock() }))
    }

    private func host<V: View>(_ view: V) {
        let host = NSHostingView(rootView: view.environment(\.locale, AppLanguage.current.locale))
        host.sizingOptions = []
        contentView = host
    }
}

private struct VaultGate: View {
    let busy: Bool
    let error: String?
    let unlock: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.rectangle.stack.fill")
                .font(.system(size: 42)).foregroundStyle(.tint)
            Text(tr("Защищённые доски", "Protected Boards")).font(.title2.bold())
            Text(tr("Чтобы открыть доски, используйте Touch ID или пароль Mac.",
                    "Use Touch ID or your Mac password to open your boards."))
                .foregroundStyle(.secondary)
            if let error { Text(verbatim: error).foregroundStyle(.red) }
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Button(tr("Разблокировать", "Unlock"), action: unlock)
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
