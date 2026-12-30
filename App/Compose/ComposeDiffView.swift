import SwiftUI

struct ComposeDiffView: View {
    let diff: ComposeDiff?
    @State private var showWhitespace = false

    var body: some View {
        if let diff {
            if diff.identical {
                ContentUnavailableView(tr("Тексты совпадают", "Identical texts"), systemImage: "equal.circle")
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Text("1").frame(width: 34, alignment: .trailing)
                        Text("2").frame(width: 34, alignment: .trailing)
                        Spacer()
                        Toggle(tr("Пробелы и переносы", "Show whitespace"), isOn: $showWhitespace)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).frame(height: 39)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(diff.rows.indices, id: \.self) { index in
                                line(diff.rows[index])
                            }
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 6)
                    }
                }
            }
        } else {
            ContentUnavailableView(tr("Слишком много строк", "Too many lines"), systemImage: "text.line.last.and.arrowtriangle.forward",
                                   description: Text(tr("Можно сравнить до 1 000 строк в каждой записи.",
                                                        "Compare up to 1,000 lines per clip.")))
        }
    }

    private func line(_ row: ComposeDiff.Row) -> some View {
        let color: Color = row.old == nil ? .green : row.new == nil ? .red : .clear
        let text = showWhitespace
            ? row.text.replacingOccurrences(of: " ", with: "·").replacingOccurrences(of: "\t", with: "→   ")
            : row.text
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: row.old.map(String.init) ?? "")
                .foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
            Text(verbatim: row.new.map(String.init) ?? "")
                .foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
            Text(verbatim: row.sign).foregroundStyle(color).bold().frame(width: 12)
            Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if showWhitespace || (row.sign != " " && row.ending != "\n") {
                Text(verbatim: row.visibleEnding).font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(color.opacity(0.13))
    }
}
