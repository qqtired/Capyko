import AppKit
import Combine

enum ShelfConfirmation: Equatable { case removeExamples, quit, deletePrivate(UUID) }

enum ShelfAction {
    case removeExamples
    case qr, converted(String), rotate(Int), activate(plain: Bool), dropOutside, copy(plain: Bool), paste, preview, edit, open, compose, queue, create, settings, close
}

@MainActor
final class ShelfModel: ObservableObject {
    let library: ClipLibrary
    let header = HeaderState()
    var protection: ShelfVault { header.protection }
    weak var recordingOptions: Options?
    @Published private(set) var cards: [Card] = []
    @Published var selection = CardSelection()
    @Published var renameID: UUID?
    @Published var draft: String?
    @Published var hints = false
    @Published var lesson: ShelfLesson?
    @Published var confirmation: ShelfConfirmation?
    var quitApplication: () -> Void = { NSApp.terminate(nil) }
    var removeExamples: (() -> Void)?
    let playback = TourPlayback()
    var finishLesson: (() -> Void)?
    @Published var masked = false
    @Published var flash: UUID?
    @Published private(set) var hasReturn = false
    @Published private(set) var scrollRequest = 0
    @Published private(set) var failed: String?
    @Published private(set) var loading = false
    @Published private(set) var query = ClipQuery()
    var perform: ((ShelfAction) -> Void)?
    var notice: ((String) -> Void)?
    var changed: (() -> Void)?
    var deleted: (([UUID]) -> Void)?
    var primaryChanged: (() -> Void)?
    var primaryPosition: (id: UUID, center: CGPoint)?
    var isPresented = false
    private var prior: (query: ClipQuery, selection: CardSelection, lastSelected: UUID, loaded: Int)?
    @Published private(set) var favoriteCount = 0
    @Published private var folded: Set<String>
    private let preferences: UserDefaults?
    private static let foldKey = "foldedFavoriteScopes"
    private var scopeKey: String { query.board?.uuidString ?? "history" }
    var canFold: Bool {
        !header.searching && !hasReturn && query == ClipQuery(board: query.board) &&
            (lesson == nil || lesson == .examples)
    }
    var favoritesCollapsed: Bool { canFold && folded.contains(scopeKey) }
    private var visibleQuery: ClipQuery {
        var filter = query
        filter.excludingFavorites = favoritesCollapsed
        return filter
    }
    private var capacity = 100
    private var more = false
    private var request: Task<Void, Never>?
    private var focusTask: Task<Void, Never>?
    private var paging: Task<Void, Never>?
    var newBoard: (id: UUID, items: [UUID])?

    init(library: ClipLibrary, preferences: UserDefaults? = nil) {
        self.library = library
        self.preferences = preferences
        self.folded = Set(preferences?.stringArray(forKey: Self.foldKey) ?? [])
        header.onSearchVisibility = { [weak self] in
            guard let self, isPresented, folded.contains(scopeKey) else { return }
            update(first: true)
        }
        header.onQuery = { [weak self] value in
            guard let self, !playback.typing, value != query else { return }
            query = value
            favoriteCount = 0
            capacity = 100
            selection.select(nil)
            cards = []
            update(first: true, delay: lesson == nil && !value.search.isEmpty)
        }
    }

    var primary: Card? { cards.first { $0.id == selection.primary } }
    var selected: [Card] { cards.filter { selection.ids.contains($0.id) } }
    var order: [UUID] { cards.map(\.id) }

    func toggleFavorites() {
        guard isPresented, canFold, favoriteCount > 0, confirmation == nil else { return }
        if folded.contains(scopeKey) { folded.remove(scopeKey) }
        else { folded.insert(scopeKey) }
        preferences?.set(folded.sorted(), forKey: Self.foldKey)
        capacity = 100
        // Keep hidden cards out of multi-selection and keyboard commands immediately.
        if favoritesCollapsed { cards.removeAll { $0.isFavorite(in: query.board) } }
        selection.select(cards.first?.id)
        reveal()
        update(first: true)
    }

    func open(whenReady: (() -> Void)? = nil) {
        releaseCards()
        isPresented = true
        header.reset()
        selection.select(cards.first?.id)
        refreshLists()
        update(first: true, whenReady: whenReady)
    }

    func close(keepFrame: Bool = false) {
        protection.leave()
        isPresented = false
        confirmation = nil
        finishRename(true)
        request?.cancel()
        paging?.cancel()
        focusTask?.cancel()
        hints = false
        prior = nil
        hasReturn = false
        flash = nil
        if !keepFrame { releaseCards() }
    }

    func releaseCards() {
        guard !isPresented else { return }
        header.reset()
        capacity = 100
        favoriteCount = 0
        cards = []
        selection.select(nil)
        primaryPosition = nil
    }

