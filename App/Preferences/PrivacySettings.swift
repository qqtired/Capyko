import SwiftUI
import UniformTypeIdentifiers

struct PrivacySettings: View {
    @ObservedObject var options: Options
    @State private var importing = false
    @State private var failed = false

    var body: some View {
        Section {
            Toggle(tr("Скрывать содержимое до нажатия", "Mask content until revealed"),
                   isOn: $options.hideDuringScreenSharing)
            Text(tr("Скрывает карточки при каждом открытии, а также текст в меню и очереди. То, что вы откроете, будет видно на записи экрана.",
                    "Hides cards on each open and masks text in the menu and queue. Anything you reveal is visible in screen recordings."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(tr("Загружать превью ссылок", "Load link previews"), isOn: $options.fetchLinks)
        } header: {
            Text(tr("Видимость и сеть", "Visibility and network"))
        } footer: {
            Text(tr("Для превью \(Product.name) запрашивает страницы по публичным HTTPS-ссылкам. Сайты видят ваш IP-адрес и запрошенный URL.",
                    "To preview public HTTPS links, \(Product.name) requests the pages. Sites can see your IP address and the requested URL."))
        }
        Section {
            ForEach(options.excluded.sorted(), id: \.self) { id in
                excludedApp(id)
            }
            Button { importing = true } label: {
                Label(tr("Добавить приложение…", "Add Application…"), systemImage: "plus")
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.applicationBundle],
                          allowsMultipleSelection: true) { result in
                do {
                    let urls = try result.get()
                    for url in urls {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        if let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty {
                            options.excluded.insert(id)
                        } else { failed = true }
                    }
                } catch { failed = true }
            }
            .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications", isDirectory: true))
            .alert(tr("Не удалось добавить некоторые приложения", "Couldn’t add some applications"), isPresented: $failed) {
                Button(tr("Повторить", "Try Again")) { importing = true }
                Button(tr("Закрыть", "Close"), role: .cancel) {}
            } message: {
                Text(tr("Выберите приложения с идентификатором пакета.", "Choose applications with a bundle identifier."))
            }
        } header: {
            Text(tr("Исключённые приложения", "Excluded apps"))
        } footer: {
            Text(tr("Источник определяется по активному приложению и меткам буфера. Для конфиденциальных данных ставьте запись на паузу. Уже сохранённые копии останутся.",
                    "Exclusions use the active app and clipboard markers. Pause recording for sensitive data. Existing history stays on this Mac."))
        }
    }

    private func excludedApp(_ id: String) -> some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        let title = url?.deletingPathExtension().lastPathComponent ?? id
        return HStack(spacing: 10) {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 26, height: 26)
            } else {
                Image(systemName: "app.dashed").frame(width: 26, height: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if title != id { Text(id).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button { options.excluded.remove(id) } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help(tr("Убрать из исключений", "Remove exclusion"))
            .accessibilityLabel(tr("Убрать \(title) из исключений", "Remove \(title) from exclusions"))
        }
    }
}
