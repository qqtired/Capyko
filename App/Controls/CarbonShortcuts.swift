import Carbon.HIToolbox

@MainActor
protocol ShortcutRegistering: AnyObject {
    var onPress: ((HotAction) -> Void)? { get set }
    /// Keep any existing binding for this action alive if registration fails.
    func register(_ key: ShortcutKey, for action: HotAction) throws(ShortcutError)
    func unregister(_ action: HotAction)
    func stop()
}

@MainActor
final class CarbonShortcuts: ShortcutRegistering {
    private struct Binding {
        let ref: EventHotKeyRef
        let id: UInt32
        var held = false
    }

    private static let signature: OSType = 0x54436C70 // TClp
    private var handler: EventHandlerRef?
    private var bindings: [HotAction: Binding] = [:]
    private var nextID: UInt32 = 0
    var onPress: ((HotAction) -> Void)?

    isolated deinit { stop() }

    func register(_ key: ShortcutKey, for action: HotAction) throws(ShortcutError) {
        if let error = key.validationError { throw error }
        guard !systemUses(key) else { throw .occupied }
        if handler == nil { try installHandler() }

        // A fresh ID ignores any queued event from a previous binding for this action.
        nextID &+= 1
        let identifier = EventHotKeyID(signature: Self.signature, id: nextID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(key.code), key.carbonFlags, identifier, GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &ref
        )
        guard status == noErr, let ref else {
            throw status == eventHotKeyExistsErr ? .occupied : .failed
        }
        unregister(action)
        bindings[action] = Binding(ref: ref, id: identifier.id)
    }

    func unregister(_ action: HotAction) {
        if let binding = bindings.removeValue(forKey: action) { UnregisterEventHotKey(binding.ref) }
    }

    func stop() {
        for action in HotAction.allCases { unregister(action) }
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func systemUses(_ key: ShortcutKey) -> Bool {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let items = array?.takeRetainedValue() as? [[String: NSNumber]] else { return false }
        return items.contains {
            $0[kHISymbolicHotKeyEnabled as String]?.boolValue == true
                && $0[kHISymbolicHotKeyCode as String]?.intValue == key.code
                && $0[kHISymbolicHotKeyModifiers as String]?.uint32Value == key.carbonFlags
        }
    }

    private func installHandler() throws(ShortcutError) {
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
            )
            guard status == noErr else { return status }
            let pressed = GetEventKind(event) == kEventHotKeyPressed
            // The application event target delivers keyboard events on the main thread.
            return MainActor.assumeIsolated {
                let owner = Unmanaged<CarbonShortcuts>.fromOpaque(context).takeUnretainedValue()
                return owner.receive(identifier, pressed: pressed)
            }
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw .failed }
    }

    private func receive(_ identifier: EventHotKeyID, pressed: Bool) -> OSStatus {
        guard identifier.signature == Self.signature,
              let action = bindings.first(where: { $0.value.id == identifier.id })?.key else {
            return OSStatus(eventNotHandledErr)
        }
        let wasHeld = bindings[action]?.held == true
        bindings[action]?.held = pressed
        if pressed && !wasHeld { onPress?(action) }
        return noErr
    }
}
