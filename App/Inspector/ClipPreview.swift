import SwiftUI

struct ClipPreview: View {
    let card: Card
    let content: ClipContent
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onClose: () -> Void
    var learning = false
    var protected = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Label(tr("Закрыть", "Close"), systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .help(tr("Закрыть", "Close") + "  ⎋")
                VStack(alignment: .leading, spacing: 2) {
                    Label(card.title ?? content.kind.label, systemImage: content.kind.symbol)
                        .font(.headline)
                    HStack(spacing: 6) {
                        if let source = card.source?.name {
                            Text(verbatim: source)
                            Text("·")
                        }
                        Text(card.date, format: .dateTime.day().month().hour().minute())
                        if card.byteCount > 0 {
                            Text("·")
                            Text(Int64(card.byteCount).formatted(.byteCount(style: .file).locale(AppLanguage.current.locale)))
                        }
                    }
                    .foregroundStyle(.secondary)
                    .font(.caption)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if !learning {
                    if !protected {
                        Button(action: onEdit) {
                            Label(tr("Изменить", "Edit"), systemImage: "pencil")
                        }
                    }
                    Button(action: onCopy) {
                        Label(tr("Копировать", "Copy"), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 58)
            .background(.bar)
            Divider()
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.75))
        }
        .background(.regularMaterial)
        .privacySensitive(protected)
        .frame(minWidth: 560, idealWidth: 650, minHeight: 320, idealHeight: 430)
    }

    @ViewBuilder private var preview: some View {
        switch content.kind {
        case .image:
            InspectorImage(data: content.png, liveText: !protected)
        case .files:
            if protected {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(content.paths.indices, id: \.self) { index in
                            Label {
                                VStack(alignment: .leading) {
                                    Text(verbatim: (content.paths[index] as NSString).lastPathComponent).font(.headline)
                                    Text(verbatim: content.paths[index]).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "doc") }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                }
            } else { InspectorFiles(paths: .constant(content.paths)) }
        case .color:
            InspectorColor(input: .constant(content.text))
                .allowsHitTesting(!protected)
        case .link:
            VStack(spacing: 0) {
                if let url = ClipClassifier.link(content.text) {
                    HStack(spacing: 10) {
                        Image(systemName: "globe").font(.title2).foregroundStyle(.secondary)
                        Text(verbatim: url.host() ?? url.absoluteString)
                            .font(.title3.weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !protected {
                            Link(destination: url) {
                                Label(tr("Открыть в браузере", "Open in browser"), systemImage: "arrow.up.right")
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                }
                InspectorText(content: content, protected: protected)
            }
        case .text, .code:
            InspectorText(content: content, protected: protected)
        }
    }
}
