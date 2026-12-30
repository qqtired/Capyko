import ApplicationServices
import SwiftUI

struct PasteSettings: View {
    @ObservedObject var options: Options
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        Section(tr("Работа с панелью", "Panel behavior")) {
            Toggle(tr("Копировать одним щелчком", "Activate cards with one click"), isOn: $options.singleClick)
            Toggle(tr("Оставлять панель после копирования", "Keep panel open after copying"), isOn: $options.keepOpen)
            Toggle(tr("Поднимать использованные карточки наверх", "Move used cards to the top"), isOn: $options.promote)
        }
        Section {
            Toggle(isOn: $options.directPaste) {
                Text(tr("Вставлять сразу", "Paste directly"))
                Text(tr("При выборе карточки панель закроется, а текст или файл вставится в предыдущее приложение. ⌘C всегда только копирует.",
                        "Activating a card closes the panel and pastes into the previous app. ⌘C always copies without pasting."))
            }
            Toggle(isOn: $options.controlKeys) {
                Text(tr("Копировать и вставлять через Control", "Copy and paste with Control"))
                Text(tr("Заменяет ⌃C и ⌃V на ⌘C и ⌘V в других приложениях, кроме терминалов.",
                        "Maps ⌃C and ⌃V to ⌘C and ⌘V in other apps, except terminals."))
            }
        } header: {
            Text(tr("Управление другими приложениями", "Control other apps"))
        }
        Section {
            HStack {
                Label(trusted ? tr("Доступ разрешён", "Access granted") : tr("Нет доступа", "Access not granted"),
                      systemImage: trusted ? "checkmark.circle" : "lock")
                Spacer()
                Button(trusted ? tr("Настройки macOS…", "System Settings…") : tr("Разрешить доступ…", "Grant Access…")) {
                    if !AXIsProcessTrusted() {
                        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    }
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                trusted = AXIsProcessTrusted()
            }
        } header: {
            Text(tr("Универсальный доступ", "Accessibility"))
        } footer: {
            if !trusted {
                Text(tr("Для прямой вставки и замены клавиш включите \(Product.name) в разделе «Конфиденциальность и безопасность» → «Универсальный доступ».",
                        "For direct paste and Control shortcuts, enable \(Product.name) under Privacy & Security → Accessibility."))
            }
        }
    }
}
