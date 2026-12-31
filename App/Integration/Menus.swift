import SwiftUI

extension Session: NSMenuDelegate {
    func installMainMenu() {
        let main = NSMenu()
        let app = NSMenu(title: Product.name)
        let settings = ActionItem(tr("Настройки…", "Settings…")) { [weak self] in self?.showSettings() }
        settings.keyEquivalent = ","
        app.addItem(settings)
        app.addItem(languageMenuItem())
        app.addItem(.separator())
        app.addItem(withTitle: tr("Завершить Capyko", "Quit Capyko"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: Product.name, action: nil, keyEquivalent: "").submenu = app
        let edit = NSMenu(title: tr("Правка", "Edit"))
        edit.addItem(withTitle: tr("Отменить", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: tr("Повторить", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: tr("Вырезать", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("Копировать", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("Вставить", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("Выбрать всё", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        let window = NSMenu(title: tr("Окно", "Window"))
        window.addItem(withTitle: tr("Закрыть", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: window.title, action: nil, keyEquivalent: "").submenu = window
        NSApp.mainMenu = main
    }

    private func languageMenuItem() -> NSMenuItem {
        let title = tr("Язык / Language", "Language")
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.identifier = .init("capyko.language")
        parent.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        let languages = NSMenu(title: title)
        for language in AppLanguage.allCases {
            let item = ActionItem(language.title) { [weak self] in
                guard let self, self.options.language != language else { return }
                self.options.language = language
            }
            item.identifier = .init("capyko.language.\(language.rawValue)")
            item.state = options.language == language ? .on : .off
            languages.addItem(item)
        }
        parent.submenu = languages
        return parent
    }

    func statusChanged() {
        guard !demo else { return }
        if options.hideIcon && shortcuts.isActive(.shelf) {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            statusMenu = nil
            return
        }
        if statusItem == nil {
            let menu = NSMenu()
            menu.delegate = self
            let entry = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            entry.menu = menu
            statusItem = entry
            statusMenu = menu
        }
        let button = statusItem?.button
        let symbol = options.paused ? "pause.circle" : queue.active ? "list.number" : "rectangle.on.rectangle"
        button?.image = options.paused || queue.active
            ? NSImage(systemSymbolName: symbol, accessibilityDescription: Product.name) : Product.menuMark
        button?.image?.isTemplate = true
        button?.toolTip = options.paused ? tr("Capyko · На паузе", "Capyko · Paused") : Product.name
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ icon: String, _ key: HotAction? = nil, _ action: @escaping (Session) -> Void) {
            let item = ActionItem(title, symbol: icon) { [weak self] in
                if let self { action(self) }
            }
            if let key, shortcuts.isActive(key) {
                let name = NSMutableAttributedString(string: title)
                name.append(NSAttributedString(string: "      " + shortcuts.label(key),
                                               attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
                item.attributedTitle = name
            }
            menu.addItem(item)
        }
        if !options.wasWelcomed {
            add(tr("Настроить Capyko…", "Set up Capyko…"), "gearshape") { $0.showWelcome() }
        } else {
            add(tr("Открыть панель", "Open panel"), "rectangle.bottomthird.inset.filled", .shelf) { $0.hotkey(.shelf) }
            add(tr("Сниппеты…", "Snippets…"), "text.bubble") { $0.showSnippets() }
            add(tr("Защищённые доски…", "Protected Boards…"), "lock.shield") { $0.showProtectedBoards() }
            add(tr("Новая карточка…", "New card…"), "square.and.pencil") { $0.edit(nil) }
            add(queue.active ? tr("Закрыть очередь", "Close paste queue") : tr("Очередь вставки", "Paste queue"),
                "list.number", .stack) { $0.queue.toggle() }
            if !latest.isEmpty {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: tr("Недавние", "Recent")))
                for card in latest {
                    let text = card.title ?? String(card.excerpt.prefix(56)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    let title = text.isEmpty || options.hideDuringScreenSharing ? card.kind.label :
                        String(text.prefix(32)) + (text.count > 32 ? "…" : "")
                    add(title, card.kind.symbol) { $0.copy([card], plain: false, paste: $0.options.directPaste) }
                }
            }
            menu.addItem(.separator())
            add(options.paused ? tr("Возобновить запись", "Resume recording") : tr("Приостановить запись", "Pause recording"),
                options.paused ? "play" : "pause", .pause) { $0.togglePause() }
            if transfer.isSkippingNext {
                add(tr("Отменить пропуск копии", "Cancel skip next copy"), "eye") { $0.transfer.cancelSkip() }
            } else if !options.paused {
                add(tr("Пропустить следующую копию", "Skip next copy"), "eye.slash") {
                    $0.transfer.skipNext()
                    $0.notice(tr("Следующая копия не попадёт в историю", "The next copy won’t be saved"))
                }
            }
            add(tr("Сохранить текущую копию", "Save current clipboard"), "square.and.arrow.down", .capture) { $0.transfer.captureOnce() }
            menu.addItem(.separator())
            add(tr("Экспорт истории…", "Export history…"), "square.and.arrow.up") { $0.archive(importing: false) }
            add(tr("Импорт истории…", "Import history…"), "square.and.arrow.down") { $0.archive(importing: true) }
            add(tr("Очистить историю…", "Clear history…"), "trash") { $0.confirmClear() }
            menu.addItem(.separator())
            add(tr("Настройки…", "Settings…"), "gearshape") { $0.showSettings() }
        }
        menu.addItem(languageMenuItem())
        add(tr("Завершить Capyko", "Quit Capyko"), "power") { _ in NSApp.terminate(nil) }
    }
}
