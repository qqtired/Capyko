import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Route directly to the foreground process. A focus or ownership change aborts
/// the pending paste instead of sending the shortcut to a different application.
enum DirectKey {
    static func accepts(_ target: pid_t, active: pid_t?, trusted: Bool, expected: Int?, current: Int?) -> Bool {
        trusted && target > 0 && target != getpid() && target == active && expected == current
    }

    @MainActor static func send(_ code: Int, to process: pid_t, written: Int? = nil) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        guard accepts(process, active: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      trusted: AXIsProcessTrusted(), expected: written,
                      current: written == nil ? nil : NSPasteboard.general.changeCount) else { return false }
        down.postToPid(process)
        up.postToPid(process)
        return true
    }
}

/// Reserve only the two requested shortcuts, and only while an eligible app is
/// frontmost. This does not monitor text entry. Ctrl-C stays a signal in terminals.
@MainActor
final class ControlKeys: NSObject {
    private var keys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var enabled = false
    private var watch: Timer?
    private var held = Set<UInt32>()
    private var generation: UInt32 = 0
    var failed: (() -> Void)?
    var forwardToQueue: (() -> Bool)?
    private var warned = false
    static let signature: OSType = 0x43704b79

    nonisolated static func eligible(_ id: String?) -> Bool {
        guard let id = id?.lowercased(), !id.isEmpty else { return false }
        let terminals = ["terminal", "iterm", "alacritty", "kitty", "wezterm", "ghostty", "warp",
                         "tabby", "hyper", "termius", "rio.", "ssh", "tmux", "royaltsx", "prompt",
                         "remoteDesktop".lowercased(), "vmware", "parallels", "screenSharing".lowercased()]
        return !terminals.contains(where: id.contains)
    }

    func configure(_ value: Bool) {
        if value != enabled {
            enabled = value
            warned = false
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            watch?.invalidate()
            watch = nil
            if value {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh),
                    name: NSWorkspace.didActivateApplicationNotification, object: nil)
                watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        }
        refresh()
    }

    @objc private func refresh() {
        let front = NSWorkspace.shared.frontmostApplication
        guard enabled, front?.processIdentifier != getpid(), Self.eligible(front?.bundleIdentifier),
              AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { releaseKeys(); return }
        guard keys.isEmpty else { return }
        guard register() else {
            releaseKeys()
            if !warned { warned = true; failed?() }
            return
        }
        warned = false
    }

    private func register() -> Bool {
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, ptr in
            guard let ptr, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                guard key.signature == ControlKeys.signature else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<ControlKeys>.fromOpaque(ptr).takeUnretainedValue()
                owner.press(key.id, down: GetEventKind(event) == kEventHotKeyPressed)
                return noErr
            }
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return false }
        generation &+= 256
        for code in [kVK_ANSI_C, kVK_ANSI_V] {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: generation | UInt32(code))
            guard RegisterEventHotKey(UInt32(code), UInt32(controlKey), id, GetApplicationEventTarget(),
                                      UInt32(kEventHotKeyExclusive), &ref) == noErr, let ref else { return false }
            keys.append(ref)
        }
        return true
    }

    private func press(_ id: UInt32, down: Bool) {
        guard down else { held.remove(id); return }
        guard held.insert(id).inserted, id & ~255 == generation,
              let app = NSWorkspace.shared.frontmostApplication, Self.eligible(app.bundleIdentifier),
              !IsSecureEventInputEnabled() else { return }
        if Int(id & 255) == kVK_ANSI_V, forwardToQueue?() == true { return }
        _ = DirectKey.send(Int(id & 255), to: app.processIdentifier)
    }

    private func releaseKeys() {
        for key in keys { UnregisterEventHotKey(key) }
        keys.removeAll()
        held.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    isolated deinit { configure(false) }
}