    func refreshLists() {
        Task {
            do {
                let boards = try await library.boards()
                header.boards = boards
                if let active = query.board, !boards.contains(where: { $0.id == active }) {
                    header.switchBoard(nil)
                }
                header.sources = try await library.sourceNames()
            } catch { report(error) }
        }
    }

    func update(first: Bool = false, delay: Bool = false, focus: UUID? = nil,
                include: UUID? = nil, whenReady: (() -> Void)? = nil) {
        request?.cancel()
        paging?.cancel()
        paging = nil
        more = false
        guard isPresented else { return }
        let position = selection.primary.flatMap { order.firstIndex(of: $0) } ?? 0
        let current = visibleQuery
        loading = true
        failed = nil
        request = Task {
            do {
                if delay { try await Task.sleep(for: .milliseconds(75)) }
                var starred = current
                starred.excludingFavorites = false
                starred.favoritesOnly = true
                let stars = try await library.count(starred)
                try Task.checkCancellation()
                if favoriteCount != stars { favoriteCount = stars }
                if !current.excludingFavorites && !current.favoritesOnly {
                    capacity = max(capacity, 100 + stars)
                }
                if let target = focus ?? include, let index = try await library.position(of: target, in: current) {
                    try Task.checkCancellation()
                    capacity = max(capacity, index + 21)
                }
                let count = capacity
                let page = try await library.cards(current, offset: 0, limit: count + 1)
                try Task.checkCancellation()
                cards = Array(page.prefix(count))
                more = page.count > count
                if first { selection.select(cards.first?.id) }
                if let focus, cards.contains(where: { $0.id == focus }) { selection.select(focus) }
                selection.reconcile(order, fallbackIndex: position)
                loading = false
                reveal()
                whenReady?()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                loading = false
                failed = error.localizedDescription
                whenReady?()
            }
        }
    }

    func reached(_ card: Card) {
        guard more, paging == nil, let i = cards.firstIndex(where: { $0.id == card.id }),
              i >= cards.count - 20 else { return }
        let offset = cards.count
        let filter = visibleQuery
        paging = Task {
            do {
                let next = try await library.cards(filter, offset: offset, limit: 201)
                try Task.checkCancellation()
                let old = Set(order)
                cards.append(contentsOf: next.prefix(200).filter { !old.contains($0.id) })
                capacity = max(capacity, cards.count)
                more = next.count > 200
            } catch {
                if !Task.isCancelled { report(error) }
            }
            if !Task.isCancelled { paging = nil }
        }
    }

    func reveal() {
        scrollRequest &+= 1
        primaryChanged?()
        if let primary { reached(primary) }
    }

    func click(_ card: Card, modifiers: NSEvent.ModifierFlags, count: Int, singleClick: Bool) {
        header.blur()
        if renameID != nil { finishRename(true) }
        let cmd = modifiers.contains(.command), shift = modifiers.contains(.shift)
        guard count == 1 || (count == 2 && !cmd && !shift && !singleClick) else { return }
        selection.click(card.id, order: order, toggle: cmd, range: shift)
        reveal()
        if !cmd && !shift && (count == 2 || singleClick) { perform?(.activate(plain: modifiers.contains(.option))) }
    }

    func focus(_ card: Card) {
        header.blur()
        if !selection.ids.contains(card.id) { selection.select(card.id); reveal() }
    }

    func move(_ delta: Int, extend: Bool) {
        header.blur()
        selection.move(delta, order: order, extend: extend)
        reveal()
    }

    func switchTab(_ index: Int) {
        let tabs = header.displayBoards
        guard index >= 0, index <= tabs.count else { return }
        header.switchBoard(index == 0 ? nil : tabs[index - 1].id)
    }

    func selectAll() {
        let filter = visibleQuery
        Task {
            do {
                let total = try await library.count(filter)
                guard total > 0, isPresented, filter == visibleQuery else { return }
                if total > cards.count {
                    let all = try await library.cards(filter, offset: 0, limit: total)
                    guard isPresented, filter == visibleQuery else { return }
                    paging?.cancel()
                    paging = nil
                    capacity = total
                    more = false
                    cards = all
                }
                guard let first = cards.first, let last = cards.last else { return }
                selection.select(first.id)
                selection.click(last.id, order: order, range: true)
                reveal()
                notice?(tr("Выбрано: \(cards.count)", "Selected: \(cards.count)"))
            } catch { report(error) }
        }
    }

