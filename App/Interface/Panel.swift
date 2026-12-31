import SwiftUI

extension NSScreen {
    static var atPointer: NSScreen? {
        screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main
    }
}

extension NSWindow {
    func apply(_ options: Options) {
        appearance = options.appearance.dark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
        sharingType = options.hideDuringScreenSharing ? .none : .readOnly
    }
}

struct ShelfMetrics {
    static let minimum: CGFloat = 202
    static let maximum: CGFloat = 510
    let height: CGFloat

    var sideWidth: CGFloat? = nil
    var vertical: Bool { sideWidth != nil }

    var header: CGFloat { vertical ? 94 : min(74, max(52, 64 + (height - 266) * (height < 266 ? 0.185 : 0.045))) }
    var side: CGFloat {
        if let sideWidth { return max(88, min(sideWidth - 44, height - header - 36)) }
        return max(88, 164 + (height - 266) * (height < 266 ? 0.75 : 8.0 / 9.0))
    }
    var gap: CGFloat { vertical ? 10 : min(40, max(15, 22 + (side - 164) * 0.25)) }
    // Keep the divider clear of the six-point selection outlines on both cards.
    var favoritesGap: CGFloat { vertical ? 28 : max(36, gap + 12) }
    var edge: CGFloat { min(44, max(14, 14 + (side - 164) * 0.68)) }
    var top: CGFloat { min(10, max(1, (height - header - side - 32) / 2)) }
}

// Measure in screen points so the outer edge stays anchored throughout a drag.
struct ShelfResizeEdge: NSViewRepresentable {
    let position: ShelfPosition

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.position = position
        view.toolTip = tr("Потяните, чтобы изменить размер. Двойной щелчок вернёт исходный размер.",
                          "Drag to resize. Double-click to restore the default size.")
    }

    final class Handle: NSView {
        var position: ShelfPosition = .bottom {
            didSet {
                guard oldValue != position else { return }
                drag = nil
                window?.invalidateCursorRects(for: self)
                needsDisplay = true
            }
        }
        private var drag: (extent: CGFloat, coordinate: CGFloat)?
        private var tracking: NSTrackingArea?
        private var hovered = false { didSet { needsDisplay = true } }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: position.isSide ? .resizeLeftRight : .resizeUpDown) }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                      owner: self, userInfo: nil)
            tracking = area
            addTrackingArea(area)
        }

        override func mouseEntered(with event: NSEvent) { hovered = true }
        override func mouseExited(with event: NSEvent) { hovered = false }

        override func draw(_ dirtyRect: NSRect) {
            let active = drag != nil || hovered
            let width: CGFloat = active ? 54 : 38
            let rect = position.isSide
                ? NSRect(x: bounds.midX - 1.5, y: bounds.midY - width / 2, width: 3, height: width)
                : NSRect(x: bounds.midX - width / 2, y: 4, width: width, height: 3)
            NSColor.labelColor.withAlphaComponent(active ? 0.62 : 0.19).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }

        override func mouseDown(with event: NSEvent) {
            guard let panel = window as? FloatingShelf else { return }
            if event.clickCount == 2 {
                drag = nil
                panel.setUserHeight(0, commit: true)
                return
            }
            drag = (panel.extent, position.resizeCoordinate(panel.convertPoint(toScreen: event.locationInWindow)))
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) { resize(event, commit: false) }
        override func mouseUp(with event: NSEvent) {
            resize(event, commit: true)
            drag = nil
            needsDisplay = true
        }

        private func resize(_ event: NSEvent, commit: Bool) {
            guard let panel = window as? FloatingShelf, let drag else { return }
            let delta = position.resizeCoordinate(panel.convertPoint(toScreen: event.locationInWindow)) - drag.coordinate
            guard abs(delta) >= 1 || panel.extent != drag.extent else { return }
            panel.setUserHeight((drag.extent + delta).rounded(), commit: commit)
        }
    }
}

@MainActor
final class FloatingShelf: NSPanel {
    private var generation = 0
    var previewOnly = false
    private let options: Options
    weak var companion: NSWindow?
    var onUserHeight: ((CGFloat, Bool) -> Void)?
    override var canBecomeKey: Bool { !previewOnly }
    override var canBecomeMain: Bool { false }

