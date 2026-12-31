import SwiftUI

/// Keeping the AppKit drag source under the SwiftUI face leaves its inline editor
/// and hover buttons in the native responder chain.
struct CardInput: NSViewRepresentable {
    let model: ShelfModel
    let card: Card
    let singleClick: Bool
    var protected = false

    func makeNSView(context: Context) -> Surface { Surface(self) }
    func updateNSView(_ view: Surface, context: Context) {
        view.input = self
    }

    final class Surface: NSView, NSDraggingSource {
        var input: CardInput
        private var down: NSEvent?
        private var loading: Task<Void, Never>?
        private var dragging = false
        private var pressed = false

        init(_ input: CardInput) {
            self.input = input
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
            loading?.cancel()
            dragging = false
            pressed = false
            down = event
            if input.protected { input.model.protection.select(input.card.id) }
        }

        override func mouseUp(with event: NSEvent) {
            loading?.cancel()
            guard let first = down, !dragging, !pressed else { return }
            down = nil
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if input.protected {
                if first.clickCount == (input.singleClick ? 1 : 2) {
                    input.model.protection.copy(input.card.id)
                }
                return
            }
            input.model.click(input.card, modifiers: first.modifierFlags, count: first.clickCount,
                              singleClick: input.singleClick)
        }

        override func pressureChange(with event: NSEvent) {
            guard event.stage == 2, !pressed, !dragging, down != nil else { return }
            pressed = true
            if input.protected { input.model.protection.togglePreview(); return }
            input.model.focus(input.card)
            input.model.perform?(input.model.lesson == nil && [.text, .code, .link].contains(input.card.kind) ? .edit : .preview)
        }

        override func rightMouseDown(with event: NSEvent) {
            down = nil
            if input.protected {
                let route = input.model.protection
                route.select(input.card.id)
                if let menu = route.menu(for: input.card.id) {
                    NSMenu.popUpContextMenu(menu, with: event, for: self)
                }
                return
            }
            input.model.focus(input.card)
            NSMenu.popUpContextMenu(input.model.menu(for: input.card), with: event, for: self)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down, !dragging, !pressed, input.model.lesson == nil else { return }
            let dx = event.locationInWindow.x - down.locationInWindow.x
            let dy = event.locationInWindow.y - down.locationInWindow.y
            guard hypot(dx, dy) >= 4 else { return }
            if input.protected { self.down = nil; return }
            dragging = true
            let model = input.model
            model.focus(input.card)
            let ids = model.selected.map(\.id)
            let grabbed = input.card.id
            loading = Task { [weak self] in
                do {
                    let payloads = try await model.library.resolve(ids)
                    try Task.checkCancellation()
                    guard let self, self.window != nil, self.input.card.id == grabbed,
                          NSEvent.pressedMouseButtons & 1 != 0 else { return }
                    let values = try ClipTransfer.items(payloads, plain: false)
                    guard let first = values.first else { return }
                    first.setData(try JSONEncoder().encode(ids), forType: .init("solutions.tired.clip.cards"))
                    let image = captureFace(count: ids.count)
                    let items = values.enumerated().map { i, item in
                        let drag = NSDraggingItem(pasteboardWriter: item)
                        let frame = self.bounds.offsetBy(dx: dx, dy: dy)
                        drag.setDraggingFrame(frame, contents: i == 0 ? image : NSImage(size: self.bounds.size))
                        return drag
                    }
                    beginDraggingSession(with: items, event: event, source: self).animatesToStartingPositionsOnCancelOrFail = true
                } catch { model.report(error) }
            }
        }

        private func captureFace(count: Int) -> NSImage {
            let root = window?.contentView
            let rect = convert(bounds, to: root)
            let representation = root?.bitmapImageRepForCachingDisplay(in: rect)
            if let representation { root?.cacheDisplay(in: rect, to: representation) }
            let size = bounds.size
            return NSImage(size: size, flipped: false) { box in
                NSBezierPath(roundedRect: box, xRadius: 18, yRadius: 18).addClip()
                NSColor.controlBackgroundColor.setFill()
                box.fill()
                representation?.draw(in: box)
                if count > 1 {
                    let badge = NSRect(x: box.maxX - 44, y: 10, width: 34, height: 24)
                    NSColor.controlAccentColor.setFill()
                    NSBezierPath(roundedRect: badge, xRadius: 12, yRadius: 12).fill()
                    let label = NSAttributedString(string: String(count), attributes: [
                        .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.white
                    ])
                    label.draw(at: CGPoint(x: badge.midX - label.size().width / 2, y: badge.midY - 8))
                }
                return true
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragging = false
            down = nil
            if !operation.isEmpty, !NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(screenPoint) }) {
                input.model.perform?(.dropOutside)
            }
        }
    }
}

extension ClipLibrary {
    /// Avoid partial file batches and avoid allowing a selection of large images
    /// to grow without bound while assembling native pasteboard representations.
    func resolve(_ ids: [UUID], allowTemplate: Bool = false) throws -> [ClipContent] {
        var result: [ClipContent] = []
        var bytes = 0
        for id in ids {
            try Task.checkCancellation()
            bytes += try card(id).byteCount
            guard bytes <= 384 * 1024 * 1024 else { throw LibraryError.tooLarge }
            let value = try content(id)
            if value.isTemplate == true && (!allowTemplate || ids.count != 1) { throw TemplateIssue.fillFirst }
            if value.kind == .files, value.paths.contains(where: { !FileManager.default.fileExists(atPath: $0) }) {
                throw CocoaError(.fileNoSuchFile)
            }
            result.append(value)
        }
        return result
    }
}
