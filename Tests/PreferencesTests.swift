import Foundation
import SwiftUI
import XCTest
@testable import Capyko

final class PreferencesTests: XCTestCase {
    @MainActor func testPanelColorPersistsAcrossAppearanceChangesAndReset() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let options = Options(store: store)
        XCTAssertEqual(options.shelfTint, "")
        for color in ShelfPalette.colors.dropFirst() {
            options.shelfTint = color.hex
            XCTAssertEqual(Options(store: store).shelfTint, color.hex)
        }
        let custom = try XCTUnwrap(ShelfPalette.hex(BoardTint.color("#74CFFE")))
        XCTAssertEqual(custom, "#74CFFE")
        options.shelfTint = custom
        options.appearance = .light
        options.shelfPosition = .left
        XCTAssertEqual(Options(store: store).shelfTint, custom)
        options.shelfTint = ""
        XCTAssertEqual(Options(store: store).shelfTint, "")
        store.set("broken", forKey: "shelfTint")
        XCTAssertEqual(Options(store: store).shelfTint, "")
    }

    func testHistorySummaryTracksPerTypeCleanupAndProtectionAfterReopen() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = try ClipLibrary(directory: url)
        let board = Board(name: "Design")
        try await library.save(board)
        let favorite = try await library.add(ClipContent(kind: .text, text: "⭐"), source: nil)
        let pinned = try await library.add(ClipContent(kind: .text, text: "pin"), source: nil, board: board.id)
        let both = try await library.add(ClipContent(kind: .code, text: "let n = 0"), source: nil, board: board.id)
        try await library.favorite([favorite.id, both.id], in: nil, value: true)
        let text = try await library.add(ClipContent(kind: .text, text: "копия"), source: nil)
        let code = try await library.add(ClipContent(kind: .code, text: "let n = 1"), source: nil)
        let usage = try await library.historyUsage()
        XCTAssertEqual(usage.total.count, 5)
        XCTAssertEqual(usage.total.bytes, usage.protected.bytes + usage.clearable.bytes)
        XCTAssertEqual(usage.protected, HistoryAmount(count: 3, bytes: favorite.byteCount + pinned.byteCount + both.byteCount))
        XCTAssertEqual(usage.amount(for: nil), HistoryAmount(count: 2, bytes: text.byteCount + code.byteCount))
        XCTAssertEqual(usage.amount(for: .text), HistoryAmount(count: 1, bytes: text.byteCount))
        XCTAssertEqual(usage.amount(for: .image), HistoryAmount(count: 0, bytes: 0))

        let removed = try await library.clearUnprotected(kind: .text)
        let reopened = try ClipLibrary(directory: url)
        let partial = try await reopened.historyUsage()
        XCTAssertEqual(removed, usage.amount(for: .text).count)
        XCTAssertEqual(partial.total.count, usage.total.count - removed)
        XCTAssertEqual(partial.protected, usage.protected)
        XCTAssertEqual(partial.clearable, usage.amount(for: .code))
        XCTAssertEqual(partial.amount(for: .text).count, 0)

        let repeated = try await reopened.clearUnprotected(kind: .text)
        XCTAssertEqual(repeated, 0)
        let last = try await reopened.clearUnprotected()
        let final = try await library.historyUsage()
        XCTAssertEqual(last, 1)
        XCTAssertEqual(final.protected, usage.protected)
        XCTAssertEqual(final.total, usage.protected)
        XCTAssertEqual(final.clearable, HistoryAmount(count: 0, bytes: 0))
    }

    func testConfirmationWhenReducingHistoryLimits() {
        let periods: [Expiry] = [.day, .week, .month, .quarter, .forever]
        for (current, previous) in periods.enumerated() {
            for (index, value) in periods.enumerated() {
                XCTAssertEqual(HistoryPolicyChange.expiry(value).tightens(expiry: previous, limit: 0),
                               index < current)
            }
        }

        XCTAssertTrue(HistoryPolicyChange.limit(100).tightens(expiry: .forever, limit: 0))
        XCTAssertTrue(HistoryPolicyChange.limit(100).tightens(expiry: .forever, limit: 200))
        XCTAssertFalse(HistoryPolicyChange.limit(0).tightens(expiry: .forever, limit: 100))
        XCTAssertFalse(HistoryPolicyChange.limit(200).tightens(expiry: .forever, limit: 100))
        XCTAssertFalse(HistoryPolicyChange.limit(200).tightens(expiry: .forever, limit: 200))
    }
}
