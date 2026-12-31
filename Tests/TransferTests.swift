import AppKit
import XCTest
@testable import Capyko

private final class ReplacingProvider: NSObject, NSPasteboardItemDataProvider {
    let board: NSPasteboard
    init(_ board: NSPasteboard) { self.board = board }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard pasteboard?.name == board.name else { return }
        item.setString("stale", forType: type)
        board.clearContents()
        board.writeObjects(["fresh" as NSString])
    }
}

final class TransferTests: XCTestCase {
    func testGeneratedProfileVariesOnlyByCreationTime() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var a = try XCTUnwrap(space.copyICCData() as Data?)
        a.replaceSubrange(84..<100, with: repeatElement(UInt8(0), count: 16))
        var b = a
        b[35] = (b[35] + 1) % 60
        let stable = try XCTUnwrap(ClipCodec.stableGeneratedProfile(a))
        XCTAssertEqual(ClipCodec.stableGeneratedProfile(b), stable)
        XCTAssertEqual(stable.prefix(24), a.prefix(24))
        XCTAssertEqual(stable.dropFirst(36), a.dropFirst(36))
        XCTAssertNotNil(CGColorSpace(iccData: stable as CFData))
        b[84] = 1
        XCTAssertNil(ClipCodec.stableGeneratedProfile(b))
        XCTAssertNil(ClipCodec.stableGeneratedProfile(Data()))
    }

    func testClassification() {
        for value in ["#abc", "#FF0070", "00ff88", "abc", "#abcd", "#33ffee12", "rgba(1, 2, 3, .5)", "rgb(100% 0% 0% / 25%)"] {
            XCTAssertEqual(ClipClassifier.classify(value), .color, value)
            XCTAssertNotNil(ClipClassifier.color(value))
        }
        for value in ["123", "123456", "#ca", "rgb(450,0,0)", "rgb(0 / 1 2 3)", "https://example.test/ and more", "Привет\nмир"] {
            XCTAssertEqual(ClipClassifier.classify(value), .text, value)
        }
        for value in ["let a = 52", "def action(x):\n    return x", "const run = () => {}", "{\"status\":true}", "#!/bin/sh", "SELECT a FROM b", "<div>Hello</div>"] {
            XCTAssertEqual(ClipClassifier.classify(value), .code, value)
        }
        XCTAssertEqual(ClipClassifier.classify(" https://пример.рф/a?b=2#x\n"), .link)
        XCTAssertNil(ClipClassifier.link("javascript:alert(1)"))
        XCTAssertEqual(ClipClassifier.classify(String(repeating: "a", count: 8192)), .text)
    }

    @MainActor
    func testTimerPicksUpOnlyNewValues() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        board.clearContents()
        XCTAssertTrue(board.writeObjects(["baseline" as NSString]))
        let expected = expectation(description: "Polling started")
        monitor.onCapture = { clip, source in
            XCTAssertEqual(clip.text, "after-start")
            XCTAssertNil(source)
            expected.fulfill()
        }
        monitor.start()
        defer { monitor.stop() }
        board.clearContents()
        XCTAssertTrue(board.writeObjects(["after-start" as NSString]))
        await fulfillment(of: [expected], timeout: 3)
    }

    @MainActor
    func testReadRaceAndDelayedOwner() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        let expected = expectation(description: "Only complete copies")
        expected.expectedFulfillmentCount = 2
        var texts: [String] = []
        monitor.onCapture = { clip, _ in texts.append(clip.text); expected.fulfill() }

        let item = NSPasteboardItem()
        XCTAssertTrue(item.setData(Data(#"{\rtf1 Stale}"#.utf8), forType: .rtf))
        XCTAssertTrue(item.setDataProvider(ReplacingProvider(board), forTypes: [.string]))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        monitor.poll(source: nil)
        monitor.poll(source: nil)
        board.clearContents()
        monitor.poll(source: nil)
        XCTAssertTrue(board.writeObjects(["delayed" as NSString]))
        monitor.poll(source: nil)
        await fulfillment(of: [expected], timeout: 3)
        XCTAssertEqual(texts, ["fresh", "delayed"])
    }

    @MainActor
    func testStartResumeSkipExclusionAndSelfEcho() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        let source = ClipSource(name: "Editor", bundleID: "test.editor")
        let expected = expectation(description: "Only the new external copy")
        var clips: [ClipContent] = []
        monitor.onCapture = { clip, app in
            clips.append(clip)
            XCTAssertEqual(source, app)
            expected.fulfill()
        }
        let external = ClipTransfer(board: board)
        let sample = ClipContent(kind: .text, text: "  Текст\n ")
        try external.write([sample], plain: false)
        monitor.start()
        defer { monitor.stop() }
        monitor.poll(source: source)
        monitor.paused = true
        try external.write([sample], plain: false)
        monitor.paused = false
        monitor.poll(source: source)
        monitor.skipNext()
        try external.write([sample], plain: false)
        monitor.poll(source: source)
        monitor.captureOnce()
        monitor.excluded = ["TEST.EDITOR"]
        try external.write([sample], plain: false)
        monitor.poll(source: source)
        monitor.excluded = []
        monitor.poll(source: source)
        try external.write([sample], plain: false)
        monitor.poll(source: ClipSource(name: "Passwords", bundleID: "com.apple.Passwords"))
        let count = try monitor.write([sample], plain: false)
        XCTAssertEqual(count, board.changeCount)
        monitor.poll(source: source)
        monitor.captureOnce()
        try external.write([sample], plain: false)
        monitor.poll(source: source)
        monitor.poll(source: source)
        await fulfillment(of: [expected], timeout: 3)
        XCTAssertEqual(clips, [sample])
    }

    @MainActor
    func testManualSaveOfCurrentClipboardDoesNotConsumeSkipNext() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func put(_ text: String) {
            board.clearContents()
            XCTAssertTrue(board.setString(text, forType: .string))
        }
        put("current")
        let monitor = ClipTransfer(board: board)
        var saved: [String] = []
        monitor.onCapture = { clip, _ in saved.append(clip.text) }

        monitor.skipNext()
        monitor.captureOnce()
        await monitor.flush()
        XCTAssertTrue(monitor.isSkippingNext)
        XCTAssertEqual(saved, ["current"])

        put("private")
        monitor.captureOnce()
        await monitor.flush()
        XCTAssertFalse(monitor.isSkippingNext)
        monitor.captureOnce()
        put("public")
        await monitor.flush()
        XCTAssertEqual(saved, ["current", "public"])
    }

    @MainActor
    func testManualCaptureWhilePausedAndProtectionOnAnyItem() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        monitor.paused = true
        let expected = expectation(description: "Manual request")
        var texts: [String] = []
        monitor.onCapture = { clip, _ in texts.append(clip.text); expected.fulfill() }
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                     "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword", "org.nspasteboard.source"] {
            let first = NSPasteboardItem()
            let second = NSPasteboardItem()
            XCTAssertTrue(first.setString("protected", forType: .string))
            XCTAssertTrue(second.setString("com.bitwarden.desktop", forType: .init(type)))
            board.clearContents()
            XCTAssertTrue(board.writeObjects([first, second]))
            XCTAssertNil(ClipTransfer.plainText(from: board))
            monitor.captureOnce()
        }
        board.clearContents()
        XCTAssertTrue(board.writeObjects(["new" as NSString]))
        monitor.poll(source: nil)
        monitor.captureOnce()
        await fulfillment(of: [expected], timeout: 3)
        XCTAssertTrue(monitor.paused)
        XCTAssertEqual(texts, ["new"])
    }

    @MainActor
    func testRichRoundTripPlainAndFailedPreparation() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        let writer = ClipTransfer(board: board)
        let expected = expectation(description: "Original formats")
        let link = ClipContent(kind: .link, text: " https://example.test/path?a=1\n",
                               rtf: Data(#"{\rtf1 test}"#.utf8), html: Data("<b>test</b>".utf8))
        monitor.onCapture = { clip, _ in XCTAssertEqual(clip, link); expected.fulfill() }
        try writer.write([link], plain: false)
        XCTAssertEqual(board.string(forType: .URL), "https://example.test/path?a=1")
        monitor.poll(source: nil)
        await fulfillment(of: [expected], timeout: 3)
        let files = ClipContent(kind: .files, paths: ["/tmp/transfer-fixture.txt"])
        let image = ClipContent(kind: .image, png: Data([1, 2, 3]))
        let another = ClipContent(kind: .text, text: "\t  more  ")
        let count = try writer.write([link, files, image, another], plain: true)
        XCTAssertEqual(board.pasteboardItems?.first?.types, [.string])
        XCTAssertEqual(ClipTransfer.plainText(from: board), link.text + "\n" + another.text)
        XCTAssertThrowsError(try writer.write([image, files], plain: true))
        XCTAssertThrowsError(try writer.write([link, image], plain: false))
        XCTAssertThrowsError(try writer.write([ClipContent(kind: .files, paths: ["relative"])], plain: false))
        XCTAssertEqual(board.changeCount, count)
        try writer.write([link, another], plain: false)
        XCTAssertEqual(board.string(forType: .string), link.text + "\n" + another.text)
    }

    @MainActor
    func testNativeColorAndRichOnlyFallbacks() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        let expected = expectation(description: "Color, RTF, HTML")
        expected.expectedFulfillmentCount = 3
        var texts: [String] = []
        monitor.onCapture = { clip, _ in texts.append(clip.text); expected.fulfill() }
        board.clearContents()
        XCTAssertTrue(board.writeObjects([NSColor(srgbRed: 1, green: 0, blue: 0.5, alpha: 1)]))
        monitor.poll(source: nil)
        let html = "<b>Привет &amp; мир</b><script>ignore()</script>"
        for (type, value) in [(NSPasteboard.PasteboardType.rtf, #"{\rtf1 Hello}"#), (.html, html)] {
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setData(Data(value.utf8), forType: type))
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            monitor.poll(source: nil)
        }
        await fulfillment(of: [expected], timeout: 3)
        XCTAssertEqual(texts, ["#FF0080", "Hello", "Привет & мир"])
        try monitor.write([ClipContent(kind: .color, text: "#F08")], plain: false)
        XCTAssertNotNil(board.data(forType: .color))
        XCTAssertEqual(ClipTransfer.plainText(from: board), "#F08")
    }

    @MainActor
    func testFinderPathsAreOrderedAndNotRewritten() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        let paths = ["/tmp/тест №2 # %.txt", "/tmp/a b", "/tmp/тест №2 # %.txt"]
        let expected = expectation(description: "Finder references")
        monitor.onCapture = { clip, _ in
            XCTAssertEqual(clip, ClipContent(kind: .files, paths: paths))
            expected.fulfill()
        }
        board.clearContents()
        XCTAssertTrue(board.writeObjects(paths.map { URL(fileURLWithPath: $0, isDirectory: false) as NSURL }))
        monitor.poll(source: nil)
        await fulfillment(of: [expected], timeout: 3)
        try monitor.write([ClipContent(kind: .files, paths: paths)], plain: false)
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls?.map(\.path), paths)
        XCTAssertNil(ClipTransfer.plainText(from: board))
    }

    @MainActor
    func testImagesAndOrderedCapture() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipTransfer(board: board)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        let tiff = try XCTUnwrap(bitmap.representation(using: .tiff, properties: [:]))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let expected = expectation(description: "FIFO")
        expected.expectedFulfillmentCount = 3
        var clips: [ClipContent] = []
        monitor.onCapture = { clip, _ in clips.append(clip); expected.fulfill() }
        for includePNG in [false, true] {
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setData(tiff, forType: .tiff))
            if includePNG { XCTAssertTrue(item.setData(png, forType: .png)) }
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            monitor.poll(source: nil)
        }
        board.clearContents()
        XCTAssertTrue(board.writeObjects(["next" as NSString]))
        monitor.poll(source: nil)
        await fulfillment(of: [expected], timeout: 3)
        XCTAssertEqual(clips.map(\.kind), [.image, .image, .text])
        XCTAssertEqual(clips.dropFirst().first?.png, png)
        let converted = try XCTUnwrap(clips.first?.png)
        let source = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let result = try XCTUnwrap(NSBitmapImageRep(data: converted))
        XCTAssertEqual(source.colorSpace, result.colorSpace)
        XCTAssertEqual(try XCTUnwrap(source.colorAt(x: 0, y: 0)), try XCTUnwrap(result.colorAt(x: 0, y: 0)))
        let image = ClipContent(kind: .image, png: png)
        try monitor.write([image], plain: false)
        XCTAssertEqual(board.data(forType: .png), png)
        let offered = try XCTUnwrap(board.data(forType: .tiff))
        XCTAssertNotNil(ClipCodec.imageSource(offered, type: .tiff))
        try monitor.write([image, ClipContent(kind: .text, text: "caption"), image], plain: false)
        let items = try XCTUnwrap(board.pasteboardItems)
        let urls = items.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }
        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(Set(urls).count, 2)
        XCTAssertEqual(items.dropFirst().first?.string(forType: .string), "caption")
        for url in urls {
            XCTAssertEqual(url.pathExtension, "png")
            XCTAssertEqual(try Data(contentsOf: url), png)
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        }
    }
}
