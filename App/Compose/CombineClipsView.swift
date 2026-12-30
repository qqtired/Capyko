import SwiftUI

struct CombineClipsView: View {
    let contents: [ClipContent]
    let onCopy: (String) throws -> Void
    let onCancel: () -> Void

    @State private var draft: ComposeDraft
    @State private var selected: Int?
    @State private var comparing = false
    @State private var failed = false

    init(contents: [ClipContent], onCopy: @escaping (String) throws -> Void, onCancel: @escaping () -> Void) {
        self.contents = contents
        self.onCopy = onCopy
        self.onCancel = onCancel
        _draft = State(initialValue: ComposeDraft(contents))
    }

    private var result: (output: String, diff: ComposeDiff?) {
        guard comparing, draft.items.count == 2 else { return (draft.combined, nil) }
        let diff = ComposeDiff(draft.items[0].text, draft.items[1].text)
        return (diff?.output ?? "", diff)
    }

    var body: some View {
        let (output, diff) = result

        VStack(spacing: 0) {
            if let problem = draft.problem {
                ContentUnavailableView(tr("Проверьте выбор", "Check selection"), systemImage: "doc.on.doc",
                                       description: Text(problem))
            } else {
                toolbar
                Divider()
                HStack(spacing: 0) {
                    sources
                    Divider()
                    Group {
                        if comparing {
                            ComposeDiffView(diff: diff)
                        } else if output.isEmpty {
                            ContentUnavailableView(tr("Нет текста", "No text"), systemImage: "text.alignleft")
                        } else {
                            ComposeTextPreview(text: output)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.8))
                }
            }
            Divider()
            footer(output, diff: diff)
        }
        .frame(minWidth: 620, idealWidth: 700, minHeight: 350, idealHeight: 500)
        .onChange(of: output) { failed = false }
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            if draft.items.count == 2 {
                Picker(tr("Режим", "Mode"), selection: $comparing) {
                    Text(tr("Объединить", "Combine")).tag(false)
                    Text(tr("Сравнить", "Compare")).tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            } else {
                Label(tr("Объединение", "Combine clips"), systemImage: "text.append").font(.headline)
            }
            Spacer()
            if comparing {
                Label(tr("Исходный текст", "Original text"), systemImage: "doc.plaintext")
                    .foregroundStyle(.secondary)
            } else {
                Picker(tr("Формат", "Format"), selection: $draft.format) {
                    ForEach(ComposeFormat.allCases, id: \.self) { format in
                        Text(format.label).tag(format)
                    }
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background(.bar)
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tr("Порядок", "Order")).font(.headline)
                Spacer()
                Text("\(draft.items.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            List(selection: draft.items.count > 2 ? $selected : nil) {
                ForEach(Array(draft.items.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 9) {
                        Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Image(systemName: item.kind.symbol).frame(width: 16).accessibilityLabel(item.kind.label)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.excerpt.isEmpty ? tr("Пустая запись", "Blank clip") : item.excerpt)
                                .lineLimit(draft.items.count == 2 ? 2 : 1)
                            if draft.items.count == 2 {
                                Text(item.kind.label + " · " + tr("Знаков", "Characters") + " " + item.text.count.formatted())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(minHeight: 26)
                    .padding(.vertical, draft.items.count == 2 ? 5 : 0)
                    .tag(item.id)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            HStack {
                Button { draft.items.reverse() } label: {
                    Label(draft.items.count == 2 ? tr("Поменять местами", "Swap clips") : tr("Развернуть", "Reverse"), systemImage: "arrow.up.arrow.down")
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                Spacer()
                if draft.items.count > 2 {
                    moveButton(-1)
                    moveButton(1)
                }
            }
            .padding(12)
            if !comparing {
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    Toggle(tr("Убрать пробелы по краям", "Trim whitespace"), isOn: $draft.trim)
                        .help(tr("Убрать пробелы и переносы по краям каждой записи и пропустить пустые.",
                                 "Trim each clip’s outer whitespace and skip empty clips."))
                    Toggle(tr("Убрать повторы", "Remove duplicates"), isOn: $draft.unique)
                        .help(tr("Оставить первое вхождение каждой записи.", "Keep the first copy of each clip."))
                }
                .padding(14)
            }
        }
        .frame(width: 242)
        .background(.regularMaterial)
    }

    private func moveButton(_ offset: Int) -> some View {
        let current = draft.items.firstIndex { $0.id == selected }
        let target = (current ?? -1) + offset
        let label = offset < 0 ? tr("Выше", "Move up") : tr("Ниже", "Move down")
        return Button {
            if let index = draft.items.firstIndex(where: { $0.id == selected }),
               draft.items.indices.contains(index + offset) { draft.items.swapAt(index, index + offset) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
        }
        .accessibilityLabel(label)
        .help(label)
        .keyboardShortcut(offset < 0 ? .upArrow : .downArrow, modifiers: [.option, .command])
        .disabled(current == nil || !draft.items.indices.contains(target))
    }

    private func footer(_ output: String, diff: ComposeDiff?) -> some View {
        HStack(spacing: 12) {
            if failed {
                Label(tr("Не удалось скопировать. Повторите попытку.", "Couldn’t copy. Try again."),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else if let diff {
                HStack(spacing: 12) {
                    Text("+\(diff.added)").foregroundStyle(.green)
                    Text("−\(diff.removed)").foregroundStyle(.red)
                }
                .font(.body.monospacedDigit().bold())
            } else if !output.isEmpty {
                Text(tr("Знаков", "Characters") + "  " + output.count.formatted())
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Button(tr("Отмена", "Cancel"), action: onCancel).keyboardShortcut(.cancelAction)
            Button(comparing ? tr("Копировать разницу", "Copy diff") : tr("Копировать", "Copy")) {
                // AppKit can retain a keyboard shortcut action across view updates.
                // Read the current draft here, never a captured preview from a prior render.
                let current = result.output
                guard !current.isEmpty else { return }
                do { try onCopy(current) }
                catch { failed = true }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(output.isEmpty)
        }
        .frame(height: 52)
        .padding(.horizontal, 16)
    }
}

private struct ComposeTextPreview: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.drawsBackground = false
            view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            view.textContainerInset = NSSize(width: 12, height: 15)
            view.setAccessibilityLabel(tr("Результат", "Result"))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView,
              !view.string.utf8.elementsEqual(text.utf8) else { return }
        view.string = text
        view.scrollToBeginningOfDocument(nil)
    }
}
