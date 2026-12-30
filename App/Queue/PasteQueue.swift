import Foundation

/// Platform services are isolated so simulations never install a shortcut, touch
/// the system clipboard, inspect the foreground app or open a window.
@MainActor
protocol QueueDesktop: AnyObject {
    var trusted: Bool { get }
    var destination: pid_t? { get }
    var changeCount: Int { get }
    func intercept(_ enabled: Bool) -> Bool
    func postPaste(to destination: pid_t, expecting changeCount: Int) -> Bool
    func show(_ queue: PasteQueue)
    func hide()
}

@MainActor
final class PasteQueue {
    enum Mode { case automatic, waitingForApp, needsAccess, unavailable, manual }

    var onLoad: ((_ card: Card, _ expectedChangeCount: Int) async throws -> Int)? { didSet { refresh() } }
    var onEdit: ((Card) -> Void)?
    var onLatest: (() async -> [Card])?
    var onNotice: ((String) -> Void)?
    var onChange: (() -> Void)?

    private(set) var active = false
    private(set) var newestFirst = false
    private(set) var mode: Mode = .waitingForApp
    private(set) var dark: Bool?
    private(set) var hiddenFromSharing = false
    private(set) var shortcut = "⌃⌥⌘N"
    private(set) var loading: Task<Void, Never>?
    private(set) var fetching: Task<Void, Never>?
    private var items: [Card] = []
    private var manual = false
    private var intendedTarget: pid_t?

    func canWrite(_ card: Card) -> Bool {
        guard active, loading != nil, next?.id == card.id, next?.revision == card.revision else { return false }
        if let intendedTarget { return desktop.trusted && desktop.destination == intendedTarget }
        return true
    }
    private let desktop: QueueDesktop

    /// The view, drag destinations and keyboard actions all use the same order.
    var ordered: [Card] { newestFirst ? Array(items.reversed()) : items }
    private var next: Card? { newestFirst ? items.last : items.first }

    convenience init() { self.init(desktop: MacQueueDesktop()) }

    init(desktop: QueueDesktop) { self.desktop = desktop }

    func configure(dark: Bool?, hiddenFromSharing: Bool, shortcut: String) {
        self.dark = dark
        self.hiddenFromSharing = hiddenFromSharing
        self.shortcut = shortcut
        refresh()
    }

    func toggle() {
        if active { stop() }
        else { active = true; refresh(); onChange?() }
    }

    /// Closing the palette suspends this session's items. Only consuming the
    /// final entry, removing rows or explicitly clearing them drops the items.
    func stop() {
        guard active else { return }
        active = false
        cancelPending()
        _ = desktop.intercept(false)
        desktop.hide()
        manual = false
        mode = .waitingForApp
        onChange?()
    }

    func add(_ cards: [Card]) {
        guard !cards.isEmpty else { return }
        guard !cards.contains(where: { $0.isTemplate == true }) else {
            onNotice?(TemplateIssue.fillFirst.localizedDescription)
            return
        }
        // Keep the last occurrence of each card, even within a single batch.
        var added = Set<UUID>()
        let unique = cards.reversed().filter { added.insert($0.id).inserted }
        items.removeAll { added.contains($0.id) }
        items.append(contentsOf: unique.reversed())
        if active { refresh() }
        else { toggle() }
    }

    func captured(_ card: Card) {
        if active { add([card]) }
    }

    func forget(_ ids: [UUID]) {
        let removed = Set(ids)
        guard !removed.isEmpty else { return }
        // An earlier snapshot must never bring a deleted item back via "+".
        fetching?.cancel()
        fetching = nil
        items.removeAll { removed.contains($0.id) }
        refresh()
    }

    func updated(_ card: Card) {
        guard let i = items.firstIndex(where: { $0.id == card.id }) else { return }
        if card.isTemplate == true { forget([card.id]); return }
        items[i] = card
        refresh()
    }

    func clear() {
        cancelPending()
        items.removeAll()
        manual = false
        refresh()
    }

    func setNewestFirst(_ value: Bool) {
        guard loading == nil else { return }
        newestFirst = value
        refresh()
    }

