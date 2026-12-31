import AppKit
import SwiftUI

/// Keep native input methods, text selection and copy/paste. Handle only the commands the
/// field editor can't infer (committing a chip and deleting the previous chip at column zero).
private struct HeaderInput: NSViewRepresentable {
    @ObservedObject var state: HeaderState
    let placeholder: String

    func makeNSView(context: Context) -> Field { Field() }
    func updateNSView(_ field: Field, context: Context) {
        field.state = state
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if field.stringValue != state.query.search {
            let value = state.query.search
            field.stringValue = value
            if let editor = field.currentEditor(), editor.string != value {
                editor.string = value
                editor.selectedRange = NSRange(location: value.utf16.count, length: 0)
            }
        }
        field.syncFocus()
    }

    final class Field: NSTextField, NSTextFieldDelegate {
        weak var state: HeaderState?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            delegate = self
            isBordered = false
            drawsBackground = false
            usesSingleLineMode = true
            lineBreakMode = .byTruncatingTail
            cell?.isScrollable = true
            focusRingType = .none
            font = .systemFont(ofSize: 13)
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncFocus()
        }

        func syncFocus() {
            guard let state, let window else { return }
            if !state.focused {
                if currentEditor() != nil { window.makeFirstResponder(nil) }
            } else if currentEditor() == nil {
                // The representable may not have its final bounds until the next layout pass.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window === window, self.state?.focused == true,
                          self.currentEditor() == nil, window.makeFirstResponder(self) else { return }
                    self.currentEditor()?.selectedRange = NSRange(location: self.stringValue.utf16.count, length: 0)
                }
            }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            if let state, !state.focused { state.search("") }
            return true
        }

        func controlTextDidChange(_ notification: Notification) { state?.type(stringValue) }

        func controlTextDidEndEditing(_ notification: Notification) {
            if let state, state.focused { state.blur() }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if currentEditor() != nil, event.keyCode == 51,
               event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                state?.reset()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard let state, !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(moveUp(_:)): return state.selectSuggestion(-1)
            case #selector(moveDown(_:)): return state.selectSuggestion(1)
            case #selector(insertTab(_:)), #selector(insertNewline(_:)):
                if !state.commitHighlighted() { state.blur() }
                return true
            case #selector(deleteBackward(_:)): return state.backspace()
            case #selector(cancelOperation(_:)): return state.escape()
            default: return false
            }
        }
    }
}

struct HeaderSearch: View {
    @ObservedObject var state: HeaderState
    var short = false

    private var placeholder: String {
        if let board = state.boards.first(where: { $0.id == state.query.board }) {
            if !state.chips.isEmpty { return board.name }
            return tr("Поиск на доске «\(board.name)»", "Search in “\(board.name)”")
        }
        return state.chips.isEmpty ? tr("Текст, имя, тип или .png", "Text, name, type or .png") : tr("Поиск", "Search")
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            if !state.chips.isEmpty {
                ViewThatFits(in: .horizontal) {
                    chips.fixedSize()
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) { chips }
                            .scrollIndicators(.hidden)
                            .onChange(of: state.chips, initial: true) {
                                if let last = state.chips.last { proxy.scrollTo(last, anchor: .trailing) }
                            }
                    }
                    .frame(maxWidth: 174, maxHeight: 24)
                }
                .layoutPriority(1)
            }
            HeaderInput(state: state, placeholder: placeholder)
                .frame(minWidth: 58, maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: state.reset) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tr("Закрыть поиск", "Close search"))
            .accessibilityLabel(tr("Закрыть поиск", "Close search"))
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(maxWidth: 300).frame(height: 32)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(state.focused ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if !state.suggestions.isEmpty { suggestions.offset(y: 36) }
        }
    }

    private var chips: some View {
        HStack(spacing: 4) {
            ForEach(state.chips, id: \.self) { chip in
                FilterChip(facet: chip, title: chip.title(state.boards)) { state.remove(chip) }
            }
        }
    }

    private var suggestions: some View {
        VStack(spacing: 0) {
            ForEach(Array(state.suggestions.enumerated()), id: \.element) { index, facet in
                Button {
                    state.commit(facet)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: facet.symbol).frame(width: 16)
                        Text(facet.title(state.boards)).lineLimit(1)
                        Spacer()
                        if index == state.highlight {
                            Image(systemName: "return").font(.system(size: 11))
                        }
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 9)
                    .frame(height: short ? 22 : 28)
                    .contentShape(Rectangle())
                    .foregroundStyle(index == state.highlight ? Color.white : Color.primary)
                    .background(index == state.highlight ? Color.accentColor : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .onHover { if $0 { state.highlight = index } }
            }
        }
        .padding(5)
        .frame(maxWidth: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.12)) }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}

private struct FilterChip: View {
    let facet: HeaderFacet
    let title: String
    let remove: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Image(systemName: hover ? "xmark.circle.fill" : facet.symbol).frame(width: 13)
                Text(title).lineLimit(1).frame(maxWidth: 95)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(tr("Убрать фильтр «\(title)»", "Remove filter “\(title)”"))
        .onHover { hover = $0 }
    }
}
