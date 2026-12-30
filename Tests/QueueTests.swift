import Foundation
import XCTest
@testable import Capyko

@MainActor
private final class FakeQueueDesktop: QueueDesktop {
    var trusted = true
    var destination: pid_t? = 10
    var changeCount = 0
    var available = true
    var armed = false
    var visible = false
    var canPost = true
    var sent: [pid_t] = []
    var loaded: [Card] = []

    func load(_ card: Card) -> Int {
        loaded.append(card)
        changeCount += 1
        return changeCount
    }

    func intercept(_ enabled: Bool) -> Bool {
        armed = enabled && available
        return armed
    }

    func postPaste(to pid: pid_t, expecting written: Int) -> Bool {
        guard armed, trusted, canPost, destination == pid, written == changeCount else { return false }
        sent.append(pid)
        return true
    }

    func show(_ queue: PasteQueue) { visible = true }
    func hide() { visible = false }
}

@MainActor
final class QueueTests: XCTestCase {
    private let a = Card(kind: .text, excerpt: "A")
    private let b = Card(kind: .link, excerpt: "https://example.invalid/")
    private let c = Card(kind: .files, excerpt: "C")

    private func fixture() -> (PasteQueue, FakeQueueDesktop) {
        let desktop = FakeQueueDesktop()
        let queue = PasteQueue(desktop: desktop)
        queue.onLoad = { card, _ in desktop.load(card) }
        return (queue, desktop)
    }

    func testClosingSuspendsCaptureAndClearKeepsAnEmptyCollector() async {
        let (queue, desktop) = fixture()
        var changes = 0
        queue.onChange = { changes += 1 }
        queue.captured(a)
        XCTAssertTrue(queue.ordered.isEmpty)
        queue.toggle()
        XCTAssertTrue(desktop.visible)
        XCTAssertFalse(desktop.armed)
        queue.captured(a)
        queue.captured(b)
        XCTAssertTrue(desktop.armed)
        queue.stop()
        queue.captured(c)
        XCTAssertFalse(desktop.visible)
        XCTAssertFalse(desktop.armed)
        queue.add([b, c, b])
        XCTAssertEqual(queue.ordered, [a, c, b])
        XCTAssertEqual(changes, 3)
        queue.clear()
        XCTAssertTrue(queue.active)
        XCTAssertFalse(desktop.armed)
        XCTAssertTrue(queue.ordered.isEmpty)
    }

    func testOrderDragEditingAndForgetReferToOriginalID() async {
        let (queue, _) = fixture()
        queue.add([a, b, c])
        queue.move([0], to: 2)
        XCTAssertEqual(queue.ordered, [b, a, c])
        queue.setNewestFirst(true)
        XCTAssertEqual(queue.ordered, [c, a, b])
        queue.move([2], to: 0)
        XCTAssertEqual(queue.ordered, [b, c, a])
        var edited = a
        edited.title = "Edited"
        queue.updated(edited)
        queue.forget([c.id])
        XCTAssertEqual(queue.ordered, [b, edited])
        queue.setNewestFirst(false)
        XCTAssertEqual(queue.ordered, [edited, b])
    }

    func testLatestSkipsQueuedCardsAndLimitsCandidatesToThirty() async {
        let (queue, _) = fixture()
        queue.add([a])
        let latest = [a, b, c]
        queue.onLatest = { latest }
        queue.addLatest()
        await queue.fetching?.value
        XCTAssertEqual(queue.ordered, [a, b])
        let beyondLimit = Array(repeating: a, count: 30) + [c]
        queue.onLatest = { beyondLimit }
        queue.addLatest()
        await queue.fetching?.value
        XCTAssertEqual(queue.ordered, [a, b])
    }

    func testOneFreshPressSkipsMissingAndLastPasteRestoresNativeShortcut() async {
        let (queue, desktop) = fixture()
        queue.add([a, b, c])
        queue.setNewestFirst(true)
        queue.onLoad = { card, _ in
            if card.kind == .files { throw CocoaError(.fileNoSuchFile) }
            return desktop.load(card)
        }
        queue.pastePressed()
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(desktop.loaded, [b])
        XCTAssertEqual(desktop.sent, [10])
        XCTAssertTrue(desktop.armed)
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(desktop.loaded, [b, a])
        XCTAssertEqual(desktop.sent, [10, 10])
        XCTAssertFalse(desktop.armed)
        XCTAssertFalse(queue.active)
        queue.pastePressed()
        XCTAssertNil(queue.loading)
    }

    func testMissingOnlyStopsWithoutSendingAnything() async {
        let (queue, desktop) = fixture()
        queue.add([a, b])
        queue.onLoad = { _, _ in throw CocoaError(.fileReadNoSuchFile) }
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertFalse(queue.active)
        XCTAssertFalse(desktop.armed)
        XCTAssertTrue(desktop.sent.isEmpty)
        XCTAssertTrue(queue.ordered.isEmpty)
    }

