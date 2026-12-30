import AppKit
import CoreImage.CIFilterBuiltins
import XCTest
@testable import Capyko

final class ConversionTests: XCTestCase {
    func testQRIsTextEvenIfItLooksLikeAURL() throws {
        let message = "https://example.org/hello?q=2026"
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(message.utf8)
        let image = try XCTUnwrap(generator.outputImage).transformed(by: .init(scaleX: 10, y: 10))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let white = CIImage(color: .white).cropped(to: image.extent.insetBy(dx: -32, dy: -32))
        let data = try XCTUnwrap(context.pngRepresentation(of: image.composited(over: white), format: .RGBA8, colorSpace: color))
        XCTAssertEqual(try QRText.read(data), [message])
        let blank = try XCTUnwrap(context.pngRepresentation(of: white, format: .RGBA8, colorSpace: color))
        XCTAssertTrue(try QRText.read(blank).isEmpty)
        XCTAssertThrowsError(try QRText.read(Data("not PNG".utf8)))
    }

    func testColorValues() throws {
        let pink = try XCTUnwrap(ColorValues("#f0f"))
        XCTAssertEqual(pink.hex, "#FF00FF")
        XCTAssertEqual(pink.rgb, "rgb(255 0 255)")
        XCTAssertEqual(pink.hsl, "hsl(300 100% 50%)")
        XCTAssertEqual(ColorValues("#fff")?.hsl, "hsl(0 0% 100%)")
        XCTAssertEqual(ColorValues("#000")?.hsl, "hsl(0 0% 0%)")
        XCTAssertEqual(ColorValues("rgba(0, 255, 0, 0.5)")?.rgb, "rgb(0 255 0 / 0.5)")
        XCTAssertNil(ColorValues("orange juice"))
    }
}

extension ConversionTests {
    @MainActor func testQuickRecognitionOfLatinNumbers() throws {
        let image = NSImage(size: .init(width: 800, height: 160), flipped: false) { box in
            NSColor.white.setFill()
            box.fill()
            NSAttributedString(string: "Order 28574", attributes: [
                .font: NSFont.systemFont(ofSize: 76, weight: .medium), .foregroundColor: NSColor.black
            ]).draw(at: .init(x: 84, y: 34))
            return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let text = try QuickText.read(cg)
        XCTAssertTrue(text.contains("28574") && text.lowercased().contains("order"), text)
    }
}
