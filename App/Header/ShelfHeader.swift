import SwiftUI

struct ShelfHeader: View {
    @ObservedObject var state: HeaderState
    @ObservedObject var recording: Options
    var barHeight: CGFloat = 64
    var vertical = false
    var reserveBack = false
    var learning = false
    var examples = false
    let save: (Board) async throws -> Void
    let delete: (Board) async throws -> Void
    let reorder: ([UUID]) async throws -> Void
    let file: ([UUID], UUID) -> Void
    let settings: () -> Void
    let quit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var widths: [UUID: CGFloat] = [:]
    @State private var pending = false
    @State private var reorderError: String?
    @State private var removingProtection: VaultTab?

    var body: some View {
        Group {
            if vertical {
                VStack(spacing: 4) {
                    actions.padding(.leading, reserveBack ? 32 : 0)
                    navigation.frame(height: 40)
                }
                .padding(.horizontal, 12)
            } else {
                GeometryReader { space in
                    let base: CGFloat = toolsAvailable ? 224 : 186
                    let margin: CGFloat = learning ? 144 : recording.pauseUntil == nil ? base : base + 40
                    let inset = min(margin, max(0, space.size.width - margin - 276))
                    ZStack(alignment: .trailing) {
                        navigation.padding(.leading, inset).padding(.trailing, margin)
                        actions
                    }
                    .frame(height: barHeight)
                }
                .padding(.horizontal, 24)
            }
        }
        .frame(height: barHeight)
        // A new board can originate from a card menu while the tab strip is offscreen or hidden.
        .popover(isPresented: editorBinding(for: nil), arrowEdge: .top) { editor }
        .alert(tr("Не удалось изменить порядок досок", "Couldn’t reorder pinboards"),
               isPresented: Binding(get: { reorderError != nil }, set: { if !$0 { reorderError = nil } })) {
            Button(tr("Закрыть", "Close")) { reorderError = nil }
        } message: { Text(reorderError ?? "") }
    }

    @ViewBuilder private var navigation: some View {
        if state.searching {
            HeaderSearch(state: state, short: barHeight < 60)
                .anchorPreference(key: TourTargets.self, value: .bounds) { learning ? [.search: $0] : [:] }
                .frame(maxWidth: .infinity)
        } else {
            boardStrip
        }
    }

    private var toolsAvailable: Bool { Session.active?.options === recording }

    private var actions: some View {
        HStack(spacing: vertical ? 2 : 6) {
            if !learning && (!examples || recording.wasWelcomed) {
                if toolsAvailable {
                    ShelfIconButton(symbol: "text.bubble", label: tr("Сниппеты", "Snippets")) {
                        NotificationCenter.default.post(name: Notification.Name("Capyko.showSnippets"), object: nil)
                    }
                    .accessibilityIdentifier("shelf.snippets")
                }
                ShelfIconButton(symbol: recording.shelfPinned ? "pin.fill" : "pin",
                                label: recording.shelfPinned ? tr("Открепить панель", "Unpin panel") :
                                    tr("Закрепить панель", "Pin panel"), selected: recording.shelfPinned) {
                    recording.shelfPinned.toggle()
                }
                .accessibilityIdentifier("shelf.pin")
                RecordingButton(options: recording, compact: vertical)
            }
            ShelfIconButton(symbol: "gearshape", label: tr("Настройки", "Settings"), action: settings)
                .accessibilityIdentifier("shelf.settings")
            ShelfIconButton(symbol: "power", label: tr("Завершить \(Product.name)", "Quit \(Product.name)"),
                            destructive: true, action: quit)
                .accessibilityIdentifier("shelf.quit")
        }
        .opacity(learning ? 0 : 1)
        .allowsHitTesting(!learning)
        .accessibilityHidden(learning)
    }

