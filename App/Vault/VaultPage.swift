import SwiftUI

struct VaultPage: View {
    @ObservedObject var store: VaultStore
    let copy: (ClipContent) -> Bool
    let lock: () -> Void
    @State var move: VaultWindow.Move?

    private enum Edit: Equatable {
        case create, rename, add, deleteBoard, deleteEntry(UUID)
    }
    @State private var selected: UUID?
    @State private var edit: Edit?
    @State private var draft = ""
    @State private var moving = false
    @State private var error: String?
    @State private var notice: String?

    init(store: VaultStore, copy: @escaping (ClipContent) -> Bool, lock: @escaping () -> Void,
         move: VaultWindow.Move?, board: UUID? = nil, addText: Bool = false) {
        self.store = store
        self.copy = copy
        self.lock = lock
        let missing = board.map { id in !store.boards.contains(where: { $0.id == id }) } ?? false
        _move = State(initialValue: move)
        _selected = State(initialValue: board ?? store.boards.first?.id)
        _edit = State(initialValue: addText && board != nil && !missing ? .add : nil)
        _error = State(initialValue: missing
            ? tr("Доска недоступна. Выберите другую доску.", "Board unavailable. Choose another board.") : nil)
    }

    private var board: VaultBoard? {
        store.boards.first { $0.id == selected }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(tr("Доски", "Boards")).font(.headline).padding(.leading, 14)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(store.boards) { item in
                            let active = item.id == board?.id
                            Button {
                                selected = item.id
                                notice = nil
                                error = nil
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "lock.rectangle")
                                    Text(verbatim: item.name).lineLimit(1)
                                    Spacer()
                                    Text(item.entries.count, format: .number).font(.caption.monospacedDigit())
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .foregroundStyle(active ? Color.white : Color.primary)
                                .background(active ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 9)
                }
                .disabled(edit != nil || moving)
                if store.scope == nil {
                    Button { begin(.create) } label: {
                        Label(tr("Новая доска", "New Board"), systemImage: "plus")
                    }
                    .disabled(edit != nil || moving)
                    .padding(.leading, 12)
                } else if let id = store.scope, let end = store.deadlines[id] {
                    BoardCountdown(end: end).padding(.leading, 14)
                }
                Divider()
                Button(action: lock) {
                    Label(tr("Заблокировать", "Lock"), systemImage: "lock.fill")
                }
                .keyboardShortcut("l", modifiers: .command)
                .padding(.leading, 12)
            }
            .padding(.vertical, 16)
            .frame(width: 198)
            .background(.bar)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                if let edit {
                    editor(edit)
                } else if move != nil {
                    confirmation
                } else if let board {
                    cards(board)
                } else if !store.boards.isEmpty {
                    ContentUnavailableView(tr("Выберите доску", "Select a board"), systemImage: "lock.rectangle")
                } else {
                    ContentUnavailableView {
                        Label(tr("Создайте первую доску", "Create your first board"), systemImage: "lock.rectangle.stack")
                    } description: {
                        Text(tr("Карточки хранятся отдельно от истории Capyko.",
                                "Cards are stored separately from your Capyko history."))
                    } actions: {
                        Button(tr("Создать доску", "Create Board")) { begin(.create) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                if let error {
                    Text(verbatim: error).foregroundStyle(.red)
                } else if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
        }
        .privacySensitive()
        .environment(\.locale, AppLanguage.current.locale)
        .task(id: moving) { if moving { await performMove() } }
    }

    private func cards(_ board: VaultBoard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: board.name).font(.title2.bold()).lineLimit(1)
                Button { begin(.rename, draft: board.name) } label: {
                    Label(tr("Переименовать", "Rename"), systemImage: "pencil")
                }
                .labelStyle(.iconOnly)
                .help(tr("Переименовать доску", "Rename board"))
                Button { begin(.deleteBoard) } label: {
                    Label(tr("Удалить доску", "Delete Board"), systemImage: "trash")
                }
                .labelStyle(.iconOnly)
                .help(tr("Удалить доску", "Delete board"))
                Spacer()
                Button { begin(.add) } label: {
                    Label(tr("Новый текст", "New Text"), systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                .buttonStyle(.borderedProminent)
            }
            if board.entries.isEmpty {
                ContentUnavailableView(tr("Доска пуста", "Empty board"), systemImage: "text.badge.plus",
                    description: Text(tr("Введите текст здесь или перенесите карточку из истории.",
                                         "Enter text here or move a card from history.")))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(board.entries) { item in
                            Divider()
                            VaultRow(item: item, copy: {
                                guard store.isUnlocked else { return }
                                let ok = copy(item.content)
                                notice = ok ? tr("В буфере Mac. В историю Capyko не записано.", "Copied to the Mac clipboard. Excluded from Capyko history.") : nil
                                error = ok ? nil : tr("Не удалось скопировать карточку.", "Couldn’t copy this card.")
                            }, remove: { begin(.deleteEntry(item.id)) })
                        }
                    }
                }
                .id(board.id)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(tr("При переходе в другое окно содержимое скрывается.",
                        "Switching windows hides the contents."))
                Text(board.tab == nil
                     ? tr("Название скрыто на панели до переименования.", "The name stays hidden on the shelf until you rename this board.")
                     : tr("Название видно на панели даже после блокировки.", "The name stays visible on the shelf even when locked."))
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func begin(_ mode: Edit?, draft: String = "") {
        self.draft = draft
        error = nil
        notice = nil
        edit = mode
    }

    @ViewBuilder private func editor(_ mode: Edit) -> some View {
        switch mode {
        case .create, .rename, .add:
            let label = mode == .add ? tr("Новый текст", "New Text") : tr("Название доски", "Board Name")
            Text(label).font(.title2.bold())
            if mode == .add, let board {
                Label(board.name, systemImage: "lock.rectangle").lineLimit(1)
            }
            VaultEditor(text: $draft, label: mode == .add ? "\(label) · \(board?.name ?? "")" : label,
                        singleLine: mode != .add)
                .frame(minHeight: 36, maxHeight: mode == .add ? .infinity : 36)
                .background(.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.quaternary))
            if mode == .add {
                Text(tr("Текст сохранится только на этой доске. При блокировке черновик исчезнет.",
                        "Text is saved only to this board. Locking discards this draft."))
                    .foregroundStyle(.secondary)
            } else {
                Label(tr("Название будет видно на панели даже после блокировки. Выберите нейтральное имя.",
                         "The board name will stay visible on the shelf when locked. Choose a non-sensitive name."),
                      systemImage: "eye")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                cancel
                Button(tr("Сохранить", "Save")) { commit(mode) }
                    .keyboardShortcut(.return, modifiers: mode == .add ? .command : [])
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        case .deleteBoard, .deleteEntry:
            Text(mode == .deleteBoard ? tr("Удалить доску со всеми карточками?", "Delete this board and all its cards?")
                                      : tr("Удалить карточку?", "Delete this card?")).font(.title2.bold())
            if let board {
                Text(verbatim: board.name).lineLimit(2)
                if case .deleteEntry(let id) = mode, let item = board.entries.first(where: { $0.id == id }) {
                    Text(verbatim: item.preview).lineLimit(3)
                }
            }
            Text(tr("Это действие нельзя отменить.", "This can’t be undone.")).foregroundStyle(.secondary)
            HStack {
                cancel
                Button(tr("Удалить", "Delete"), role: .destructive) { commit(mode) }
            }
        }
    }

    private var cancel: some View {
        Button(tr("Отмена", "Cancel")) { begin(nil) }.keyboardShortcut(.cancelAction)
    }

    private func commit(_ mode: Edit) {
        do {
            if mode == .create {
                selected = try store.createBoard(name: draft)
            } else if let board {
                switch mode {
                case .rename: try store.renameBoard(board.id, name: draft)
                case .deleteBoard:
                    try store.removeBoard(board.id)
                    selected = store.boards.first?.id
                case .add: try store.add(ClipContent(kind: .text, text: draft), to: board.id)
                case .deleteEntry(let id): try store.removeEntry(id, from: board.id)
                case .create: break
                }
            }
            begin(nil)
        } catch { self.error = error.localizedDescription }
    }

    @ViewBuilder private var confirmation: some View {
        Text(tr("Перенести карточку?", "Move this card?")).font(.title2.bold())
        if let board {
            Text(tr("Выберите доску слева.", "Choose a board on the left."))
            Label(board.name, systemImage: "lock.rectangle").font(.headline).lineLimit(2)
        } else {
            Button(tr("Создать доску", "Create Board")) { begin(.create) }
        }
        Text(tr("После переноса карточка исчезнет из истории, избранного и всех обычных досок.",
                "Moving removes this card from history, favorites and all regular boards."))
            .foregroundStyle(.secondary)
        if moving {
            ProgressView().controlSize(.small)
        } else {
            HStack {
                Button(tr("Отмена", "Cancel")) { move = nil; error = nil }.keyboardShortcut(.cancelAction)
                Button(tr("Перенести", "Move")) { error = nil; moving = true }
                    .buttonStyle(.borderedProminent).disabled(board == nil)
            }
        }
    }

    private func performMove() async {
        defer { moving = false }
        guard let move, let board, store.isUnlocked, !Task.isCancelled else { return }
        do {
            try await move(board.id)
            self.move = nil
            notice = tr("Перенос завершён", "Move complete")
        } catch { self.error = error.localizedDescription }
    }
}

private extension VaultEntry {
    var preview: String {
        switch content.kind {
        case .files: content.paths.prefix(3).joined(separator: "\n")
        case .image: content.kind.label
        default: String(content.text.prefix(400))
        }
    }
}

private struct VaultRow: View {
    let item: VaultEntry
    let copy: () -> Void
    let remove: () -> Void
    @State private var thumbnail: CGImage?

