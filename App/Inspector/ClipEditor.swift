import SwiftUI

struct ClipEditor: View {
    let content: ClipContent?
    let onSave: (ClipContent) async throws -> Void
    let onCancel: () -> Void

    @State private var document = InspectorDocument()
    @State private var template: Bool
    @State private var input: String
    @State private var paths: [String]
    @State private var turns = 0
    @State private var saving = false
    @State private var failure: String?

    init(content: ClipContent?, onSave: @escaping (ClipContent) async throws -> Void, onCancel: @escaping () -> Void) {
        self.content = content
        self.onSave = onSave
        self.onCancel = onCancel
        _template = State(initialValue: content?.isTemplate == true)
        _input = State(initialValue: content?.text ?? "")
        _paths = State(initialValue: content?.paths ?? [])
    }

    private var kind: ClipType { content?.kind ?? .text }
    private var isTextual: Bool { kind == .text || kind == .code || kind == .link }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(content == nil ? tr("Новая запись", "New clip") : kind.label, systemImage: kind.symbol)
                    .font(.headline)
                Spacer()
                toolbar
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(.bar)
            .disabled(saving || document.writing)
            Divider()
            if kind == .text {
                HStack(spacing: 12) {
                    Toggle(tr("Шаблон с полями", "Template with fields"), isOn: $template)
                        .toggleStyle(.switch).controlSize(.small)
                        .onChange(of: template) { if template { document.startTemplate() } }
                    if template {
                        Text(tr("Пример поля — {имя}", "Example field — {name}"))
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button { document.insertField() } label: {
                            Label(tr("Добавить поле", "Add field"), systemImage: "plus")
                        }
                    } else { Spacer() }
                }
                .disabled(saving || document.writing)
                .padding(.horizontal, 16).frame(height: 42)
                Divider()
            }
            workspace
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.75))
                .disabled(saving)
            Divider()
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(3)
                    .help(failure)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }
            HStack(spacing: 10) {
                if isTextual {
                    HStack(spacing: 14) {
                        Text(tr("Знаков", "Characters") + "  " + document.counts.characters.formatted())
                        Text(tr("Слов", "Words") + "  " + document.counts.words.formatted())
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(tr("Отмена", "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving)
                Button(tr("Сохранить", "Save"), action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(saving || document.writing)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
        }
        .background(.regularMaterial)
        .frame(minWidth: 540, idealWidth: 640, minHeight: 320, idealHeight: 480)
    }

    @ViewBuilder private var toolbar: some View {
        if kind == .text {
            HStack(spacing: 3) {
                ForEach(InspectorStyle.allCases, id: \.self) { style in
                    let selected = document.styles.contains(style)
                    Button { document.toggle(style) } label: {
                        Image(systemName: style.symbol)
                            .frame(width: 28, height: 26)
                            .contentShape(Rectangle())
                            .foregroundStyle(selected ? Color.accentColor : .primary)
                            .background(.tint.opacity(selected ? 0.14 : 0), in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(style.label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(style.label)
                }
            }
            if #available(macOS 15.2, *), NSWritingToolsCoordinator.isWritingToolsAvailable {
                Divider().frame(height: 18)
                Button { document.writingTools() } label: {
                    Label(tr("Инструменты для письма", "Writing Tools"), systemImage: "pencil.and.scribble")
                }
                .buttonStyle(.borderless)
            }
        } else if kind == .image {
            Button { turns -= 1 } label: {
                Label(tr("Влево", "Rotate left"), systemImage: "rotate.left")
            }
            Button { turns += 1 } label: {
                Label(tr("Вправо", "Rotate right"), systemImage: "rotate.right")
            }
        } else if kind == .files && paths.count > 1 {
            Text(tr("Порядок вставки", "Paste order")).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var workspace: some View {
        switch kind {
        case .image:
            InspectorImage(data: content?.png, turns: turns)
        case .color:
            InspectorColor(input: $input, editing: true)
        case .files:
            InspectorFiles(paths: $paths, editing: true)
        case .text, .link, .code:
            InspectorText(content: content ?? ClipContent(kind: .text), editor: document, saving: saving)
        }
    }

    private func save() {
        guard !saving, !document.writing else { return }
        saving = true
        failure = nil
        Task {
            do {
                let value = try await editedValue()
                try await onSave(value)
            } catch {
                failure = error.localizedDescription
                saving = false
            }
        }
    }

    private func editedValue() async throws -> ClipContent {
        switch kind {
        case .image:
            guard var result = content, let png = result.png else { throw InspectorImageError.unreadable }
            let rotation = turns
            result.png = try await Task.detached(priority: .userInitiated) {
                try InspectorBitmap.rotate(png, clockwise: rotation)
            }.value
            return result
        case .color:
            guard ClipClassifier.color(input) != nil else { throw InspectorTextError.invalidColor }
            if let content, content.text == input { return content }
            return ClipContent(kind: .color, text: input)
        case .files:
            var result = content ?? ClipContent(kind: .files)
            result.paths = paths
            return result
        case .text, .code, .link:
            var value = try document.value(original: content)
            if template {
                _ = try ReplyTemplate(value.text)
                value.kind = .text
            }
            value.isTemplate = template ? true : nil
            return value
        }
    }
}
