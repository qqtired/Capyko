import SwiftUI

struct AppearanceSettings: View {
    @ObservedObject var options: Options

    var body: some View {
        Section(tr("Тема", "Theme")) {
            HStack(spacing: 14) {
                ForEach(DisplayMode.allCases, id: \.self) { mode in
                    themeButton(mode)
                }
            }
            .padding(.vertical, 6)
        }
        Section(tr("Карточки", "Cards")) {
            Toggle(tr("Показывать приложение", "Show source app"), isOn: $options.showSource)
            Toggle(tr("Показывать время копирования", "Show time copied"), isOn: $options.showTime)
        }
        Section(tr("Панель", "Panel")) {
            Picker(tr("Расположение", "Position"), selection: $options.shelfPosition) {
                ForEach(ShelfPosition.allCases, id: \.self) { position in
                    Text(position.title).tag(position)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.shelfPosition")
            LabeledContent(options.shelfPosition.isSide ? tr("Ширина панели", "Panel width") :
                            tr("Высота панели", "Panel height")) {
                if options.shelfExtent > 0 {
                    Text("\(Int(min(9999, options.shelfExtent))) pt").monospacedDigit().foregroundStyle(.secondary)
                    Button(tr("Сбросить", "Reset")) { options.shelfExtent = 0 }
                } else {
                    Text(options.shelfPosition.isSide ? tr("Потяните за внутренний край панели", "Drag the inner edge of the panel") :
                         tr("Потяните за верхний край панели", "Drag the top edge of the panel"))
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(tr("Показывать подсказки", "Show hints"), isOn: $options.showHints)
            Toggle(tr("Уменьшить движение", "Reduce motion"), isOn: $options.reduceMotion)
        }
    }

    private func themeButton(_ mode: DisplayMode) -> some View {
        let selected = mode == options.appearance
        let name = switch mode {
        case .system: tr("Как в системе", "System")
        case .light: tr("Светлая", "Light")
        case .dark: tr("Тёмная", "Dark")
        }
        return Button { options.appearance = mode } label: {
            VStack(spacing: 10) {
                ZStack {
                    if mode != .dark { sample(dark: false) }
                    if mode != .light {
                        sample(dark: true)
                            .mask {
                                HStack(spacing: 0) {
                                    if mode == .system { Color.clear }
                                    Color.black
                                }
                            }
                    }
                }
                .frame(height: 72)
                .clipShape(.rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 12).inset(by: -2)
                        .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1)
                }
                HStack(spacing: 5) {
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                    Text(name).fontWeight(selected ? .medium : .regular)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sample(dark: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                    Spacer()
                    Capsule().fill(.primary.opacity(0.46)).frame(height: 3)
                    Capsule().fill(.primary.opacity(0.22)).frame(height: 3).padding(.trailing, index == 1 ? 4 : 10)
                }
                .padding(6)
                .background(.background, in: .rect(cornerRadius: 6))
            }
        }
        .padding(12)
        .background(dark ? Color(white: 0.09) : Color(white: 0.89))
        .environment(\.colorScheme, dark ? .dark : .light)
        .accessibilityHidden(true)
    }
}
