import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Capyko

final class LibraryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let source = ClipSource(name: "Орёл", bundleID: "org.example.Editor")
    private let projects = Board(name: "Projects", emoji: "📌")
    private let ideas = Board(name: "Идеи", color: "#FE4590")

    private func open(_ name: String = "Local") throws -> ClipLibrary {
        try ClipLibrary(directory: root.appendingPathComponent(name))
    }

    private func all(_ library: ClipLibrary, _ query: ClipQuery = ClipQuery()) async throws -> [Card] {
        try await library.cards(query, offset: 0, limit: .max)
    }

    private func png(dpi: Int, red: CGFloat = 0) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3, height: 3, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0.2, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 2))
        let data = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try XCTUnwrap(context.makeImage()),
            [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        return data as Data
    }

    func testRepeatWithDifferentPNGMetadataPromotesTheOriginalAfterReopen() async throws {
        let db = try open()
        try await db.save(ideas)
        let a = try png(dpi: 72), b = try png(dpi: 144)
        XCTAssertNotEqual(a, b)
        let first = try await db.add(.init(kind: .image, png: a), source: nil, board: ideas.id)
        try await db.rename(first.id, title: "Утро")
        try await db.favorite([first.id], in: ideas.id, value: true)
        let later = try await db.add(.init(kind: .image, png: try png(dpi: 72, red: 1)), source: nil)
        let reopened = try open()
        let repeatCard = try await reopened.add(.init(kind: .image, png: b), source: source)
        let page = try await all(reopened)
        let data = try await reopened.content(repeatCard.id)
        XCTAssertEqual(page.map(\.id), [first.id, later.id])
        XCTAssertEqual(repeatCard.id, first.id)
        XCTAssertEqual(repeatCard.title, "Утро")
        XCTAssertEqual(repeatCard.starredIn, [ideas.id])
        XCTAssertEqual(repeatCard.source, source)
        XCTAssertEqual(data.png, a)
        try await reopened.edit(first.id, content: .init(kind: .image, png: try png(dpi: 72, red: 0.5)))
        let recaptured = try await reopened.add(.init(kind: .image, png: a), source: nil)
        XCTAssertNotEqual(recaptured.id, first.id)
    }

    func testTypeFilenameAndExactExtensionSearchRespectBoardScope() async throws {
        let db = try open()
        try await db.save(ideas)
        let image = try await db.add(.init(kind: .image, png: try png(dpi: 72)), source: nil)
        try await db.rename(image.id, title: "Майский рассвет")
        let files = ClipContent(kind: .files, paths: ["/tmp/Капибара.PnG", "/tmp/записка.pdf"])
        let file = try await db.add(files, source: nil, board: ideas.id)
        _ = try await db.add(.init(kind: .files, paths: ["/tmp/folder.png/name.pngx"]), source: nil)
        _ = try await db.add(.init(kind: .text, text: "справка .png"), source: nil)
        for term in ["изображение", "Изображения", "image", "МАЙСКИЙ"] {
            let hits = try await all(db, .init(search: term))
            XCTAssertEqual(hits.map(\.id), [image.id])
        }
        for term in ["КАПИБ", ".PDF", "капибара.png"] {
            let hits = try await all(db, .init(search: term))
            XCTAssertEqual(hits.map(\.id), [file.id])
        }
        let allImages = try await all(db, .init(search: ".PNG"))
        let pinned = try await all(db, .init(board: ideas.id, search: ".png"))
        XCTAssertEqual(Set(allImages.map(\.id)), [file.id, image.id])
        XCTAssertEqual(pinned.map(\.id), [file.id])
        let repeated = try await db.add(files, source: source)
        let latest = try await db.latest(limit: 1)
        XCTAssertEqual(latest.first?.id, file.id)
        XCTAssertEqual(repeated.id, file.id)
        XCTAssertEqual(repeated.boards, [ideas.id])
    }

    func testRepeatReplacesRepresentationsAndPreservesMetadataAcrossReopen() async throws {
        let library = try open()
        try await library.save(projects)
        try await library.save(ideas)
        try await library.reorder([ideas.id, projects.id])
        let text = "   Привет\n\0line"
        let first = try await library.add(ClipContent(kind: .text, text: text, html: Data([0, 2])), source: nil)
        try await library.rename(first.id, title: "  Статья  ")
        try await library.file([first.id], in: projects.id, value: true)
        try await library.favorite([first.id], in: projects.id, value: true)
        let other = try await library.add(ClipContent(kind: .text, text: "later"), source: nil)
        let changed = ClipContent(kind: .code, text: text, rtf: Data([0, 1, 42, 255]))
        let repeated = try await library.add(changed, source: source, board: ideas.id)
        XCTAssertEqual(repeated.id, first.id)
        XCTAssertEqual(repeated.title, "Статья")
        XCTAssertEqual(repeated.source, source)
        XCTAssertEqual(repeated.boards, [projects.id, ideas.id])
        XCTAssertEqual(repeated.starredIn, [projects.id])
        XCTAssertGreaterThan(repeated.revision, first.revision)

        let reopened = try open()
        let labels = try await reopened.boards()
        let cards = try await all(reopened)
        let content = try await reopened.content(first.id)
        XCTAssertEqual(labels, [ideas, projects])
        XCTAssertEqual(cards.map(\.id), [first.id, other.id])
        XCTAssertEqual(cards.first, repeated)
        XCTAssertEqual(content, changed)
    }

    func testScopedFavoritesPagingAndJump() async throws {
        let library = try open()
        try await library.save(ideas)
        var ids = [UUID]()
        for i in 0..<7 {
            let card = try await library.add(ClipContent(kind: .text, text: String(i)), source: nil, board: ideas.id)
            ids.append(card.id)
        }
        try await library.favorite([ids[0]], in: nil, value: true)
        try await library.favorite([ids[1]], in: ideas.id, value: true)
        let global = try await all(library)
        let board = try await all(library, ClipQuery(board: ideas.id))
        let page = try await library.cards(ClipQuery(board: ideas.id), offset: 2, limit: 3)
        let position = try await library.position(of: ids[0], in: ClipQuery(board: ideas.id))
        let filtered = try await library.position(of: ids[0], in: ClipQuery(board: ideas.id, favoritesOnly: true))
        XCTAssertEqual(global.first?.id, ids[0])
        XCTAssertEqual(board.first?.id, ids[1])
        XCTAssertEqual(page.map(\.id), [ids[5], ids[4], ids[3]])
        XCTAssertEqual(position, 6)
        XCTAssertNil(filtered)
        let globalPosition = try await library.position(of: ids[1], in: ClipQuery())
        let missing = try await library.position(of: UUID(), in: ClipQuery())
        XCTAssertEqual(globalPosition, 6)
        XCTAssertNil(missing)
        try await library.touch(ids[2])
        let recent = try await library.latest(limit: 1)
        XCTAssertEqual(recent.first?.id, ids[2])
    }

    func testWordPrefixesAcrossFieldsFacetsAndEdit() async throws {
        let library = try open()
        try await library.save(ideas)
        try await library.save(projects)
        let longText = String(repeating: "a ", count: 1600) + "Молочный Ёжик"
        let item = try await library.add(ClipContent(kind: .text, text: longText), source: source, board: ideas.id)
        try await library.rename(item.id, title: "A powerful Heading")
        try await library.add(ClipContent(kind: .link, text: "https://example.org"), source: source, board: projects.id)
        let match = ClipQuery(search: "моЛ head ЕЖ оре", types: [.text, .color], boards: [ideas.id, projects.id],
                              app: "ORG.EXAMPLE.Editor", after: item.date, before: item.date.addingTimeInterval(60))
        let found = try await all(library, match)
        let total = try await library.count(match)
        let appCount = try await library.count(ClipQuery(app: "ОРЁЛ"))
        let partial = try await library.count(ClipQuery(app: "ОР"))
        XCTAssertEqual(total, 1)
        XCTAssertEqual(appCount, 2)
        XCTAssertEqual(partial, 0)
        XCTAssertEqual(found.map(\.id), [item.id])
        for query in [ClipQuery(search: "лоч"), ClipQuery(search: "НЕСУЩЕСТВУЮЩИЙ \"*"),
                      ClipQuery(board: projects.id, boards: [ideas.id]), ClipQuery(before: item.date)] {
            let result = try await all(library, query)
            XCTAssertTrue(result.isEmpty)
        }
        try await library.edit(item.id, content: ClipContent(kind: .code, text: "var foo = 42"))
        let old = try await all(library, match)
        let updated = try await all(library, ClipQuery(search: "HEA fo", kind: .code))
        let names = try await library.sourceNames()
        XCTAssertTrue(old.isEmpty)
        XCTAssertEqual(updated.first?.id, item.id)
        XCTAssertEqual(names, ["Орёл"])
    }

    func testBatchUndoAndUnpinRestoreAllStars() async throws {
        let library = try open()
        try await library.save(ideas)
        try await library.save(projects)
        let first = try await library.add(ClipContent(kind: .text, text: "first"), source: nil, board: projects.id)
        let second = try await library.add(ClipContent(kind: .text, text: "second"), source: nil, board: projects.id)
        let ids = [first.id, second.id]
        try await library.file(ids, in: ideas.id, value: true)
        try await library.favorite(ids, in: nil, value: true)
        try await library.favorite(ids, in: ideas.id, value: true)
        try await library.favorite([first.id], in: projects.id, value: true)
        let initial = try await all(library)
        try await library.file(ids, in: ideas.id, value: false)
        try await library.delete(ids + [first.id])
        let deleted = try await all(library)
        let restored = try await library.undoDelete()
        let unpinned = try await all(library)
        let repinned = try await library.undoDelete()
        let final = try await all(library)
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertEqual(Set(restored), Set(ids))
        XCTAssertEqual(Set(repinned), Set(ids))
        XCTAssertTrue(unpinned.allSatisfy { $0.boards == [projects.id] })
        XCTAssertEqual(final, initial)
        try await library.removeBoard(ideas.id)
        let remaining = try await all(library)
        XCTAssertTrue(remaining.allSatisfy { $0.boards == [projects.id] && !$0.starredIn.contains(ideas.id) })
    }
}

