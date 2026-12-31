import SwiftUI

struct CardFace: View {
    let card: Card
    let side: CGFloat
    let selected: Bool
    let starred: Bool
    let onBoard: Bool
    let hovered: Bool
    let showSource: Bool
    let showTime: Bool
    let fetchLinks: Bool
    let load: () async throws -> ClipContent
    let onStar: () -> Void
    let boards: HeaderState
    let onTrash: () -> Void
    let onRename: () -> Void
    @Binding var renameText: String?
    let finishRename: (Bool) -> Void
    var example = false
    var protected = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    private var inset: CGFloat { min(26, max(8, 12 + (side - 164) * 0.125)) }
    private var fontSize: CGFloat { min(21, max(11, 12 + (side - 164) / 16)) }
    private var topPadding: CGFloat { inset + max(25, min(42, side * 0.17)) }
    private var corner: CGFloat { min(25, max(13, side * 0.095)) }
    private var overlayHeader: Bool { card.kind == .image || card.kind == .link }
    private var showBadge: Bool { !onBoard && !card.boards.isEmpty }
    private var badgeSpace: CGFloat { showBadge ? min(40, max(24, inset + 18)) : 0 }
    private var displayActions: Bool { hovered && renameText == nil }
    private var base: Color {
        if scheme == .dark { return Color(white: selected ? 0.12 : 0.065) }
        return Color(nsColor: .controlBackgroundColor)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                base
                content
                if overlayHeader {
                    LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: side * 0.39)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
            .allowsHitTesting(false)
            header
                .frame(height: 20)
                .padding(inset)
        }
        .frame(width: side, height: side)
        .overlay(alignment: .bottomLeading) {
            if showBadge {
                CardBoardBadge(card: card, header: boards, fontSize: min(14, max(10, fontSize - 2)))
                    .padding(.horizontal, inset)
                    .padding(.bottom, max(5, inset * 0.70))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: corner + 4, style: .continuous)
                    .strokeBorder(scheme == .dark ? .white.opacity(0.48) : .black.opacity(0.4), lineWidth: 3)
                    .padding(-6)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch card.kind {
        case .image, .files, .link:
            // Use a few resolution bands, not a new decoding task per pointer event.
            let resolution: CGFloat = side <= 196 ? 196 : side <= 288 ? 288 : 384
            let key = CardArtwork.Key(card: card, pixels: Int(ceil(resolution * scale)), fetchLinks: fetchLinks)
            CardMedia(card: card, key: key, side: side, inset: inset,
                      footer: card.kind == .image ? 0 : badgeSpace, load: load, protected: protected)
                .id(card.revision)
        case .color:
            CardSwatch(value: card.excerpt, fontSize: max(11, fontSize - 1))
                .padding(.horizontal, inset)
                .padding(.top, topPadding)
                .padding(.bottom, inset + badgeSpace)
        case .code, .text:
            let excerpt = String(card.excerpt.prefix(1_500))
            let text = Group {
                if card.kind == .code {
                    Text(CardTypography.highlighted(excerpt))
                        .font(.system(size: fontSize, design: .monospaced))
                } else {
                    Text(verbatim: excerpt).font(.system(size: fontSize))
                }
            }
            Group {
                if #available(macOS 26.0, *) { text.lineHeight(.exact(points: ceil(fontSize * 1.15))) }
                else { text }
            }
            .lineLimit(max(2, Int((side - topPadding - badgeSpace - 8) / ceil(fontSize * 1.15))))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, inset)
            .padding(.top, topPadding)
            .padding(.bottom, badgeSpace + 8)
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            if renameText != nil {
                CardNameField(name: $renameText, finish: finishRename)
                    .font(.system(size: fontSize))
            } else {
                Button(action: onRename) {
                    Text(verbatim: card.title ?? (card.isTemplate == true ? tr("Шаблон", "Template") : card.kind.label))
                        .font(.system(size: fontSize))
                        .foregroundStyle(overlayHeader ? .white : Color.primary)
                        .lineLimit(1)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!example)
                .accessibilityHidden(example)
                .help(tr("Переименовать", "Rename"))
                .accessibilityHint(tr("Переименовать", "Rename"))
                if card.isTemplate == true && !displayActions {
                    Image(systemName: "text.badge.plus").font(.system(size: 11)).foregroundStyle(.teal)
                        .accessibilityLabel(tr("Шаблон", "Template")).allowsHitTesting(false)
                }
                if showTime && side >= 145 && !displayActions && card.isTemplate != true {
                    CardAge(date: card.date)
                        .font(.system(size: min(15, max(10, fontSize - 2))))
                        .foregroundStyle(overlayHeader ? .white.opacity(0.78) : Color.secondary)
                        .allowsHitTesting(false)
                }
                Spacer(minLength: 0).allowsHitTesting(false)
                if displayActions {
                    HStack(spacing: 0) {
                        if !example {
                            action(starred ? "star.fill" : "star",
                                   starred ? tr("Убрать из избранного", "Remove from favorites") : tr("В избранное", "Add to favorites"),
                                   color: starred ? .yellow : .primary, perform: onStar)
                        }
                        if example {
                            action("trash", tr("Удалить примеры", "Remove examples"), perform: onTrash)
                        } else if onBoard && card.onlyOnOneBoard {
                            action("trash", tr("Удалить последнюю копию", "Delete last copy"), perform: onTrash)
                        } else if onBoard {
                            action("pin.slash", tr("Убрать с доски", "Remove from board"), perform: onTrash)
                        } else {
                            action("trash", tr("Убрать из истории", "Remove from history"), perform: onTrash)
                        }
                    }
                    .padding(.horizontal, 3)
                    .background { Capsule().fill(.regularMaterial).allowsHitTesting(false) }
                    .fixedSize()
                } else {
                    if starred {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.yellow)
                            .accessibilityLabel(tr("В избранном", "Favorite"))
                            .allowsHitTesting(false)
                    }
                    if showSource, let source = card.source {
                        SourceIcon(source: source, side: min(26, max(14, side * 0.10)))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func action(_ symbol: String, _ name: String, color: Color = .primary, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 23, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }
}

private struct CardNameField: View {
    @Binding var name: String?
    let finish: (Bool) -> Void
    @FocusState private var focused: Bool
    @State private var finished = false

    var body: some View {
        TextField(tr("Название", "Title"), text: Binding(
            get: { name ?? "" },
            set: { if !finished && name != nil { name = $0 } }
        ))
        .textFieldStyle(.roundedBorder)
        .focused($focused)
        .onAppear { focused = true }
        .onSubmit { end(true) }
        .onExitCommand { end(false) }
        .onChange(of: focused) { _, active in if !active { end(true) } }
    }

    private func end(_ commit: Bool) {
        guard !finished, name != nil else { return }
        finished = true
        finish(commit)
    }
}

struct CardAge: View {
    let date: Date

    static func label(seconds: TimeInterval) -> String {
        let age = max(0, Int(seconds))
        switch age {
        case ..<60: return "\(age)" + tr("с", "s")
        case ..<3600: return "\(age / 60)" + tr("м", "m")
        case ..<86400: return "\(age / 3600)" + tr("ч", "h")
        default: return "\(age / 86400)" + tr("д", "d")
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: date.timeIntervalSinceNow > -60 ? 1 : 60)) { context in
            Text(verbatim: Self.label(seconds: context.date.timeIntervalSince(date)))
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// A board star belongs to the named board, independently of the history star.
private struct CardBoardBadge: View {
    let card: Card
    @ObservedObject var header: HeaderState
    let fontSize: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matches = header.boards.filter { card.boards.contains($0.id) }
        if let board = matches.first(where: { card.starredIn.contains($0.id) }) ?? matches.first {
            let dark = scheme == .dark || card.kind == .image
            HStack(spacing: 4) {
                if let emoji = board.emoji, !emoji.isEmpty {
                    Text(verbatim: emoji).fixedSize()
                } else {
                    Circle().fill(BoardTint.color(board.color)).frame(width: 8, height: 8)
                        .overlay(Circle().stroke(.primary.opacity(0.15), lineWidth: 0.5))
                }
                Text(verbatim: board.name).lineLimit(1)
                if card.starredIn.contains(board.id) {
                    Image(systemName: "star.fill")
                        .font(.system(size: fontSize - 1))
                        .foregroundStyle(dark ? Color.yellow : Color(red: 0.72, green: 0.44, blue: 0.02))
                }
                if matches.count > 1 {
                    Text(verbatim: "+\(matches.count - 1)").fixedSize().opacity(0.8)
                }
            }
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(dark ? Color.white : Color.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background {
                Capsule().fill(card.kind == .image ? Color.black.opacity(0.78) : Color.primary.opacity(0.085))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: matches.map {
                card.starredIn.contains($0.id) ? tr("\($0.name), в избранном", "\($0.name), favorite") : $0.name
            }.joined(separator: ", ")))
        }
    }
}

private struct SourceIcon: View {
    let source: ClipSource
    let side: CGFloat
    private static let icons = NSCache<NSString, NSImage>()

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app").foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityLabel(Text(verbatim: source.name))
    }

    private var icon: NSImage? {
        guard let id = source.bundleID else { return nil }
        if let icon = Self.icons.object(forKey: id as NSString) { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        Self.icons.setObject(icon, forKey: id as NSString)
        return icon
    }
}
