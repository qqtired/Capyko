import XCTest
@testable import Capyko

final class HeaderTests: XCTestCase {
    @MainActor
    func testBoardScopeAndFacetInsertionOrderSurviveFiltering() async throws {
        let state = HeaderState()
        let active = Board(name: "Work")
        let first = Board(name: "Shared")
        let second = Board(name: "Pinned")
        state.boards = [active, first, second]
        var observed: [ClipQuery] = []
        state.onQuery = { observed.append($0) }
        state.switchBoard(active.id)
        state.search("shar")
        XCTAssertTrue(state.commitHighlighted())
        state.commit(.type(.image))
        state.commit(.board(second.id))
        state.commit(.type(.text))
        state.commit(.favorites)
        XCTAssertEqual(state.query.boards, [first.id, second.id])
        XCTAssertEqual(state.query.types, [.text, .image])
        XCTAssertTrue(state.query.favoritesOnly)
        XCTAssertTrue(state.backspace())
        XCTAssertFalse(state.query.favoritesOnly)
        XCTAssertTrue(state.backspace())
        XCTAssertEqual(state.query.types, [.image])
        XCTAssertTrue(state.backspace())
        XCTAssertEqual(state.query.boards, [first.id])
        state.type("abc")
        XCTAssertFalse(state.backspace())
        state.blur()
        XCTAssertFalse(state.editing)
        XCTAssertTrue(state.searching)
        state.search("")
        XCTAssertEqual(state.query.search, "abc")
        state.reset()
        XCTAssertEqual(state.query, ClipQuery(board: active.id))
        XCTAssertTrue(state.chips.isEmpty)
        XCTAssertFalse(state.searching || state.editing)
        XCTAssertTrue(observed.allSatisfy { $0.board == active.id })
        XCTAssertEqual(observed.last, state.query)
    }

    @MainActor
    func testSuggestionsRankingWrappingAndDismissal() async {
        let state = HeaderState()
        let boards = (1...7).map { Board(name: "Board zoom-\($0)") }
        state.boards = boards
        state.sources = ["Zoom"]
        state.search("Zoo")
        XCTAssertEqual(state.suggestions, boards.prefix(6).map { .board($0.id) })
        XCTAssertTrue(state.selectSuggestion(-1))
        XCTAssertEqual(state.highlight, 5)
        XCTAssertTrue(state.selectSuggestion(1))
        XCTAssertEqual(state.highlight, 0)
        state.boards = Array(boards.prefix(2))
        XCTAssertEqual(state.suggestions.last, .app("Zoom"))
        XCTAssertTrue(state.escape())
        XCTAssertTrue(state.suggestions.isEmpty)
        XCTAssertTrue(state.searching)
        XCTAssertTrue(state.escape())
        XCTAssertFalse(state.escape())
        state.search(ClipType.text.label)
        XCTAssertEqual(state.suggestions.first, .type(.text))
        XCTAssertTrue(state.commitHighlighted())
        XCTAssertTrue(state.suggestions.isEmpty)
        XCTAssertTrue(state.query.search.isEmpty)
        XCTAssertTrue(state.editing)
        XCTAssertTrue(HeaderFacet.matches("МоЯ до", in: "Моя тестовая Доска"))
        XCTAssertFalse(HeaderFacet.matches("ост", in: "Посты"))
    }

    @MainActor
    func testSingleAppAndDateReplacedAtomically() async throws {
        let state = HeaderState()
        let now = Date()
        state.search("")
        state.commit(.app("Editor"))
        state.commit(.type(.link))
        state.commit(.app("Pages"))
        state.commit(HeaderPeriod.yesterday.range(at: now, calendar: .current))
        state.commit(HeaderPeriod.week.range(at: now, calendar: .current))
        XCTAssertEqual(state.chips.count, 3)
        XCTAssertEqual(state.query.app, "Pages")
        XCTAssertTrue(state.backspace())
        XCTAssertNil(state.query.after)
        XCTAssertNil(state.query.before)
        XCTAssertTrue(state.backspace())
        XCTAssertNil(state.query.app)
        XCTAssertEqual(state.chips, [.type(.link)])
        let snapshot = state.query
        state.restore(ClipQuery())
        XCTAssertFalse(state.searching)
        state.restore(snapshot)
        XCTAssertTrue(state.searching)
        XCTAssertFalse(state.editing)
        XCTAssertEqual(state.chips, [.type(.link)])
    }

    func testDateBoundariesUseCalendarDaysAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 3, day: 10, hour: 12)))
        let midnight = calendar.startOfDay(for: now)
        for (period, days) in [(HeaderPeriod.today, 1), (.week, 7), (.month, 30), (.quarter, 90)] {
            let start = calendar.date(byAdding: .day, value: 1 - days, to: midnight)
            let end = calendar.date(byAdding: .day, value: 1, to: midnight)
            XCTAssertEqual(period.range(at: now, calendar: calendar), .dates(start, end))
        }
        let yesterday = HeaderPeriod.yesterday.range(at: now, calendar: calendar)
        XCTAssertEqual(yesterday, .dates(midnight.addingTimeInterval(-23 * 3600), midnight))
    }

    @MainActor
    func testDraftAndDragCancellation() async {
        let state = HeaderState()
        state.search("foo")
        state.draft = Board(name: "")
        XCTAssertTrue(state.creating)
        XCTAssertTrue(state.editing)
        XCTAssertFalse(state.focused)
        state.confirmingDelete = true
        XCTAssertTrue(state.escape())
        XCTAssertNotNil(state.draft)
        XCTAssertTrue(state.escape())
        XCTAssertFalse(state.editing)
        XCTAssertEqual(state.query.search, "foo")
        let a = UUID(), b = UUID(), c = UUID()
        var drag = BoardDrag(id: b, original: [a, b, c], widths: [a: 40, b: 80, c: 120])
        drag.distance = 65
        XCTAssertEqual(drag.proposed, [a, b, c])
        drag.distance = 66
        XCTAssertEqual(drag.proposed, [a, c, b])
        XCTAssertEqual(drag.offset(c), -92)
        drag.distance = -27
        XCTAssertEqual(drag.proposed, [b, a, c])
        XCTAssertEqual(drag.offset(a), 92)
        state.drag = drag
        XCTAssertTrue(state.escape())
        XCTAssertNil(state.drag)
        XCTAssertEqual(drag.original, [a, b, c])
        XCTAssertEqual(BoardTint.normalized("007aff"), "#007AFF")
        XCTAssertNil(BoardTint.normalized("#GGGGGG"))
        XCTAssertNil(BoardTint.normalized("#1234"))
    }
}