extension LibraryTests {
    func testUndoLastUnpinSurvivesAutomaticPruningAndRestoresEarlierPins() async throws {
        let db = try open()
        try await db.save(ideas)
        try await db.save(projects)
        let content = ClipContent(kind: .text, text: "Archive me")
        let item = try await db.add(content, source: source, board: ideas.id)
        try await db.file([item.id], in: projects.id, value: true)
        try await db.favorite([item.id], in: projects.id, value: true)
        try await db.delete([item.id], from: ideas.id)
        let cutoff = item.date.addingTimeInterval(1)
        let kept = try await db.prune(olderThan: cutoff, maxCount: nil)
        XCTAssertEqual(kept, 0)
        try await db.delete([item.id], from: projects.id)
        let removed = try await db.prune(olderThan: cutoff, maxCount: nil)
        XCTAssertEqual(removed, 1)
        let restored = try await db.undoDelete()
        XCTAssertEqual(restored, [item.id])
        let stillKept = try await db.prune(olderThan: cutoff, maxCount: nil)
        XCTAssertEqual(stillKept, 0)
        let card = try await db.card(item.id)
        XCTAssertEqual(card.boards, [projects.id])
        XCTAssertEqual(card.starredIn, [projects.id])
        let earlier = try await db.undoDelete()
        XCTAssertEqual(earlier, [item.id])
        let reopened = try open()
        let final = try await reopened.card(item.id)
        let payload = try await reopened.content(item.id)
        XCTAssertEqual(final.boards, [ideas.id, projects.id])
        XCTAssertEqual(payload, content)
    }

