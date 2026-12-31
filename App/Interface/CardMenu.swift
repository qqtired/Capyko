import AppKit

@MainActor
final class ActionItem: NSMenuItem {
    private let actionBlock: () -> Void
    init(_ label: String, symbol: String? = nil, action: @escaping () -> Void) {
        self.actionBlock = action
        super.init(title: label, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { actionBlock() }
}

extension ShelfModel {
    func menu(for card: Card) -> NSMenu {
        let menu = NSMenu()
        let group = selected
        let ids = group.map(\.id)
        let scope = query.board
        let textCount = group.filter { $0.kind != .files && $0.kind != .image }.count
        func add(_ text: String, _ symbol: String, _ action: @escaping () -> Void) {
            menu.addItem(ActionItem(text, symbol: symbol, action: action))
        }
        let template = group.count == 1 && card.isTemplate == true
        add(template ? tr("Заполнить шаблон…", "Fill template…") : tr("Копировать", "Copy"), "doc.on.doc") { self.perform?(.copy(plain: false)) }
        if textCount > 0 {
            add(tr("Только текст", "Copy plain text"), "textformat") { self.perform?(.copy(plain: true)) }
        }
        if lesson == .examples {
            add(tr("Предпросмотр", "Preview"), "eye") { self.perform?(.preview) }
            menu.addItem(.separator())
            add(tr("Удалить", "Delete"), "trash") { self.requestExampleRemoval() }
            return menu
        }
        add(tr("Вставить сразу", "Paste directly"), "doc.on.clipboard") { self.perform?(.paste) }
        if textCount == group.count && textCount >= 2 {
            add(textCount == 2 ? tr("Объединить или сравнить…", "Combine or compare…") : tr("Объединить…", "Combine…"),
                "text.append") { self.perform?(.compose) }
        }
        if group.count == 1 {
            menu.addItem(.separator())
            add(tr("Предпросмотр", "Preview"), "eye") { self.perform?(.preview) }
            if card.kind == .files || card.kind == .link {
                add(tr("Открыть", "Open"), "arrow.up.forward.app") { self.perform?(.open) }
            }
            if card.kind != .image {
                add(tr("Изменить…", "Edit…"), "pencil") { self.perform?(.edit) }
                if card.kind == .color, let colors = ColorValues(card.excerpt) {
                    let formats = NSMenu()
                    for value in [colors.hex, colors.rgb, colors.hsl] {
                        formats.addItem(ActionItem(value) { self.perform?(.converted(value)) })
                    }
                    let item = NSMenuItem(title: tr("Копировать цвет как", "Copy color as"), action: nil, keyEquivalent: "")
                    item.image = .init(systemSymbolName: "eyedropper", accessibilityDescription: nil)
                    item.submenu = formats
                    menu.addItem(item)
                }
                add(tr("Переименовать", "Rename"), "character.cursor.ibeam") { self.beginRename(card) }
            }
            if query != ClipQuery() && card.boardOnly != true {
                add(tr("Показать в истории", "Show in history"), "clock.arrow.circlepath") { self.showInHistory() }
            }
        }
        menu.addItem(.separator())
        let favorite = group.allSatisfy { $0.isFavorite(in: scope) }
        add(favorite ? tr("Из избранного", "Remove from favorites") : tr("В избранное", "Add to favorites"),
            favorite ? "star.slash" : "star") { self.favorite(group) }
        let boards = NSMenu()
        for board in header.boards {
            let starred = group.count == 1 && card.starredIn.contains(board.id)
            let item = ActionItem(board.name, symbol: starred ? "star.fill" : nil) {
                self.file(ids, board: board.id, open: false)
            }
            if group.allSatisfy({ $0.boards.contains(board.id) }) { item.state = .on }
            boards.addItem(item)
        }
        boards.addItem(ActionItem(tr("Новая доска…", "New board…"), symbol: "plus") {
            let board = Board(name: "")
            self.newBoard = (board.id, ids)
            self.header.draft = board
        })
        let addTo = NSMenuItem(title: tr("Добавить на доску", "Add to board"), action: nil, keyEquivalent: "")
        addTo.submenu = boards
        addTo.image = .init(systemSymbolName: "rectangle.stack.badge.plus", accessibilityDescription: nil)
        menu.addItem(addTo)
        if group.count == 1, lesson == nil {
            add(tr("Перенести в защищённую доску…", "Move to Protected Board…"), "lock.shield") {
                NotificationCenter.default.post(name: Notification.Name("Capyko.protectCard"), object: card.id)
            }
        }
        if !group.contains(where: { $0.isTemplate == true }) {
            add(tr("В очередь вставки", "Add to paste queue"), "text.badge.plus") { self.perform?(.queue) }
        }
        menu.addItem(.separator())
        let last = scope != nil && group.contains(where: \.onlyOnOneBoard)
        let title: String
        if last {
            title = group.count == 1 ? tr("Удалить последнюю копию", "Delete last copy")
                                     : tr("Убрать с доски, включая последние копии", "Remove from board, including last copies")
        } else {
            title = scope == nil ? tr("Убрать из истории", "Remove from history") : tr("Убрать с доски", "Remove from board")
        }
        add(title, scope == nil || last ? "trash" : "pin.slash") {
            guard self.query.board == scope else { return }
            self.remove(ids)
        }
        return menu
    }
}
