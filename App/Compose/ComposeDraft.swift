import Foundation

enum ComposeFormat: CaseIterable {
    case lines, space, comma, paragraphs, bullets, numbered, markdown

    var label: String {
        switch self {
        case .lines: tr("Новая строка", "New line")
        case .space: tr("Пробел", "Space")
        case .comma: tr("Запятая", "Comma")
        case .paragraphs: tr("Пустая строка", "Blank line")
        case .bullets: tr("Маркеры", "Bullets")
        case .numbered: tr("Нумерация", "Numbered list")
        case .markdown: tr("Блоки Markdown", "Markdown blocks")
        }
    }

    func join(_ texts: [String]) -> String {
        switch self {
        case .lines: texts.joined(separator: "\n")
        case .space: texts.joined(separator: " ")
        case .comma: texts.joined(separator: ", ")
        case .paragraphs: texts.joined(separator: "\n\n")
        case .bullets: texts.map { "• " + $0 }.joined(separator: "\n")
        case .numbered: texts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        case .markdown: texts.map(Self.fenced).joined(separator: "\n\n")
        }
    }

    private static func fenced(_ text: String) -> String {
        // A pasted Markdown document may itself contain multiple fenced code blocks.
        var longest = 2
        var run = 0
        for byte in text.utf8 {
            run = byte == 96 ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: longest + 1)
        let breakBeforeFence = text.hasSuffix("\n") || text.hasSuffix("\r") || text.hasSuffix("\r\n") ? "" : "\n"
        return fence + "\n" + text + breakBeforeFence + fence
    }
}

struct ComposeDraft {
    // Bound the cost of laying out the complete text. Never truncate the result to fit.
    static let byteLimit = 512 * 1024
    static let clipLimit = 1_000

    struct Item: Identifiable {
        let id: Int
        let kind: ClipType
        let text: String
        let excerpt: String
    }

    let problem: String?
    var items: [Item]
    var format: ComposeFormat = .lines
    var trim = false
    var unique = false

    init(_ contents: [ClipContent]) {
        problem = Self.validationError(contents)
        items = problem == nil ? contents.enumerated().map { index, content in
            let excerpt = content.text.prefix(96).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Item(id: index, kind: content.kind, text: content.text, excerpt: excerpt)
        } : []
    }

    private static func validationError(_ contents: [ClipContent]) -> String? {
        guard contents.count >= 2, contents.allSatisfy({ $0.kind != .image && $0.kind != .files }) else {
            return tr("Выберите хотя бы две текстовые записи.", "Select at least two text clips.")
        }
        var remaining = byteLimit
        if contents.count <= clipLimit {
            for content in contents {
                remaining -= content.text.utf8.count
                if remaining < 0 { break }
            }
            if remaining >= 0 { return nil }
        }
        return tr("Выберите до 1 000 записей общим размером до 512 КБ.",
                  "Select up to 1,000 clips totaling at most 512 KB.")
    }

    var combined: String {
        var seen = Set<Data>()
        let texts = items.compactMap { item -> String? in
            let text = trim ? item.text.trimmingCharacters(in: .whitespacesAndNewlines) : item.text
            if trim && text.isEmpty { return nil }
            if unique && !seen.insert(Data(text.utf8)).inserted { return nil }
            return text
        }
        return format.join(texts)
    }
}
