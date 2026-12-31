import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Capyko

@MainActor
final class PanelPositionTests: XCTestCase {
    func testIndependentDimensionsAndPinPersist() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "panel-\(UUID())"))
        defaults.set("unknown", forKey: "shelfPosition")
        let options = Options(store: defaults)
        XCTAssertEqual(options.shelfPosition, .bottom)
        XCTAssertFalse(options.shelfPinned)
        options.shelfHeight = 251
        options.shelfPosition = .right
        options.shelfPinned = true
        options.shelfExtent = 318
        let restored = Options(store: defaults)
        XCTAssertEqual(restored.shelfPosition, .right)
        XCTAssertTrue(restored.shelfPinned)
        XCTAssertEqual(restored.shelfExtent, 318)
        restored.shelfPosition = .left
        restored.shelfExtent = 0
        restored.shelfPosition = .bottom
        XCTAssertEqual(restored.shelfExtent, 251)
        XCTAssertEqual(restored.shelfWidth, 0)
    }

    func testEdgesOnOffsetScreensAndPreviewPlacement() {
        for visible in [CGRect(x: -1728, y: 80, width: 1728, height: 1000),
                        CGRect(x: 1480, y: -320, width: 1152, height: 692)] {
            for position in ShelfPosition.allCases {
                for extent: CGFloat in [0, 245, 330, 1000] {
                    let shelf = FloatingShelf.placement(visible: visible, height: extent,
                                                        reserved: position.isSide ? 820 : 330, position: position)
                    let settings = AppearanceLayout.frame(CGRect(x: 0, y: 0, width: 940, height: 718),
                                                          above: shelf, in: visible, position: position)
                    let preview = Session.previewFrame(panel: shelf, position: position, visible: visible,
                                                       anchor: CGPoint(x: 110, y: 140), big: true)
                    for frame in [settings, preview] {
                        XCTAssertTrue(visible.contains(frame))
                        XCTAssertFalse(frame.intersects(shelf))
                    }
                    XCTAssertTrue(visible.contains(shelf))
                    switch position {
                    case .left:
                        XCTAssertEqual(shelf.minX, visible.minX + 10)
                        XCTAssertEqual(preview.minX, shelf.maxX + 12)
                    case .right:
                        XCTAssertEqual(shelf.maxX, visible.maxX - 10)
                        XCTAssertEqual(preview.maxX, shelf.minX - 12)
                    case .bottom:
                        XCTAssertEqual(shelf.minY, visible.minY + 10)
                        XCTAssertEqual(preview.minY, shelf.maxY + 12)
                    }
                }
            }
        }
    }

    func testSidePanelResizesAndStaysAfterCopyAndOutsideClick() async throws {
        let session = try Session(demo: true)
        session.start(offline: true)
        defer { session.model.close(); session.stop() }
        session.options.reduceMotion = true
        let screen = try XCTUnwrap(NSScreen.main)
        let model = session.model
        for index in 0..<18 {
            try await session.library.add(.init(kind: .text, text: "Sample \(index)"), source: nil)
        }
        let panel = session.panel
        let view = try XCTUnwrap(panel.contentView)
        session.options.shelfPosition = .right
        session.options.shelfPinned = true
        panel.align(options: session.options, on: screen)
        await withCheckedContinuation { ready in model.open { ready.resume() } }
        let edge = panel.frame.maxX
        panel.setUserHeight(352, commit: true)
        XCTAssertEqual(session.options.shelfWidth, panel.frame.width)
        XCTAssertEqual(panel.frame.maxX, edge)
        XCTAssertEqual(session.options.shelfHeight, 0)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: UInt16(kVK_DownArrow)))
        for _ in 0..<6 {
            XCTAssertTrue(session.handle(event))
            try await Task.sleep(for: .milliseconds(30))
        }
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(model.primary?.id, model.cards[6].id)
        let anchor = try XCTUnwrap(model.primaryPosition)
        XCTAssertEqual(anchor.id, model.primary?.id)
        XCTAssertGreaterThan(anchor.center.y, 94)
        XCTAssertLessThan(anchor.center.y, panel.frame.height)
        if let path = ProcessInfo.processInfo.environment["CAPYKO_SNAPSHOTS"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let bytes = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try bytes.write(to: folder.appendingPathComponent("shelf-right.png"))
        }
        session.action(.copy(plain: false))
        await session.copyTask?.value
        XCTAssertTrue(model.isPresented)
        session.action(.paste)
        await session.copyTask?.value
        XCTAssertTrue(model.isPresented)
        session.action(.dropOutside)
        session.resigned()
        session.outsideMouseDown(at: CGPoint(x: panel.frame.minX - 100, y: panel.frame.midY))
        try await Task.sleep(for: .milliseconds(130))
        XCTAssertTrue(model.isPresented)
        session.options.shelfPosition = .left
        XCTAssertEqual(panel.frame.minX, screen.visibleFrame.minX + 10)
        session.options.shelfPinned = false
        session.outsideMouseDown(at: CGPoint(x: panel.frame.maxX + 100, y: panel.frame.midY))
        XCTAssertFalse(model.isPresented)
    }
}

extension PanelPositionTests {
    func testPinAndPositionChangesAcrossSettings() async throws {
        let session = try Session(demo: true)
        session.start(offline: true)
        defer { session.model.close(); session.stop() }
        session.options.reduceMotion = true
        session.options.shelfPinned = true
        let settings = UtilityWindow("Settings", content: EmptyView(), size: .init(width: 940, height: 718),
                                     options: session.options, resizable: true)
        session.settings = settings
        defer { settings.close() }
        let original = settings.frame
        session.model.open()
        session.settingsPage = .appearance
        for edge in [ShelfPosition.left, .right, .bottom] {
            session.options.shelfPosition = edge
            XCTAssertFalse(session.panel.hidesOnDeactivate)
            XCTAssertFalse(session.panel.frame.intersects(settings.frame))
            XCTAssertTrue(session.model.isPresented)
        }
        session.settingsPage = .general
        XCTAssertEqual(settings.frame, original)
        XCTAssertTrue(session.model.isPresented)
        let panel = session.panel
        let host = try XCTUnwrap(panel.contentView)
        panel.alphaValue = 0
        panel.orderFront(nil)
        defer { panel.orderOut(nil) }
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        let point = CGPoint(x: panel.frame.width - 176, y: panel.frame.height - 32)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            _ = session.handle(click)
            NSApp.sendEvent(click)
        }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(session.options.shelfPinned)
    }
}
