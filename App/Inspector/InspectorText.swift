import SwiftUI

enum InspectorTextError: LocalizedError {
    case empty, invalidLink, invalidColor, richText

    var errorDescription: String? {
        switch self {
        case .empty: tr("Введите текст.", "Enter some text.")
        case .invalidLink: tr("Укажите адрес с http:// или https://.", "Enter a URL starting with http:// or https://.")
        case .invalidColor: tr("Проверьте значение цвета.", "Check the color value.")
        case .richText: tr("Не удалось сохранить форматирование.", "Couldn’t save the formatting.")
        }
    }
}

struct InspectorText: NSViewRepresentable {
    let content: ClipContent
    var editor: InspectorDocument?
    var saving = false
    var protected = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = InspectorTextView(frame: scroll.contentView.bounds)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = view.maxSize
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 15, height: 16)
        view.drawsBackground = false
        view.isEditable = editor != nil
        view.isSelectable = !protected
        view.isRichText = editor == nil || content.kind == .text
        view.importsGraphics = false
        view.allowsUndo = editor != nil
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.usesAdaptiveColorMappingForDarkAppearance = true
        if #available(macOS 15.0, *), editor != nil, content.kind == .text { view.writingToolsBehavior = .complete }
        view.setAccessibilityLabel(content.kind.label)
        if protected {
            view.isAutomaticDataDetectionEnabled = false
            if #available(macOS 15.0, *) { view.writingToolsBehavior = .none }
        }
        var display = content
        if protected { display.rtf = nil }
        let value = Self.value(display, highlightCode: editor == nil)
        view.textStorage?.setAttributedString(value)
        if value.length == 0 { view.typingAttributes = Self.defaults(content.kind) }
        scroll.documentView = view
        if let editor {
            view.delegate = editor
            view.session = editor
            editor.attach(view)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // AppKit owns the mutable attributed string and undo stack for one
        // card. SwiftUI only manages the surrounding controls and save state.
        guard let view = scroll.documentView as? NSTextView else { return }
        let editable = editor != nil && !saving
        if editable != view.isEditable { view.isEditable = editable }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let view = scroll.documentView as? InspectorTextView else { return }
        view.delegate = nil
        view.session = nil
    }

    static func defaults(_ kind: ClipType) -> [NSAttributedString.Key: Any] {
        let font: NSFont = kind == .code ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 15)
        return [.font: font, .foregroundColor: NSColor.textColor]
    }

    static func value(_ content: ClipContent, highlightCode: Bool) -> NSAttributedString {
        if content.kind == .text, let data = content.rtf,
           let rich = NSAttributedString(rtf: data, documentAttributes: nil), rich.string == content.text {
            return rich
        }
        // HTML from another application may reference remote resources. The
        // clipboard's plain text stays authoritative if there is no usable RTF.
        let text = NSMutableAttributedString(string: content.text, attributes: defaults(content.kind))
        if content.kind == .code && highlightCode {
            let code = CardTypography.attributedCode(content.text)
            code.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: code.length)) { color, range, _ in
                if let color { text.addAttribute(.foregroundColor, value: color, range: range) }
            }
        }
        return text
    }
}

final class InspectorTextView: NSTextView {
    weak var session: InspectorDocument?

    // Keep native text paste, without loading attachments or external HTML resources.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        isRichText ? [.rtf, .string] : [.string]
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, isEditable else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditable else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // A menu-bar utility may have no Edit menu to dispatch these actions.
        guard window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased()
        else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        switch (flags, key) {
        case (.command, "a"): selectAll(nil)
        case (.command, "c"): copy(nil)
        case (.command, "x") where isEditable: cut(nil)
        case (.command, "v") where isEditable: paste(nil)
        case ([.command, .shift, .option], "v") where isEditable: pasteAsPlainText(nil)
        case (.command, "z") where isEditable: undoManager?.undo()
        case ([.command, .shift], "z") where isEditable: undoManager?.redo()
        case (.command, "b") where isEditable && isRichText: session?.toggle(.bold)
        case (.command, "i") where isEditable && isRichText: session?.toggle(.italic)
        case (.command, "u") where isEditable && isRichText: session?.toggle(.underline)
        case ([.command, .shift], "x") where isEditable && isRichText: session?.toggle(.strike)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
