import SwiftUI

struct ShortcutSettings: View {
    @ObservedObject var center: ShortcutCenter

    var body: some View {
        Section {
            ForEach(HotAction.allCases, id: \.self) { action in
                row(action)
            }
        } header: {
            Text(tr("Глобальные сочетания", "Global shortcuts"))
        } footer: {
            Text(tr("Нажмите на сочетание и задайте новое с ⌘, ⌥ или ⌃. Esc отменяет запись, Delete очищает поле. Если в поле пароля не работает ⌥ с буквой, задайте второе сочетание с ⌃ или ⌘.",
                    "Click a shortcut and press a new combination with ⌘, ⌥ or ⌃. Esc cancels, Delete clears. If Option and a letter do not work in a password field, set an alternate shortcut with Control or Command."))
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(ShortcutRecording(center: center))
    }

    private func row(_ action: HotAction) -> some View {
        let recording = center.recording == action
        let label = recording ? tr("Нажмите…", "Press keys…") : center.label(action)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(action.title)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    center.beginRecording(action)
                } label: {
                    Text(label).frame(width: 90)
                }
                .buttonStyle(.bordered)
                .tint(recording ? .accentColor : nil)
                .accessibilityLabel(tr("Назначить сочетание для «\(action.title)»", "Set shortcut for “\(action.title)”"))
                .accessibilityValue(label)

                Button {
                    center.cancelRecording()
                    try? center.assign(nil, to: action)
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .disabled(!center.isConfigured(action))
                .help(tr("Убрать сочетание", "Clear shortcut"))
                .accessibilityLabel(tr("Убрать сочетание для «\(action.title)»", "Clear shortcut for “\(action.title)”"))
            }
            if recording, let error = center.recordingError {
                Text(error.message).font(.caption).foregroundStyle(.red)
            } else if let notice = center.notice(for: action) {
                HStack {
                    Text(notice).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(tr("Повторить", "Retry")) { center.retry(action) }
                        .buttonStyle(.link)
                }
                .font(.caption)
            }
        }
    }
}

struct ShortcutRecording: ViewModifier {
    @ObservedObject var center: ShortcutCenter
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onChange(of: center.recording) { _, action in
                removeMonitor()
                if action != nil { installMonitor() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                if center.recording != nil { center.cancelRecording() }
            }
            .onDisappear {
                removeMonitor()
                center.cancelRecording()
            }
    }

    // Only intercept this app's key presses while a recorder is visible and active.
    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak center] event in
            guard let center, center.recording != nil else { return event }
            guard event.type == .keyDown else {
                center.cancelRecording()
                return event
            }
            if event.isARepeat { return nil }
            let key = ShortcutKey(Int(event.keyCode), event.modifierFlags)
            return center.record(key) ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct PanelKeyReference: View {
    var body: some View {
        Section(tr("В открытой панели", "While the panel is open")) {
            key("←  →", tr("Сменить карточку", "Move between cards"))
            key("⇧ ←  →", tr("Выделить диапазон", "Extend selection"))
            key("⌘C · ⌃C", tr("Копировать", "Copy"))
            key("↩", tr("Выбрать карточку", "Activate card"))
            key("⌥ ↩", tr("Взять только текст", "Use plain text"))
            key("⌘V · ⌃V", tr("Вставить сразу", "Paste directly"))
            key(tr("Пробел", "Space"), tr("Предпросмотр", "Preview"))
            key("⌘F", tr("Поиск", "Search"))
            key("⌘1 – ⌘9", tr("История или доска", "History or board"))
            key("⌘G · ⌘[", tr("К истории и обратно", "Jump to history and back"))
            key("⌘J", tr("Объединить или сравнить", "Combine or compare"))
            key("⌘D", tr("Изменить избранное", "Toggle favorite"))
            key("⌘E · ⌘R", tr("Изменить или переименовать", "Edit or rename"))
            key("⌘O", tr("Открыть ссылку или файл", "Open link or file"))
            key("⌘N", tr("Новая карточка", "New card"))
            key("⌘Z", tr("Отменить удаление или открепление", "Undo deletion or unpinning"))
        }
    }

    private func key(_ combo: String, _ action: String) -> some View {
        LabeledContent(action) { Text(combo).font(.system(.body, design: .rounded).weight(.medium)) }
    }
}
