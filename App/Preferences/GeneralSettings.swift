import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @ObservedObject var options: Options
    @ObservedObject var center: ShortcutCenter
    @ObservedObject var imageText: ImageTextIndex

    var body: some View {
        Section {
            Picker(tr("Язык", "Language"), selection: $options.language) {
                Text(tr("Как в системе", "System")).tag(AppLanguage.system)
                Text("Русский").tag(AppLanguage.ru)
                Text("English").tag(AppLanguage.en)
            }
            .pickerStyle(.segmented)
        }
        Section {
            LoginItemSetting()
            Toggle(tr("Значок в строке меню", "Show menu bar icon"), isOn: Binding(
                get: { !options.hideIcon }, set: { options.hideIcon = !$0 }
            ))
            .disabled(!center.isActive(.shelf) && !options.hideIcon)
        } header: {
            Text("macOS")
        } footer: {
            if center.isActive(.shelf) {
                let keys = center.label(.shelf)
                Text(tr("Откройте панель сочетанием \(keys), даже если значок скрыт.",
                        "Press \(keys) to open the panel, even when the icon is hidden."))
            } else {
                Text(tr("Чтобы скрыть значок, назначьте сочетание для открытия панели.",
                        "Set a shortcut for opening the panel before hiding the icon."))
            }
        }
        Section {
            Toggle(tr("Сохранять копии в историю", "Save copies to history"), isOn: Binding(
                get: { !options.paused }, set: { options.paused = !$0 }
            ))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), alignment: .leading, spacing: 14) {
                ForEach(ClipType.allCases, id: \.self) { kind in
                    Toggle(kind.label, isOn: Binding(
                        get: { !options.ignoredTypes.contains(kind) },
                        set: { enabled in
                            if enabled { options.ignoredTypes.remove(kind) }
                            else { options.ignoredTypes.insert(kind) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                }
            }
            .padding(.vertical, 8)
        } header: {
            Text(tr("Буфер обмена", "Clipboard"))
        } footer: {
            if options.paused || options.ignoredTypes.count == ClipType.allCases.count {
                Text(tr("Новые копии не сохраняются. Существующая история доступна.",
                        "New copies won’t be saved. Existing history is still available."))
            } else {
                Text(tr("Выберите, какие типы данных сохранять. Это повлияет только на новые копии.",
                        "Choose which types to save. This only affects new copies."))
            }
        }
        Section {
            Toggle(tr("Искать текст на изображениях", "Search text in images"), isOn: $options.searchImageText)
                .accessibilityIdentifier("settings.imageText")
            if options.searchImageText {
                let progress = imageText.progress
                HStack {
                    if imageText.failed {
                        Text(tr("Не удалось обновить поиск.", "Couldn’t update the index."))
                    } else if imageText.waitingForPower {
                        Text(tr("Осталось \(progress.remaining). Продолжим при подключении питания.",
                                "\(progress.remaining) remaining. Connect power to continue."))
                    } else if progress.failed > 0 && progress.remaining == 0 {
                        Text(tr("Не удалось распознать изображений — \(progress.failed)",
                                "Images that couldn't be read — \(progress.failed)"))
                    } else if progress.total == 0 {
                        Text(tr("В истории пока нет изображений.", "No images in history yet."))
                    } else {
                        Text(tr("Обработано \(progress.indexed) из \(progress.total)",
                                "Indexed \(progress.indexed) of \(progress.total)"))
                        if progress.remaining > 0 { ProgressView().controlSize(.small) }
                    }
                    Spacer()
                    if imageText.failed || progress.failed > 0 && progress.remaining == 0 {
                        Button(tr("Повторить", "Retry")) { imageText.retry() }
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text(tr("Поиск по снимкам", "Screenshot search"))
        } footer: {
            Text(tr("Capyko распознаёт русский и английский текст на этом Mac. На батарее обрабатываются только новые снимки. При выключении индекс удаляется, изображения остаются.",
                    "Capyko reads English and Russian text on this Mac. On battery, only new images are processed. Turning this off clears the index and keeps the images."))
        }
    }
}

private struct LoginItemSetting: View {
    @State private var state = SMAppService.mainApp.status
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        Toggle(tr("Запускать при входе в систему", "Open at login"), isOn: Binding(
            get: { state == .enabled || state == .requiresApproval },
            set: { enabled in
                busy = true
                failed = false
                Task { @MainActor in
                    do {
                        if enabled { try SMAppService.mainApp.register() }
                        else { try await SMAppService.mainApp.unregister() }
                    } catch { failed = true }
                    state = SMAppService.mainApp.status
                    busy = false
                }
            }
        ))
        .disabled(busy)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state = SMAppService.mainApp.status
        }

        if state == .requiresApproval || failed {
            HStack {
                Text(failed ? tr("Не удалось изменить автозапуск.", "Couldn’t change the login item.")
                     : tr("Подтвердите автозапуск в macOS.", "Approve this login item in macOS."))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(tr("Объекты входа…", "Login Items…")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        }
    }
}
