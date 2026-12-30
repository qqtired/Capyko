import SwiftUI
import XCTest
@testable import Capyko

final class ComposeTests: XCTestCase {
    private func text(_ value: String) -> ClipContent { ClipContent(kind: .text, text: value) }

    func testPresetsRespectOrderAndKeepOriginals() {
        let originals = [ClipContent(kind: .code, text: "one"), ClipContent(kind: .color, text: "#123"),
                         ClipContent(kind: .link, text: "two")]
        var draft = ComposeDraft(originals)
        XCTAssertEqual(draft.combined, "one\n#123\ntwo")
        draft.items.swapAt(0, 1)
        draft.items.reverse()
        for (format, expected): (ComposeFormat, String) in [
            (.lines, "two\none\n#123"), (.space, "two one #123"), (.comma, "two, one, #123"),
            (.paragraphs, "two\n\none\n\n#123"), (.bullets, "• two\n• one\n• #123"),
            (.numbered, "1. two\n2. one\n3. #123")
        ] {
            draft.format = format
            XCTAssertEqual(draft.combined, expected)
        }
        XCTAssertEqual(draft.items.sorted { $0.id < $1.id }.map(\.text), originals.map(\.text))
    }

    func testNestedMarkdownAndLineEndings() {
        let code = "```swift\nlet example = \"````\"\n```\r\n"
        let output = ComposeFormat.markdown.join([code, "next"])
        XCTAssertEqual(output, "`````\n" + code + "`````\n\n```\nnext\n```")
    }

    func testOptionalTrimmingAndByteExactDeduplication() {
        let originals = ["  café\t", "  ", "café", "cafe\u{301}", "second\n line\n"]
        var draft = ComposeDraft(originals.map(text))
        XCTAssertEqual(draft.combined, originals.joined(separator: "\n"))
        draft.unique = true
        XCTAssertEqual(draft.combined, originals.joined(separator: "\n"))
        draft.trim = true
        draft.format = .numbered
        XCTAssertEqual(draft.combined, "1. café\n2. cafe\u{301}\n3. second\n line")
        draft.unique = false
        draft.trim = false
        XCTAssertEqual(draft.items.map(\.text), originals)
    }

    func testInvalidSelectionDoesNotProducePartialText() {
        for selection in [[text("one")], [text("one"), ClipContent(kind: .image)],
                          [text("one"), ClipContent(kind: .files, text: "path")],
                          [text("one"), text(String(repeating: "x", count: ComposeDraft.byteLimit))],
                          Array(repeating: text("a"), count: ComposeDraft.clipLimit + 1)] {
            let draft = ComposeDraft(selection)
            XCTAssertNotNil(draft.problem)
            XCTAssertTrue(draft.combined.isEmpty)
        }
    }

    func testDiffCopiesOneHunkAndKeepsContext() throws {
        let diff = try XCTUnwrap(ComposeDiff("same\nold\ntail\n", "same\nnew\nextra\ntail\n"))
        XCTAssertEqual(diff.added, 2)
        XCTAssertEqual(diff.removed, 1)
        XCTAssertEqual(diff.output, "--- 1\n+++ 2\n@@ -1,3 +1,4 @@\n same\n-old\n+new\n+extra\n tail\n")
        XCTAssertEqual(diff.rows.map(\.old), [1, 2, nil, nil, 3])
        XCTAssertEqual(diff.rows.map(\.new), [1, nil, 2, 3, 4])
    }

    func testDiffReconstructsEachInputByteForByte() throws {
        let values = ["", "\n", "\r", "a\n", "a\r\n", "a", "é", "e\u{301}", "b\na\nb", "a\nb\na", "a\n\n"]
        for first in values {
            for second in values {
                let diff = try XCTUnwrap(ComposeDiff(first, second))
                XCTAssertEqual(diff.identical, first.utf8.elementsEqual(second.utf8))
                XCTAssertEqual(diff.output.isEmpty, diff.identical)
                let before = diff.rows.filter { $0.old != nil }.map { $0.text + $0.ending }.joined()
                let after = diff.rows.filter { $0.new != nil }.map { $0.text + $0.ending }.joined()
                XCTAssertEqual(Data(before.utf8), Data(first.utf8))
                XCTAssertEqual(Data(after.utf8), Data(second.utf8))
            }
        }
        XCTAssertTrue(try XCTUnwrap(ComposeDiff("a", "a\n")).output.contains("\\ No newline at end of file"))
    }

    func testLineLimitDoesNotAffectCombine() {
        let full = String(repeating: "a\n", count: ComposeDiff.lineLimit)
        XCTAssertNotNil(ComposeDiff(full, "end"))
        XCTAssertNil(ComposeDiff("start", full + "x"))
        XCTAssertEqual(ComposeDraft([text("start"), text(full + "x")]).combined, "start\n" + full + "x")
    }
}

extension ComposeTests {
    // Use a private, never-presented window. Neither the system pasteboard nor the
    // application's event queue receives any test input.
    @MainActor
    func testReturnRetriesAndUsesTheCurrentPreviewAfterSwap() throws {
        _ = NSApplication.shared
        var copies: [String] = []
        var cancelled = false
        let content = CombineClipsView(contents: [text("  A"), text("B")], onCopy: { value in
            copies.append(value)
            if copies.count == 1 { throw CocoaError(.fileWriteUnknown) }
        }, onCancel: { cancelled = true })
        let view = NSHostingView(rootView: content.frame(width: 700, height: 500))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        @MainActor func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil,
                                                      characters: key, charactersIgnoringModifiers: key,
                                                      isARepeat: false, keyCode: code))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        @MainActor func preview(in node: NSView) -> String? {
            if let text = node as? NSTextView { return text.string }
            for child in node.subviews {
                if let value = preview(in: child) { return value }
            }
            return nil
        }

        try press("\r", 36)
        try press("\r", 36)
        XCTAssertEqual(copies, ["  A\nB", "  A\nB"])
        try press("r", 15, [.shift, .command])
        XCTAssertEqual(preview(in: view), "B\n  A")
        try press("\r", 36)
        XCTAssertEqual(copies.last, preview(in: view))
        try press("\u{1b}", 53)
        XCTAssertTrue(cancelled)
    }
}