    private var boardStrip: some View {
        GeometryReader { space in
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: BoardDrag.gap) {
                        Button { state.search("") } label: {
                            Image(systemName: "magnifyingglass").font(.system(size: 16))
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(tr("Поиск", "Search") + "  ⌘F")
                        .accessibilityLabel(tr("Поиск", "Search"))
                        .anchorPreference(key: TourTargets.self, value: .bounds) { learning ? [.search: $0] : [:] }
                        .padding(.trailing, 6)

                        Button { state.switchBoard(nil) } label: {
                            TabLabel(board: nil, selected: state.selectedTab == nil)
                        }
                        .buttonStyle(.plain)
                        .help(tr("Буфер обмена", "Clipboard") + "  ⌘1")
                        .id(StripItem.history)

                        ForEach(state.displayBoards) { board in
                            Group {
                                if let tab = state.privateTab(board.id) {
                                    protectedTab(tab)
                                } else if examples {
                                    Button { state.switchBoard(board.id) } label: {
                                        TabLabel(board: board, selected: state.query.board == board.id)
                                    }
                                    .buttonStyle(.plain)
                                } else { boardTab(board) }
                            }
                            .id(StripItem.board(board.id))
                        }

                        if !examples {
                            Button {
                                state.protection.leave()
                                state.draft = Board(name: "", color: BoardTint.blue)
                            } label: {
                                Image(systemName: "plus").font(.system(size: 15))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(tr("Новая доска", "New Pinboard"))
                            .accessibilityLabel(tr("Новая доска", "New Pinboard"))
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: space.size.width, minHeight: space.size.height)
                    .onPreferenceChange(BoardWidths.self) { widths = $0 }
                }
                .scrollIndicators(.hidden)
                .onChange(of: state.selectedTab, initial: true) {
                    if let id = state.selectedTab {
                        reader.scrollTo(StripItem.board(id))
                    } else {
                        reader.scrollTo(StripItem.history, anchor: .trailing)
                    }
                }
                .onChange(of: state.displayBoards.map(\.id)) {
                    state.drag = nil
                    if let id = state.selectedTab { reader.scrollTo(StripItem.board(id)) }
                }
                .onChange(of: space.size.width) {
                    if let id = state.selectedTab { reader.scrollTo(StripItem.board(id), anchor: .center) }
                }
                .onChange(of: state.protection.opened) {
                    if let id = state.protection.tabID { reader.scrollTo(StripItem.board(id), anchor: .center) }
                }
            }
        }
    }

    private enum StripItem: Hashable { case history, board(UUID) }

