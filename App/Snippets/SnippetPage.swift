import ApplicationServices
import SwiftUI

struct SnippetPage: View {
    @ObservedObject var controller: SnippetController
    @ObservedObject var options: Options
    @State private var draft: Snippet?
    @State private var deletion: Snippet?
    @State private var sample = ""
    @State private var failure: String?
    @FocusState private var trying: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tr("Сниппеты", "Snippets")).font(.system(size: 23, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { draft = Snippet(trigger: "", replacement: "") } label: {
                    Label(tr("Добавить", "Add snippet"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent).keyboardShortcut("n")
                .disabled(controller.unavailable)
            }
            .padding(.bottom, 8)
            Text(tr("Напечатайте сокращение в скобках. Закрывающая скобка сразу заменит его текстом.",
                    "Type a shortcut in parentheses. It expands when you type the closing parenthesis."))
                .foregroundStyle(.secondary)
            settings.padding(.vertical, 14)
            if let error = failure ?? (controller.unavailable ? SnippetIssue.storage.localizedDescription : nil) {
                Text(error).foregroundStyle(.red).padding(.bottom, 8)
            }
            Group {
                if controller.items.isEmpty {
                    VStack(spacing: 10) {
                        Text(verbatim: Snippet.example.trigger).font(.title3.monospaced().weight(.medium))
                            .foregroundStyle(.tint)
                        Text(verbatim: Snippet.example.replacement).font(.title3)
                        Button(tr("Добавить этот пример", "Add this example")) { save(Snippet.example) }
                            .disabled(controller.unavailable)
                    }
                } else {
                    List {
                        ForEach(controller.items) { item in row(item) }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
            testArea.padding(.top, 16)
        }
        .padding(22)
        .frame(minWidth: 680, idealWidth: 780, minHeight: 440, idealHeight: 520)
        .background(.regularMaterial)
        .environment(\.locale, options.language.locale)
        .sheet(item: $draft) { item in
            SnippetEditor(controller: controller, draft: item)
        }
        .alert(tr("Удалить сниппет?", "Delete snippet?"), isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { item in
            Button(tr("Удалить", "Delete"), role: .destructive) {
                do { try controller.delete(item); failure = nil } catch { failure = error.localizedDescription }
            }
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
        } message: { item in Text(verbatim: item.trigger) }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 22) {
                Toggle(tr("В Capyko", "In Capyko"), isOn: $controller.local)
                Toggle(tr("В других приложениях", "In other apps"), isOn: $controller.external)
                Spacer()
                if options.paused || controller.localPaused {
                    Label(tr("На паузе", "Paused"), systemImage: "pause.circle").foregroundStyle(.orange)
                }
                if controller.external && !controller.trusted {
                    Button(tr("Разрешить доступ…", "Grant access…")) {
                        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            if !controller.external {
                Text(tr("В других приложениях Capyko проверяет до 66 знаков перед курсором при вводе «)». Поля паролей исключены.",
                        "In other apps, Capyko checks up to 66 characters before the cursor when you type “)”. Password fields are excluded."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(controller.trusted
                     ? tr("В других приложениях доступны текстовые области и поля поиска. Поля паролей исключены.",
                          "Other apps support text areas and search fields. Password fields are excluded.")
                     : tr("Включите Capyko в настройках macOS → Конфиденциальность и безопасность → Универсальный доступ.",
                          "Enable Capyko in macOS Settings → Privacy & Security → Accessibility."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(controller.unavailable)
    }

    private func row(_ item: Snippet) -> some View {
        HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { item.enabled }, set: { value in
                var changed = item
                changed.enabled = value
                save(changed)
            })) { Text(verbatim: item.trigger) }
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            Button { draft = item } label: {
                HStack(spacing: 14) {
                    Text(verbatim: item.trigger).font(.body.monospaced().weight(.medium))
                        .foregroundStyle(item.enabled ? Color.accentColor : .secondary)
                        .frame(width: 158, alignment: .leading)
                    Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                    Text(verbatim: item.replacement)
                        .foregroundStyle(item.enabled ? Color.primary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                .lineLimit(1).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tr("Редактировать", "Edit"))
            Button { deletion = item } label: {
                Label(tr("Удалить", "Delete"), systemImage: "trash").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private var testArea: some View {
        let shortcut = controller.items.first(where: \.enabled)?.trigger
        let available = controller.local && !options.paused && !controller.localPaused && shortcut != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr("Проверить", "Try it")).font(.headline)
                Spacer()
                if !sample.isEmpty {
                    Button(tr("Очистить", "Clear")) { sample = ""; trying = true }.buttonStyle(.link)
                }
            }
            TextField(!controller.local
                      ? tr("Включите замену в Capyko", "Turn on expansion in Capyko")
                      : shortcut.map { tr("Введите \($0)", "Type \($0)") }
                            ?? tr("Добавьте или включите сниппет", "Add or enable a snippet"),
                      text: $sample, axis: .vertical)
                .lineLimit(2...3).textFieldStyle(.roundedBorder).controlSize(.large)
                .focused($trying).disabled(!available)
        }
    }

    private func save(_ item: Snippet) {
        do { try controller.save(item); failure = nil }
        catch { failure = error.localizedDescription }
    }
}

private struct SnippetEditor: View {
    @ObservedObject var controller: SnippetController
    @State var draft: Snippet
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingTrigger: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(controller.items.contains(where: { $0.id == draft.id })
                 ? tr("Изменить сниппет", "Edit snippet") : tr("Новый сниппет", "New snippet"))
                .font(.title2.bold())
            Text(tr("Сокращение", "Shortcut")).font(.headline).padding(.top, 4)
            TextField(Snippet.example.trigger, text: $draft.trigger).font(.body.monospaced())
                .textFieldStyle(.roundedBorder).controlSize(.large).focused($editingTrigger)
            Text(tr("Скобки добавятся автоматически. Регистр букв не важен.",
                    "Parentheses are added automatically. Shortcuts ignore case."))
                .font(.callout).foregroundStyle(.secondary)
            Text(tr("Текст замены", "Replacement text")).font(.headline).padding(.top, 4)
            TextEditor(text: $draft.replacement).font(.body)
                .accessibilityLabel(tr("Текст замены", "Replacement text"))
                .scrollContentBackground(.hidden).padding(6).frame(height: 124)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            if let failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Сохранить", "Save")) {
                    do { try controller.save(draft); dismiss() } catch { failure = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.trigger.isEmpty || draft.replacement.isEmpty)
            }
        }
        .padding(22).frame(width: 460)
        .onAppear { editingTrigger = true }
        .onChange(of: draft) { failure = nil }
    }
}
