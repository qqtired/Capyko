import SwiftUI

struct InspectorColorValue {
    let color: NSColor
    let hex: String
    let rgb: String

    init?(_ input: NSColor?) {
        guard let color = input?.usingColorSpace(.sRGB) else { return nil }
        let channels = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
            .map { Int((min(1, max(0, $0)) * 255).rounded()) }
        let opaque = channels[3] == 255
        self.color = color
        hex = "#" + channels.prefix(opaque ? 3 : 4).map { String(format: "%02X", $0) }.joined()
        let values = channels.prefix(3).map(String.init).joined(separator: ", ")
        let opacity = (Double(channels[3]) / 255).formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(0...3)))
        rgb = opaque ? "rgb(\(values))" : "rgba(\(values), \(opacity))"
    }
}

struct InspectorColor: View {
    @Binding var input: String
    var editing = false

    private var value: InspectorColorValue? { InspectorColorValue(ClipClassifier.color(input)) }

    var body: some View {
        VStack(spacing: 16) {
            if let value {
                Canvas { context, size in
                    for row in 0...Int(size.height / 10) {
                        for column in stride(from: row % 2, through: Int(size.width / 10), by: 2) {
                            let rect = CGRect(x: column * 10, y: row * 10, width: 10, height: 10)
                            context.fill(Path(rect), with: .color(.secondary.opacity(0.22)))
                        }
                    }
                }
                .overlay(Color(nsColor: value.color))
                .clipShape(.rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)) }
                .accessibilityLabel(value.hex)
            } else {
                Text(tr("Введите цвет в формате HEX, RGB или RGBA", "Enter a HEX, RGB or RGBA color"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.secondary)
            }
            if editing {
                HStack {
                    ColorPicker(tr("Цвет", "Color"), selection: Binding(
                        get: { value.map { Color(nsColor: $0.color) } ?? .clear },
                        set: { if let selection = InspectorColorValue(NSColor($0)) { input = selection.hex } }
                    ), supportsOpacity: true)
                    .labelsHidden()
                    TextField("#168BFF", text: $input)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: 260)
                        .accessibilityLabel(tr("Значение цвета", "Color value"))
                }
            }
            if let value {
                HStack(spacing: 20) {
                    Text(verbatim: value.hex).fontWeight(.semibold)
                    Text(verbatim: value.rgb).foregroundStyle(.secondary)
                }
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
            } else if !editing {
                Text(verbatim: input).textSelection(.enabled)
            }
        }
        .padding(20)
    }
}
