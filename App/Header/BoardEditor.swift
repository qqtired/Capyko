import SwiftUI

enum BoardTint {
    static let blue = "#007AFF"
    static let presets = [blue, "#30B0C7", "#34C759", "#FFCC00", "#FF9500", "#FF3B30", "#FF2D55", "#AF52DE", "#8E8E93"]

    static func normalized(_ text: String) -> String? {
        let hex = text.hasPrefix("#") ? text.dropFirst() : text[...]
        guard hex.utf8.count == 6, hex.allSatisfy(\.isHexDigit), UInt32(hex, radix: 16) != nil else { return nil }
        return "#" + hex.uppercased()
    }

    static func color(_ text: String) -> Color {
        guard let hex = normalized(text), let rgb = UInt32(hex.dropFirst(), radix: 16) else { return .secondary }
        return Color(red: Double(rgb >> 16) / 255,
                     green: Double(rgb >> 8 & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
}

private enum EmojiGroup: CaseIterable {
    case recent, faces, nature, food, places, things, symbols

    var label: String {
        switch self {
        case .recent: tr("Недавние", "Recents")
        case .faces: tr("Смайлики", "Smileys")
        case .nature: tr("Природа", "Nature")
        case .food: tr("Еда", "Food")
        case .places: tr("Путешествия", "Travel")
        case .things: tr("Предметы", "Objects")
        case .symbols: tr("Символы", "Symbols")
        }
    }

    var icon: String {
        switch self {
        case .recent: "clock"
        case .faces: "face.smiling"
        case .nature: "leaf"
        case .food: "fork.knife"
        case .places: "airplane"
        case .things: "lightbulb"
        case .symbols: "heart"
        }
    }

    var emoji: String {
        switch self {
        case .recent: ""
        case .faces: "😀😄😂😊😇😍🥰😘😎🥳🤓🤩🙃🤔🤨🙄😬😴🤯🥶👻👽🤖👾"
        case .nature: "🐶🐱🐻🦊🐼🐨🦁🐸🐧🦉🐳🦋🌷🌻🌿🌴🌲🍀☀️🌈🔥⚡️🌙⭐️"
        case .food: "🍏🍎🍋🍊🍓🥑🍒🍇🍉🍑🥦🥕🥐🍔🍕🍣🍰🍪☕️🍺🥂🍷🫖🧊"
        case .places: "🏠🏢🏰🏔️🏖️🌋🌍🗺️🧭⛺️🎡🌅🚗🚕🚆🚲🛵🚜🛸🚀✈️🚁⛵️🛟"
        case .things: "📌📎📁📝📚💼💻📱🎨📷🎬🎧💡🔑🔒🧰⚙️🔬💎🎁💰💳🏆🎯"
        case .symbols: "❤️🧡💛💚💙💜🖤🤍💖💬💭💫✅❌⚠️❗️❓♻️⏰🔔🔗🔖🔍🧩"
        }
    }
}

struct BoardEditor: View {
    @ObservedObject var state: HeaderState
    let original: Board
    let creating: Bool
    let save: (Board) async throws -> Void
    let delete: (Board) async throws -> Void

    @State private var value: Board
    @State private var group: EmojiGroup
    @State private var busy = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    init(state: HeaderState, original: Board, creating: Bool,
         save: @escaping (Board) async throws -> Void, delete: @escaping (Board) async throws -> Void) {
        self.state = state
        self.original = original
        self.creating = creating
        self.save = save
        self.delete = delete
        var initial = original
        if creating { initial.color = BoardTint.blue }
        _value = State(initialValue: initial)
        _group = State(initialValue: state.recentEmoji.isEmpty ? .things : .recent)
    }

    private var trimmed: String { value.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !trimmed.isEmpty && BoardTint.normalized(value.color) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.confirmingDelete {
                Text(tr("Удалить доску «\(original.name)»?", "Delete “\(original.name)”?")).font(.headline)
                Text(tr("Карточки останутся в истории.", "Cards will remain in your history."))
                HStack {
                    Spacer()
                    Button(tr("Отмена", "Cancel")) { state.confirmingDelete = false }
                        .keyboardShortcut(.cancelAction)
                    Button(tr("Удалить", "Delete"), role: .destructive) { perform(deleting: true) }
                }
            } else {
                Text(creating ? tr("Новая доска", "New Pinboard") : tr("Изменить доску", "Edit Pinboard"))
                    .font(.headline)
                TextField(tr("Название", "Name"), text: $value.name)
                    .focused($nameFocused)
                    .onSubmit { perform() }
                tintPicker
                Divider()
                emojiPicker
                Divider()
                actions
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(16)
        .frame(width: 280)
        .disabled(busy)
        .onAppear { nameFocused = true }
    }

    private var tintPicker: some View {
        VStack(spacing: 8) {
            HStack {
                Text(tr("Цвет", "Color"))
                Spacer()
                Circle().fill(BoardTint.color(value.color)).frame(width: 12, height: 12)
                TextField("#007AFF", text: $value.color)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 80)
                    .overlay {
                        if BoardTint.normalized(value.color) == nil {
                            RoundedRectangle(cornerRadius: 5).stroke(.red)
                        }
                    }
                    .accessibilityLabel(tr("Цвет HEX", "Hex color"))
                    .help(tr("Шесть символов HEX, например #007AFF", "Six hex digits, such as #007AFF"))
            }
            HStack(spacing: 0) {
                ForEach(BoardTint.presets, id: \.self) { hex in
                    Button {
                        value.color = hex
                        value.emoji = nil
                    } label: {
                        Circle().fill(BoardTint.color(hex))
                            .frame(width: 20, height: 20)
                            .overlay {
                                if BoardTint.normalized(value.color) == hex && value.emoji == nil {
                                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(hex)
                    .accessibilityLabel(hex)
                }
            }
        }
    }

    private var emojiPicker: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(EmojiGroup.allCases, id: \.self) { category in
                    Button { group = category } label: {
                        Image(systemName: category.icon)
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(.primary.opacity(group == category ? 0.09 : 0),
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(category == .recent && state.recentEmoji.isEmpty)
                    .help(category.label)
                    .accessibilityLabel(category.label)
                }
                Button { value.emoji = nil } label: { Image(systemName: "xmark.circle").frame(width: 24) }
                    .buttonStyle(.plain)
                    .disabled(value.emoji == nil)
                    .help(tr("Убрать эмодзи", "Clear emoji"))
                    .accessibilityLabel(tr("Убрать эмодзи", "Clear emoji"))
            }
            let items = group == .recent ? state.recentEmoji : group.emoji.map(String.init)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 6), spacing: 2) {
                ForEach(items, id: \.self) { emoji in
                    Button { value.emoji = value.emoji == emoji ? nil : emoji } label: {
                        Text(emoji).font(.system(size: 19))
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(Color.accentColor.opacity(value.emoji == emoji ? 0.24 : 0),
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 118, alignment: .top)
        }
    }

    private var actions: some View {
        HStack {
            if !creating {
                Button(role: .destructive) {
                    error = nil
                    state.confirmingDelete = true
                } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(tr("Удалить доску…", "Delete pinboard…"))
                .accessibilityLabel(tr("Удалить доску", "Delete pinboard"))
            }
            Spacer()
            Button(tr("Отмена", "Cancel")) { state.draft = nil }
                .keyboardShortcut(.cancelAction)
            Button(creating ? tr("Создать", "Create") : tr("Сохранить", "Save")) { perform() }
                .disabled(!valid)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func perform(deleting: Bool = false) {
        guard !busy, deleting || valid else { return }
        busy = true
        error = nil
        var board = value
        board.name = trimmed
        board.color = BoardTint.normalized(board.color) ?? BoardTint.blue
        Task {
            defer { busy = false }
            do {
                if deleting {
                    try await delete(original)
                } else {
                    try await save(board)
                    state.remember(board.emoji)
                }
                guard state.draft?.id == original.id else { return }
                state.confirmingDelete = false
                state.draft = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}