    func testAutomaticPruningPreservesUnpinUndoButManualClearDoesNot() async throws {
        let db = try open()
        try await db.save(ideas)
        let old = try await db.add(.init(kind: .text, text: "Old"), source: nil, board: ideas.id)
        let new = try await db.add(.init(kind: .text, text: "New"), source: nil, board: ideas.id)
        try await db.delete([old.id, new.id], from: ideas.id)
        let removed = try await db.prune(olderThan: nil, maxCount: 1)
        XCTAssertEqual(removed, 1)
        let cleared = try await db.clearUnprotected()
        XCTAssertEqual(cleared, 1)
        let restored = try await db.undoDelete()
        XCTAssertEqual(restored, [old.id])
        let remaining = try await all(db, ClipQuery(board: ideas.id))
        XCTAssertEqual(remaining.map(\.id), [old.id])
    }

    func testUnpinUndoMergesRecaptureAfterBytePruneButNotAfterConfirmedLimit() async throws {
        let db = try open()
        try await db.save(ideas)
        let content = ClipContent(kind: .text, text: "Large")
        let item = try await db.add(content, source: nil, board: ideas.id)
        try await db.favorite([item.id], in: ideas.id, value: true)
        try await db.delete([item.id], from: ideas.id)
        let removed = try await db.prune(olderThan: nil, maxCount: nil, maxBytes: 2)
        XCTAssertEqual(removed, 1)
        let fresh = try await db.add(content, source: source)
        let restored = try await db.undoDelete()
        XCTAssertEqual(restored, [fresh.id])
        let cards = try await all(db)
        XCTAssertEqual(cards.map(\.id), [fresh.id])
        XCTAssertEqual(cards.first?.starredIn, [ideas.id])
        XCTAssertEqual(cards.first?.source, source)
        try await db.delete([fresh.id], from: ideas.id)
        let plan = try await db.previewSizeLimit(2)
        try await db.confirmSizeLimit(plan)
        let undone = try await db.undoDelete()
        let remaining = try await db.stats()
        XCTAssertTrue(undone.isEmpty)
        XCTAssertEqual(remaining.count, 0)
    }

