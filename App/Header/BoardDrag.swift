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
    let boardName: String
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
        private var confirmation: NSPopover?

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
            guard let owner, let id = owner.protectID else { return }
            // Let AppKit finish dismissing the contextual menu first.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.owner?.protectID == id, window?.isVisible == true else { return }
                confirmation?.close()
                let popup = NSPopover()
                popup.behavior = .transient
                let prompt = ProtectBoardPrompt(name: owner.boardName, cancel: { [weak popup] in
                    popup?.performClose(nil)
                }, protect: { [weak self, weak popup] in
                    guard let self, self.owner?.protectID == id, popup?.isShown == true else { return }
                    popup?.close()
                    NotificationCenter.default.post(name: Notification.Name("Capyko.protectBoard"), object: id)
                })
                let controller = NSHostingController(rootView: prompt)
                popup.contentViewController = controller
                popup.contentSize = controller.view.fittingSize
                confirmation = popup
                popup.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
            }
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

/// A real popover so the confirmation sits outside the shelf, attached to
/// the exact tab the owner clicked. Dismissal never starts authentication.
struct ProtectBoardPrompt: View {
    let name: String
    let cancel: () -> Void
    let protect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "touchid").font(.title2).foregroundStyle(.orange)
                Text(tr("Защитить «\(name)»?", "Protect “\(name)”?"))
                    .font(.headline).lineLimit(2)
            }
            Text(tr("Touch ID или пароль Mac откроет доску на 5 минут. Потом понадобится новый вход.",
                    "Touch ID or your Mac password unlocks this board for 5 minutes. Then sign in again."))
            Text(tr("Название останется видно. Карточки исчезнут из истории и других обычных досок.",
                    "The name stays visible. Cards leave history and other regular boards."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(tr("Защитить", "Protect"), action: protect)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("vault.confirm")
            }.padding(.top, 3)
        }
        .frame(width: 286, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(17)
    }
}
