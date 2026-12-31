import AppKit
import Carbon.HIToolbox

extension Session {
    func action(_ action: ShelfAction) {
        switch action {
        case .removeExamples: break
        case .activate(let plain): copy(model.selected, plain: plain, paste: options.directPaste)
        case .qr: if let card = model.primary { scanCode(card) }
        case .converted(let text):
            do {
                let count = try transfer.write([ClipContent(kind: .text, text: text)], plain: true)
                completeCopy(count: count, paste: false, target: nil)
            } catch { model.report(error) }
        case .copy(let plain): copy(model.selected, plain: plain, paste: false)
        case .paste: copy(model.selected, plain: false, paste: true)
        case .preview:
            if previewPendingOrVisible { closePreview() }
            else if let card = model.primary { showPreview(card) }
        case .edit: if let card = model.primary { edit(card) }
        case .create: edit(nil)
        case .open: if let card = model.primary { open(card) }
        case .compose: combine(model.selected)
        case .queue:
            guard !demo else { return }
            queue.add(model.selected)
        case .settings: showSettings()
        case .rotate(let turns): if let card = model.primary { rotate(card, turns: turns) }
        case .close: hideShelf()
        case .dropOutside: if !options.shelfPinned { hideShelf(restore: false) }
        }
    }

    private func targetApp() -> NSRunningApplication? {
        if model.isPresented { return destination }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        return app
    }

    func pasteLatest() {
        let target = targetApp()
        let before = transfer.changeCount
        Task {
            do {
                await flushCapture()
                guard let card = try await library.latest(limit: 1).first else {
                    notice(tr("История пока пуста", "No items yet"))
                    return
                }
                guard transfer.changeCount == before else { throw TransferFailure.changed }
                copy([card], plain: false, paste: true, to: target)
            } catch { model.report(error) }
        }
    }

    func pasteClipboardText() {
        guard !demo, let value = ClipTransfer.plainText(from: .general) else {
            notice(tr("В буфере нет доступного текста", "No available text on the clipboard"))
            return
        }
        do {
            let count = try transfer.write([ClipContent(kind: .text, text: value)], plain: true)
            completeCopy(count: count, paste: true, target: targetApp())
        } catch { model.report(error) }
    }

    func copy(_ cards: [Card], plain: Bool, paste: Bool, to target: NSRunningApplication? = nil) {
        guard !cards.isEmpty else { NSSound.beep(); return }
        let destination = target ?? targetApp()
        let items = plain ? cards.filter { $0.kind != .files && $0.kind != .image } : cards
        guard !items.isEmpty else {
            notice(tr("Выберите карточку с текстом", "Select a card containing text"))
            return
        }
        copyTask?.cancel()
        pendingPaste?.cancel()
        let before = transfer.changeCount
        copyTask = Task {
            do {
                let contents = try await library.resolve(items.map(\.id), allowTemplate: true)
                try Task.checkCancellation()
                if let first = contents.first, first.isTemplate == true {
                    try fillTemplate(first, card: items[0], plain: plain, paste: paste, target: destination)
                    return
                }
                let count = try transfer.write(contents, plain: plain, expecting: before)
                if cards.count == 1 { promote(cards[0].id) }
                completeCopy(count: count, paste: paste, target: destination)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                guard !Task.isCancelled else { return }
                notice(tr("Файл недоступен. Выберите его карточку и укажите путь через ⌘E.",
                          "File unavailable. Select its card and use ⌘E to locate it."))
            } catch { model.report(error) }
        }
    }

    func promote(_ id: UUID) {
        let reorder = options.promote
        Task {
            do {
                try await library.touch(id, promote: reorder)
                contentChanged()
                if model.isPresented { model.update() }
            } catch { model.report(error) }
        }
    }

    func completeCopy(count: Int, paste: Bool, target: NSRunningApplication?) {
        if options.shelfPinned && model.isPresented {
            closePreview()
            if !demo, paste || !options.keepOpen, let target = target ?? destination, !target.isTerminated,
               NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
                NSApp.yieldActivation(to: target)
                target.activate()
            }
        } else if !options.keepOpen || paste { hideShelf(immediate: paste) }
        else { closePreview() }
        guard !demo else { notice(tr("Скопировано в тестовый буфер", "Copied to the demo clipboard")); return }
        guard paste else {
            if options.keepOpen || options.shelfPinned { notice(tr("Скопировано", "Copied")) }
            return
        }
        pendingPaste?.cancel()
        guard let target, !target.isTerminated, AXIsProcessTrusted() else {
            notice(tr("Скопировано. Нажмите ⌘V. Автовставка доступна в настройках.",
                      "Copied. Press ⌘V. Enable direct paste in Settings."))
            return
        }
        pendingPaste = Task {
            for _ in 0..<12 {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard NSPasteboard.general.changeCount == count else {
                    notice(tr("Буфер изменился. Вставка отменена.", "Clipboard changed. Paste canceled."))
                    return
                }
                let active = NSWorkspace.shared.frontmostApplication?.processIdentifier
                guard active == getpid() || active == target.processIdentifier else { break }
                if active == target.processIdentifier && !target.isTerminated &&
                    DirectKey.send(kVK_ANSI_V, to: target.processIdentifier, written: count) { return }
            }
            notice(tr("Скопировано. Проверьте окно и нажмите ⌘V.", "Copied. Check the destination and press ⌘V."))
        }
    }

    private func open(_ card: Card) {
        Task {
            do {
                let clip = try await library.content(card.id)
                let url: URL?
                switch clip.kind {
                case .link: url = ClipClassifier.link(clip.text)
                case .files: url = clip.paths.first(where: FileManager.default.fileExists(atPath:)).map(URL.init(fileURLWithPath:))
                default: return
                }
                guard let url else { throw CocoaError(.fileNoSuchFile) }
                guard NSWorkspace.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
                if !options.shelfPinned { hideShelf(restore: false) }
            } catch { model.report(error) }
        }
    }

    private func rotate(_ card: Card, turns: Int) {
        Task {
            do {
                guard let png = try await library.content(card.id).png else { throw LibraryError.invalidClip }
                let rotated = try await Task.detached(priority: .userInitiated) {
                    try InspectorBitmap.rotate(png, clockwise: turns)
                }.value
                try await save(ClipContent(kind: .image, png: rotated), replacing: card, board: nil)
            } catch { model.report(error) }
        }
    }

    func save(_ value: ClipContent, replacing card: Card?, board: UUID?) async throws {
        let id: UUID
        if let card {
            try await library.edit(card.id, content: value)
            id = card.id
            if let updated = try? await library.card(id) { queue.updated(updated) }
        } else {
            let source = ClipSource(name: Product.name, bundleID: Bundle.main.bundleIdentifier)
            id = try await library.add(value, source: source, board: board).id
            model.header.reset()
        }
        contentChanged()
        model.update(focus: id)
        if previewID == id { previewID = nil }
    }
}
