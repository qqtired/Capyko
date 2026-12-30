import SwiftUI

enum InspectorStyle: CaseIterable {
    case bold, italic, underline, strike

    var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .underline: "underline"
        case .strike: "strikethrough"
        }
    }

    var label: String {
        switch self {
        case .bold: tr("Полужирный", "Bold") + "  ⌘B"
        case .italic: tr("Курсив", "Italic") + "  ⌘I"
        case .underline: tr("Подчёркнутый", "Underline") + "  ⌘U"
        case .strike: tr("Зачёркнутый", "Strikethrough") + "  ⇧⌘X"
        }
    }

    private var key: NSAttributedString.Key {
        switch self {
        case .bold, .italic: .font
        case .underline: .underlineStyle
        case .strike: .strikethroughStyle
        }
    }

    @MainActor
    func isActive(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
        switch self {
        case .bold, .italic:
            guard let font = attrs[.font] as? NSFont else { return false }
            return NSFontManager.shared.traits(of: font).contains(self == .bold ? .boldFontMask : .italicFontMask)
        case .underline, .strike:
            return ((attrs[key] as? NSNumber)?.intValue ?? 0) != 0
        }
    }

    @MainActor
    func applying(_ enabled: Bool, to attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var result = attrs
        switch self {
        case .bold, .italic:
            let font = attrs[.font] as? NSFont ?? NSFont.systemFont(ofSize: 15)
            let trait: NSFontTraitMask = self == .bold ? .boldFontMask : .italicFontMask
            let manager = NSFontManager.shared
            result[.font] = enabled ? manager.convert(font, toHaveTrait: trait) : manager.convert(font, toNotHaveTrait: trait)
        case .underline, .strike:
            result[key] = enabled ? NSUnderlineStyle.single.rawValue : nil
        }
        return result
    }
}

struct InspectorCounts: Equatable {
    let characters: Int
    let words: Int

    init(_ string: String) {
        characters = string.count
        var inside = false
        var count = 0
        for character in string {
            if character.isWhitespace { inside = false }
            else if !inside { inside = true; count += 1 }
        }
        words = count
    }
}

@MainActor @Observable
final class InspectorDocument: NSObject, NSTextViewDelegate {
    private(set) var counts = InspectorCounts("")
    private(set) var styles: Set<InspectorStyle> = []
    private(set) var writing = false
    @ObservationIgnored private weak var view: NSTextView?
    @ObservationIgnored private let undo = UndoManager()
    @ObservationIgnored private var initial = NSAttributedString()
    @ObservationIgnored private var countTask: Task<Void, Never>?

    func attach(_ textView: NSTextView) {
        view = textView
        initial = NSAttributedString(attributedString: textView.attributedString())
        Task { [weak self] in self?.update() }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) { update() }
    func textViewDidChangeSelection(_ notification: Notification) { updateSelection() }
    func textViewDidChangeTypingAttributes(_ notification: Notification) { updateSelection() }

    @available(macOS 15.0, *)
    func textViewWritingToolsWillBegin(_ textView: NSTextView) { writing = true }

    @available(macOS 15.0, *)
    func textViewWritingToolsDidEnd(_ textView: NSTextView) {
        writing = false
        update()
    }

    @available(macOS 15.2, *)
    func writingTools() {
        guard let view else { return }
        view.window?.makeFirstResponder(view)
        view.showWritingTools(nil)
    }

    private func update() {
        guard let view else { return }
        updateSelection()
        countTask?.cancel()
        let string = view.string
        if string.utf8.count < 32_768 {
            counts = InspectorCounts(string)
        } else {
            countTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let next = await Task.detached(priority: .userInitiated) { InspectorCounts(string) }.value
                guard !Task.isCancelled else { return }
                self?.counts = next
            }
        }
    }

    private func updateSelection() {
        guard let view else { return }
        let range = view.selectedRange()
        let attrs: [NSAttributedString.Key: Any]
        if let storage = view.textStorage, range.length > 0, range.location < storage.length {
            attrs = storage.attributes(at: range.location, effectiveRange: nil)
        } else {
            attrs = view.typingAttributes
        }
        let next = Set(InspectorStyle.allCases.filter { $0.isActive(attrs) })
        if styles != next { styles = next }
    }

    func toggle(_ style: InspectorStyle) {
        guard let view, view.isEditable, view.isRichText, let storage = view.textStorage else { return }
        view.window?.makeFirstResponder(view)
        updateSelection()
        let enabled = !styles.contains(style)
        if view.selectedRange().length == 0 {
            view.typingAttributes = style.applying(enabled, to: view.typingAttributes)
        } else {
            let ranges = view.selectedRanges
            guard view.shouldChangeText(inRanges: ranges, replacementStrings: nil) else { return }
            storage.beginEditing()
            for selection in ranges {
                let range = selection.rangeValue
                storage.enumerateAttributes(in: range, options: .reverse) { attrs, span, _ in
                    storage.setAttributes(style.applying(enabled, to: attrs), range: span)
                }
            }
            storage.endEditing()
            view.didChangeText()
            view.selectedRanges = ranges
        }
        updateSelection()
    }

    func startTemplate() {
        guard let view, view.string.isEmpty else { return }
        view.insertText(tr("Здравствуйте, {имя}! Ваша заявка №{номер} принята.",
                           "Hello, {name}! We received your request #{number}."), replacementRange: view.selectedRange())
        view.window?.makeFirstResponder(view)
    }

    func insertField() {
        guard let view else { return }
        let range = view.selectedRange()
        let selected = (view.string as NSString).substring(with: range)
        let field = selected.isEmpty ? tr("поле", "field") : selected
        let token = "{\(field)}"
        view.window?.makeFirstResponder(view)
        view.insertText(token, replacementRange: range)
        if NSMaxRange(view.selectedRange()) >= range.location + token.utf16.count {
            view.setSelectedRange(NSRange(location: range.location + 1, length: field.utf16.count))
        }
    }

    func value(original: ClipContent?) throws -> ClipContent {
        guard let view else { throw InspectorTextError.empty }
        let value = view.attributedString()
        let text = value.string
        guard text.contains(where: { !$0.isWhitespace }) else { throw InspectorTextError.empty }
        if let original, value.isEqual(to: initial) { return original }
        if original?.kind == .link, ClipClassifier.link(text) == nil { throw InspectorTextError.invalidLink }
        let kind = ClipClassifier.classify(text)
        var result = ClipContent(kind: kind, text: text)
        if view.isRichText, original?.rtf != nil || Self.hasStyles(value) {
            guard let data = value.rtf(from: NSRange(location: 0, length: value.length), documentAttributes: [:]) else {
                throw InspectorTextError.richText
            }
            result.rtf = data
        }
        return result
    }

    private static func hasStyles(_ string: NSAttributedString) -> Bool {
        var styled = false
        string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { attrs, _, stop in
            if let font = attrs[.font] as? NSFont, font != NSFont.systemFont(ofSize: 15) { styled = true }
            if let color = attrs[.foregroundColor] as? NSColor, color != NSColor.textColor { styled = true }
            if attrs[.link] != nil || attrs[.backgroundColor] != nil ||
                InspectorStyle.underline.isActive(attrs) || InspectorStyle.strike.isActive(attrs) { styled = true }
            stop.pointee = ObjCBool(styled)
        }
        return styled
    }
}