    func testProtectedPruningAndPerKindUsage() async throws {
        let library = try open()
        try await library.save(ideas)
        let pinned = try await library.add(ClipContent(kind: .text, text: "pinned"), source: nil, board: ideas.id)
        let star = try await library.add(ClipContent(kind: .text, text: "star"), source: nil)
        try await library.favorite([star.id], in: nil, value: true)
        try await library.add(ClipContent(kind: .text, text: "expired"), source: nil)
        let young = try await library.add(ClipContent(kind: .text, text: "fresh"), source: nil)
        try await library.add(ClipContent(kind: .color, text: "#FFFFFF"), source: nil)
        let usage = try await library.usage()
        XCTAssertEqual(usage[.text]?.count, 2)
        XCTAssertEqual(usage[.text]?.bytes, 12)
        XCTAssertEqual(usage[.color]?.count, 1)
        let aged = try await library.prune(olderThan: young.date, maxCount: nil)
        let byCount = try await library.prune(olderThan: nil, maxCount: 3)
        let color = try await library.clearUnprotected(kind: .color)
        let left = try await library.clearUnprotected()
        let cards = try await all(library)
        XCTAssertEqual([aged, byCount, color, left], [1, 1, 1, 0])
        XCTAssertEqual(cards.map(\.id), [star.id, pinned.id])
    }

    func testUndoIsBoundedByBatchesAndSurvivesARepeatedCapture() async throws {
        let library = try open()
        for i in 0..<26 {
            let content = ClipContent(kind: .text, text: "Item \(i)")
            let item = try await library.add(content, source: nil)
            try await library.rename(item.id, title: "#\(i)")
            try await library.delete([item.id])
        }
        let fresh = try await library.add(ClipContent(kind: .text, text: "Item 25"), source: source)
        let first = try await library.undoDelete()
        XCTAssertEqual(first, [fresh.id])
        for _ in 0..<24 { _ = try await library.undoDelete() }
        let empty = try await library.undoDelete()
        let result = try await all(library)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(result.count, 25)
        XCTAssertEqual(result.first?.title, "#25")
        XCTAssertEqual(result.first?.source, source)
        XCTAssertFalse(result.contains { $0.title == "#0" })
    }

    func testArchiveRoundtripMergeAndRollback() async throws {
        let library = try open()
        try await library.save(ideas)
        try await library.save(projects)
        let rich = ClipContent(kind: .text, text: "Фрагмент", rtf: Data([0, 1]), html: Data([42]))
        let first = try await library.add(rich, source: source, board: projects.id)
        try await library.rename(first.id, title: "From backup")
        try await library.favorite([first.id], in: projects.id, value: true)
        try await library.favorite([first.id], in: nil, value: true)
        let files = ClipContent(kind: .files, paths: ["/tmp/A", "/tmp/B", "/tmp/A"])
        let second = try await library.add(files, source: nil, board: ideas.id)
        let archive = root.appendingPathComponent("test.capyko")
        try await library.exportArchive(to: archive)
        let copy = try open("Restored")
        let added = try await copy.importArchive(from: archive)
        let unchanged = try await copy.importArchive(from: archive)
        let restored = try await all(copy)
        let original = try await all(library)
        let restoredBoards = try await copy.boards()
        let restoredRich = try await copy.content(first.id)
        let restoredFiles = try await copy.content(second.id)
        XCTAssertEqual([added, unchanged], [2, 0])
        XCTAssertEqual(restoredBoards, [ideas, projects])
        XCTAssertEqual(restored, original)
        XCTAssertEqual(restoredRich, rich)
        XCTAssertEqual(restoredFiles, files)

        let target = try open("Merge")
        let sameName = Board(name: projects.name)
        try await target.save(sameName)
        let local = try await target.add(ClipContent(kind: .text, text: rich.text), source: nil)
        try await target.rename(local.id, title: "Keep me")
        var bytes = try Data(contentsOf: archive)
        bytes[bytes.count - 1] ^= 1
        let broken = root.appendingPathComponent("broken.capyko")
        try bytes.write(to: broken)
        do {
            _ = try await target.importArchive(from: broken)
            XCTFail("Bad checksum accepted")
        } catch LibraryError.badArchive {}
        let afterFailure = try await all(target)
        let boardsAfterFailure = try await target.boards()
        XCTAssertEqual(boardsAfterFailure, [sameName])
        XCTAssertEqual(afterFailure.map(\.id), [local.id])
        XCTAssertFalse(afterFailure[0].favorite)
        XCTAssertTrue(afterFailure[0].boards.isEmpty)

        let merged = try await target.importArchive(from: archive)
        let result = try await all(target)
        let finalBoards = try await target.boards()
        XCTAssertEqual(merged, 1)
        XCTAssertEqual(finalBoards, [sameName, ideas])
        XCTAssertEqual(result.first?.id, local.id)
        XCTAssertEqual(result.first?.title, "Keep me")
        XCTAssertEqual(result.first?.starredIn, [sameName.id])
        XCTAssertEqual(result.first?.favorite, true)
    }

