import AppKit
import AppIntents
import XCTest
@testable import Capyko

@MainActor
final class IntentHistoryTests: XCTestCase {
    private func history(_ pasteboard: NSPasteboard) throws -> IntentHistory {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return IntentHistory(library: try ClipLibrary(directory: directory),
                             transfer: ClipTransfer(board: pasteboard))
    }

    func testLatestUsesDateAndPinboardUsesItsOwnFavorites() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let actions = try history(pasteboard)
        let library = actions.library
        let board = Board(name: "Идеи")
        try await library.save(board)
        let pinned = try await library.add(.init(kind: .text, text: "pinned"), source: nil, board: board.id)
        try await library.favorite([pinned.id], in: board.id, value: true)
        let other = try await library.add(.init(kind: .text, text: "other"), source: nil, board: board.id)
        try await library.favorite([other.id], in: nil, value: true)
        let long = String(repeating: "text ", count: 800) + "\n"
        try await library.add(.init(kind: .code, text: long), source: nil)
        let latest = try await actions.first()
        let first = try await actions.first(board: "  идеи\n")
        XCTAssertEqual(latest, long)
        XCTAssertEqual(first, "pinned")
        let copied = try await actions.copyPlain(board: "Идеи")
        XCTAssertTrue(copied)
        XCTAssertEqual(pasteboard.string(forType: .string), "pinned")
        let stillLatest = try await library.latest(limit: 1)
        XCTAssertEqual(stillLatest.first?.kind, .code)
    }

    func testSearchFiltersBeforeLimitAndNeverReturnsFilePaths() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let actions = try history(pasteboard)
        for index in 0..<12 {
            try await actions.library.add(.init(kind: .text, text: "Ёжик \(index)"), source: nil)
        }
        for index in 0..<10 {
            try await actions.library.add(.init(kind: .text, text: "Ёжик {имя} \(index)", isTemplate: true), source: nil)
        }
        try await actions.library.add(.init(kind: .link, text: "https://example.test/path"), source: nil)
        try await actions.library.add(.init(kind: .files, paths: ["/tmp/Ёжик"]), source: nil)
        let matches = try await actions.search("еж")
        let links = try await actions.search("example")
        let empty = try await actions.search(" \n")
        let last = try await actions.first()
        XCTAssertEqual(matches, (2...11).reversed().map { "Ёжик \($0)" })
        XCTAssertEqual(links, ["https://example.test/path"])
        XCTAssertEqual(empty, [])
        XCTAssertEqual(last, "")
    }

    func testNoMatchDoesNotChangeClipboard() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let actions = try history(pasteboard)
        try actions.transfer.write([.init(kind: .text, text: "keep")], plain: true)
        let initial = pasteboard.changeCount
        let empty = try await actions.copyPlain()
        XCTAssertFalse(empty)
        let board = Board(name: "Work")
        try await actions.library.save(board)
        try await actions.library.add(.init(kind: .text, text: "draft"), source: nil, board: board.id)
        try await actions.library.save(Board(name: board.name))
        for name in ["missing", "", "Work"] {
            let copied = try await actions.copyPlain(board: name)
            XCTAssertFalse(copied)
        }
        try await actions.library.add(.init(kind: .files, paths: ["/tmp/test"]), source: nil)
        let nontext = try await actions.copyPlain()
        XCTAssertFalse(nontext)
        XCTAssertEqual(pasteboard.changeCount, initial)
        XCTAssertEqual(pasteboard.string(forType: .string), "keep")
    }

    func testPlainCopyWaitsForCaptureAndChecksForNewClipboardWrites() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var actions = try history(pasteboard)
        let library = actions.library
        actions.flushCapture = {
            do {
                try await library.add(.init(kind: .text, text: "\tnew\n", html: Data("<b>new</b>".utf8)), source: nil)
            } catch { XCTFail(error.localizedDescription) }
        }
        let copied = try await actions.copyPlain()
        XCTAssertTrue(copied)
        XCTAssertEqual(pasteboard.pasteboardItems?.first?.types, [.string])
        XCTAssertEqual(pasteboard.string(forType: .string), "\tnew\n")
        actions.flushCapture = {
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.setString("newer", forType: .string))
        }
        do {
            _ = try await actions.copyPlain()
            XCTFail("Expected the new clipboard write to win")
        } catch TransferFailure.changed {}
        XCTAssertEqual(pasteboard.string(forType: .string), "newer")
    }

    func testSessionStopDuringCaptureCancelsReadAndCopy() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var actions = try history(pasteboard)
        try await actions.library.add(.init(kind: .text, text: "private"), source: nil)
        var active = true
        actions.isActive = { active }
        actions.flushCapture = { active = false }
        let original = pasteboard.changeCount
        let copied = try await actions.copyPlain()
        let matches = try await actions.search("private")
        XCTAssertFalse(copied)
        XCTAssertEqual(matches, [])
        XCTAssertEqual(pasteboard.changeCount, original)
    }

    func testNoSessionExposesNoHistory() async throws {
        guard Session.active == nil else { return XCTFail("Unit tests must run without a live session") }
        let result = try await LatestClipIntent().perform()
        XCTAssertEqual(result.value, "")
    }
}