    func move(_ offsets: IndexSet, to destination: Int) {
        guard loading == nil, !offsets.isEmpty,
              offsets.allSatisfy(items.indices.contains),
              (0...items.count).contains(destination) else { return }
        var shown = ordered
        let moving = offsets.map { shown[$0] }
        for index in offsets.reversed() { shown.remove(at: index) }
        shown.insert(contentsOf: moving, at: destination - offsets.count(in: 0..<destination))
        items = newestFirst ? Array(shown.reversed()) : shown
        refresh()
    }

    func addLatest() {
        guard active, fetching == nil, let onLatest else { return }
        fetching = Task { [weak self] in
            let latest = await onLatest()
            guard let self, !Task.isCancelled, active else { return }
            fetching = nil
            let queued = Set(items.map(\.id))
            if let entry = latest.prefix(30).first(where: { $0.isTemplate != true && !queued.contains($0.id) }) {
                add([entry])
            } else {
                refresh()
                onNotice?(tr("Среди последних 30 нет новых карточек", "No new cards in the last 30"))
            }
        }
        refresh()
    }

    func takeNext() {
        guard active, loading == nil, next != nil, onLoad != nil else { return }
        // The user's next physical ⌘V must paste the prepared card normally,
        // even if Accessibility is granted halfway through this session.
        manual = true
        startLoad(to: nil)
    }

    func pastePressed() {
        guard active, mode == .automatic, loading == nil, next != nil,
              desktop.trusted, let target = desktop.destination else {
            reconsiderMode()
            return
        }
        startLoad(to: target)
    }

    private func startLoad(to target: pid_t?) {
        guard let onLoad else { return }
        // A copy can arrive between the key press and the first turn of this task.
        let before = desktop.changeCount
        intendedTarget = target
        loading = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { loading = nil; refresh() }
            }
            while active, let card = next, !Task.isCancelled {
                if let target, desktop.destination != target || !desktop.trusted { return }
                guard desktop.changeCount == before else {
                    onNotice?(tr("Буфер изменился. Карточка осталась в очереди.",
                                 "The clipboard changed. The card is still queued."))
                    return
                }
                do {
                    let written = try await onLoad(card, before)
                    guard !Task.isCancelled, active else { return }
                    guard next?.id == card.id, next?.revision == card.revision,
                          desktop.changeCount == written else {
                        onNotice?(tr("Карточка или буфер изменились. Повторите попытку.",
                                     "The card or clipboard changed. Try again."))
                        return
                    }
                    if let target {
                        guard desktop.trusted, desktop.destination == target,
                              desktop.postPaste(to: target, expecting: written) else {
                            onNotice?(tr("Вставка отменена. Карточка осталась в очереди.",
                                         "Paste canceled. The card is still queued."))
                            return
                        }
                    }
                    consume(card)
                    if target == nil { onNotice?(tr("Готово к вставке · ⌘V", "Ready to paste · ⌘V")) }
                    return
                } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                    guard !Task.isCancelled, next?.id == card.id, next?.revision == card.revision else { return }
                    consume(card)
                } catch {
                    if !Task.isCancelled {
                        onNotice?(tr("Не удалось подготовить карточку. Повторите попытку.",
                                     "Couldn’t prepare the card. Try again."))
                    }
                    return
                }
            }
        }
        refresh()
    }

    private func consume(_ card: Card) {
        guard next?.id == card.id else { return }
        if newestFirst { items.removeLast() } else { items.removeFirst() }
        if items.isEmpty { stop() }
    }

    private func cancelPending() {
        fetching?.cancel()
        fetching = nil
        loading?.cancel()
        loading = nil
    }

    /// Called on changes to app activation, key windows and permission state.
    func reconsiderMode() {
        guard active else { return }
        let oldMode = mode
        updateInterceptor()
        if mode != oldMode { desktop.show(self) }
    }

    private func refresh() {
        guard active else { return }
        updateInterceptor()
        desktop.show(self)
    }

    private func updateInterceptor() {
        if manual { mode = .manual }
        else if items.isEmpty || onLoad == nil { mode = .waitingForApp }
        else if !desktop.trusted { mode = .needsAccess }
        else if desktop.destination == nil { mode = .waitingForApp }
        else {
            mode = desktop.intercept(true) ? .automatic : .unavailable
            return
        }
        _ = desktop.intercept(false)
    }
}
