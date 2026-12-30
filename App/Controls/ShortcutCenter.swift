import AppKit
import Carbon.HIToolbox
import Combine

@MainActor
final class ShortcutCenter: ObservableObject {
    private let defaults: UserDefaults
    private let registrar: ShortcutRegistering
    private var running = false
    @Published private var requested: [HotAction: ShortcutKey] = [:]
    @Published private var active: [HotAction: ShortcutKey] = [:]
    @Published private var failures: [HotAction: ShortcutError] = [:]
    @Published private(set) var recording: HotAction?
    @Published private(set) var recordingError: ShortcutError?
    var onPress: ((HotAction) -> Void)?

    convenience init(defaults: UserDefaults) {
        self.init(defaults: defaults, registrar: CarbonShortcuts())
    }

    init(defaults: UserDefaults, registrar: ShortcutRegistering) {
        self.defaults = defaults
        self.registrar = registrar
        for action in HotAction.allCases {
            let value = defaults.array(forKey: Self.preference(action)) as? [Int]
            if let value, value.count == 2, let bits = UInt(exactly: value[1]),
               bits & ~ShortcutKey.modifiers.rawValue == 0 {
                requested[action] = ShortcutKey(value[0], .init(rawValue: bits))
            } else if value != [] {
                // An empty array means the user explicitly cleared a default binding.
                requested[action] = action.initialKey
            }
        }
        registrar.onPress = { [weak self] action in
            guard let self, let key = active[action] else { return }
            // Registered shortcuts arrive via Carbon instead of the local recorder.
            if recording != nil { record(key) } else { onPress?(action) }
        }
    }

    private static func preference(_ action: HotAction) -> String { "shortcut.\(action.rawValue)" }

    var unavailable: [HotAction: String] {
        failures.mapValues(\.message)
    }

    var shelfNotice: String? { notice(for: .shelf) }

    func notice(for action: HotAction) -> String? {
        guard let key = requested[action] else { return nil }
        if let error = failures[action] {
            return "\(key.label) · \(error.message)"
        }
        if let other = active[action], other != key {
            return tr("\(key.label) занято. Для панели действует \(other.label).",
                      "\(key.label) is in use. Open the panel with \(other.label).")
        }
        return nil
    }

    func label(_ action: HotAction) -> String {
        if let key = active[action] { return key.label }
        if failures[action] != nil { return tr("Недоступно", "Unavailable") }
        return requested[action]?.label ?? tr("Не задано", "Not set")
    }

    func isActive(_ action: HotAction) -> Bool { active[action] != nil }
    func isConfigured(_ action: HotAction) -> Bool { requested[action] != nil }

    func start() {
        guard !running else { return }
        running = true
        for action in HotAction.allCases { retry(action) }
    }

    func stop() {
        cancelRecording()
        registrar.stop()
        active.removeAll()
        failures.removeAll()
        running = false
    }

    private func activate(_ key: ShortcutKey, for action: HotAction) throws(ShortcutError) {
        if let error = key.validationError { throw error }
        if let other = HotAction.allCases.first(where: {
            $0 != action && (active[$0] == key || requested[$0] == key)
        }) {
            throw .duplicate(other)
        }
        if running, active[action] != key {
            try registrar.register(key, for: action)
            active[action] = key
        }
    }

    func assign(_ key: ShortcutKey?, to action: HotAction) throws(ShortcutError) {
        if let key {
            try activate(key, for: action)
        } else {
            registrar.unregister(action)
            active[action] = nil
        }
        requested[action] = key
        failures[action] = nil
        defaults.set(key.map { [$0.code, Int($0.flags.rawValue)] } ?? [], forKey: Self.preference(action))
    }

    func retry(_ action: HotAction) {
        guard running, let key = requested[action] else { return }
        do {
            try activate(key, for: action)
            failures[action] = nil
        } catch {
            // Respect a user's explicit choice for a different action, even one
            // later in the startup order. Never persist an automatic fallback.
            let fallback = ShortcutKey.shelfFallback
            if action == .shelf, error == .occupied, key != fallback,
               !requested.values.contains(fallback),
               (try? activate(fallback, for: action)) != nil {
                failures[action] = nil
            } else if !isActive(action) {
                failures[action] = error
            }
        }
    }

    func beginRecording(_ action: HotAction) {
        recordingError = nil
        recording = action
    }

    func cancelRecording() {
        recording = nil
        recordingError = nil
    }

    /// Return false for Tab so keyboard navigation can move to the next control.
    @discardableResult
    func record(_ key: ShortcutKey) -> Bool {
        guard let action = recording else { return false }
        switch key.code {
        case kVK_Tab, kVK_Escape:
            cancelRecording()
            return key.code != kVK_Tab
        case kVK_Delete, kVK_ForwardDelete:
            guard key.flags.isEmpty else { recordingError = .unsupported; return true }
            try? assign(nil, to: action)
        default:
            do {
                try assign(key, to: action)
            } catch {
                recordingError = error
                return true
            }
        }
        cancelRecording()
        return true
    }
}