    func nextTab() {
        let tabs = header.displayBoards
        let index = header.selectedTab.flatMap { id in tabs.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        switchTab((index + 1) % (tabs.count + 1))
    }

    func showInHistory() {
        guard let id = selection.primary else { return }
        if primary?.boardOnly == true {
            notice?(tr("Скопируйте карточку, чтобы вернуть её в историю", "Copy this card to bring it back to history"))
            return
        }
        if query != ClipQuery() {
            let lastSelected = cards.last { selection.ids.contains($0.id) }?.id ?? id
            prior = (query, selection, lastSelected, cards.count)
            hasReturn = true
        }
        header.restore(ClipQuery())
        update(focus: id)
        flash = id
        focusTask?.cancel()
        focusTask = Task {
            try? await Task.sleep(for: .milliseconds(1150))
            if !Task.isCancelled { flash = nil }
        }
    }

    func goBack() {
        guard let saved = prior else { return }
        prior = nil
        hasReturn = false
        header.restore(saved.query)
        selection = saved.selection
        // The primary can be at either end. Reload through the farthest selection,
        // keeping the previous page depth in case that card was deleted.
        capacity = max(capacity, saved.loaded)
        update(include: saved.lastSelected)
    }

    func beginRename(_ card: Card) {
        focus(card)
        renameID = card.id
        draft = card.title ?? ""
    }

    func finishRename(_ commit: Bool) {
        guard let id = renameID else { return }
        let value = draft?.trimmingCharacters(in: .whitespacesAndNewlines)
        renameID = nil
        draft = nil
        guard commit else { return }
        run { try await $0.rename(id, title: value?.isEmpty == false ? value : nil) }
    }

    func favorite(_ items: [Card]) {
        let scope = query.board
        let next = !items.allSatisfy { $0.isFavorite(in: scope) }
        run { try await $0.favorite(items.map(\.id), in: scope, value: next) }
    }

    func remove(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        if lesson == .examples { requestExampleRemoval(); return }
        let scope = query.board
        run { [weak self] db in
            let gone = try await db.delete(ids, from: scope)
            if !gone.isEmpty { self?.deleted?(gone) }
            if scope != nil {
                self?.notice?(tr("Убрано с доски · ⌘Z для отмены", "Removed from board · ⌘Z to undo"))
            } else if gone.isEmpty {
                self?.notice?(tr("Осталось на досках · ⌘Z для отмены", "Kept on boards · ⌘Z to undo"))
            } else {
                self?.notice?(tr("Убрано из истории · ⌘Z для отмены", "Removed from history · ⌘Z to undo"))
            }
        }
    }

    func requestQuit() {
        guard isPresented, confirmation == nil else { return }
        header.blur()
        confirmation = .quit
    }

    func confirmQuit() {
        guard isPresented, confirmation == .quit else { return }
        confirmation = nil
        quitApplication()
    }

    func requestExampleRemoval() {
        guard lesson == .examples, isPresented, confirmation == nil else { return }
        header.blur()
        perform?(.removeExamples)
    }

    func confirmExampleRemoval() {
        guard lesson == .examples, isPresented, confirmation == .removeExamples else { return }
        confirmation = nil
        removeExamples?()
    }

    func undo() {
        Task {
            do {
                let restored = try await library.undoDelete()
                if let id = restored.first {
                    changed?()
                    update(focus: id)
                    notice?(tr("Восстановлено: \(restored.count)", "Restored: \(restored.count)"))
                } else { NSSound.beep() }
            } catch { report(error) }
        }
    }

    func file(_ ids: [UUID], board: UUID, open: Bool) {
        run { [weak self] db in
            try await db.file(ids, in: board, value: true)
            if open { self?.header.switchBoard(board) }
            self?.notice?(tr("На доску добавлено: \(ids.count)", "Added to board: \(ids.count)"))
        }
    }

    func boardChange(_ job: (ClipLibrary) async throws -> Void) async throws {
        try await job(library)
        header.boards = try await library.boards()
        if let board = query.board, !header.boards.contains(where: { $0.id == board }) {
            header.switchBoard(nil)
        }
        changed?()
        update()
    }

    private func run(_ operation: @escaping (ClipLibrary) async throws -> Void) {
        Task {
            do {
                try await operation(library)
                changed?()
                update()
            } catch { report(error) }
        }
    }

    func report(_ error: Error) {
        if !(error is CancellationError) { notice?(error.localizedDescription) }
    }
}

extension ShelfModel {
    /// Immediately remove stale visible selections and outstanding page results
    /// after a card leaves the ordinary history for a protected board.
    func redact(_ ids: Set<UUID>, board: UUID?) {
        request?.cancel()
        paging?.cancel()
        focusTask?.cancel()
        prior = nil
        hasReturn = false
        if let renameID, ids.contains(renameID) { self.renameID = nil; draft = nil }
        if let flash, ids.contains(flash) { self.flash = nil }
        cards.removeAll { ids.contains($0.id) }
        selection.reconcile(order)
        if let board { header.boards.removeAll { $0.id == board } }
        if (query.board == board && board != nil) || !query.search.isEmpty ||
            board.map(query.boards.contains) == true {
            header.switchBoard(nil)
        }
    }
}
