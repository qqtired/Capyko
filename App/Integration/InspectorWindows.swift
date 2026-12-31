import SwiftUI

/// The shelf remains the keyboard owner when the user clicks a private preview.
private final class ProtectedPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

extension Session {
    func closePreview() {
        previewTask?.cancel()
        previewTask = nil
        previewID = nil
        if let preview {
            panel.removeChildWindow(preview)
            preview.orderOut(nil)
            if preview is ProtectedPreviewPanel { preview.contentView = nil }
            else if model.isPresented && tool == nil { panel.makeKey() }
        }
        preview = nil
        if model.lesson == .browse { model.lesson = .search }
    }

    func refreshPreview() {
        guard previewPendingOrVisible else { return }
        if model.protection.active {
            guard preview is ProtectedPreviewPanel, let id = model.protection.selected else {
                closePreview()
                return
            }
            if id != previewID { showProtectedPreview() } else { positionPreview() }
            return
        }
        guard !(preview is ProtectedPreviewPanel), let card = model.primary else { closePreview(); return }
        if previewID != card.id { showPreview(card) }
        else { positionPreview() }
    }

    func showProtectedPreview() {
        let route = model.protection
        guard model.isPresented, !model.masked, route.opened, let id = route.selected,
              let card = route.cards.first(where: { $0.id == id }),
              let entry = route.entries.first(where: { $0.id == id }) else { closePreview(); return }
        previewTask?.cancel()
        previewTask = nil
        previewID = id
        presentPreview(card, content: entry.content, protected: true)
    }

