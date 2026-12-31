import SwiftUI
import Quartz

struct InspectorFiles: View {
    @Binding var paths: [String]
    var editing = false
    var protected = false
    @State private var selection: Int? = 0

    var body: some View {
        HStack(spacing: 0) {
            if paths.count > 1 {
                VStack(spacing: 0) {
                    List(paths.indices, id: \.self, selection: $selection) { index in
                        let url = URL(fileURLWithPath: paths[index])
                        Label(url.lastPathComponent, systemImage: "doc")
                            .lineLimit(1).truncationMode(.middle)
                            .help(paths[index])
                            .tag(index)
                    }
                    .scrollContentBackground(.hidden)
                    .listStyle(.inset)
                    if editing {
                        Divider()
                        HStack(spacing: 12) {
                            Button { move(-1) } label: {
                                Label(tr("Выше", "Move up"), systemImage: "arrow.up")
                            }
                            .disabled((selection ?? 0) == 0)
                            Button { move(1) } label: {
                                Label(tr("Ниже", "Move down"), systemImage: "arrow.down")
                            }
                            .disabled((selection ?? paths.count) >= paths.count - 1)
                            Spacer()
                        }
                        .buttonStyle(.borderless)
                        .padding(10)
                    }
                }
                .frame(width: 192)
                Divider()
            }
            if let selection, paths.indices.contains(selection) {
                let path = paths[selection]
                VStack(spacing: 0) {
                    InspectorFile(path: path).id(path)
                    Divider()
                    HStack(spacing: 10) {
                        // Keep private copies on Capyko's protected pasteboard route.
                        Group {
                            if protected { Text(verbatim: path) }
                            else { Text(verbatim: path).textSelection(.enabled) }
                        }
                        .lineLimit(1).truncationMode(.middle)
                        .help(path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if editing {
                            Button(tr("Указать путь…", "Locate…")) { locate(selection) }
                                .fixedSize()
                                .help(tr("Выберите файл или папку для этой карточки",
                                         "Choose a file or folder for this card"))
                        }
                    }
                    .padding(9)
                }
            } else {
                Text(paths.isEmpty ? tr("Список файлов пуст", "No files") : tr("Выберите файл", "Select a file"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func locate(_ index: Int) {
        guard let window = NSApp.keyWindow, paths.indices.contains(index) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        panel.prompt = tr("Выбрать", "Choose")
        let name = (paths[index] as NSString).lastPathComponent
        panel.message = tr("Укажите новое расположение «\(name)». Путь изменится после сохранения карточки.",
                           "Locate “\(name)”. The new path takes effect when you save the card.")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url, url.isFileURL, paths.indices.contains(index) else { return }
            paths[index] = url.path(percentEncoded: false)
        }
    }

    private func move(_ delta: Int) {
        guard let index = selection, paths.indices.contains(index), paths.indices.contains(index + delta) else { return }
        paths.swapAt(index, index + delta)
        selection = index + delta
    }
}

private struct InspectorFile: View {
    let path: String
    @State private var readable: Bool?

    var body: some View {
        Group {
            switch readable {
            case true:
                FileQuickLook(url: URL(fileURLWithPath: path))
            case false:
                ContentUnavailableView(tr("Файл недоступен", "File unavailable"),
                                       systemImage: "doc.badge.ellipsis",
                                       description: Text(tr("Проверьте путь и права доступа.", "Check the path and access permissions.")))
            case nil:
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            let path = path
            let available = await Task.detached(priority: .userInitiated) {
                path.hasPrefix("/") && FileManager.default.isReadableFile(atPath: path)
            }.value
            guard !Task.isCancelled else { return }
            readable = available
        }
    }
}

private struct FileQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view: QLPreviewView = QLPreviewView(frame: .zero, style: .compact)
        view.autostarts = false
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        // Each path has its own SwiftUI identity. Reassigning the URL here
        // would reset scrolling, page selection and playback.
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
