import AppKit
import XCTest
@testable import Capyko

final class CardFaceTests: XCTestCase {
    @MainActor func testAgeAndSwatch() {
        XCTAssertEqual(CardAge.label(seconds: -5), "0" + tr("с", "s"))
        XCTAssertEqual(CardAge.label(seconds: 59), "59" + tr("с", "s"))
        XCTAssertEqual(CardAge.label(seconds: 60), "1" + tr("м", "m"))
        XCTAssertEqual(CardAge.label(seconds: 3_600), "1" + tr("ч", "h"))
        XCTAssertEqual(CardAge.label(seconds: 86_400), "1" + tr("д", "d"))
        XCTAssertEqual(CardSwatch.hex(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)), "#FF8000")
        XCTAssertEqual(CardSwatch.hex(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 0.5)), "#00FF0080")
    }

    func testOnlyEligibleLinksAndSameHostArt() throws {
        let url = try XCTUnwrap(CardLinkPreview.allowedURL("https://example.org/news/latest#private"))
        XCTAssertNil(url.fragment)
        for link in ["http://example.org", "file:///tmp/t", "https://user:pass@example.org",
                     "https://example.org/?a=b", "https://127.0.0.1", "https://[::1]",
                     "https://my.local", "https://intranet", "https://localhost", "https://example.org:8080"] {
            XCTAssertNil(CardLinkPreview.allowedURL(link))
        }
        let info = CardLinkPreview.metadata("""
            <title> News &amp; updates </title>
            <meta content='../image.jpg' property="og:image">
            """, base: url)
        XCTAssertEqual(info.title, "News & updates")
        XCTAssertEqual(info.image?.absoluteString, "https://example.org/image.jpg")
        for image in ["//cdn.example.org/private", "http://example.org/image", "/image?secret=value"] {
            let html = "<meta property='og:image' content='\(image)'>"
            XCTAssertNil(CardLinkPreview.metadata(html, base: url).image)
        }
    }

    @MainActor func testDisabledPreviewSkipsPayload() async {
        let card = Card(kind: .link, excerpt: "https://example.org")
        let key = CardArtwork.Key(card: card, pixels: 320, fetchLinks: false)
        let result = await CardArtwork.resolve(key) {
            XCTFail("Disabled link previews must not request content")
            throw CancellationError()
        }
        XCTAssertNil(result)
    }

    @MainActor func testThumbnailCacheAndRevision() async throws {
        var card = Card(kind: .image, excerpt: "")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 320,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        var requests = 0
        func resolve(_ size: Int) async -> CardArtwork? {
            let key = CardArtwork.Key(card: card, pixels: size, fetchLinks: false)
            return await CardArtwork.resolve(key) {
                requests += 1
                return ClipContent(kind: .image, png: png)
            }
        }
        let first = await resolve(160)
        XCTAssertEqual(first?.image?.width, 160)
        XCTAssertEqual(first?.image?.height, 80)
        let background = try XCTUnwrap(first?.backdrop)
        XCTAssertEqual(background.width, 32)
        XCTAssertEqual(background.height, 32)
        XCTAssertEqual(background.bytesPerRow * background.height, 4096)
        let repeated = await resolve(160)
        XCTAssertTrue(first === repeated)
        XCTAssertTrue(repeated?.backdrop === background)
        XCTAssertEqual(requests, 1)
        card.revision += 1
        let updated = await resolve(160)
        XCTAssertFalse(updated === first)
        XCTAssertEqual(requests, 2)
        let retina = await resolve(320)
        XCTAssertEqual(retina?.image?.width, 320)
        let invalid = await CardArtwork.thumbnail(Data(), pixels: 160)
        XCTAssertNil(invalid)
    }
}