    func showPreview(_ card: Card) {
        guard !model.protection.active else { return }
        previewTask?.cancel()
        previewID = card.id
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await library.content(card.id)
                try Task.checkCancellation()
                guard model.isPresented, !model.protection.active,
                      previewID == card.id, model.primary?.id == card.id else { return }
                presentPreview(card, content: content, protected: false)
            } catch {
                if !Task.isCancelled { closePreview(); model.report(error) }
            }
        }
    }

    private func presentPreview(_ card: Card, content: ClipContent, protected: Bool) {
        let id = card.id
        let child: NSPanel
        if let preview { child = preview }
        else {
            let style: NSWindow.StyleMask = [.titled, .fullSizeContentView]
            child = protected
                ? ProtectedPreviewPanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
                : NSPanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
            child.isReleasedWhenClosed = false
            child.isRestorable = false
            child.titleVisibility = .hidden
            child.titlebarAppearsTransparent = true
            child.hidesOnDeactivate = false
            child.level = .floating
            child.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        }
        child.apply(options)
        if protected { child.sharingType = .none }
        let view = ClipPreview(card: card, content: content, onEdit: { [weak self] in
            if !protected { self?.edit(card) }
        }, onCopy: { [weak self] in
            guard let self, self.previewID == id else { return }
            if protected { self.model.protection.copy(id) }
            else { self.action(.copy(plain: false)) }
        }, onClose: { [weak self] in
            self?.model.playback.takeControl()
            self?.closePreview()
        }, learning: model.lesson != nil, protected: protected)
        let host = NSHostingView(rootView: view.ignoresSafeArea().environment(\.locale, options.language.locale))
        host.sizingOptions = []
        child.contentView = host
        if preview == nil {
            preview = child
            panel.addChildWindow(child, ordered: .above)
        }
        positionPreview()
        if panel.isVisible { child.orderFront(nil) }
        if model.lesson == .space { model.lesson = .browse }
    }

    private func positionPreview() {
        guard let preview, let screen = panel.screen else { return }
        let available = screen.visibleFrame
        let protected = preview is ProtectedPreviewPanel
        let card = protected ? model.protection.cards.first { $0.id == previewID } : model.primary
        let big = card?.kind == .image
        let location = protected ? model.protection.anchor : model.primaryPosition
        let anchor = location.flatMap { $0.id == previewID ? $0.center : nil }
        if protected && anchor == nil && !preview.frame.isEmpty { return }
        let frame = Self.previewFrame(panel: panel.frame, position: options.shelfPosition, visible: available,
                                      anchor: anchor, big: big)
        guard preview.frame != frame else { return }
        if model.lesson != nil, preview.isVisible, !options.reduceMotion,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.26
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                preview.animator().setFrame(frame, display: true)
            }
        } else {
            preview.setFrame(frame, display: true)
        }
    }

    nonisolated static func previewFrame(panel: CGRect, position: ShelfPosition, visible: CGRect,
                                         anchor: CGPoint?, big: Bool) -> CGRect {
        let bounds = visible.insetBy(dx: 10, dy: 10)
        let width = min(big ? 900 : 650, bounds.width)
        let height = min(big ? 650 : 430, bounds.height)
        if position.isSide {
            let left = position == .left ? panel.maxX + 12 : bounds.minX
            let right = position == .right ? panel.minX - 12 : bounds.maxX
            let w = min(width, max(1, right - left))
            let y = panel.maxY - (anchor?.y ?? panel.height / 2) - height / 2
            return CGRect(x: position == .left ? left : right - w,
                          y: min(max(bounds.minY, y), bounds.maxY - height), width: w, height: height)
        }
        let x = panel.minX + (anchor?.x ?? panel.width / 2) - width / 2
        let h = min(height, max(320, bounds.maxY - panel.maxY - 12))
        return CGRect(x: min(max(bounds.minX, x), bounds.maxX - width),
                      y: min(panel.maxY + 12, bounds.maxY - h), width: width, height: h)
    }

    private func presentTool<V: View>(_ title: @autoclosure @escaping () -> String, size: CGSize, content: V) {
        guard tool == nil else { tool?.bringForward(); return }
        closePreview()
        let window = UtilityWindow(title(), content: LocalizedTool(options: options, content: content),
                                   size: size, options: options)
        window.localizedTitle = title
        tool = window
        if model.isPresented {
            window.level = .floating
            panel.addChildWindow(window, ordered: .above)
        }
        window.didClose = { [weak self, weak window] in
            guard let self else { return }
            if let window, window.parent != nil { self.panel.removeChildWindow(window) }
            self.templateDraft = nil
            self.tool = nil
            if !self.offline && self.model.isPresented { self.panel.makeKeyAndOrderFront(nil) }
        }
        if !offline { window.bringForward() }
    }

    func fillTemplate(_ content: ClipContent, card: Card, plain: Bool, paste: Bool, target: NSRunningApplication?) throws {
        guard tool == nil else { tool?.bringForward(); return }
        let draft = try TemplateDraft(content: content, title: card.title, plain: plain, paste: paste)
        templateDraft = draft
        draft.onCancel = { [weak self, weak draft] in
            guard let self, let draft, self.templateDraft === draft else { return }
            self.tool?.close()
        }
        draft.onSubmit = { [weak self, weak draft] value in
            guard let self, let draft, self.templateDraft === draft else { throw CancellationError() }
            // Never record a filled reply as history, even in a second running profile.
            let count = try self.transfer.write([value], plain: plain, transient: true)
            self.tool?.close()
            self.promote(card.id)
            self.completeCopy(count: count, paste: paste, target: target)
        }
        let height = 338 + min(191, CGFloat(draft.template.fields.count) * 69)
        presentTool(tr("Шаблон", "Template"), size: CGSize(width: 536, height: height), content: TemplateEntry(draft: draft))
    }

    func edit(_ card: Card?) {
        let board = model.isPresented ? model.query.board : nil
        Task { [weak self] in
            guard let self else { return }
            do {
                var value: ClipContent?
                if let card { value = try await library.content(card.id) }
                guard tool == nil else { tool?.bringForward(); return }
                weak var owner: UtilityWindow?
                let editor = ClipEditor(content: value, onSave: { [weak self] content in
                    guard let self, let owner, self.tool === owner else { throw CancellationError() }
                    try await self.save(content, replacing: card, board: board)
                    if self.tool === owner { owner.close() }
                }, onCancel: { owner?.close() })
                presentTool(card == nil ? tr("Новая карточка", "New card") : tr("Редактирование", "Edit card"),
                            size: CGSize(width: 640, height: 520), content: editor)
                owner = tool
            } catch { model.report(error) }
        }
    }

    func combine(_ cards: [Card]) {
        guard cards.count >= 2, cards.allSatisfy({ ![.image, .files].contains($0.kind) }) else {
            notice(tr("Выберите несколько текстовых карточек", "Select at least two text cards"))
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let clips = try await library.resolve(cards.map(\.id))
                let view = CombineClipsView(contents: clips, onCopy: { [weak self] text in
                    guard let self else { throw CancellationError() }
                    let count = try self.transfer.write([ClipContent(kind: .text, text: text)], plain: true)
                    self.tool?.close()
                    self.completeCopy(count: count, paste: false, target: nil)
                }, onCancel: { [weak self] in self?.tool?.close() })
                presentTool(tr("Работа с текстом", "Text tools"), size: .init(width: 700, height: 542), content: view)
            } catch { model.report(error) }
        }
    }
}

// Changing language must not recreate the editor or clear a draft.
private struct LocalizedTool<Content: View>: View {
    @ObservedObject var options: Options
    let content: Content

    var body: some View {
        content.environment(\.locale, options.language.locale)
    }
}

extension Session {
    func scanCode(_ card: Card) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let png = try await library.content(card.id).png else { throw LibraryError.invalidClip }
                let codes = try await Task.detached(priority: .userInitiated) { try QRText.read(png) }.value
                guard model.isPresented, model.primary?.id == card.id, tool == nil else { return }
                guard !codes.isEmpty else {
                    notice(tr("На изображении не найден QR-код", "No QR code found in this image"))
                    return
                }
                let result = QRResult(codes: codes, copy: { [weak self] text in
                    guard let self else { throw CancellationError() }
                    let count = try self.transfer.write([ClipContent(kind: .text, text: text)], plain: true)
                    self.tool?.close()
                    self.completeCopy(count: count, paste: false, target: nil)
                }, cancel: { [weak self] in self?.tool?.close() })
                presentTool(tr("QR-код", "QR code"), size: .init(width: 560, height: 350), content: result)
            } catch { model.report(error) }
        }
    }
}