    func testRejectsTruncatedOrFutureArchiveAndBadContent() async throws {
        let library = try open()
        for invalid in [ClipContent(kind: .text), ClipContent(kind: .files, paths: ["relative"]),
                        ClipContent(kind: .image, png: Data([1, 2]))] {
            do {
                _ = try await library.add(invalid, source: nil)
                XCTFail("Invalid clip accepted")
            } catch LibraryError.invalidClip {}
        }
        let file = root.appendingPathComponent("version.capyko")
        let prefix = Data("Capyko\n".utf8)
        try (prefix + Data([0, 0, 0, 9])).write(to: file)
        do {
            _ = try await library.importArchive(from: file)
            XCTFail("Unsupported version accepted")
        } catch LibraryError.archiveVersion {}
        try (prefix + Data([0, 0, 0, 1, 0, 0, 0, 4, 0])).write(to: file)
        do {
            _ = try await library.importArchive(from: file)
            XCTFail("Truncated archive accepted")
        } catch LibraryError.badArchive {}
        let stats = try await library.stats()
        XCTAssertEqual(stats.count, 0)
    }
}

extension LibraryTests {
    func testLargeSelectionIsOneUndoAndOnePageHasNoOverlaps() async throws {
        let library = try open()
        try await library.save(projects)
        var ids = [UUID]()
        for index in 0..<505 {
            let item = try await library.add(ClipContent(kind: .text, text: "row \(index)"), source: nil)
            ids.append(item.id)
        }
        try await library.file(ids, in: projects.id, value: true)
        try await library.favorite(ids, in: projects.id, value: true)
        let query = ClipQuery(board: projects.id, search: "row", favoritesOnly: true)
        let lastPage = try await library.cards(query, offset: 500, limit: 100)
        XCTAssertEqual(lastPage.map(\.id), ids.prefix(5).reversed())
        try await library.delete(ids)
        let visible = try await library.count(ClipQuery())
        let stored = try await library.stats()
        let onBoard = try await library.count(query)
        XCTAssertEqual(visible, 0)
        XCTAssertEqual(stored.count, ids.count)
        XCTAssertEqual(onBoard, ids.count)
        let restored = try await library.undoDelete()
        let tail = try await library.cards(query, offset: 500, limit: 100)
        XCTAssertEqual(Set(restored), Set(ids))
        XCTAssertEqual(tail, lastPage)
    }

    func testImageAndDistinctSameNamedBoardsRoundTrip() async throws {
        let library = try open()
        let other = Board(name: ideas.name, color: "#112233", emoji: "🎵")
        try await library.save(ideas)
        try await library.save(other)
        let pixel = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let image = ClipContent(kind: .image, png: pixel)
        let first = try await library.add(image, source: nil, board: ideas.id)
        let second = try await library.add(image, source: source, board: other.id)
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(second.byteCount, pixel.count)
        let file = root.appendingPathComponent("image.capyko")
        try await library.exportArchive(to: file)
        let copy = try open("Image")
        try await copy.importArchive(from: file)
        try await copy.importArchive(from: file)
        let importedBoards = try await copy.boards()
        let imported = try await all(copy)
        let restored = try await copy.content(first.id)
        XCTAssertEqual(importedBoards, [ideas, other])
        XCTAssertEqual(imported, [second])
        XCTAssertEqual(restored, image)
    }

    func testDuplicateEditIsNonDestructiveAndMissingBoardCannotRefreshCard() async throws {
        let library = try open()
        try await library.save(ideas)
        let first = try await library.add(ClipContent(kind: .text, text: "first"), source: nil, board: ideas.id)
        let content = ClipContent(kind: .text, text: "second")
        try await library.add(content, source: source)
        let initial = try await all(library)
        do {
            try await library.edit(first.id, content: content)
            XCTFail("A colliding edit must not discard metadata")
        } catch LibraryError.duplicate {}
        do {
            _ = try await library.add(content, source: nil, board: UUID())
            XCTFail("Expected a missing-board failure")
        } catch LibraryError.missingBoard {}
        let final = try await all(library)
        XCTAssertEqual(initial, final)
    }
}

