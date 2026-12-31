import SwiftUI

struct AboutSettings: View {
    let onWelcome: () -> Void
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        AboutContent(onWelcome: onWelcome, controls: updates.available ? UpdateSettings(
            phase: updates.phase, automatic: Binding(get: { updates.automatic }, set: updates.setAutomatic),
            check: updates.check, discard: updates.discard, install: { NSApp.terminate(nil) }
        ) : nil)
    }
}

struct AboutContent: View {
    let onWelcome: () -> Void
    let controls: UpdateSettings?

    @State private var showingLicense = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var simple: Bool { opaque || contrast == .increased }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            artwork
            Text(Product.name)
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text(tr("Версия \(Product.version) · Beta \(Product.build)", "Version \(Product.version) · Beta \(Product.build)"))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 6)

            if let controls {
                controls.padding(.top, 23)
            }
            HStack(spacing: 12) {
                Button { onWelcome() } label: {
                    Label(tr("Как пользоваться", "Take a Tour"), systemImage: "play.circle")
                }
                Button { showingLicense = true } label: {
                    Label(tr("Лицензия MIT", "MIT License"), systemImage: "doc.plaintext")
                }
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .padding(.top, 20)
            Spacer()
            authorLinks.padding(.bottom, 22)
        }
        .sheet(isPresented: $showingLicense) { LicenseSheet() }
    }

    private var authorLinks: some View {
        HStack(spacing: 0) {
            AuthorLink(destination: Product.authorChannel,
                       title: tr("уставший про ии", "@tiredaboutai"),
                       subtitle: tr("Канал автора в Telegram", "Creator’s Telegram channel")) {
                Image("AuthorChannel").renderingMode(.original).resizable()
                    .interpolation(.high).scaledToFill().clipShape(Circle())
            }
            .accessibilityIdentifier("about.channel")
            Divider().frame(height: 27)
            AuthorLink(destination: Product.authorWebsite, title: "tired.solutions",
                       subtitle: tr("Сайт Романа Смирнова", "Roman Smirnov’s website")) {
                Image(systemName: "globe").font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.primary.opacity(0.06), in: Circle())
            }
            .accessibilityIdentifier("about.website")
        }
        .frame(width: 440)
    }

    private var artwork: some View {
        ZStack {
            if !simple {
                Ellipse().fill(.radialGradient(colors: [.teal.opacity(0.34), .clear],
                                              center: .center, startRadius: 6, endRadius: 205))
                    .frame(width: 460, height: 238)
                    .mask(Ellipse().fill(.linearGradient(colors: [.clear, .black, .clear],
                                                         startPoint: .top, endPoint: .bottom)))
                ForEach([0, 1, 2], id: \.self) { index in
                    Ellipse()
                        .stroke(.secondary.opacity(0.13), lineWidth: 0.8)
                        .frame(width: 275 + CGFloat(index) * 86, height: 108 + CGFloat(index) * 38)
                        .rotationEffect(.degrees(-8))
                }
                satellite("link", x: -179, y: -31)
                satellite("photo", x: 158, y: -63)
                satellite("text.alignleft", x: 193, y: 24)
                satellite("chevron.left.forwardslash.chevron.right", x: -136, y: 67)
            }
            Image("Capybara").renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .frame(width: 172, height: 172)
                .shadow(color: .black.opacity(simple ? 0 : 0.13), radius: 14, y: 10)
        }
        .frame(width: 475, height: 238)
        .accessibilityHidden(true)
    }

    private func satellite(_ symbol: String, x: CGFloat, y: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 38, height: 38)
            .background(.regularMaterial, in: Circle())
            .overlay(Circle().stroke(.primary.opacity(0.09), lineWidth: 0.7))
            .offset(x: x, y: y)
    }
}

private struct AuthorLink<Icon: View>: View {
    let destination: URL
    let title: String
    let subtitle: String
    @ViewBuilder let icon: () -> Icon
    @State private var hovered = false

    var body: some View {
        Link(destination: destination) {
            HStack(spacing: 10) {
                icon().frame(width: 36, height: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(verbatim: title).fontWeight(.semibold)
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.primary.opacity(hovered ? 0.06 : 0), in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(destination.absoluteString)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(title), \(subtitle)")
    }
}

private struct LicenseSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Лицензия MIT", "MIT License")).font(.title2.bold())
            ScrollView {
                Text(verbatim: license)
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(tr("Готово", "Done")) { dismiss() }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(24)
        .frame(width: 555, height: 456)
        .onExitCommand { dismiss() }
    }

    private var license: String {
        let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil)
            ?? Bundle.main.url(forResource: "LICENSE", withExtension: "txt")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else {
            return tr("Не удалось прочитать файл LICENSE.", "Couldn’t read the LICENSE file.")
        }
        return text
    }
}
