import AppKit
import Carbon.HIToolbox

extension ShelfModel {
    /// Shelf shortcuts have priority only when the card strip is the editing target.
    func key(_ event: NSEvent, preview: Bool, vertical: Bool = false, hidePreview: () -> Void) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option])
        let key = Int(event.keyCode)
        let command = modifiers == .command
        let previous = key == kVK_LeftArrow || (vertical && key == kVK_UpArrow)
        let next = key == kVK_RightArrow || (vertical && key == kVK_DownArrow)
        let delete = [kVK_Delete, kVK_ForwardDelete].contains(key)
        if confirmation != nil {
            if key == kVK_Escape { confirmation = nil; return true }
            return delete || key == kVK_Return || key == kVK_ANSI_KeypadEnter
        }
        if let lesson {
            playback.takeControl()
            if lesson == .examples {
                if delete && !header.editing && (modifiers.isEmpty || command) {
                    if !event.isARepeat && !selected.isEmpty { requestExampleRemoval() }
                    return true
                }
                if command && key == kVK_ANSI_C && !header.focused {
                    if !event.isARepeat { perform?(.copy(plain: false)) }
                    return true
                }
                if command && key == kVK_ANSI_Comma { perform?(.settings); return true }
                if key == kVK_Escape, !preview, header.escape() { return true }
                if !header.focused && [kVK_Return, kVK_ANSI_KeypadEnter].contains(key) {
                    if !event.isARepeat { perform?(.copy(plain: modifiers == .option)) }
                    return true
                }
            }
            if key == kVK_Escape {
                if preview { hidePreview() }
                else { finishLesson?() }
                return true
            }
            if key == kVK_Space, !header.focused, modifiers.isEmpty {
                if !event.isARepeat { perform?(.preview) }
                return true
            }
            if !header.focused, previous || next, modifiers.isEmpty {
                move(previous ? -1 : 1, extend: false)
                return true
            }
            if lesson == .search || lesson == .examples, !header.focused {
                if command && key == kVK_ANSI_F { header.search(""); return true }
                if modifiers.subtracting(.shift).isEmpty, let input = event.characters, !input.isEmpty,
                   input.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
                    header.search(input)
                    return true
                }
            }
            return false
        }
        if renameID != nil {
            switch key {
            case kVK_Escape: finishRename(false); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: finishRename(true); return true
            default: return false
            }
        }
        if key == kVK_Escape {
            if header.dismissSuggestions() { return true }
            if preview { hidePreview(); return true }
            if !header.escape() { perform?(.close) }
            return true
        }
        guard header.draft == nil, !header.confirmingDelete else { return false }
        if command && key == kVK_ANSI_F { header.search(""); return true }
        if command, let tab = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                              kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].firstIndex(of: key) {
            switchTab(tab)
            return true
        }
        if command && delete && header.searching { header.reset(); return true }
        if command && key == kVK_ANSI_G { showInHistory(); return true }
        if command && key == kVK_ANSI_LeftBracket && hasReturn { goBack(); return true }
        if command && key == kVK_ANSI_N { perform?(.create); return true }
        if command && key == kVK_ANSI_Comma { perform?(.settings); return true }
        if header.editing {
            if key == kVK_DownArrow && header.suggestions.isEmpty && !cards.isEmpty { header.blur(); return true }
            if [kVK_Return, kVK_ANSI_KeypadEnter].contains(key), modifiers.isEmpty || modifiers == .option,
               header.suggestions.isEmpty, !cards.isEmpty || loading {
                guard !event.isARepeat else { return true }
                let action = ShelfAction.activate(plain: modifiers == .option)
                if cards.isEmpty {
                    // Commit this query without the typing delay. Changing the query or
                    // closing the panel cancels this request and its pending activation.
                    update(first: true) { [weak self] in
                        guard let self, isPresented, !masked, header.focused, header.suggestions.isEmpty,
                              primary != nil else { return }
                        perform?(action)
                    }
                } else {
                    perform?(action)
                }
                return true
            }
            return false
        }
        if command {
            switch key {
            case kVK_ANSI_Z: if !event.isARepeat { undo() }
            case kVK_ANSI_A: selectAll()
            case kVK_ANSI_E: perform?(.edit)
            case kVK_ANSI_R: if let primary { beginRename(primary) }
            case kVK_ANSI_O: perform?(.open)
            case kVK_ANSI_J: perform?(.compose)
            case kVK_ANSI_D: if !selected.isEmpty { favorite(selected) }
            default: break
            }
            if [kVK_ANSI_Z,kVK_ANSI_A,kVK_ANSI_E,kVK_ANSI_R,kVK_ANSI_O,kVK_ANSI_J,kVK_ANSI_D].contains(key) { return true }
        }
        if command || modifiers == .control {
            if key == kVK_ANSI_C { perform?(.copy(plain: false)); return true }
            if key == kVK_ANSI_V { perform?(.paste); return true }
        }
        if delete && (modifiers.isEmpty || command) {
            if !event.isARepeat { remove(selected.map(\.id)) }
            return true
        }
        if previous || next, modifiers.isEmpty || modifiers == .shift {
            move(previous ? -1 : 1, extend: modifiers == .shift)
            return true
        }
        if [kVK_Return,kVK_ANSI_KeypadEnter].contains(key), modifiers.isEmpty || modifiers == .option {
            if !event.isARepeat { perform?(.activate(plain: modifiers == .option)) }
            return true
        }
        if key == kVK_Space && modifiers.isEmpty {
            if !event.isARepeat { perform?(.preview) }
            return true
        }
        if modifiers.subtracting(.shift).isEmpty, let text = event.characters, !text.isEmpty,
           text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            header.search(text)
            return true
        }
        return false
    }
}
