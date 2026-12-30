import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import Capyko

final class LegacyArchiveTests: XCTestCase {
    private typealias Object = [String: Any]
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let date = "2025-02-03T09:42:00Z"

    private func open() throws -> ClipLibrary { try ClipLibrary(directory: root) }

    private func format(_ uti: String, _ data: Data) -> Object {
        ["uti": uti, "dataBase64": data.base64EncodedString()]
    }

    private func item(_ hash: String, _ kind: String, _ formats: [Object] = [], _ fields: Object = [:]) -> Object {
        let base: Object = [
            "kind": kind, "contentHash": hash, "createdAt": "2024-11-15T08:15:00Z",
            "lastUsedAt": date, "isFavorite": false, "representations": formats
        ]
        return base.merging(fields, uniquingKeysWith: { _, supplied in supplied })
    }

    private func board(_ name: String, _ hashes: [String], _ stars: [String] = []) -> Object {
        ["name": name, "symbol": "bookmark", "tint": "00AAFF", "emoji": "🗂️",
         "itemHashes": hashes, "favoriteItemHashes": stars]
    }

    private func write(_ items: [Object], _ boards: [Object] = [], version: Int = 1) throws -> URL {
        let body: Object = ["version": version, "exportedAt": date, "items": items, "pinboards": boards]
        let url = root.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
        try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .prettyPrinted]).write(to: url)
        return url
    }

    private func cards(_ library: ClipLibrary) async throws -> [Card] {
        try await library.cards(ClipQuery(), offset: 0, limit: 200)
    }

    func testMergeRelationshipsAndRepeatedImport() async throws {
        let library = try open()
        let existing = Board(name: "Studio", color: "#AA0000", emoji: "🔒")
        try await library.save(existing)
        let old = try await library.add(ClipContent(kind: .text, text: "old"), source: nil, board: existing.id)
        try await library.favorite([old.id], in: existing.id, value: true)
        try await library.rename(old.id, title: "Local title")
        let fresh = item("fresh", "text", [], ["plainText": "new", "isFavorite": true])
        let duplicate = item("old", "text", [], ["plainText": "old", "title": "From the archive"])
        let file = try write([
            fresh, duplicate, fresh, item("alias", "text", [], ["plainText": "new"]),
            ["kind": "unsupported", "contentHash": "other", "payload": ["custom": true]],
            item("broken", "image", [["uti": "public.png", "dataBase64": "???"]])
        ], [
            board("Studio", ["old", "fresh", "gone"]),
            board("studio", ["alias", "old", "other"], ["alias", "old"])
        ])
        let first = try await library.importLegacy(from: file)
        let second = try await library.importLegacy(from: file)
        XCTAssertEqual(first.added, 1)
        XCTAssertEqual(first.skipped, 2)
        XCTAssertEqual(first.missing, 2)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.skipped, 2)
        XCTAssertEqual(second.missing, 2)
        let copy = try open()
        let boards = try await copy.boards()
        let upper = try XCTUnwrap(boards.first)
        let lower = try XCTUnwrap(boards.last)
        XCTAssertEqual(boards.count, 2)
        XCTAssertEqual(upper, existing)
        XCTAssertEqual(lower.color, "#00AAFF")
        XCTAssertEqual(lower.emoji, "🗂️")
        let all = try await cards(copy)
        XCTAssertEqual(all.count, 2)
        let original = try XCTUnwrap(all.first { $0.id == old.id })
        let imported = try XCTUnwrap(all.first { $0.excerpt == "new" })
        XCTAssertEqual(original.title, "Local title")
        XCTAssertFalse(original.favorite)
        XCTAssertEqual(original.starredIn, [upper.id, lower.id])
        XCTAssertTrue(imported.favorite)
        XCTAssertEqual(imported.boards, [upper.id, lower.id])
        XCTAssertEqual(imported.starredIn, [lower.id])
    }

    func testRepresentationsPreserveRichBytesWhitespaceOrderAndSource() async throws {
        let library = try open()
        let text = "  Пример \n\"[]\\{}\"  "
        let rtf = Data([12, 1, 0, 255])
        let html = Data("<b>Пример</b>".utf8)
        let rich = item("a", "richText", [
            format("public.utf8-plain-text", Data(text.utf8)), format("public.rtf", rtf), format("public.html", html)
        ], ["appName": "Editor", "appBundleID": "org.example.editor", "plainText": "fallback", "title": "Card"])
        let encoded = format("public.file-url", Data("file:///nonexistent/test%20one.txt".utf8))
        let archive = try write([
            rich,
            item("b", "file", [encoded, format("public.file-url", Data("file:///nonexistent/two".utf8)), encoded]),
            item("c", "color", [format("com.apple.cocoa.pasteboard.color", Data("#55CC77".utf8))]),
            item("d", "link", [], ["plainText": "https://example.invalid/", "linkTitle": "Offline"]),
            item("e", "text", [format("public.rtf", rtf)], ["plainText": "edited"]),
            item("f", "file", [format("public.file-url", Data("https://example.invalid/".utf8))])
        ])
        let count = try await library.importLegacy(from: archive)
        XCTAssertEqual(count.added, 5)
        XCTAssertEqual(count.skipped, 1)
        let all = try await cards(library)
        let styled = try XCTUnwrap(all.first { $0.title == "Card" })
        let body = try await library.content(styled.id)
        XCTAssertEqual(body, ClipContent(kind: .text, text: text, rtf: rtf, html: html))
        XCTAssertEqual(styled.date, ISO8601DateFormatter().date(from: date))
        XCTAssertEqual(styled.source, ClipSource(name: "Editor", bundleID: "org.example.editor"))
        let files = try XCTUnwrap(all.first { $0.kind == .files })
        let references = try await library.content(files.id)
        XCTAssertEqual(references.paths, ["/nonexistent/test one.txt", "/nonexistent/two", "/nonexistent/test one.txt"])
        XCTAssertEqual(all.first { $0.kind == .color }?.excerpt, "#55CC77")
        XCTAssertEqual(all.first { $0.kind == .link }?.title, "Offline")
        let edited = try XCTUnwrap(all.first { $0.excerpt == "edited" })
        let formatted = try await library.content(edited.id)
        XCTAssertEqual(formatted.rtf, rtf)
    }

    func testNonWebLinkImportsAsInertTextWithTitleAndBoard() async throws {
        let library = try open()
        let uri = "custom-app://example/42"
        let old = item("nonweb", "link", [], ["plainText": uri, "linkTitle": "Reference"])
        let archive = try write([old], [board("Reading", ["nonweb"], ["nonweb"])])
        let first = try await library.importLegacy(from: archive)
        let second = try await library.importLegacy(from: archive)
        XCTAssertEqual(first.added, 1)
        XCTAssertEqual(first.skipped, 0)
        XCTAssertEqual(first.missing, 0)
        XCTAssertEqual(second.added, 0)
        let rows = try await cards(library)
        let card = try XCTUnwrap(rows.first)
        XCTAssertEqual(card.kind, .text)
        XCTAssertEqual(card.excerpt, uri)
        XCTAssertEqual(card.title, "Reference")
        XCTAssertEqual(card.starredIn.count, 1)
    }

    func testAllImageFormatsReimportAndPinByOriginalHash() async throws {
        let pixel = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        for type in [UTType.tiff, .jpeg, .png] {
            let library = try ClipLibrary(directory: root.appendingPathComponent(type.identifier))
            let input = type == .png ? pixel : try ClipCodec.convert(pixel, from: .png, to: type)
            let archive = try write([item("original", "image", [format(type.identifier, input)])],
                                    [board("Images", ["original"], ["original"])])
            let first = try await library.importLegacy(from: archive)
            let second = try await library.importLegacy(from: archive)
            XCTAssertEqual(first.added, 1)
            XCTAssertEqual(first.missing, 0)
            XCTAssertEqual(second.added, 0)
            let rows = try await cards(library)
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.starredIn.count, 1)
            let output = try await library.content(row.id)
            let data = try XCTUnwrap(output.png)
            XCTAssertNotNil(ClipCodec.imageSource(data, type: .png))
            if type == .png { XCTAssertEqual(data, pixel) }
        }
    }

    func testMalformedLateRecordRollsBackPinsMetadataAndClips() async throws {
        let library = try open()
        let original = try await library.add(ClipContent(kind: .text, text: "alpha"), source: nil)
        let first = item("first", "text", [], ["plainText": "alpha", "isFavorite": true, "title": "Imported"])
        let second = item("second", "text", [], ["plainText": "beta"])
        let validBoard = board("Queued", ["first", "second"])
        let broken = try write([first, second], [validBoard, ["name": "missing fields"]])
        do {
            _ = try await library.importLegacy(from: broken)
            XCTFail("Expected a malformed board error")
        } catch LibraryError.badArchive {}
        let afterFailure = try await cards(library)
        let boards = try await library.boards()
        XCTAssertEqual(afterFailure, [original])
        XCTAssertTrue(boards.isEmpty)
        let good = try write([first, second], [validBoard])
        let retry = try await library.importLegacy(from: good)
        XCTAssertEqual(retry.added, 1)
        let restored = try await cards(library)
        XCTAssertEqual(restored.count, 2)
    }

    func testRejectsFutureVersionMalformedStructureAndInvalidDate() async throws {
        let library = try open()
        let future = try write([["unknown": true]], version: 2)
        do {
            _ = try await library.importLegacy(from: future)
            XCTFail("Expected a version rejection before decoding unrecognized items")
        } catch LibraryError.archiveVersion {}
        let invalid = try write([item("one", "text", [], ["lastUsedAt": "invalid", "plainText": "abc"])])
        let url = root.appendingPathComponent("invalid.json")
        for bytes in [
            try Data(contentsOf: invalid), Data("{}".utf8), Data("{\"version\":1,\"version\":1}".utf8),
            Data("{\"items\":[{\"kind\":\"text\"".utf8), Data("{\"items\":[{},]}".utf8)
        ] {
            try bytes.write(to: url)
            do {
                _ = try await library.importLegacy(from: url)
                XCTFail("Expected a structural rejection")
            } catch LibraryError.badArchive {}
        }
        let count = try await library.stats()
        XCTAssertEqual(count.count, 0)
    }

    func testMultipleChunksAndEscapedDelimiters() async throws {
        let library = try open()
        let bytes = Data(repeating: 42, count: 1_310_731)
        let archive = try write([
            item("a", "text", [format("public.rtf", bytes)], ["plainText": "first"]),
            item("b", "text", [], ["plainText": "second", "title": " ]} \\\" [{\n\\\" "])
        ], [board("Brackets { [ ] }", ["a", "b"])])
        let totals = try await library.importLegacy(from: archive)
        XCTAssertEqual(totals.added, 2)
        let rows = try await cards(library)
        let first = try XCTUnwrap(rows.first { $0.excerpt == "first" })
        let output = try await library.content(first.id)
        XCTAssertEqual(output.rtf, bytes)
        XCTAssertEqual(first.boards.count, 1)
    }
}

extension LegacyArchiveTests {
    func testWholeSecondTiesAndPinboardsBeforeItems() async throws {
        let library = try open()
        let names = ["first", "second", "third"]
        let items = names.map { item($0, "text", [], ["plainText": $0]) }
        let boards = [board("Ordered", names, ["second"])]
        var json = Data([0xEF, 0xBB, 0xBF])
        json.append(Data("{\"pinboards\":".utf8))
        json.append(try JSONSerialization.data(withJSONObject: boards))
        json.append(Data(",\"items\":".utf8))
        json.append(try JSONSerialization.data(withJSONObject: items))
        json.append(Data(",\"exportedAt\":\"\(date)\",\"version\":1}".utf8))
        let url = root.appendingPathComponent("ordered.json")
        try json.write(to: url)
        let result = try await library.importLegacy(from: url)
        XCTAssertEqual(result.added, 3)
        let rows = try await cards(library)
        XCTAssertEqual(rows.map(\.excerpt), names)
        let available = try await library.boards()
        let id = try XCTUnwrap(available.first?.id)
        let scoped = try await library.cards(ClipQuery(board: id), offset: 0, limit: 10)
        XCTAssertEqual(scoped.map(\.excerpt), ["second", "first", "third"])
    }
}
