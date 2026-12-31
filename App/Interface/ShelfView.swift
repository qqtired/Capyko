import SwiftUI

struct ShelfView: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject var options: Options
    @ObservedObject private var protection: ShelfVault

    init(model: ShelfModel, options: Options) {
        self.model = model
        self.options = options
        self.protection = model.protection
    }
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    private var vertical: Bool { options.shelfPosition.isSide }
    private var resizeAlignment: Alignment {
        switch options.shelfPosition {
        case .bottom: .top
        case .left: .trailing
        case .right: .leading
        }
    }

    var body: some View {
        Group {
            if model.masked {
                VStack(spacing: 12) {
                    Image(systemName: "eye.slash").font(.largeTitle).foregroundStyle(.secondary)
                    Text(tr("Содержимое скрыто", "Content is hidden")).font(.headline)
                    Text(tr("При демонстрации экрана открытые карточки будут видны другим.",
                            "Anyone watching your screen will see the cards you reveal."))
                        .foregroundStyle(.secondary)
                    let layout = vertical ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Button(tr("Настройки…", "Settings…")) { model.perform?(.settings) }
                        Button(tr("Показать до закрытия", "Reveal until closed")) { model.masked = false }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            } else {
                GeometryReader { bounds in
                    contents(ShelfMetrics(height: bounds.size.height, sideWidth: vertical ? bounds.size.width : nil))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: resizeAlignment) {
            if model.lesson == nil || model.lesson == .examples {
                ShelfResizeEdge(position: options.shelfPosition)
                    .frame(width: vertical ? 12 : nil, height: vertical ? nil : 12)
                    .padding(vertical ? .vertical : .horizontal, 22)
            }
        }
        .allowsHitTesting(model.confirmation == nil)
        .accessibilityHidden(model.confirmation != nil)
        .coordinateSpace(name: "shelf")
        .background { surface }
        .overlayPreferenceValue(TourTargets.self) { targets in
            if model.lesson != nil && model.lesson != .examples {
                TourOverlay(model: model, player: model.playback, targets: targets,
                            reduceMotion: options.reduceMotion)
            }
        }
        .overlay {
            if let request = model.confirmation {
                confirmation(request)
            }
        }
        .animation(options.reduceMotion ? nil : .easeOut(duration: 0.14), value: model.confirmation)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.14)).allowsHitTesting(false) }
        .environment(\.locale, options.language.locale)
        .id(options.language)
        .transaction { if options.reduceMotion { $0.disablesAnimations = true } }
    }

    private func confirmation(_ request: ShelfConfirmation) -> some View {
        let quitting = request == .quit
        let title: String, detail: String, button: String
        switch request {
        case .quit:
            title = tr("Завершить \(Product.name)?", "Quit \(Product.name)?")
            detail = tr("Запись новых копий остановится.", "Clipboard recording will stop.")
            button = tr("Завершить", "Quit")
        case .removeExamples:
            title = tr("Удалить все примеры?", "Remove all examples?")
            detail = tr("Ваши карточки и доски останутся.", "Your cards and boards will stay.")
            button = tr("Удалить все", "Remove all")
        case .deletePrivate:
            title = tr("Удалить карточку?", "Delete this card?")
            detail = tr("Восстановить её не получится.", "This cannot be undone.")
            button = tr("Удалить", "Delete")
        }
        return ZStack {
            Color.black.opacity(0.40)
                .contentShape(Rectangle())
                .onTapGesture { model.confirmation = nil }
            VStack(spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: quitting ? "power" : "trash")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.red)
                        .frame(width: 42, height: 42)
                        .background(.red.opacity(0.11), in: .circle)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.system(size: 17, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(detail)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    Button { model.confirmation = nil } label: {
                        Text(tr("Отмена", "Cancel")).frame(maxWidth: .infinity)
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.bordered)
                    // The shelf can be non-key, so use the same plain button as the
                    // header controls and keep the confirmation visually distinct.
                    Button {
                        switch request {
                        case .quit: model.confirmQuit()
                        case .removeExamples: model.confirmExampleRemoval()
                        case .deletePrivate(let id): protection.confirmDelete(id)
                        }
                    } label: {
                        Text(button)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(Color(red: 0.80, green: 0.16, blue: 0.17), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .controlSize(.large)
            }
            .frame(maxWidth: 318)
            .padding(22)
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 23))
            .overlay(RoundedRectangle(cornerRadius: 23).strokeBorder(.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.23), radius: 18, y: 5)
            .padding(.horizontal, 12)
            .accessibilityElement(children: .contain)
        }
        .transition(.opacity)
    }

    private func contents(_ metrics: ShelfMetrics) -> some View {
        VStack(spacing: 0) {
            ShelfHeader(state: model.header, recording: model.recordingOptions ?? options,
                        barHeight: metrics.header, vertical: vertical,
                        reserveBack: model.hasReturn || model.lesson == .examples,
                        learning: model.lesson != nil && model.lesson != .examples,
                        examples: model.lesson == .examples, save: { board in
                try await model.boardChange { library in
                    try await library.save(board)
                    if let pending = model.newBoard, pending.id == board.id {
                        try await library.file(pending.items, in: board.id, value: true)
                    }
                    model.newBoard = nil
                }
            }, delete: { board in
                try await model.boardChange { try await $0.removeBoard(board.id) }
            }, reorder: { ids in
                try await model.boardChange { try await $0.reorder(ids) }
            }, file: { ids, board in
                model.file(ids, board: board, open: true)
            }, settings: { model.perform?(.settings) }, quit: { model.requestQuit() })
            .frame(height: metrics.header)
            .overlay(alignment: vertical ? .topLeading : .leading) {
                if model.lesson == .examples {
                    Button { model.requestExampleRemoval() } label: {
                        Label(tr("Удалить примеры", "Remove examples"), systemImage: "trash")
                            .labelStyle(ShelfNavigationLabel(vertical: vertical))
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, vertical ? 6 : 12).frame(height: 30)
                            .background(.primary.opacity(0.08), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, vertical ? 12 : 18)
                    .padding(.top, vertical ? 10 : 0)
                    .accessibilityIdentifier("shelf.removeExamples")
                } else if model.hasReturn && !protection.active {
                    Button { model.goBack() } label: {
                        Label(tr("К результатам", "Back to results"), systemImage: "arrow.uturn.backward")
                            .labelStyle(ShelfNavigationLabel(vertical: vertical))
                    }
                    .buttonStyle(.borderless)
                    .padding(.leading, vertical ? 16 : 24)
                    .padding(.top, vertical ? 16 : 0)
                }
            }
            .zIndex(2)
            .allowsHitTesting(model.lesson == nil || model.lesson == .examples || model.header.searching)
            if protection.opened, protection.editor == nil, !protection.cards.isEmpty {
                row(metrics, protected: true)
                    .privacySensitive()
                    .transaction { $0.disablesAnimations = true }
            } else if protection.active {
                ShelfVaultView(vault: protection, metrics: metrics)
            } else if let message = model.failed {
                VStack(spacing: 10) {
                    Text(verbatim: message)
                    Button(tr("Повторить", "Retry")) { model.update() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.cards.isEmpty && !(model.favoritesCollapsed && model.favoriteCount > 0) {
                placeholder
            } else {
                row(metrics)
                    .padding(.bottom, vertical && model.hints && options.showHints ? 20 : 0)
            }
        }
        .overlay(alignment: .bottom) {
            if !protection.active && model.hints && options.showHints && (model.lesson == nil || model.lesson == .examples) && !model.cards.isEmpty {
                Text(vertical ? tr("↵  Копировать    Пробел  Просмотр", "↵  Copy    Space  Preview") :
                        tr("↵  Копировать     ⌥↵  Только текст     Пробел  Просмотр     ⌘E  Изменить     ⌘F  Поиск     ⌘N  Создать",
                        "↵  Copy     ⌥↵  Plain text     Space  Preview     ⌘E  Edit     ⌘F  Search     ⌘N  New"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8).padding(.bottom, metrics.height < 280 ? 3 : 5)
            }
        }
    }

    @ViewBuilder private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        ZStack {
            if opaque {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.regularMaterial)
            }
            if !options.shelfTint.isEmpty {
                shape.fill(ShelfPalette.background(options.shelfTint, dark: scheme == .dark))
                    .opacity(opaque ? 1 : 0.83)
            }
        }
    }

    private var placeholder: some View {
        let filtered = model.query != ClipQuery(board: model.query.board)
        let board = model.query.board != nil
        return VStack(spacing: 9) {
            if model.loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: filtered ? "magnifyingglass" : board ? "pin" : "doc.on.clipboard")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text(filtered ? tr("Совпадений нет", "No matches")
                     : board ? tr("На доске пока пусто", "This board is empty")
                     : tr("Здесь появятся ваши копии", "Your clipboard history starts here"))
                    .font(.headline)
                if filtered {
                    Button(tr("Сбросить фильтры", "Clear filters")) { model.header.reset() }
                } else if board {
                    Text(tr("Перетащите карточку из истории на название доски.", "Drag a card from history onto the board name."))
                        .foregroundStyle(.secondary)
                } else if options.paused {
                    Button(tr("Возобновить запись", "Resume recording")) { options.paused = false }
                } else {
                    Text(tr("Скопируйте текст, файл или изображение с помощью ⌘C.", "Copy text, a file or an image with ⌘C."))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, vertical ? 18 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 30)
    }

    private func row(_ metrics: ShelfMetrics, protected: Bool = false) -> some View {
        let items = protected ? protection.cards : model.cards
        let scope = protected ? protection.tabID : model.query.board
        let split = items.first?.isFavorite(in: scope) == true
            ? items.first { !$0.isFavorite(in: scope) }?.id : nil
        let folded = !protected && model.favoritesCollapsed && model.favoriteCount > 0
        let primary = protected ? protection.selected : model.selection.primary
        return ScrollViewReader { proxy in
            ScrollView(vertical ? .vertical : .horizontal) {
                if vertical {
                    LazyVStack(spacing: 0) { cards(metrics, items: items, protected: protected, split: split, folded: folded) }
                        .padding(.top, 8).padding(.bottom, 22)
                        .frame(maxWidth: .infinity)
                } else {
                    LazyHStack(spacing: 0) { cards(metrics, items: items, protected: protected, split: split, folded: folded) }
                        .padding(.horizontal, metrics.edge)
                        .padding(.top, metrics.top)
                        .padding(.bottom, max(10, metrics.height - metrics.header - metrics.side - metrics.top - 16))
                }
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: .infinity, alignment: .top)
            .onChange(of: metrics.side) {
                if let primary { proxy.scrollTo(primary) }
            }
            .onChange(of: protection.selected, initial: true) {
                if protected, let primary { proxy.scrollTo(primary) }
            }
            .onChange(of: model.scrollRequest, initial: true) {
                guard !protected else { return }
                if folded && model.selection.primary == model.cards.first?.id {
                    proxy.scrollTo("foldedFavorites")
                } else if let primary = model.selection.primary {
                    proxy.scrollTo(primary)
                }
            }
        }
    }

    @ViewBuilder private func cards(_ metrics: ShelfMetrics, items: [Card], protected: Bool, split: UUID?, folded: Bool) -> some View {
        if folded {
            FavoritesHandle(model: model, metrics: metrics, collapsed: true)
                .padding(vertical ? .bottom : .trailing, max(15, metrics.gap * 0.65))
                .id("foldedFavorites")
            if model.cards.isEmpty && !model.loading {
                Text(tr("Избранное свёрнуто", "Favorites are collapsed"))
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
        }
        ForEach(items) { card in
            ShelfCard(model: model, options: options, card: card, side: metrics.side, protected: protected,
                      isPrivateSelection: protected && card.id == protection.selected)
                .allowsHitTesting(model.lesson == nil || model.lesson == .examples)
                .overlay {
                    if model.lesson != nil && model.lesson != .examples {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture {
                                model.playback.takeControl()
                                model.click(card, modifiers: [], count: 1, singleClick: false)
                            }
                    }
                }
                .padding(vertical ? .top : .leading, card.id == split ? metrics.favoritesGap :
                         (card.id == items.first?.id ? 0 : metrics.gap))
                .overlay(alignment: vertical ? .top : .leading) {
                    if card.id == split, protected {
                        Divider().frame(width: vertical ? metrics.side : metrics.favoritesGap,
                                        height: vertical ? metrics.favoritesGap : metrics.side)
                    } else if card.id == split {
                        FavoritesHandle(model: model, metrics: metrics, collapsed: false)
                    }
                }
                .padding(.vertical, 7)
                .id(card.id)
                .onAppear { if !protected { model.reached(card) } }
        }
        if !protected && model.canFold && !folded && split == nil && model.favoriteCount > 0 {
            FavoritesHandle(model: model, metrics: metrics, collapsed: false)
        }
    }
}

private struct ShelfNavigationLabel: LabelStyle {
    let vertical: Bool
    func makeBody(configuration: Configuration) -> some View {
        if vertical { Label(configuration).labelStyle(.iconOnly) }
        else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}

private struct FavoritesHandle: View {
    @ObservedObject var model: ShelfModel
    let metrics: ShelfMetrics
    let collapsed: Bool
    @State private var hovering = false

    private var label: String {
        collapsed ? tr("Развернуть избранное", "Expand favorites")
                  : tr("Свернуть избранное", "Collapse favorites")
    }

    var body: some View {
        Button(action: model.toggleFavorites) {
            let layout = metrics.vertical ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
            layout {
                Image(systemName: "star.fill")
                    .font(.system(size: collapsed ? 13 : 10))
                    .frame(height: collapsed ? 16 : 12)
                    .foregroundStyle(collapsed || hovering ? Color.yellow : Color.secondary.opacity(0.65))
                if collapsed {
                    Text(model.favoriteCount.formatted())
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.7)
                } else {
                    Capsule().fill(Color.secondary.opacity(0.65))
                        .frame(width: metrics.vertical ? nil : 1, height: metrics.vertical ? 1 : nil)
                }
            }
            .padding(metrics.vertical ? .horizontal : .vertical, 6)
            .frame(width: metrics.vertical ? metrics.side : metrics.favoritesGap,
                   height: metrics.vertical ? metrics.favoritesGap : metrics.side)
            .background {
                if collapsed || hovering {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.12 : 0.07))
                        .padding(metrics.vertical ? .vertical : .horizontal, collapsed ? 0 : 6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.canFold ? label : tr("Избранное", "Favorites"))
        .accessibilityLabel(label)
        .accessibilityValue(model.favoriteCount.formatted())
        .accessibilityIdentifier("shelf.favorites")
        .disabled(!model.canFold)
        .accessibilityHidden(!model.canFold)
        .onHover { hovering = $0 && model.canFold }
    }
}

private struct ShelfCard: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject var options: Options
    let card: Card
    let side: CGFloat
    let protected: Bool
    let isPrivateSelection: Bool
    @State private var hovered = false

    var body: some View {
        let route = model.protection
        let primary = protected ? isPrivateSelection : card.id == model.selection.primary
        let selected = protected ? isPrivateSelection : model.selection.ids.contains(card.id)
        let board = protected ? route.tabID : model.query.board
        CardFace(card: card, side: side, selected: selected, starred: card.isFavorite(in: board), onBoard: board != nil,
                 hovered: hovered, showSource: options.showSource, showTime: options.showTime,
                 fetchLinks: !protected && options.fetchLinks, load: {
                     if !protected { return try await model.library.content(card.id) }
                     guard let entry = route.entries.first(where: { $0.id == card.id }) else { throw VaultError.locked }
                     return entry.content
                 },
                 onStar: { if protected { route.favorite(card.id) } else { model.favorite([card]) } }, boards: model.header,
                 onTrash: { if protected { route.requestDelete(card.id) } else { model.remove([card.id]) } },
                 onRename: { if protected { route.beginEditor(.title(card.id)) } else { model.beginRename(card) } },
                 renameText: Binding(get: { !protected && model.renameID == card.id ? model.draft : nil },
                                     set: { if !protected && model.renameID == card.id { model.draft = $0 } }),
                 finishRename: { commit in
                     if !protected && model.renameID == card.id { model.finishRename(commit) }
                 }, example: model.lesson == .examples, protected: protected)
            .anchorPreference(key: TourTargets.self, value: .bounds) {
                guard model.lesson != nil, model.lesson != .examples else { return [:] }
                if primary { return [.card: $0] }
                if model.cards.count == 2, model.cards.last?.id == card.id { return [.second: $0] }
                return [:]
            }
            .background { CardInput(model: model, card: card, singleClick: options.singleClick, protected: protected) }
            .onGeometryChange(for: CGRect?.self) { geometry in
                primary ? geometry.frame(in: .named("shelf")) : nil
            } action: { rect in
                guard let rect, (protected ? route.selected : model.selection.primary) == card.id else { return }
                let position = (card.id, CGPoint(x: rect.midX, y: rect.midY))
                if protected { route.anchor = position } else { model.primaryPosition = position }
                model.primaryChanged?()
            }
            .overlay {
                if !protected && model.flash == card.id {
                    RoundedRectangle(cornerRadius: 21).stroke(.tint, lineWidth: 3)
                        .padding(-4).allowsHitTesting(false)
                }
            }
            .onHover { hovered = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: card.title ?? card.kind.label))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityAction {
                if protected { route.select(card.id); route.copy(card.id) }
                else { model.focus(card); model.perform?(.copy(plain: false)) }
            }
    }
}
