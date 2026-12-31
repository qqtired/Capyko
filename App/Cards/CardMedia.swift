import SwiftUI
import UniformTypeIdentifiers

struct CardMedia: View {
    let card: Card
    let key: CardArtwork.Key
    let side: CGFloat
    let inset: CGFloat
    let footer: CGFloat
    let load: () async throws -> ClipContent
    var protected = false

    @State private var artwork: CardArtwork?
    private var fontSize: CGFloat { min(21, max(11, 12 + (side - 164) / 16)) }

    var body: some View {
        Group {
            switch card.kind {
            case .image:
                ZStack {
                    Color(white: 0.14)
                    if let backdrop = artwork?.backdrop {
                        Image(decorative: backdrop, scale: 1)
                            .resizable().interpolation(.medium).opacity(0.68)
                    }
                    if let image = artwork?.image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } else {
                        Image(systemName: card.kind.symbol)
                            .font(.largeTitle)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(card.kind.label)
            case .link:
                link
            case .files:
                files
            default: EmptyView()
            }
        }
        .frame(width: side, height: side - footer)
        .padding(.bottom, footer)
        .task(id: key) {
            guard card.kind != .link || key.fetchLinks else { artwork = nil; return }
            let result = await CardArtwork.resolve(key, protected: protected, load: load)
            if !Task.isCancelled { artwork = result }
        }
    }

    private var link: some View {
        let address = card.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = URL(string: address)?.host ?? ""
        return VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let image = artwork?.image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Color(white: 0.2)
                    Image(systemName: "link")
                        .font(.system(size: max(22, side * 0.18), weight: .medium))
                        .foregroundStyle(.white.opacity(0.67))
                        .padding(.top, 24)
                }
            }
            .frame(width: side, height: (side - footer) * 0.64)
            .clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: artwork?.title ?? address)
                    .font(.system(size: fontSize, weight: .medium))
                    .lineLimit(side - footer < 155 ? 1 : 2)
                if !host.isEmpty && side - footer >= 146 {
                    Text(verbatim: host)
                        .font(.system(size: max(10, fontSize - 2)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, inset)
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    private func fallbackIcon(_ type: UTType) -> NSImage {
        let original = NSWorkspace.shared.icon(for: type)
        guard let icon = original.copy() as? NSImage else { return original }
        icon.size = NSSize(width: 96, height: 96)
        return icon
    }

    private var files: some View {
        let names = card.excerpt.split(separator: "\n").prefix(side - footer < 115 ? 1 : 2).map(String.init)
        let type = UTType(filenameExtension: (names.first as NSString?)?.pathExtension ?? "") ?? .data
        return VStack(spacing: 8) {
            if let image = artwork?.image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Image(nsImage: fallbackIcon(type)).resizable().scaledToFit()
            }
            VStack(spacing: 2) {
                ForEach(names.indices, id: \.self) { index in
                    HStack(spacing: 4) {
                        Text(verbatim: names[index])
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if index == 1 && card.fileCount > 2 {
                            Text(verbatim: "+\(card.fileCount - 2)").foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
            }
            .font(.system(size: max(10, fontSize - 2), design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, inset)
        .padding(.top, inset + max(25, min(42, side * 0.17)))
        .padding(.bottom, inset)
    }
}

struct CardSwatch: View {
    let value: String
    var fontSize: CGFloat = 13

    static func hex(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        var values = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        if rgb.alphaComponent < 1 { values.append(rgb.alphaComponent) }
        return "#" + values.map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    var body: some View {
        if let color = ClipClassifier.color(value) {
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: color))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.primary.opacity(0.1), lineWidth: 1)
                    }
                Text(verbatim: Self.hex(color) ?? value)
                    .font(.system(size: fontSize, weight: .medium, design: .monospaced))
                    .lineLimit(1)
            }
        } else {
            Text(verbatim: value).lineLimit(4)
        }
    }
}
