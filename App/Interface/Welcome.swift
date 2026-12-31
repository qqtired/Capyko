import SwiftUI

struct Welcome: View {
    @ObservedObject var options: Options
    @ObservedObject var center: ShortcutCenter
    let done: () -> Void
    @State var step = 0
    @State private var denied = false

    var body: some View {
        VStack(spacing: 15) {
            HStack {
                Spacer()
                Picker(tr("Язык", "Language"), selection: $options.language) {
                    Text(tr("Как в системе", "System")).tag(AppLanguage.system)
                    Text("Русский").tag(AppLanguage.ru)
                    Text("English").tag(AppLanguage.en)
                }.labelsHidden().frame(width: 146)
            }
            Spacer(minLength: 0)
            switch step {
            case 0:
                Image("Capybara").renderingMode(.original).resizable().frame(width: 134, height: 134)
                title(tr("Привет, я Capyko", "Meet Capyko"))
                paragraph(tr("Менеджер буфера обмена с наглядной историей в карточках и быстрым поиском.",
                             "A clipboard manager with a visual history and fast search."))
            case 1:
                icon("lock.shield")
                title(tr("История на вашем Mac", "Your history lives on this Mac"))
                paragraph(tr("Запись начнётся после настройки. Системные пометки о скрытых данных учитываются, но не все приложения их ставят. Управляйте исключениями в разделе «Приватность».",
                             "Recording starts after setup. Capyko skips items marked confidential, but not every app marks them. Choose excluded apps in Privacy."))
                if denied {
                    Button(tr("Открыть настройки macOS…", "Open System Settings…")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
                    }
                } else {
                    paragraph(tr("Если macOS спросит о доступе к буферу, разрешите чтение для сохранения копий.",
                                 "If macOS asks for clipboard access, allow reading to save new copies."))
                }
            case 2:
                icon("doc.on.doc")
                title(tr("Как скопировать", "Copy a card"))
                paragraph(tr("Дважды щёлкните по карточке или выберите её и нажмите ⌘C.",
                             "Double-click a card or select it and press ⌘C."))
                Text(tr("Чтобы вставить, нажмите ⌘V.", "Press ⌘V to paste."))
                    .font(.system(size: 15, weight: .medium))
            default:
                icon("keyboard")
                title(tr("Как открыть панель", "Open the panel"))
                shortcutStep
                if AppUpdates.shared.available { UpdateConsent() }
            }
            Spacer(minLength: 0)
            HStack {
                Button(tr("Назад", "Back")) { step -= 1 }.disabled(step == 0).opacity(step == 0 ? 0 : 1)
                Spacer()
                ForEach(0..<4) { i in Circle().fill(i == step ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7) }
                Spacer()
                Button(step == 3 ? finishTitle : tr("Далее", "Continue")) {
                    if step == 3 { done() } else { step += 1 }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(center.recording != nil)
            }.controlSize(.large)
        }
        .padding(.horizontal, 30).padding(.vertical, 20)
        .multilineTextAlignment(.center)
        .environment(\.locale, options.language.locale)
        .onAppear { check() }
        .onChange(of: step) { center.cancelRecording() }
        .modifier(ShortcutRecording(center: center))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
    }

    private var finishTitle: String {
        options.examplesDismissed ? tr("Готово", "Done") : tr("Попробовать на примерах", "Try it out")
    }

    @ViewBuilder private var shortcutStep: some View {
        let recording = center.recording == .shelf
        let label = center.label(.shelf)
        Button { center.beginRecording(.shelf) } label: {
            HStack(spacing: 16) {
                if recording {
                    Text(tr("Нажмите сочетание…", "Press a shortcut…")).font(.headline)
                } else {
                    Text(label).font(.system(size: 26, weight: .medium, design: .rounded))
                    Divider().frame(height: 22)
                    Label(tr("Изменить", "Change"), systemImage: "pencil")
                        .font(.body.weight(.medium)).foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 20).frame(height: 52)
            .background(.thinMaterial, in: .rect(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13)
                .strokeBorder(recording ? Color.accentColor : .primary.opacity(0.1), lineWidth: recording ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("welcome.shortcut")
        .accessibilityLabel(tr("Изменить сочетание для панели", "Change panel shortcut"))
        .accessibilityValue(label)
        if recording {
            if let error = center.recordingError {
                Text(error.message).foregroundStyle(.red).font(.callout)
            }
            paragraph(tr("Удерживайте ⌘, ⌥ или ⌃ и нажмите ещё одну клавишу. Esc отменяет изменение.",
                         "Hold ⌘, ⌥ or ⌃ and press another key. Press Esc to cancel."))
        } else if let warning = center.shelfNotice {
            paragraph(warning)
        } else if center.isActive(.shelf) {
            paragraph(tr("Нажмите \(label), чтобы открыть историю. Для поиска просто начните печатать.",
                         "Press \(label) to open your clipboard history. Start typing to search."))
        } else {
            paragraph(tr("Выберите сочетание, чтобы открывать панель из любого приложения.",
                         "Choose a shortcut to open the panel from any app."))
        }
    }

    private func check() {
        if #available(macOS 15.4, *), !ProcessInfo.processInfo.arguments.contains("--demo"),
           NSClassFromString("XCTestCase") == nil { denied = NSPasteboard.general.accessBehavior == .alwaysDeny }
    }
    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 42, weight: .medium)).foregroundStyle(.teal)
    }
    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 27, weight: .bold, design: .rounded))
    }
    private func paragraph(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3).frame(maxWidth: 465)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension Session {
    func showWelcome() {
        if let welcome {
            if welcome.isVisible || options.examplesDismissed { welcome.bringForward() }
            return
        }
        let view = Welcome(options: options, center: shortcuts) { [weak self] in
            guard let self else { return }
            self.shortcuts.cancelRecording()
            self.options.showExamplesWhileEmpty = !self.options.examplesDismissed
            self.options.wasWelcomed = true
            self.welcome?.close()
            self.beginRecording()
            if self.options.examplesDismissed { self.showShelf() } else { self.showTour() }
        }
        let window = UtilityWindow(Product.name, content: view, size: CGSize(width: 568, height: 476), options: options)
        window.didClose = { [weak self] in
            guard let self else { return }
            self.welcome = nil
            self.shortcuts.cancelRecording()
            if !self.options.wasWelcomed { self.endTour(openHistory: false) }
        }
        window.screenChanged = { [weak self] in
            if self?.welcome?.isVisible == true && self?.samplePurpose == .welcome { self?.presentSamples(.welcome) }
        }
        welcome = window
        if options.examplesDismissed { window.bringForward() }
        else { presentSamples(.welcome) }
    }
}
