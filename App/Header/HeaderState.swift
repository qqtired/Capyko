import SwiftUI
import Combine

@MainActor
final class HeaderState: ObservableObject {
    let protection = ShelfVault()
    private var protectionChanged: AnyCancellable?

    init() {
        protectionChanged = protection.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // Ordinary board queries, file targets and search facets must never
    // receive a vault ID. Only the shelf’s navigation combines the two lists.
    var displayBoards: [Board] {
        var result = boards
        let ordinary = Set(boards.map(\.id))
        let visible = protection.tabs.filter { !ordinary.contains($0.id) }
        for item in visible.sorted(by: { ($0.position ?? .max) < ($1.position ?? .max) }) {
            result.insert(item.board, at: min(item.position ?? result.count, result.count))
        }
        return result
    }

    var selectedTab: UUID? { protection.tabID ?? query.board }

    func privateTab(_ id: UUID) -> VaultTab? {
        guard !boards.contains(where: { $0.id == id }) else { return nil }
        return protection.tabs.first(where: { $0.id == id })
    }

    @Published var boards: [Board] = [] {
        didSet { if boards != oldValue { updateSuggestions() } }
    }
    @Published var sources: [String] = [] {
        didSet { if sources != oldValue { updateSuggestions() } }
    }
    @Published var query = ClipQuery() {
        didSet {
            guard oldValue != query else { return }
            let active = HeaderFacet.active(in: query)
            // Preserve insertion order for Backspace, even when a singleton filter was replaced.
            chips.removeAll { !active.contains($0) }
            chips.append(contentsOf: active.filter { !chips.contains($0) })
            updateSuggestions()
            onQuery?(query)
        }
    }
    var onQuery: ((ClipQuery) -> Void)?

    var onSearchVisibility: (() -> Void)?
    @Published private(set) var searching = false {
        didSet { if searching != oldValue { onSearchVisibility?() } }
    }
    @Published private(set) var focused = false
    @Published private(set) var suggestions: [HeaderFacet] = []
    @Published var highlight = 0
    @Published var draft: Board? {
        didSet {
            confirmingDelete = false
            if let draft {
                creating = !boards.contains { $0.id == draft.id }
                if focused { blur() }
            }
        }
    }
    private(set) var creating = false
    @Published var confirmingDelete = false
    @Published var drag: BoardDrag?
    private(set) var chips: [HeaderFacet] = []
    private(set) var recentEmoji: [String] = []
    var editing: Bool { focused || draft != nil }
    private var suppressed = false

    func search(_ text: String) {
        guard draft == nil, !protection.busy else { return }
        if protection.active { switchBoard(nil) }
        searching = true
        focused = true
        suppressed = false
        if text.isEmpty {
            updateSuggestions()
        } else {
            query.search.append(text)
        }
    }

    func type(_ value: String) {
        suppressed = false
        if !focused { focused = true }
        query.search = value
    }

    func switchBoard(_ id: UUID?) {
        if let id, let tab = privateTab(id) {
            if searching { restore(ClipQuery()) }
            protection.open(tab)
            return
        }
        restore(ClipQuery(board: id))
    }

    func reset() { switchBoard(query.board) }

    func restore(_ value: ClipQuery) {
        // The public query is reset as the last part of the transfer.
        if !protection.moving { protection.leave() }
        draft = nil
        confirmingDelete = false
        drag = nil
        blur()
        searching = value != ClipQuery(board: value.board)
        query = value
    }

    func blur() {
        focused = false
        dismissSuggestions()
    }

    @discardableResult
    func dismissSuggestions() -> Bool {
        suppressed = true
        guard !suggestions.isEmpty else { return false }
        suggestions = []
        highlight = 0
        return true
    }

    func escape() -> Bool {
        if drag != nil { drag = nil; return true }
        if confirmingDelete { confirmingDelete = false; return true }
        if draft != nil { draft = nil; return true }
        if dismissSuggestions() { return true }
        guard searching else { return false }
        reset()
        return true
    }

    private func updateSuggestions() {
        guard focused, !suppressed else { return }
        highlight = 0
        suggestions = HeaderFacet.suggestions(for: query, boards: boards, sources: sources)
    }

    func selectSuggestion(_ delta: Int) -> Bool {
        if suppressed {
            suppressed = false
            updateSuggestions()
            if delta > 0, !suggestions.isEmpty { return true }
        }
        guard !suggestions.isEmpty else { return false }
        highlight = (highlight + delta + suggestions.count) % suggestions.count
        return true
    }

    func commit(_ facet: HeaderFacet) {
        var value = query
        facet.apply(true, to: &value)
        value.search = ""
        query = value
        focused = true
        dismissSuggestions()
    }

    func commitHighlighted() -> Bool {
        guard suggestions.indices.contains(highlight) else { return false }
        commit(suggestions[highlight])
        return true
    }

    func remove(_ chip: HeaderFacet) {
        var value = query
        chip.apply(false, to: &value)
        query = value
        if !focused { search("") }
    }

    func backspace() -> Bool {
        guard query.search.isEmpty, let last = chips.last else { return false }
        remove(last)
        return true
    }

    func remember(_ emoji: String?) {
        guard let emoji else { return }
        recentEmoji = Array(([emoji] + recentEmoji.filter { $0 != emoji }).prefix(12))
    }
}