extension LibraryTests {
    func testBoardOnlySurvivesReopenSearchArchiveAndRepeatWithoutDuplicates() async throws {
        let db = try open()
        try await db.save(ideas)
        try await db.save(projects)
        let older = try await db.add(.init(kind: .text, text: "First"), source: nil)
        let content = ClipContent(kind: .text, text: "Redwood")
        let item = try await db.add(content, source: nil, board: ideas.id)
        let id = item.id
        try await db.file([id], in: projects.id, value: true)
        try await db.favorite([id], in: ideas.id, value: true)
        try await db.rename(id, title: "Forest")
        try await db.touch(id)
        let deleted = try await db.delete([id])
        XCTAssertTrue(deleted.isEmpty)
        let reopened = try open()
        let latest = try await reopened.latest(limit: 10)
        let search = try await all(reopened, ClipQuery(search: "Forest"))
        let hiddenIndex = try await reopened.position(of: id, in: ClipQuery())
        let firstIndex = try await reopened.position(of: older.id, in: ClipQuery())
        let onBoard = try await all(reopened, ClipQuery(board: ideas.id, search: "Red", favoritesOnly: true))
        XCTAssertEqual(latest.map(\.id), [older.id])
        XCTAssertTrue(search.isEmpty)
        XCTAssertNil(hiddenIndex)
        XCTAssertEqual(firstIndex, 0)
        XCTAssertEqual(onBoard.map(\.id), [id])
        XCTAssertEqual(onBoard.first?.boards, [ideas.id, projects.id])
        XCTAssertEqual(onBoard.first?.starredIn, [ideas.id])
        XCTAssertTrue(onBoard.first?.boardOnly == true)
        let usage = try await reopened.historyUsage()
        XCTAssertEqual(usage.total.count, 2)
        XCTAssertEqual(usage.protected.count, 1)
        let file = root.appendingPathComponent("kept.capyko")
        try await reopened.exportArchive(to: file)
        let target = try open("Restored")
        let added = try await target.importArchive(from: file)
        XCTAssertEqual(added, 2)
        let visible = try await all(target)
        let star = try await all(target, ClipQuery(board: ideas.id, favoritesOnly: true))
        XCTAssertEqual(visible.map(\.id), [older.id])
        XCTAssertEqual(star, onBoard)
        let removed = try await target.clearUnprotected()
        XCTAssertEqual(removed, 1)
        let repeated = try await target.add(content, source: source)
        let after = try await all(target)
        let stored = try await target.stats()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(after.map(\.id), [id])
        XCTAssertEqual(repeated.starredIn, [ideas.id])
        XCTAssertEqual(repeated.title, "Forest")
        XCTAssertFalse(repeated.favorite)
    }

    func testMixedHistoryRemovalAndBoardRemovalUndoIndependently() async throws {
        let db = try open()
        try await db.save(ideas)
        try await db.save(projects)
        let a = try await db.add(.init(kind: .text, text: "A"), source: nil, board: ideas.id)
        let b = try await db.add(.init(kind: .text, text: "B"), source: nil)
        let c = try await db.add(.init(kind: .text, text: "C"), source: nil, board: ideas.id)
        try await db.file([a.id], in: projects.id, value: true)
        try await db.favorite([a.id, c.id], in: ideas.id, value: true)
        try await db.favorite([a.id], in: nil, value: true)
        let initial = try await all(db)
        let gone = try await db.delete([a.id, b.id, c.id, b.id])
        let goneFromBoard = try await db.delete([a.id, c.id], from: ideas.id)
        XCTAssertEqual(gone, [b.id])
        XCTAssertEqual(goneFromBoard, [c.id])
        let remaining = try await all(db, ClipQuery(board: projects.id))
        XCTAssertEqual(remaining.map(\.id), [a.id])
        let restoredPins = try await db.undoDelete()
        let history = try await all(db)
        let restoredBoard = try await all(db, ClipQuery(board: ideas.id, favoritesOnly: true))
        XCTAssertEqual(Set(restoredPins), [a.id, c.id])
        XCTAssertTrue(history.isEmpty)
        XCTAssertEqual(Set(restoredBoard.map(\.id)), [a.id, c.id])
        let restored = try await db.undoDelete()
        let final = try await all(db)
        XCTAssertEqual(Set(restored), [a.id, b.id, c.id])
        XCTAssertEqual(final, initial)
        try await db.delete([a.id, c.id])
        try await db.removeBoard(ideas.id)
        let orphan = try await all(db)
        XCTAssertEqual(Set(orphan.map(\.id)), [b.id, c.id])
        let other = try await all(db, ClipQuery(board: projects.id))
        XCTAssertEqual(other.map(\.id), [a.id])
    }
}

