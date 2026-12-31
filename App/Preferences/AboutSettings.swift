import SwiftUI

struct AboutSettings: View {
    let onWelcome: () -> Void

    @State private var showingUpdates = false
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
            Text(tr("Версия \(Product.version) · сборка \(Product.build)", "Version \(Product.version) · build \(Product.build)"))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 6)

            Text(tr("История буфера обмена для Mac.\nКопии, избранное и доски в одной панели.",
                    "Clipboard history for Mac.\nCopies, favorites and boards in one panel."))
                .font(.system(size: 15))
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .padding(.vertical, 24)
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
            if AppUpdates.shared.available {
                Button(tr("Обновления…", "Updates…")) { showingUpdates = true }
                    .padding(.top, 12)
            }
            Spacer()
            Text(tr("Автор — \(Product.author)", "Created by \(Product.author)"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.bottom, 25)
        }
        .sheet(isPresented: $showingUpdates) { UpdateSettings() }
        .sheet(isPresented: $showingLicense) { LicenseSheet() }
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
