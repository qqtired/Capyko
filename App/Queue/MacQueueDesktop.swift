import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct QueueKeyLatch {
    private var held = false

    mutating func freshPress(down: Bool) -> Bool {
        defer { held = down }
        return down && !held
    }
}

/// Only Carbon's registered shortcut is observed. There is no stream of
/// keystrokes, accessibility tree traversal or prompting for permissions.
@MainActor
final class MacQueueDesktop: NSObject, QueueDesktop {
    private weak var queue: PasteQueue?
    private var panel: QueuePanel?
    private var permissionCheck: Timer?
    private var shortcut: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var hotKey = EventHotKeyID(signature: 0x54435156, id: 0) // TCQV
    private var keyLatch = QueueKeyLatch()

    var changeCount: Int { NSPasteboard.general.changeCount }
    var trusted: Bool { AXIsProcessTrusted() }

    var destination: pid_t? {
        guard !NSApp.isActive, NSApp.keyWindow == nil,
              let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated,
              app.processIdentifier > 0, app.processIdentifier != getpid() else { return nil }
        return app.processIdentifier
    }

    func show(_ queue: PasteQueue) {
        if panel == nil {
            self.queue = queue
            panel = QueuePanel()
            let local = NotificationCenter.default
            for event in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                          NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                local.addObserver(self, selector: #selector(activationChanged), name: event, object: nil)
            }
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(activationChanged),
                name: NSWorkspace.didActivateApplicationNotification, object: nil
            )
            // macOS has no public notification for Accessibility changes.
            permissionCheck = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.queue?.reconsiderMode() }
            }
            permissionCheck?.tolerance = 0.25
        }
        panel?.present(queue)
    }

    @objc private func activationChanged(_ note: Notification) {
        queue?.reconsiderMode()
    }

    func hide() {
        permissionCheck?.invalidate()
        permissionCheck = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        panel?.orderOut(nil)
        panel = nil
        queue = nil
    }

    func intercept(_ enabled: Bool) -> Bool {
        guard enabled else {
            if let shortcut { UnregisterEventHotKey(shortcut) }
            if let handler { RemoveEventHandler(handler) }
            shortcut = nil
            handler = nil
            keyLatch = QueueKeyLatch()
            return false
        }
        if shortcut != nil { return true }
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr
            else { return OSStatus(eventNotHandledErr) }

            return MainActor.assumeIsolated {
                let owner = Unmanaged<MacQueueDesktop>.fromOpaque(context).takeUnretainedValue()
                guard key.signature == owner.hotKey.signature, key.id == owner.hotKey.id else {
                    return OSStatus(eventNotHandledErr)
                }
                let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                if owner.keyLatch.freshPress(down: down) { owner.queue?.pastePressed() }
                return noErr
            }
        }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }

        hotKey.id &+= 1
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(cmdKey), hotKey,
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &shortcut)
        if result != noErr || shortcut == nil { return intercept(false) }
        return true
    }

    func postPaste(to target: pid_t, expecting written: Int) -> Bool {
        // Route directly to the receiving process, downstream of global shortcut
        // dispatch. Never inject a session-wide event or switch focus ourselves.
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        guard destination == target, trusted, changeCount == written else { return false }
        down.postToPid(target)
        up.postToPid(target)
        return true
    }

    isolated deinit {
        _ = intercept(false)
        if panel != nil { hide() }
    }
}