extension LibraryTests {
    func testUpgradeKeepsExistingHistoryAndBoardStar() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        do {
            let old = try LibraryDatabase(url: root.appendingPathComponent("History.sqlite3"))
            try old.script("""
                PRAGMA user_version = 1;
                CREATE TABLE clips(
                    number INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, fingerprint BLOB UNIQUE NOT NULL,
                    kind TEXT NOT NULL, excerpt TEXT NOT NULL, title TEXT, source TEXT, bundle TEXT,
                    appKey TEXT NOT NULL, date REAL NOT NULL, favorite INTEGER NOT NULL DEFAULT 0,
                    bytes INTEGER NOT NULL, files INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE boards(id TEXT PRIMARY KEY, name TEXT, color TEXT, emoji TEXT, position INTEGER);
                CREATE TABLE pins(clip TEXT NOT NULL, board TEXT NOT NULL, starred INTEGER, PRIMARY KEY(clip, board));
                CREATE TABLE payloads(id TEXT PRIMARY KEY, data BLOB NOT NULL);
                """)
            let value = ClipContent(kind: .text, text: "Old")
            try old.run("INSERT INTO clips(id,fingerprint,kind,excerpt,appKey,date,bytes,files) VALUES(?,?,'text','Old','',7,3,0)",
                        [.id(id), .blob(try StoredClip(value).fingerprint)])
            try old.run("INSERT INTO payloads VALUES(?,?)", [.id(id), .blob(try PropertyListEncoder().encode(value))])
            try old.run("INSERT INTO boards VALUES(?,'Shop','#32A3FF',NULL,0)", [.id(ideas.id)])
            try old.run("INSERT INTO pins VALUES(?,?,1)", [.id(id), .id(ideas.id)])
        }
        let upgraded = try ClipLibrary(directory: root)
        let visible = try await all(upgraded)
        XCTAssertEqual(visible.map(\.id), [id])
        XCTAssertEqual(visible.first?.starredIn, [ideas.id])
        try await upgraded.delete([id])
        let reopened = try ClipLibrary(directory: root)
        let hidden = try await all(reopened)
        let retained = try await all(reopened, ClipQuery(board: ideas.id, favoritesOnly: true))
        let content = try await reopened.content(id)
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(retained.map(\.id), [id])
        XCTAssertEqual(content.text, "Old")
    }
}

extension LibraryTests {
    func testByteLimitProtectsBoardsAndChecksCurrentPlan() async throws {
        let db = try open()
        try await db.save(ideas)
        let kept = try await db.add(.init(kind: .text, text: "9999"), source: nil, board: ideas.id)
        let star = try await db.add(.init(kind: .text, text: "0000"), source: nil)
        try await db.favorite([star.id], in: nil, value: true)
        let first = try await db.add(.init(kind: .text, text: "a"), source: nil)
        let next = try await db.add(.init(kind: .text, text: "Бета"), source: nil)
        let last = try await db.add(.init(kind: .text, text: "New"), source: nil)
        let old = try await db.previewSizeLimit(11)
        XCTAssertEqual(old.removal, HistoryAmount(count: 2, bytes: 9))
        XCTAssertEqual(old.retained, HistoryAmount(count: 3, bytes: 11))
        let allRows = try await all(db)
        XCTAssertEqual(allRows.count, 5)
        try await db.touch(first.id)
        do {
            try await db.confirmSizeLimit(old)
            XCTFail("Order changed while the confirmation was open")
        } catch HistoryConflict.changed {}
        let retry = try await db.previewSizeLimit(11)
        XCTAssertEqual(retry.removal, HistoryAmount(count: 2, bytes: 11))
        try await db.confirmSizeLimit(retry)
        let after = try await all(db)
        XCTAssertEqual(Set(after.map(\.id)), [kept.id, star.id, first.id])
        XCTAssertFalse(after.contains { $0.id == last.id || $0.id == next.id })
        let tooSmall = try await db.previewSizeLimit(3)
        XCTAssertEqual(tooSmall.retained.bytes, 8)
        XCTAssertEqual(tooSmall.removal.count, 1)
        try await db.confirmSizeLimit(tooSmall)
        let usage = try await db.historyUsage()
        XCTAssertEqual(usage.total, usage.protected)
        XCTAssertEqual(usage.total.bytes, 8)
    }

