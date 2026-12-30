import Foundation

enum HeaderPeriod: CaseIterable {
    case today, yesterday, week, month, quarter

    var label: String {
        switch self {
        case .today: tr("Сегодня", "Today")
        case .yesterday: tr("Вчера", "Yesterday")
        case .week: tr("Последние 7 дней", "Last 7 days")
        case .month: tr("Последние 30 дней", "Last 30 days")
        case .quarter: tr("Последние 90 дней", "Last 90 days")
        }
    }

    func range(at now: Date, calendar: Calendar) -> HeaderFacet {
        let start = calendar.startOfDay(for: now)
        let offset: Int = switch self {
        case .today: 0
        case .yesterday: -1
        case .week: -6
        case .month: -29
        case .quarter: -89
        }
        return .dates(calendar.date(byAdding: .day, value: offset, to: start),
                      calendar.date(byAdding: .day, value: self == .yesterday ? 0 : 1, to: start))
    }
}

enum HeaderFacet: Hashable {
    case type(ClipType)
    case favorites
    case board(UUID)
    case app(String)
    case dates(Date?, Date?)

    var symbol: String {
        switch self {
        case .type(let kind): kind.symbol
        case .favorites: "star"
        case .board: "pin"
        case .app: "app"
        case .dates: "calendar"
        }
    }

    func title(_ boards: [Board], at now: Date = Date(), calendar: Calendar = .current) -> String {
        switch self {
        case .type(let type): return type.label
        case .favorites: return tr("Избранное", "Favorites")
        case .board(let id): return boards.first { $0.id == id }?.name ?? tr("Доска", "Pinboard")
        case .app(let app): return app
        case .dates(let start, let end):
            if let period = HeaderPeriod.allCases.first(where: { $0.range(at: now, calendar: calendar) == self }) {
                return period.label
            }
            return [start, end?.addingTimeInterval(-1)].compactMap {
                $0?.formatted(date: .abbreviated, time: .omitted)
            }.joined(separator: " – ")
        }
    }

    static func active(in query: ClipQuery) -> [Self] {
        var facets = ClipType.allCases.filter { query.types.contains($0) || query.kind == $0 }.map(Self.type)
        if query.favoritesOnly { facets.append(.favorites) }
        facets += query.boards.sorted { $0.uuidString < $1.uuidString }.map(Self.board)
        if let app = query.app { facets.append(.app(app)) }
        if query.after != nil || query.before != nil { facets.append(.dates(query.after, query.before)) }
        return facets
    }

    func apply(_ enabled: Bool, to query: inout ClipQuery) {
        switch self {
        case .type(let type):
            if let kind = query.kind {
                query.types.insert(kind)
                query.kind = nil
            }
            if enabled { query.types.insert(type) } else { query.types.remove(type) }
        case .favorites: query.favoritesOnly = enabled
        case .board(let id):
            if enabled { query.boards.insert(id) } else { query.boards.remove(id) }
        case .app(let app): query.app = enabled ? app : nil
        case .dates(let after, let before):
            query.after = enabled ? after : nil
            query.before = enabled ? before : nil
        }
        // query.board is the tab scope. Board chips constrain that scope and can never replace it.
    }

    static func matches(_ text: String, in name: String) -> Bool {
        let delimiters = CharacterSet.alphanumerics.inverted
        let parts = name.localizedLowercase.components(separatedBy: delimiters)
        let words = text.localizedLowercase.components(separatedBy: delimiters).filter { !$0.isEmpty }
        return !words.isEmpty && words.allSatisfy { prefix in parts.contains { $0.hasPrefix(prefix) } }
    }

    static func suggestions(for query: ClipQuery, boards: [Board], sources: [String],
                            now: Date = Date(), calendar: Calendar = .current) -> [Self] {
        let text = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        let current = Set(active(in: query))
        var results: [Self] = []
        func offer(_ item: Self, name: String) {
            guard !current.contains(item), !results.contains(item), matches(text, in: name) else { return }
            results.append(item)
        }
        for type in ClipType.allCases {
            offer(.type(type), name: type.label)
            if results.count == 6 { return results }
        }
        offer(.favorites, name: HeaderFacet.favorites.title(boards))
        if results.count == 6 { return results }
        for board in boards where board.id != query.board {
            offer(.board(board.id), name: board.name)
            if results.count == 6 { return results }
        }
        for source in sources {
            offer(.app(source), name: source)
            if results.count == 6 { return results }
        }
        for period in HeaderPeriod.allCases {
            offer(period.range(at: now, calendar: calendar), name: period.label)
            if results.count == 6 { break }
        }
        return results
    }
}