    init(model: ShelfModel, options: Options) {
        self.options = options
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 302),
                   styleMask: [.borderless], backing: .buffered, defer: false)
        title = Product.name
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        level = .floating
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        let host = NSHostingView(rootView: ShelfView(model: model, options: options))
        host.sizingOptions = []
        contentView = host
        apply(options)
    }

    nonisolated static func placement(visible: CGRect, height: CGFloat = 0,
                                       reserved: CGFloat = 0, position: ShelfPosition = .bottom) -> CGRect {
        if position.isSide {
            let desired = height > 0 && height.isFinite ? height : 300
            let upper = min(420, max(280, visible.width - max(380, reserved + 22)))
            let width = min(max(1, visible.width - 20), min(upper, max(280, desired)))
            return CGRect(x: position == .left ? visible.minX + 10 : visible.maxX - width - 10,
                          y: visible.minY + 10, width: width, height: max(1, visible.height - 20))
        }
        let desired = height > 0 && height.isFinite ? height : 302
        let upper = min(ShelfMetrics.maximum, max(ShelfMetrics.minimum, visible.height - max(355, reserved + 30)))
        let actual = min(max(1, visible.height - 20), min(upper, max(ShelfMetrics.minimum, desired)))
        return CGRect(x: visible.minX + 10, y: visible.minY + 10,
                      width: max(1, visible.width - 20), height: actual)
    }

    var extent: CGFloat { options.shelfPosition.isSide ? frame.width : frame.height }

    private var reservedExtent: CGFloat {
        guard let companion else { return 0 }
        if options.shelfPosition.isSide { return companion.minSize.width }
        return companion.styleMask.contains(.resizable) ? 330 : companion.frame.height
    }

    func align(options: Options, on screen: NSScreen) {
        let target = Self.placement(visible: screen.visibleFrame, height: options.shelfExtent,
                                    reserved: reservedExtent, position: options.shelfPosition)
        if frame != target { setFrame(target, display: isVisible) }
    }

    func setUserHeight(_ value: CGFloat, commit: Bool) {
        guard let screen else { return }
        let next = Self.placement(visible: screen.visibleFrame, height: value,
                                  reserved: reservedExtent, position: options.shelfPosition)
        if frame != next { setFrame(next, display: true) }
        onUserHeight?(value == 0 ? 0 : extent, commit)
    }

    func present(options: Options, alongside settings: NSWindow? = nil, walkthrough: Bool = false) {
        guard let screen = settings?.screen ?? NSScreen.atPointer else { return }
        generation &+= 1
        companion = settings
        align(options: options, on: screen)
        apply(options)
        let end = frame
        let motion = !options.reduceMotion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if motion {
            let distance = walkthrough ? extent + 24 : 24
            setFrameOrigin(options.shelfPosition.shifted(end, outward: distance))
            alphaValue = walkthrough ? 0.75 : 0
        } else { alphaValue = 1 }
        if settings != nil {
            orderFront(nil)
        } else {
            NSApp.activate()
            makeKeyAndOrderFront(nil)
            makeFirstResponder(nil)
        }
        guard motion else { return }
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = walkthrough ? 0.56 : 0.22
            animation.timingFunction = walkthrough
                ? CAMediaTimingFunction(controlPoints: 0.18, 0.88, 0.24, 1)
                : CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(end, display: true)
            animator().alphaValue = 1
        }
    }

    func dismiss(animated: Bool) {
        generation &+= 1
        let now = generation
        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = 0.14
            animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().setFrameOrigin(options.shelfPosition.shifted(frame, outward: 21))
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == now else { return }
                self.orderOut(nil)
            }
        }
    }

    func horizontalWheel(_ event: NSEvent) -> Bool {
        guard !options.shelfPosition.isSide, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
              event.locationInWindow.y < frame.height - ShelfMetrics(height: frame.height).header, let view = contentView else { return false }
        func find(_ current: NSView) -> NSScrollView? {
            if let area = current as? NSScrollView, area.documentView?.frame.width ?? 0 > area.bounds.width,
               area.frame.height > 90 { return area }
            for sub in current.subviews {
                if let area = find(sub) { return area }
            }
            return nil
        }
        guard let area = find(view), let document = area.documentView else { return false }
        var origin = area.contentView.bounds.origin
        let amount = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24)
        origin.x = min(max(0, origin.x - amount), max(0, document.frame.width - area.contentView.bounds.width))
        area.contentView.scroll(to: origin)
        area.reflectScrolledClipView(area.contentView)
        return true
    }
}

@MainActor
final class Notice {
    private var panel: NSPanel?
    private var hide: Task<Void, Never>?

    func show(_ message: String, above shelf: NSPanel? = nil) {
        guard let screen = shelf?.screen ?? NSScreen.atPointer else { return }
        hide?.cancel()
        panel?.orderOut(nil)
        let view = NSHostingView(rootView: Text(verbatim: message).font(.system(size: 13, weight: .medium))
            .multilineTextAlignment(.center).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20).padding(.vertical, 11).frame(maxWidth: 520)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)))
        let bounds = screen.visibleFrame
        let width = min(bounds.width - 24, max(126, view.fittingSize.width))
        let height = max(38, view.fittingSize.height)
        let y = (shelf?.frame.maxY ?? (bounds.minY + 35)) + 16
        let frame = NSRect(x: bounds.midX - width / 2, y: y + height < bounds.maxY ? y : bounds.minY + 51,
                           width: width, height: height)
        let note = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        note.contentView = view
        note.isOpaque = false
        note.backgroundColor = .clear
        note.hasShadow = true
        note.hidesOnDeactivate = false
        note.sharingType = .none
        note.ignoresMouseEvents = true
        note.level = .statusBar
        note.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        note.orderFrontRegardless()
        panel = note
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(message.count > 45 ? 4 : 2))
            if !Task.isCancelled { self?.panel?.orderOut(nil); self?.panel = nil }
        }
    }
}

@MainActor
final class UtilityWindow: NSWindow, NSWindowDelegate {
    var didClose: (() -> Void)?
    var screenChanged: (() -> Void)?
    var localizedTitle: (() -> String)?

    init<V: View>(_ title: String, content: V, size: CGSize, options: Options, resizable: Bool = false) {
        var style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        super.init(contentRect: .init(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        self.title = title
        isReleasedWhenClosed = false
        isRestorable = false
        delegate = self
        let host = NSHostingView(rootView: content.padding(.top, 6))
        host.sizingOptions = []
        contentView = host
        setContentSize(size)
        if resizable { minSize = .init(width: 820, height: 630) }
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        apply(options)
        center()
    }

    func windowWillClose(_ notification: Notification) { didClose?() }
    func windowDidChangeScreen(_ notification: Notification) { screenChanged?() }
    func bringForward() { NSApp.activate(); makeKeyAndOrderFront(nil) }
}