    func testCombinedAgeCountAndSizeRemoveOnlyOneOldestPrefix() async throws {
        let db = try open()
        let old = try await db.add(.init(kind: .text, text: "old"), source: nil)
        let first = try await db.add(.init(kind: .text, text: "AAAA"), source: nil)
        try await db.add(.init(kind: .text, text: "BBBB"), source: nil)
        try await db.add(.init(kind: .text, text: "CCCC"), source: nil)
        let newest = try await db.add(.init(kind: .text, text: "DDDD"), source: nil)
        XCTAssertLessThanOrEqual(old.date, first.date)
        let removed = try await db.prune(olderThan: first.date, maxCount: 3, maxBytes: 8)
        XCTAssertEqual(removed, 3)
        let same = try await db.prune(olderThan: nil, maxCount: 2, maxBytes: 8)
        XCTAssertEqual(same, 0)
        let last = try await db.prune(olderThan: nil, maxCount: 1, maxBytes: 100)
        XCTAssertEqual(last, 1)
        let final = try await all(db)
        XCTAssertEqual(final.map(\.id), [newest.id])
        XCTAssertEqual(HistorySizePlan.parse("2,5"), 2_500_000_000)
        XCTAssertEqual(HistorySizePlan.parse(" 1.075 "), 1_075_000_000)
        for invalid in ["0", "0.0001", "-1", "1,2.3", "abc", "1e10", "2,", "inf", ""] {
            XCTAssertNil(HistorySizePlan.parse(invalid))
        }
    }
}

extension LibraryTests {
    func testTemplateSurvivesArchiveAndUndoWithoutImplicitPaste() async throws {
        let db = try open()
        let clip = ClipContent(kind: .text, text: "Спасибо, {имя}!", isTemplate: true)
        let item = try await db.add(clip, source: nil)
        let regular = try await db.add(.init(kind: .text, text: "До встречи"), source: nil)
        do {
            _ = try await db.resolve([regular.id, item.id], allowTemplate: true)
            XCTFail("Incomplete template was added to a mixed copy")
        } catch TemplateIssue.fillFirst {}
        try await db.delete([item.id])
        _ = try await db.undoDelete()
        let restored = try await db.card(item.id)
        XCTAssertTrue(restored.isTemplate == true)
        let file = root.appendingPathComponent("Template.capyko")
        try await db.exportArchive(to: file)
        let target = try open("Restored")
        try await target.importArchive(from: file)
        let result = try await target.card(item.id)
        let payload = try await target.content(item.id)
        XCTAssertTrue(result.isTemplate == true)
        XCTAssertEqual(payload, clip)
    }
}

extension LibraryTests {
    func testImageTextLifetimeMatchesImageRevisionAndRemoval() async throws {
        let db = try open()
        try await db.save(ideas)
        let a = try png(dpi: 72)
        let b = try png(dpi: 72, red: 1)
        let image = try await db.add(.init(kind: .image, png: a), source: source, board: ideas.id)
        let inactive = try await db.nextImageText(since: nil)
        XCTAssertNil(inactive)
        try await db.configureImageText(enabled: true)
        let raw = try await db.nextImageText(since: nil)
        let first = try XCTUnwrap(raw)
        let plan = try await db.previewSizeLimit(500_000_000)
        try await db.saveImageText("Проверка макёта", for: first)
        try await db.confirmSizeLimit(plan)
        let q = ClipQuery(search: "макет")
        let hit = try await db.cards(q, offset: 0, limit: 10)
        XCTAssertEqual(hit.map(\.id), [image.id])
        try await db.edit(image.id, content: .init(kind: .image, png: b))
        let stale = try await db.saveImageText("stale", for: first)
        let cleared = try await db.count(q)
        XCTAssertFalse(stale)
        XCTAssertEqual(cleared, 0)
        let revised = try await db.nextImageText(since: nil)
        let next = try XCTUnwrap(revised)
        try await db.saveImageText("Новый макет", for: next)
        try await db.delete([image.id])
        let hidden = try await db.count(q)
        let onBoard = try await db.count(ClipQuery(board: ideas.id, search: "макет"))
        XCTAssertEqual(hidden, 0)
        XCTAssertEqual(onBoard, 1)
        try await db.delete([image.id], from: ideas.id)
        let late = try await db.saveImageText("stale", for: next)
        let status = try await db.imageTextProgress()
        XCTAssertFalse(late)
        XCTAssertEqual(status, ImageTextProgress())
        let another = try await db.add(.init(kind: .image, png: a), source: nil)
        let leakage = try await db.cards(q, offset: 0, limit: 3)
        XCTAssertNotEqual(another.id, image.id)
        XCTAssertTrue(leakage.isEmpty)
    }
}
