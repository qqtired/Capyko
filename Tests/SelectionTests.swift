import AppKit
import XCTest
@testable import Capyko

final class SelectionTests: XCTestCase {
    func testAnchorAndRangeAcrossPrimary() {
        let ids = (0..<6).map { _ in UUID() }
        var selection = CardSelection()
        selection.click(ids[3], order: ids)
        selection.click(ids[0], order: ids, range: true)
        XCTAssertEqual(selection.ids, Set(ids.prefix(4)))
        selection.click(ids[5], order: ids, range: true)
        XCTAssertEqual(selection.ids, Set(ids.suffix(3)))
        selection.move(-1, order: ids, extend: true)
        XCTAssertEqual(selection.ids, Set(ids[3...4]))
        selection.click(ids[3], order: ids, toggle: true)
        XCTAssertEqual(selection.primary, ids[4])
        selection.move(1, order: ids, extend: false)
        XCTAssertEqual(selection.ids, [ids.last!])
        selection.reconcile(Array(ids.prefix(5)), fallbackIndex: 5)
        XCTAssertEqual(selection.primary, ids[4])
        selection.reconcile([])
        XCTAssertTrue(selection.ids.isEmpty)
        XCTAssertNil(selection.primary)
    }

    func testDestinationGuard() {
        let target: pid_t = 900001
        XCTAssertTrue(DirectKey.accepts(target, active: target, trusted: true, expected: 19, current: 19))
        XCTAssertFalse(DirectKey.accepts(target, active: target + 1, trusted: true, expected: 19, current: 19))
        XCTAssertFalse(DirectKey.accepts(target, active: target, trusted: true, expected: 19, current: 20))
        XCTAssertFalse(DirectKey.accepts(target, active: target, trusted: false, expected: 19, current: 19))
        XCTAssertFalse(DirectKey.accepts(getpid(), active: getpid(), trusted: true, expected: nil, current: nil))
    }

    func testTerminalsAndUnknownClientsKeepControlC() {
        for app in ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty"] {
            XCTAssertFalse(ControlKeys.eligible(app))
        }
        XCTAssertFalse(ControlKeys.eligible(nil))
        XCTAssertTrue(ControlKeys.eligible("com.apple.TextEdit"))
    }

    func testLayoutAcrossDisplays() {
        let frame = CGRect(x: -1440, y: 94, width: 1440, height: 850)
        let compact = FloatingShelf.placement(visible: frame, height: 266)
        let normal = FloatingShelf.placement(visible: frame)
        XCTAssertEqual(normal.minY, 104)
        XCTAssertEqual(normal.minX, -1430)
        XCTAssertEqual(compact.maxX, -10)
        XCTAssertEqual(compact.height, 266)
        XCTAssertEqual(normal.height, 302)
    }
}