    private func protectedTab(_ tab: VaultTab) -> some View {
        let active = state.selectedTab == tab.id
        return Button {
            state.switchBoard(tab.id)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "touchid")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.orange)
                if let emoji = tab.board.emoji, !emoji.isEmpty { Text(emoji) }
                Text(tab.board.name).font(.system(size: 13, weight: .medium)).lineLimit(1).frame(maxWidth: 180)
                if let end = state.protection.deadlines[tab.id] {
                    BoardCountdown(end: end)
                }
            }
            .padding(.horizontal, 10).frame(height: 29)
            .background(.orange.opacity(active ? 0.22 : 0.10), in: Capsule())
            .overlay { Capsule().strokeBorder(.orange.opacity(active ? 0.65 : 0.32)) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(state.protection.deadlines[tab.id] == nil
              ? tr("Открыть на 5 минут · Touch ID или пароль Mac", "Open for 5 minutes · Touch ID or Mac password")
              : tr("Доступна до конца таймера", "Available until the timer ends"))
        .accessibilityLabel(tr("Защищённая доска \(tab.board.name)", "Protected board \(tab.board.name)"))
        .accessibilityIdentifier("shelf.protected.\(tab.id.uuidString)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu {
            if active && state.protection.opened {
                Button { state.protection.beginEditor(.text) } label: {
                    Label(tr("Новый текст…", "New Text…"), systemImage: "square.and.pencil")
                }
                Divider()
            }
            if state.protection.deadlines[tab.id] != nil {
                Button { state.protection.lock(tab.id) } label: {
                    Label(tr("Заблокировать сейчас", "Lock Now"), systemImage: "lock")
                }
                .disabled(state.protection.busy)
            }
            Button {
                DispatchQueue.main.async { removingProtection = tab }
            } label: {
                Label(tr("Снять защиту", "Remove Protection"), systemImage: "lock.open")
            }
            .disabled(state.protection.busy)
            .accessibilityIdentifier("vault.removeProtection")
        }
        .popover(isPresented: Binding(get: { removingProtection == tab }, set: {
            if !$0 && removingProtection == tab { removingProtection = nil }
        }), arrowEdge: .bottom) {
            UnprotectBoardPrompt(name: tab.board.name, cancel: { removingProtection = nil }) {
                guard removingProtection == tab else { return }
                removingProtection = nil
                state.protection.unprotect(tab)
            }
        }
    }

    private func boardTab(_ board: Board) -> some View {
        let edit = {
            state.protection.leave()
            state.draft = board
        }
        let activate = {
            if state.selectedTab == board.id && !state.protection.active { edit() } else { state.switchBoard(board.id) }
        }
        return BoardButton(board: board, selected: state.selectedTab == board.id,
                           activate: activate, edit: edit, protectID: toolsAvailable ? board.id : nil, begin: {
            if !pending { state.drag = BoardDrag(id: board.id, original: state.boards.map(\.id), widths: widths) }
        }, move: { delta in
            if state.drag?.id == board.id { state.drag?.distance = delta }
        }, finish: finishDrag, file: { file($0, board.id) })
        .background {
            GeometryReader { bounds in
                Color.clear.preference(key: BoardWidths.self, value: [board.id: bounds.size.width])
            }
        }
        .popover(isPresented: editorBinding(for: board.id), arrowEdge: .top) { editor }
        .offset(x: state.drag?.offset(board.id) ?? 0)
        .animation(reduceMotion || state.drag?.id == board.id ? nil : .easeOut(duration: 0.15),
                   value: state.drag?.offset(board.id))
        .zIndex(state.drag?.id == board.id ? 1 : 0)
    }

    private func finishDrag(_ accepted: Bool) {
        guard let drag = state.drag else { return }
        let order = drag.proposed
        guard accepted, order != drag.original, state.boards.map(\.id) == drag.original else {
            state.drag = nil
            return
        }
        pending = true
        Task {
            defer {
                state.drag = nil
                pending = false
            }
            do { try await reorder(order) } catch { reorderError = error.localizedDescription }
        }
    }

    private func editorBinding(for id: UUID?) -> Binding<Bool> {
        Binding(get: {
            guard let draft = state.draft else { return false }
            return state.creating ? id == nil : id == draft.id
        }, set: { visible in
            if !visible && (state.creating ? id == nil : id == state.draft?.id) {
                state.confirmingDelete = false
                state.draft = nil
            }
        })
    }

    @ViewBuilder private var editor: some View {
        if let draft = state.draft {
            BoardEditor(state: state, original: draft, creating: state.creating, save: save, delete: delete)
                .id(draft.id)
        }
    }
}

struct BoardCountdown: View {
    let end: ContinuousClock.Instant

    static func label(seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let remaining = ContinuousClock.now.duration(to: end).components
            let seconds = max(0, Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0))
            Text(verbatim: Self.label(seconds: seconds))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .frame(width: 32)
                .foregroundStyle(.orange)
                .accessibilityLabel(tr("До блокировки \(seconds) сек.", "Locks in \(seconds) seconds"))
                .accessibilityIdentifier("vault.countdown")
        }
    }
}

struct UnprotectBoardPrompt: View {
    let name: String
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "lock.open").font(.title2).foregroundStyle(.orange)
                Text(tr("Снять защиту с «\(name)»?", "Remove protection from “\(name)”?"))
                    .font(.headline).lineLimit(2)
            }
            Text(tr("Доска откроется без пароля. Карточки войдут в обычный экспорт. Одинаковые карточки объединятся.",
                    "This board will open without a password. Cards will be included in exports. Identical items will merge."))
            Text(tr("Подтвердите действие через Touch ID или пароль Mac.",
                    "Confirm with Touch ID or your Mac password."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(tr("Снять защиту", "Remove Protection"), action: confirm)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("vault.confirmRemoveProtection")
            }.padding(.top, 3)
        }
        .frame(width: 286, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(17)
    }
}

