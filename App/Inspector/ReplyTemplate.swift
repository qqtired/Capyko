import SwiftUI

enum TemplateIssue: LocalizedError {
    case noFields, incomplete, fillFirst, tooLarge

    var errorDescription: String? {
        switch self {
        case .noFields:
            tr("Добавьте поле в фигурных скобках, например {имя}.", "Add a field in braces, for example {name}.")
        case .incomplete:
            tr("Заполните все поля.", "Fill in all the fields.")
        case .fillFirst:
            tr("Откройте шаблон отдельно и заполните поля.", "Open the template separately and fill in its fields.")
        case .tooLarge:
            tr("Сократите шаблон или значения полей.", "Shorten the template or its field values.")
        }
    }
}

/// Parse the source once. Inserted values, including braces, are always literal.
struct ReplyTemplate {
    let fields: [String]
    private let tokens: [(range: NSRange, key: String)]
    private let source: String

    init(_ source: String) throws {
        guard source.utf8.count <= 256 * 1024 else { throw TemplateIssue.tooLarge }
        let regex = try NSRegularExpression(pattern: #"\{([\p{L}\p{N}_][\p{L}\p{M}\p{N}_ .-]{0,63})\}"#)
        let text = source as NSString
        let matches = regex.matches(in: source, range: NSRange(location: 0, length: text.length))
        guard !matches.isEmpty else { throw TemplateIssue.noFields }
        var keys = [String]()
        var seen = Set<String>()
        self.tokens = matches.map { match in
            let key = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if seen.insert(key).inserted { keys.append(key) }
            return (match.range, key)
        }
        guard keys.count <= 64, matches.count <= 1024 else { throw TemplateIssue.tooLarge }
        self.source = source
        self.fields = keys
    }

    func complete(_ values: [String: String]) -> Bool {
        fields.allSatisfy { values[$0]?.contains(where: { !$0.isWhitespace }) == true }
    }

    func render(_ values: [String: String]) throws -> String {
        let text = source as NSString
        var result = "", offset = 0
        for token in tokens {
            result += text.substring(with: NSRange(location: offset, length: token.range.location - offset))
            let value = values[token.key] ?? ""
            guard value.utf8.count + result.utf8.count <= 1_000_000 else { throw TemplateIssue.tooLarge }
            result += value.isEmpty ? text.substring(with: token.range) : value
            offset = NSMaxRange(token.range)
        }
        return result + text.substring(from: offset)
    }

    @MainActor
    func filled(_ values: [String: String], richText: Data?) throws -> ClipContent {
        guard complete(values) else { throw TemplateIssue.incomplete }
        var result = ClipContent(kind: .text, text: try render(values))
        // Use the same ranges only if the styled and plain sources agree exactly.
        if let richText, let rich = NSMutableAttributedString(rtf: richText, documentAttributes: nil),
           rich.string.utf16.elementsEqual(source.utf16) {
            for token in tokens.reversed() {
                rich.replaceCharacters(in: token.range, with: values[token.key] ?? "")
            }
            result.rtf = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:])
        }
        return result
    }
}

@MainActor @Observable
final class TemplateDraft {
    let template: ReplyTemplate
    let title: String
    let paste: Bool
    let richText: Data?
    var values = [String: String]()
    var failure: String?
    var onSubmit: ((ClipContent) throws -> Void)?
    var onCancel: (() -> Void)?

    init(content: ClipContent, title: String?, plain: Bool, paste: Bool) throws {
        template = try ReplyTemplate(content.text)
        self.title = title ?? tr("Заполнить шаблон", "Fill template")
        self.paste = paste
        richText = plain ? nil : content.rtf
    }

    func submit() {
        do {
            let result = try template.filled(values, richText: richText)
            try onSubmit?(result)
        } catch { failure = error.localizedDescription }
    }
}

struct TemplateEntry: View {
    let draft: TemplateDraft
    @FocusState private var focus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(draft.title, systemImage: "text.badge.plus")
                .font(.title2.bold()).lineLimit(1)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(draft.template.fields, id: \.self) { field in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: field).font(.callout.weight(.medium))
                                TextField("", text: Binding(
                                    get: { draft.values[field] ?? "" },
                                    set: { draft.values[field] = $0.isEmpty ? nil : $0; draft.failure = nil }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.large)
                                .focused($focus, equals: field)
                                .accessibilityLabel(Text(verbatim: field))
                                .onSubmit {
                                    if let missing = draft.template.fields.first(where: {
                                        draft.values[$0]?.contains(where: { !$0.isWhitespace }) != true
                                    }) { focus = missing }
                                    else { draft.submit() }
                                }
                            }.id(field)
                        }
                    }.padding(4)
                }
                .frame(height: min(191, CGFloat(draft.template.fields.count) * 69))
                .onChange(of: focus) { if let focus { reader.scrollTo(focus) } }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("Готовый ответ", "Reply preview")).font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: (try? draft.template.render(draft.values)) ?? TemplateIssue.tooLarge.localizedDescription)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 10))
            }
            if let error = draft.failure {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(tr("Шаблон останется прежним.", "Your template stays unchanged."))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(tr("Отмена", "Cancel")) { draft.onCancel?() }.keyboardShortcut(.cancelAction)
                Button(draft.paste ? tr("Вставить", "Paste") : tr("Копировать", "Copy")) { draft.submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.template.complete(draft.values))
            }
        }
        .padding(22)
        .onAppear { focus = draft.template.fields.first }
    }
}
