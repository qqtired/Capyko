import SwiftUI

enum PreferencesPage: String, CaseIterable {
    case general, appearance, history, paste, shortcuts, privacy, about

    var label: String {
        switch self {
        case .general: tr("Основные", "General")
        case .appearance: tr("Оформление", "Appearance")
        case .history: tr("История", "History")
        case .paste: tr("Вставка", "Pasting")
        case .shortcuts: tr("Сочетания клавиш", "Shortcuts")
        case .privacy: tr("Приватность", "Privacy")
        case .about: tr("О приложении", "About")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .history: "clock.arrow.circlepath"
        case .paste: "doc.on.clipboard"
        case .shortcuts: "keyboard"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var options: Options
    @ObservedObject var center: ShortcutCenter
    let library: ClipLibrary
    let imageText: ImageTextIndex
    let revision: Int
    let onClear: (ClipType?, Int64) async throws -> Int
    let onSizeLimit: (HistorySizePlan) async throws -> Void
    let onImport: () -> Void
    let onExport: () -> Void
    let onWelcome: () -> Void

    @Binding var page: PreferencesPage

    var body: some View {
        HStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                PreferencesSidebar(selection: $page, options: options)
                    .frame(minHeight: 492)
                ScrollView {
                    PreferencesSidebar(selection: $page, options: options)
                        .frame(minHeight: 492)
                }
            }
                .id(options.language)
                .frame(width: 204)
                .padding(.leading, 10)
                .padding(.vertical, 10)
            VStack(alignment: .leading, spacing: 0) {
                if page != .about {
                    Text(page.label)
                        .font(.system(size: 23, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 24)
                        .padding(.top, 18)
                        .padding(.bottom, 4)
                }
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(page)
                    .id(options.language)
            }
            .frame(maxWidth: 744)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 820, minHeight: page == .appearance ? 300 : 590)
        .environment(\.locale, options.language.locale)
        .preferredColorScheme(options.appearance.scheme)
        .transaction { if options.reduceMotion { $0.disablesAnimations = true } }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .history:
            HistorySettings(options: options, library: library, revision: revision,
                            onClear: onClear, onSizeLimit: onSizeLimit, onImport: onImport, onExport: onExport)
        case .about:
            AboutSettings(onWelcome: onWelcome)
        default:
            Form {
                switch page {
                case .general:
                    GeneralSettings(options: options, center: center, imageText: imageText)
                case .appearance:
                    AppearanceSettings(options: options)
                case .paste:
                    PasteSettings(options: options)
                case .shortcuts:
                    ShortcutSettings(center: center)
                    PanelKeyReference()
                case .privacy:
                    PrivacySettings(options: options)
                default:
                    EmptyView()
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .scrollContentBackground(.hidden)
        }
    }
}

private struct PreferencesSidebar: View {
    @Binding var selection: PreferencesPage
    @ObservedObject var options: Options
    @FocusState private var focused: PreferencesPage?
    @State private var hovered: PreferencesPage?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var highContrast: Bool { opaque || contrast == .increased }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image("Capybara").renderingMode(.original)
                    .resizable().frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                Text(Product.name).font(.system(size: 18, weight: .semibold))
            }
            .padding(.leading, 6)
            .padding(.bottom, 22)
            ForEach(PreferencesPage.allCases, id: \.self) { page in
                if page == .about {
                    Spacer(minLength: 16)
                    Button {
                        options.paused.toggle()
                    } label: {
                        HStack(spacing: 9) {
                            Circle().fill(options.paused ? .orange : .teal).frame(width: 7, height: 7)
                            Text(options.paused ? tr("На паузе", "Paused") : tr("Запись включена", "Recording"))
                                .font(.callout)
                            Spacer()
                            Image(systemName: options.paused ? "play.fill" : "pause.fill")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).frame(height: 35)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(options.paused ? tr("Продолжить запись", "Resume recording") : tr("Поставить на паузу", "Pause recording"))
                    Divider().padding(.horizontal, 8).padding(.vertical, 5)
                }
                item(page)
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 17)
        .padding(.bottom, 11)
        .background {
            let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
            if highContrast {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            } else if #available(macOS 26, *) {
                shape.fill(.primary.opacity(0.035)).glassEffect(.regular, in: shape)
                    .overlay(shape.strokeBorder(.primary.opacity(0.055), lineWidth: 0.8))
            } else {
                shape.fill(.regularMaterial).overlay(shape.strokeBorder(.primary.opacity(0.08)))
            }
        }
        .onMoveCommand { direction in
            guard direction == .up || direction == .down else { return }
            let items = PreferencesPage.allCases
            guard let index = items.firstIndex(of: focused ?? selection) else { return }
            let next = index + (direction == .up ? -1 : 1)
            guard items.indices.contains(next) else { return }
            selection = items[next]
            focused = selection
        }
    }

    private func item(_ page: PreferencesPage) -> some View {
        let selected = page == selection
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button { selection = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .frame(width: 19)
                    .accessibilityHidden(true)
                Text(page.label)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
            .contentShape(shape)
            .background {
                if selected {
                    if highContrast {
                        shape.fill(.primary.opacity(0.12)).overlay(shape.stroke(.primary, lineWidth: 1))
                    } else {
                        shape.fill(.primary.opacity(0.09))
                    }
                } else if hovered == page {
                    shape.fill(.primary.opacity(0.05))
                }
            }
        }
        .buttonStyle(.plain)
        .focused($focused, equals: page)
        .onHover { inside in
            if inside { hovered = page } else if hovered == page { hovered = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("preferences.\(page.rawValue)")
    }
}
