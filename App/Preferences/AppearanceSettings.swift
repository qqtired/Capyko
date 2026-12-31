import SwiftUI

enum ShelfPalette {
    static var colors: [(hex: String, name: String)] {
        [("", tr("Системный фон", "System background")),
         ("#64748B", tr("Графит", "Graphite")), ("#3673EF", tr("Сапфир", "Sapphire")),
         ("#009D92", tr("Мята", "Mint")), ("#8B5CF6", tr("Сирень", "Lilac")),
         ("#DA457D", tr("Роза", "Rose")), ("#F48A30", tr("Мандарин", "Mandarin"))]
    }

    static func hex(_ color: Color) -> String? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }

    // Preserve foreground contrast even for white in dark mode and vice versa.
    static func background(_ hex: String, dark: Bool) -> Color {
        let neutral = dark ? 0.075 : 0.985
        guard let rgb = UInt32(hex.dropFirst(), radix: 16) else { return Color(white: dark ? 0.09 : 0.89) }
        func channel(_ shift: Int) -> Double {
            let component = Double((rgb >> shift) & 255) / 255
            return neutral + (component - neutral) * (dark ? 0.29 : 0.24)
        }
        return Color(red: channel(16), green: channel(8), blue: channel(0))
    }
}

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
            LabeledContent(tr("Цвет панели", "Panel color")) {
                HStack(spacing: 9) {
                    ForEach(ShelfPalette.colors, id: \.hex) { tint in
                        let selected = options.shelfTint == tint.hex
                        Button { options.shelfTint = tint.hex } label: {
                            ZStack {
                                Circle().fill(tint.hex.isEmpty ? Color.secondary.opacity(0.13) : BoardTint.color(tint.hex))
                                if tint.hex.isEmpty {
                                    Image(systemName: "circle.lefthalf.filled").font(.system(size: 14))
                                } else if selected {
                                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                }
                            }
                            .frame(width: 23, height: 23)
                            .overlay { if selected { Circle().strokeBorder(.primary.opacity(0.7), lineWidth: 1.6).padding(-3) } }
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tint.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(tint.name)
                    }
                    Divider().frame(height: 22).padding(.horizontal, 3)
                    ColorPicker(tr("Свой цвет", "Custom color"), selection: Binding(get: {
                        BoardTint.color(options.shelfTint.isEmpty ? "#84848A" : options.shelfTint)
                    }, set: { color in
                        if let value = ShelfPalette.hex(color) { options.shelfTint = value }
                    }), supportsOpacity: false)
                        .fixedSize()
                        .accessibilityIdentifier("settings.customPanelColor")
                }
                .padding(.vertical, 5)
            }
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
        .background(ShelfPalette.background(options.shelfTint, dark: dark))
        .environment(\.colorScheme, dark ? .dark : .light)
        .accessibilityHidden(true)
    }
}
