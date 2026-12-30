import AppKit
import Carbon.HIToolbox

enum HotAction: String, CaseIterable {
    case shelf, alternateShelf, latest, stack, pause, capture, plain, nextBoard, nextStack

    var title: String {
        switch self {
        case .shelf: tr("Показать панель", "Show panel")
        case .alternateShelf: tr("Второе сочетание для панели", "Alternate panel shortcut")
        case .latest: tr("Вставить последнюю копию", "Paste latest copy")
        case .stack: tr("Очередь вставки", "Paste queue")
        case .pause: tr("Приостановить или продолжить запись", "Pause or resume recording")
        case .capture: tr("Сохранить текущую копию", "Save current clipboard")
        case .plain: tr("Вставить без форматирования", "Paste as plain text")
        case .nextBoard: tr("Следующая доска", "Next board")
        case .nextStack: tr("Взять из очереди", "Take next item from queue")
        }
    }

    var initialKey: ShortcutKey? {
        switch self {
        case .shelf: ShortcutKey(kVK_ANSI_V, [.shift, .command])
        case .stack: ShortcutKey(kVK_ANSI_C, [.shift, .command])
        case .nextStack: ShortcutKey(kVK_ANSI_N, [.control, .option, .command])
        default: nil
        }
    }
}

enum ShortcutError: Error, Equatable {
    case missingModifier, unsupported, reserved, duplicate(HotAction), occupied, failed

    var message: String {
        switch self {
        case .missingModifier: tr("Добавьте ⌘, ⌥ или ⌃.", "Include ⌘, ⌥ or ⌃.")
        case .unsupported: tr("Выберите другую клавишу.", "Choose another key.")
        case .reserved: tr("Сочетание защищено для стандартных команд.", "Reserved for standard commands.")
        case .duplicate(let action): tr("Уже назначено для «\(action.title)».", "Already assigned to “\(action.title)”.")
        case .occupied: tr("Сочетание занято.", "Shortcut in use.")
        case .failed: tr("Не удалось включить сочетание.", "Couldn’t enable shortcut.")
        }
    }
}

/// A physical virtual-key code and four modifier bits. Never infer keys from typed text.
struct ShortcutKey: Equatable {
    static let shelfFallback = ShortcutKey(kVK_ANSI_V, [.option, .shift, .command])
    static let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    let code: Int
    let flags: NSEvent.ModifierFlags

    init(_ code: Int, _ flags: NSEvent.ModifierFlags) {
        self.code = code
        self.flags = flags.intersection(Self.modifiers)
    }

    var carbonFlags: UInt32 {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.shift) { result |= shiftKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        return UInt32(result)
    }

    var validationError: ShortcutError? {
        guard Self.keyNames[code] != nil else { return .unsupported }
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return .missingModifier }
        if flags == .command || flags == .control {
            switch code {
            case kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_Y, kVK_ANSI_F:
                return .reserved
            default: break
            }
        }
        if flags == .command, [kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_S, kVK_ANSI_Comma].contains(code) {
            return .reserved
        }
        if flags == [.command, .shift], code == kVK_ANSI_Z { return .reserved }
        return nil
    }

    var label: String {
        let prefix = (flags.contains(.control) ? "⌃" : "")
            + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "")
            + (flags.contains(.command) ? "⌘" : "")
        return prefix + (Self.keyNames[code] ?? "?")
    }

    // Labels refer to the same positions regardless of the active input source.
    private static let keyNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
        kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
        kVK_ANSI_9: "9", kVK_ANSI_Equal: "=", kVK_ANSI_Minus: "-", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Quote: "'", kVK_ANSI_Semicolon: ";", kVK_ANSI_Grave: "`",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_Return: "↩", kVK_Space: "␣", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20"
    ]
}