    var body: some View {
        HStack(spacing: 12) {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 2).resizable().scaledToFit().frame(width: 60, height: 48)
            } else {
                Image(systemName: item.content.kind.symbol).foregroundStyle(.secondary).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 5) {
                if let title = item.title, !title.isEmpty {
                    Text(verbatim: title).font(.headline).lineLimit(1)
                }
                Text(verbatim: item.preview).lineLimit(3)
                Text(item.date, format: .dateTime.day().month().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(tr("Копировать", "Copy"), action: copy)
            Button(role: .destructive, action: remove) {
                Label(tr("Удалить карточку", "Delete Card"), systemImage: "trash")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(tr("Удалить карточку", "Delete card"))
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 4)
        .task {
            if let png = item.content.png {
                thumbnail = await CardArtwork.thumbnail(png, pixels: 120)
            }
        }
    }
}

/// Only the explicit card button can export content through the private copy
/// route. The standard field editor would also offer Services, drag and Find.
final class VaultTextView: NSTextView {
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [] }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func copy(_ sender: Any?) {}
    override func cut(_ sender: Any?) {}
    override func performTextFinderAction(_ sender: Any?) {}
    override func performFindPanelAction(_ sender: Any?) {}

    // AppKit’s Ctrl-K/Ctrl-Y kill buffer is shared between text views.
    override func deleteToEndOfParagraph(_ sender: Any?) {}
    override func deleteToBeginningOfParagraph(_ sender: Any?) {}
    override func deleteToEndOfLine(_ sender: Any?) {}
    override func deleteToBeginningOfLine(_ sender: Any?) {}
    override func yank(_ sender: Any?) {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "x", "c", "e": return true
        case "a": selectAll(nil); return true
        case "v": pasteAsPlainText(nil); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

private struct VaultEditor: NSViewRepresentable {
    @Binding var text: String
    let label: String
    let singleLine: Bool

    final class Coordinator: NSObject, NSTextViewDelegate {
        let field: VaultEditor
        init(_ field: VaultEditor) { self.field = field }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? VaultTextView else { return }
            field.text = view.string
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool {
            !field.singleLine || replacementString?.rangeOfCharacter(from: .newlines) == nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = !singleLine
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = VaultTextView(frame: scroll.contentView.bounds)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = view.maxSize
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 14)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        if #available(macOS 15.0, *) { view.writingToolsBehavior = .none }
        view.setAccessibilityLabel(label)
        view.string = text
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let view = scroll.documentView as? VaultTextView else { return }
        view.delegate = nil
        view.string = ""
    }
}