private struct BoardButton: View {
    let board: Board
    let selected: Bool
    let activate: () -> Void
    let edit: () -> Void
    let protectID: UUID?
    let begin: () -> Void
    let move: (CGFloat) -> Void
    let finish: (Bool) -> Void
    let file: ([UUID]) -> Void
    @State private var targeted = false

    var body: some View {
        Button(action: activate) {
            TabLabel(board: board, selected: selected)
        }
        .buttonStyle(.plain)
        .background(Color.accentColor.opacity(targeted ? 0.20 : 0), in: Capsule())
        .overlay {
            if targeted { Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5) }
            BoardSurface(activate: activate, edit: edit, protectID: protectID, boardName: board.name, begin: begin, move: move, finish: finish,
                         file: file, targeted: $targeted)
        }
        .help(board.name)
        .accessibilityAction(named: tr("Изменить", "Edit"), edit)
    }
}

private struct TabLabel: View {
    let board: Board?
    let selected: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            if let board {
                if let emoji = board.emoji, !emoji.isEmpty { Text(emoji) }
                else if BoardTint.normalized(board.color) != nil {
                    Circle().fill(BoardTint.color(board.color)).frame(width: 10, height: 10)
                }
                Text(board.name).lineLimit(1).frame(maxWidth: 200)
            } else {
                Image(systemName: "clock")
                Text(tr("Буфер обмена", "Clipboard"))
            }
        }
        .font(.system(size: 13, weight: .regular))
        .padding(.horizontal, 10.4)
        .frame(height: 28)
        .background(.primary.opacity(selected ? 0.08 : hover ? 0.05 : 0), in: Capsule())
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ShelfIconButton: View {
    let symbol: String
    let label: String
    var destructive = false
    var selected = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 32, height: 32)
                .foregroundStyle(selected ? Color.accentColor : destructive && hovered ? Color.red : Color.primary)
                .background {
                    Circle().fill(selected ? Color.accentColor.opacity(hovered ? 0.22 : 0.14)
                                  : (destructive ? Color.red : Color.primary).opacity(hovered ? 0.12 : 0))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
        .onHover { hovered = $0 }
    }
}

struct RecordingButton: View {
    @ObservedObject var options: Options
    var compact = false
    @State private var hovered = false

    private var label: String {
        options.paused ? tr("Возобновить запись", "Resume recording") : tr("Приостановить запись", "Pause recording")
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if options.paused { options.paused = false }
                else { options.pauseRecording() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: options.paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 13, weight: .semibold))
                    if !compact, let end = options.pauseUntil {
                        Text(timerInterval: Date.distantPast...end, countsDown: true)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .frame(width: 36)
                    }
                }
                .padding(.leading, 5).frame(minWidth: 32, minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityIdentifier("shelf.recording")
            .help(label)
            Menu {
                Button(tr("На 5 минут", "For 5 minutes")) { options.pauseRecording(for: 5 * 60) }
                Button(tr("На 30 минут", "For 30 minutes")) { options.pauseRecording(for: 30 * 60) }
                Button(tr("Пока не верну", "Until I resume")) { options.pauseRecording() }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 21, height: 30)
                    .padding(.trailing, 3)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(tr("Длительность паузы", "Pause duration"))
            .help(tr("Длительность паузы", "Pause duration"))
        }
        .foregroundStyle(options.paused ? Color.orange : Color.primary)
        .background {
            Capsule().fill(options.paused ? Color.orange.opacity(hovered ? 0.25 : 0.15)
                            : Color.primary.opacity(hovered ? 0.09 : 0))
        }
        .onHover { hovered = $0 }
    }
}
