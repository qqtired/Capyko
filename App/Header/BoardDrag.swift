import AppKit
import SwiftUI

// Freeze widths until release so a neighbor moving under the pointer can't change its own threshold.
struct BoardDrag: Equatable {
    static let gap: CGFloat = 12
    let id: UUID
    let original: [UUID]
    let widths: [UUID: CGFloat]
    var distance: CGFloat = 0

    var proposed: [UUID] {
        guard let start = original.firstIndex(of: id) else { return original }
        let step = distance < 0 ? -1 : 1
        var target = start
        var remaining = abs(distance)
        while original.indices.contains(target + step),
              let width = widths[original[target + step]], remaining >= (width + Self.gap) / 2 {
            remaining -= width + Self.gap
            target += step
        }
        var order = original
        order.insert(order.remove(at: start), at: target)
        return order
    }

    func offset(_ candidate: UUID) -> CGFloat {
        if candidate == id { return distance }
        guard let before = original.firstIndex(of: candidate),
              let after = proposed.firstIndex(of: candidate), let width = widths[id] else { return 0 }
        return CGFloat(after - before) * (width + Self.gap)
    }
}

struct BoardWidths: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]
    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, rhs in rhs })
    }
}

// NSPasteboard's in-process card type isn't an external file/URL representation.
struct BoardSurface: NSViewRepresentable {
    let activate: () -> Void
    let edit: () -> Void
    let protectID: UUID?
    let begin: () -> Void
    let move: (CGFloat) -> Void
    let finish: (Bool) -> Void
    let file: ([UUID]) -> Void
    @Binding var targeted: Bool

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.owner = self }

    final class Surface: NSView {
        var owner: BoardSurface?
        private static let cardType = NSPasteboard.PasteboardType("solutions.tired.clip.cards")
        private var origin: NSPoint?
        private var dragging = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([Self.cardType])
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
            origin = event.locationInWindow
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            let delta = event.locationInWindow.x - origin.x
            if !dragging, abs(delta) >= 4 {
                dragging = true
                owner?.begin()
            }
            if dragging { owner?.move(delta) }
        }

        override func mouseUp(with event: NSEvent) {
            guard let origin else { return }
            if dragging {
                owner?.finish(abs(origin.y - event.locationInWindow.y) < 48)
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                owner?.activate()
            }
            self.origin = nil
            dragging = false
        }

        override func rightMouseDown(with event: NSEvent) {
            origin = nil
            dragging = false
            let menu = NSMenu()
            menu.addItem(withTitle: tr("Изменить…", "Edit…"),
                         action: #selector(editBoard), keyEquivalent: "").target = self
            if owner?.protectID != nil {
                let item = menu.addItem(withTitle: tr("Защитить доску…", "Protect Board…"),
                                        action: #selector(protectBoard), keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
                item.target = self
            }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func editBoard() { owner?.edit() }

        @objc private func protectBoard() {
            guard let id = owner?.protectID else { return }
            NotificationCenter.default.post(name: Notification.Name("Capyko.protectBoard"), object: id)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard sender.draggingSource != nil, sender.draggingSourceOperationMask.contains(.copy),
                  sender.draggingPasteboard.types?.contains(Self.cardType) == true else { return [] }
            owner?.targeted = true
            return .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { owner?.targeted = false }
        override func draggingEnded(_ sender: (any NSDraggingInfo)?) { owner?.targeted = false }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { owner?.targeted = false }
            guard let owner, sender.draggingSource != nil,
                  let data = sender.draggingPasteboard.data(forType: Self.cardType),
                  let ids = try? JSONDecoder().decode([UUID].self, from: data), !ids.isEmpty else { return false }
            owner.file(ids)
            return true
        }
    }
}