    func testManualModeSurvivesAccessChangesAndNeverStealsNextPaste() async {
        let (queue, desktop) = fixture()
        desktop.trusted = false
        queue.add([a, b])
        XCTAssertEqual(queue.mode, .needsAccess)
        XCTAssertFalse(desktop.armed)
        queue.takeNext()
        await queue.loading?.value
        desktop.trusted = true
        queue.reconsiderMode()
        XCTAssertEqual(queue.mode, .manual)
        XCTAssertFalse(desktop.armed)
        queue.pastePressed()
        XCTAssertNil(queue.loading)
        XCTAssertEqual(desktop.loaded, [a])
        XCTAssertTrue(desktop.sent.isEmpty)
        queue.stop()
        queue.toggle()
        XCTAssertTrue(desktop.armed)
        queue.takeNext()
        XCTAssertFalse(desktop.armed)
        await queue.loading?.value
        XCTAssertFalse(queue.active)
        XCTAssertEqual(desktop.loaded, [a, b])
    }

    func testFocusConflictAndPermissionLossDisarmImmediately() async {
        let (queue, desktop) = fixture()
        desktop.destination = nil
        queue.add([a])
        XCTAssertFalse(desktop.armed)
        desktop.destination = 10
        desktop.available = false
        queue.reconsiderMode()
        XCTAssertEqual(queue.mode, .unavailable)
        desktop.available = true
        queue.reconsiderMode()
        XCTAssertTrue(desktop.armed)
        desktop.trusted = false
        queue.pastePressed()
        XCTAssertFalse(desktop.armed)
        XCTAssertNil(queue.loading)
        XCTAssertTrue(desktop.loaded.isEmpty)
    }

    func testCopyBeforeScheduledLoadDoesNotLoseCardOrReplaceNewClipboard() async {
        for automatic in [true, false] {
            let (queue, desktop) = fixture()
            var notices = [String]()
            queue.onNotice = { notices.append($0) }
            queue.add([a, b])
            if automatic { queue.pastePressed() } else { queue.takeNext() }
            desktop.changeCount += 1
            await queue.loading?.value
            XCTAssertEqual(queue.ordered, [a, b])
            XCTAssertTrue(desktop.sent.isEmpty)
            XCTAssertTrue(desktop.loaded.isEmpty)
            XCTAssertEqual(notices.count, 1)
            XCTAssertNil(queue.loading)
            queue.onLoad = { card, expected in
                XCTAssertEqual(expected, 1)
                return desktop.load(card)
            }
            if automatic { queue.pastePressed() } else { queue.takeNext() }
            await queue.loading?.value
            XCTAssertEqual(queue.ordered, [b])
            XCTAssertEqual(desktop.loaded, [a])
            XCTAssertEqual(desktop.sent, automatic ? [10] : [])
        }
    }

    func testStaleBoardFocusAndPostFailurePreserveItemForRetry() async {
        let (queue, desktop) = fixture()
        queue.add([a])
        queue.onLoad = { card, _ in desktop.load(card) - 1 }
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(queue.ordered, [a])
        queue.onLoad = { card, _ in desktop.destination = 20; return desktop.load(card) }
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(queue.ordered, [a])
        desktop.canPost = false
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(queue.ordered, [a])
        XCTAssertTrue(desktop.sent.isEmpty)
        desktop.canPost = true
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(desktop.sent, [20])
        XCTAssertFalse(queue.active)
    }

    func testCloseWhileLoadingAndTransientFailureAreSafeToRetry() async {
        let (queue, desktop) = fixture()
        queue.add([a])
        queue.onLoad = { [weak queue] card, _ in queue?.stop(); return desktop.load(card) }
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertFalse(desktop.armed)
        XCTAssertEqual(queue.ordered, [a])
        queue.toggle()
        queue.onLoad = { _, _ in throw CocoaError(.fileReadNoPermission) }
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(queue.ordered, [a])
        XCTAssertTrue(desktop.sent.isEmpty)
        queue.onLoad = { card, _ in desktop.load(card) }
        queue.pastePressed()
        await queue.loading?.value
        XCTAssertEqual(desktop.sent, [10])
    }

    func testHeldKeyIsIgnoredUntilRelease() async {
        var latch = QueueKeyLatch()
        XCTAssertTrue(latch.freshPress(down: true))
        XCTAssertFalse(latch.freshPress(down: true))
        XCTAssertFalse(latch.freshPress(down: false))
        XCTAssertTrue(latch.freshPress(down: true))
    }

    func testWindowExpandsDownFromDraggedLocationAndRespectsVisibleFrame() async {
        let screen = CGRect(x: -1400, y: 40, width: 1400, height: 900)
        let first = QueuePlacement.frame(count: 0, visible: screen, anchor: nil)
        XCTAssertEqual(first, CGRect(x: -296, y: 769, width: 280, height: 155))
        let dragged = CGPoint(x: -800, y: 700)
        XCTAssertEqual(QueuePlacement.frame(count: 1, visible: screen, anchor: dragged),
                       CGRect(x: -800, y: 520, width: 280, height: 180))
        let large = QueuePlacement.frame(count: 100, visible: screen, anchor: dragged)
        XCTAssertEqual(large.maxY, 700)
        XCTAssertEqual(large.height, 420)
        let edge = QueuePlacement.frame(count: 20, visible: screen, anchor: CGPoint(x: -5, y: 88))
        XCTAssertTrue(screen.contains(edge))
    }
}
