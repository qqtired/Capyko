import Charts
import SwiftUI

private enum HistoryMetric: Hashable {
    case bytes, count

    func value(_ amount: HistoryAmount) -> Int {
        self == .bytes ? amount.bytes : amount.count
    }

    func display(_ amount: HistoryAmount) -> String {
        self == .bytes ? amount.size : amount.quantity
    }
}

private extension ClipType {
    var chartColor: Color {
        switch self {
        case .text: .blue
        case .link: .mint
        case .image: .indigo
        case .files: .orange
        case .color: .pink
        case .code: .cyan
        }
    }
}

struct HistoryChart: View {
    let usage: HistoryUsage
    let requestClear: (ClipType?) -> Void

    @State private var metric = HistoryMetric.bytes
    @State private var hover: ClipType?

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 20) {
                summary(tr("Вся история", "All history"), amount: usage.total)
                Divider().frame(height: 41)
                summary(tr("Защищено", "Protected"), amount: usage.protected, locked: true)
                Spacer(minLength: 0)
                Picker(tr("Показатель", "Measure"), selection: $metric) {
                    Text(tr("Объём", "Size")).tag(HistoryMetric.bytes)
                    Text(tr("Количество", "Count")).tag(HistoryMetric.count)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 168)
            }
            Divider()
            HStack(spacing: 20) {
                ring
                    .frame(width: 184, height: 184)
                VStack(spacing: 1) {
                    HStack(spacing: 8) {
                        Text(tr("Можно удалить", "Can be cleared")).frame(maxWidth: .infinity, alignment: .leading)
                        Text(tr("Копий", "Copies")).frame(width: 57, alignment: .trailing)
                        Text(tr("Объём", "Size")).frame(width: 88, alignment: .trailing)
                        Color.clear.frame(width: 23, height: 1)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 3)
                    ForEach(ClipType.allCases, id: \.self) { kind in
                        row(kind)
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                if usage.clearable.count == 0 {
                    Text(usage.total.count == 0 ? tr("История пока пуста.", "History is empty.")
                         : tr("Все копии защищены.", "All copies are protected."))
                } else {
                    Text(tr("Избранное и копии на досках сохранятся.", "Favorites and copies on boards will be kept."))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(tr("Очистить историю…", "Clear History…"), role: .destructive) { requestClear(nil) }
                    .disabled(usage.clearable.count == 0)
            }
            .foregroundStyle(.secondary)
            .font(.callout)
        }
        .padding(10)
    }

    private func summary(_ title: String, amount: HistoryAmount, locked: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if locked { Image(systemName: "lock.fill").imageScale(.small) }
                Text(title)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(amount.quantity).font(.system(size: 21, weight: .semibold, design: .rounded))
                Text(amount.size).font(.callout).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var ring: some View {
        let selected = hover.flatMap { metric.value(usage.amount(for: $0)) > 0 ? $0 : nil }
        let amount = usage.amount(for: selected)
        return ZStack {
            if metric.value(usage.clearable) == 0 {
                Circle().strokeBorder(.quaternary, lineWidth: 16).padding(6)
            } else {
                Chart(ClipType.allCases, id: \.self) { kind in
                    let value = metric.value(usage.amount(for: kind))
                    if value > 0 {
                        SectorMark(angle: .value(kind.label, value), innerRadius: .ratio(0.76),
                                   outerRadius: .ratio(selected == kind ? 1 : 0.94), angularInset: 0.8)
                            .cornerRadius(3)
                            .foregroundStyle(kind.chartColor.opacity(selected == nil || selected == kind ? 1 : 0.32))
                    }
                }
                .chartLegend(.hidden)
                .accessibilityHidden(true)
            }
            VStack(spacing: 3) {
                Text(selected?.label ?? tr("Можно удалить", "Can be cleared"))
                    .font(.callout).foregroundStyle(.secondary)
                Text(metric.display(amount))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(metric == .bytes ? amount.copies : amount.size)
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.66)
            .padding(.horizontal, 27)
            .accessibilityElement(children: .combine)
        }
    }

    private func row(_ kind: ClipType) -> some View {
        let amount = usage.amount(for: kind)
        return HStack(spacing: 8) {
            Circle().fill(kind.chartColor).frame(width: 9, height: 9)
                .opacity(amount.count == 0 ? 0.36 : 1)
            Text(kind.label)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(amount.quantity)
                .fontWeight(metric == .count ? .medium : .regular)
                .frame(width: 57, alignment: .trailing)
            Text(amount.size)
                .fontWeight(metric == .bytes ? .medium : .regular)
                .frame(width: 88, alignment: .trailing)
            Button { requestClear(kind) } label: {
                Image(systemName: "trash").frame(width: 23, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(amount.count == 0)
            .help(tr("Очистить «\(kind.label)»…", "Clear “\(kind.label)”…"))
            .accessibilityLabel(tr("Очистить «\(kind.label)»", "Clear “\(kind.label)”"))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.78)
        .monospacedDigit()
        .foregroundStyle(amount.count == 0 ? .secondary : .primary)
        .padding(.horizontal, 6)
        .frame(height: 29)
        .contentShape(Rectangle())
        .background {
            if hover == kind { RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(0.06)) }
        }
        .onHover { inside in
            if inside { hover = kind } else if hover == kind { hover = nil }
        }
    }
}
