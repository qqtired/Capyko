import Foundation

struct Snippet: Codable, Equatable, Identifiable {
    var id = UUID()
    var trigger: String
    var replacement: String
    var enabled = true

    static var example: Self {
        Self(trigger: tr("(приветствие)", "(greeting)"),
             replacement: tr("Здравствуйте, как ваши дела?", "Hello, how are you?"))
    }

    static let maxLength = 64
    static let lookBehind = maxLength + 2

    /// The editor accepts both a name and a complete trigger. The stored form always has one pair of parentheses.
    static func canonical(_ input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("("), name.hasSuffix(")") {
            name = String(name.dropFirst().dropLast())
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_.-"))
        guard !name.isEmpty, name.utf16.count <= maxLength, name.unicodeScalars.allSatisfy(allowed.contains),
              name.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return nil }
        return "(\(name))"
    }

    func validated(among items: [Snippet]) throws -> Self {
        guard let trigger = Self.canonical(trigger) else { throw SnippetIssue.invalid }
        guard !items.contains(where: { $0.id != id && $0.trigger.lowercased() == trigger.lowercased() })
        else { throw SnippetIssue.duplicate }
        guard replacement.contains(where: { !$0.isWhitespace }), replacement.utf8.count <= 64 * 1024,
              !replacement.utf8.contains(0) else { throw SnippetIssue.replacement }
        var result = self
        result.trigger = trigger
        return result
    }

    /// The only input here is a bounded suffix ending at a single insertion point. Ranges are UTF-16.
    static func match(_ suffix: String, caret: Int, in items: [Snippet]) -> (range: NSRange, text: String)? {
        guard suffix.utf16.count <= lookBehind, suffix.utf16.count <= caret, suffix.last == ")",
              let open = suffix.lastIndex(of: "(") else { return nil }
        let token = String(suffix[open...])
        guard let item = items.first(where: { $0.enabled && $0.trigger.lowercased() == token.lowercased() }) else { return nil }
        let length = token.utf16.count
        return (NSRange(location: caret - length, length: length), item.replacement)
    }
}

enum SnippetIssue: LocalizedError, Equatable {
    case invalid, duplicate, replacement, storage

    var errorDescription: String? {
        switch self {
        case .invalid:
            tr("До 64 знаков. Используйте буквы, цифры, дефис, точку или подчёркивание.",
               "Use up to 64 letters, numbers, hyphens, periods or underscores.")
        case .duplicate:
            tr("Такое сокращение уже есть. Выберите другое.", "This shortcut is already taken. Choose another.")
        case .replacement:
            tr("Введите текст до 64 КБ.", "Enter text up to 64 KB.")
        case .storage:
            tr("Не удалось прочитать сниппеты. Сохранённые данные не изменены.",
               "Couldn’t load snippets. Your saved data is unchanged.")
        }
    }
}
