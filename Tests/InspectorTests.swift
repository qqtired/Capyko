import AppKit
import SwiftUI
import XCTest
@testable import Capyko

final class InspectorTests: XCTestCase {
    func testCodeStylingPreservesUnicodeAndLongInput() {
        let code = "let hello = \"Привет 🌍\" // 42\nreturn true"
        let styled = CardTypography.highlighted(code)
        XCTAssertEqual(String(styled.characters), code)
        XCTAssertGreaterThan(styled.runs.filter { $0.foregroundColor != nil }.count, 3)
        let large = String(repeating: code, count: 2000)
        XCTAssertEqual(String(CardTypography.highlighted(large).characters), large)
    }

    func testCountersUseGraphemesAndWhitespace() {
        let counts = InspectorCounts("A  👋🏽\nБ")
        XCTAssertEqual(counts.words, 3)
        XCTAssertEqual(counts.characters, 6)
    }

    func testColorRoundTripPreservesOpacity() throws {
        for text in ["#3A58", "#ff0033", "rgba(47, 128, 222, 0.5)", "rgb(0 128 255 / 40%)"] {
            let value = try XCTUnwrap(InspectorColorValue(ClipClassifier.color(text)))
            let restored = try XCTUnwrap(InspectorColorValue(ClipClassifier.color(value.rgb)))
            XCTAssertEqual(restored.hex, value.hex)
        }
        XCTAssertEqual(InspectorColorValue(ClipClassifier.color("#3A58"))?.hex, "#33AA5588")
        XCTAssertNil(InspectorColorValue(ClipClassifier.color("#GGGG")))
    }

    func testRotationMovesSamplesIncludingAlphaAndRestoresBytes() throws {
        let original = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied, bytesPerRow: 0, bitsPerPixel: 32))
        let values = [[1, 5, 7, 255], [2, 9, 8, 223], [3, 22, 13, 127],
                      [4, 15, 17, 64], [5, 80, 4, 32], [6, 10, 18, 12]]
        for (index, sample) in values.enumerated() {
            var samples = sample
            original.setPixel(&samples, atX: index % 3, y: index / 3)
        }
        let png = try XCTUnwrap(original.representation(using: .png, properties: [:]))
        XCTAssertEqual(try InspectorBitmap.rotate(png, clockwise: 4), png)
        for (turns, expected) in [(1, [3, 0, 4, 1, 5, 2]), (2, [5, 4, 3, 2, 1, 0]), (-1, [2, 5, 1, 4, 0, 3])] {
            let rotated = try InspectorBitmap.rotate(png, clockwise: turns)
            let actual = try XCTUnwrap(NSBitmapImageRep(data: rotated))
            XCTAssertEqual(actual.pixelsWide, turns == 2 ? 3 : 2)
            XCTAssertEqual(actual.pixelsHigh, turns == 2 ? 2 : 3)
            for (index, source) in expected.enumerated() {
                var pixel = [Int](repeating: 0, count: 4)
                actual.getPixel(&pixel, atX: index % actual.pixelsWide, y: index / actual.pixelsWide)
                XCTAssertEqual(pixel, values[source])
            }
        }
        XCTAssertThrowsError(try InspectorBitmap(data: Data([0, 1])))
        XCTAssertThrowsError(try InspectorBitmap.rotate(Data([0, 1]), clockwise: 1))
    }

    @MainActor
    private func editing(_ content: ClipContent) -> (NSTextView, InspectorDocument) {
        _ = NSApplication.shared
        let view = InspectorTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        let document = InspectorDocument()
        view.isEditable = true
        view.isRichText = content.kind == .text
        view.allowsUndo = true
        view.textStorage?.setAttributedString(InspectorText.value(content, highlightCode: false))
        view.delegate = document
        view.session = document
        document.attach(view)
        return (view, document)
    }

    @MainActor
    func testEditorCombinesStylesAndExportsRTF() async throws {
        let original = ClipContent(kind: .text, text: "Привет 🧑🏿‍💻", html: Data("<p>old</p>".utf8))
        let (view, document) = editing(original)
        XCTAssertEqual(try document.value(original: original), original)
        view.setSelectedRange(NSRange(location: 0, length: 6))
        for style in InspectorStyle.allCases { document.toggle(style) }
        let edited = try document.value(original: original)
        XCTAssertEqual(edited.text, original.text)
        XCTAssertNil(edited.html)
        let rtf = try XCTUnwrap(edited.rtf)
        let rich = try XCTUnwrap(NSAttributedString(rtf: rtf, documentAttributes: nil))
        XCTAssertEqual(rich.string, original.text)
        for style in InspectorStyle.allCases {
            XCTAssertTrue(style.isActive(rich.attributes(at: 0, effectiveRange: nil)), style.symbol)
            XCTAssertFalse(style.isActive(rich.attributes(at: 6, effectiveRange: nil)), style.symbol)
        }
    }

    @MainActor
    func testEditorFormattingUndoAndRedo() async throws {
        let original = ClipContent(kind: .text, text: "Undo this")
        let (view, document) = editing(original)
        let undo = try XCTUnwrap(view.undoManager)
        view.setSelectedRange(NSRange(location: 0, length: 4))
        document.toggle(.underline)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(try document.value(original: original), original)
        undo.redo()
        XCTAssertNotNil(try document.value(original: original).rtf)
    }

    @MainActor
    func testNewEntryRejectsWhitespaceAndClassifiesAfterTyping() async throws {
        let (view, document) = editing(ClipContent(kind: .text))
        view.string = "  \n"
        XCTAssertThrowsError(try document.value(original: nil))
        view.string = "https://example.org/first"
        XCTAssertEqual(try document.value(original: nil).kind, .link)
        view.string = "let count = 15"
        XCTAssertEqual(try document.value(original: nil).kind, .code)
        view.string = "#225577CC"
        XCTAssertEqual(try document.value(original: nil).kind, .color)
    }

    @MainActor
    func testEditorRefusesInvalidLinkAndSupportsCorrection() async throws {
        let original = ClipContent(kind: .link, text: "https://example.org")
        let (view, document) = editing(original)
        view.string = "https://"
        XCTAssertThrowsError(try document.value(original: original))
        view.string = "https://example.org/next"
        let corrected = try document.value(original: original)
        XCTAssertEqual(corrected.kind, .link)
        XCTAssertEqual(corrected.text, view.string)
        XCTAssertNil(corrected.rtf)
    }
}
