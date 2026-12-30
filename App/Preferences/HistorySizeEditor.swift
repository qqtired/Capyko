import SwiftUI

struct HistorySizePlan: Equatable, Sendable {
    let limit: Int
    let usage: HistoryUsage
    let otherChanges: Int
    let removal: HistoryAmount
    var retained: HistoryAmount {
        .init(count: usage.total.count - removal.count, bytes: usage.total.bytes - removal.bytes)
    }

    static func parse(_ input: String) -> Int? {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              parts.count == 1 || (1...3).contains(parts[1].count),
              let value = Double(normalized), value >= 0.001, value <= 1_000_000 else { return nil }
        return Int((value * 1_000_000_000).rounded())
    }

    static func number(_ bytes: Int) -> String {
        (Double(bytes) / 1e9).formatted(.number.locale(AppLanguage.current.locale)
            .grouping(.never).precision(.fractionLength(0...3)))
    }

    static func label(_ bytes: Int) -> String { number(bytes) + tr(" ГБ", " GB") }
}

struct HistorySizeEditor: View {
    let library: ClipLibrary
    let revision: Int
    let current: Int
    let confirm: (HistorySizePlan) async throws -> Void
    let disable: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var input: String
    @State private var plan: HistorySizePlan?
    @State private var requested: HistorySizePlan?
    @State private var attempted = false
    @State private var busy = false
    @State private var reload = 0
    @State private var message: String?

    init(library: ClipLibrary, revision: Int, current: Int, confirm: @escaping (HistorySizePlan) async throws -> Void,
         disable: @escaping () -> Void) {
        self.library = library
        self.revision = revision
        self.current = current
        self.confirm = confirm
        self.disable = disable
        _input = State(initialValue: HistorySizePlan.number(current > 0 ? current : 2_000_000_000))
    }

    private var bytes: Int? { HistorySizePlan.parse(input) }
    private var ready: HistorySizePlan? { plan?.limit == bytes ? plan : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Объём истории", "History storage")).font(.title2.bold())
            HStack(spacing: 8) {
                TextField("2", text: $input).frame(width: 82)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(tr("Лимит в гигабайтах", "Limit in gigabytes"))
                Text(tr("ГБ", "GB"))
                Spacer()
                ForEach([500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000, 10_000_000_000], id: \.self) { size in
                    Button(HistorySizePlan.number(size)) { input = HistorySizePlan.number(size) }
                        .tint(bytes == size ? Color.accentColor : nil)
                        .accessibilityLabel(HistorySizePlan.label(size))
                }
            }
            Group {
                if let ready {
                    SizePreview(plan: ready)
                } else if bytes == nil {
                    Text(tr("Укажите объём от 0,001 ГБ. Можно ввести до трёх знаков после запятой.",
                            "Enter at least 0.001 GB, using up to three decimal places."))
                        .foregroundStyle(.secondary)
                } else if attempted {
                    Button(tr("Повторить расчёт", "Try again")) { reload += 1 }
                } else { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            if let message { Text(message).font(.callout).foregroundStyle(.orange) }
            Text(tr("При превышении лимита Capyko будет удалять самые старые копии. Избранное и карточки на досках сохранятся. Считается объём содержимого.",
                    "Capyko will remove the oldest copies when the limit is exceeded. Favorites and cards on boards are kept. Sizes reflect saved content."))
                .fixedSize(horizontal: false, vertical: true).font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                if current > 0 {
                    Button(tr("Снять лимит", "Remove limit")) { disable(); dismiss() }
                }
                Spacer()
                Button(tr("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Применить", "Apply")) {
                    guard let ready else { return }
                    if ready.removal.count > 0 { requested = ready }
                    else { apply(ready) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ready == nil || bytes == current)
            }
        }
        .padding(22)
        .frame(width: 490)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .task(id: [revision, bytes ?? -1, reload]) { await refresh() }
        .onChange(of: revision) {
            guard !busy else { return }
            requested = nil
            message = tr("История изменилась. Проверьте новый расчёт.", "History changed. Review the new estimate.")
        }
        .alert(tr("Применить лимит и удалить копии?", "Apply limit and delete copies?"),
               isPresented: Binding(get: { requested != nil }, set: { if !$0 { requested = nil } }),
               presenting: requested) { snapshot in
            Button(tr("Удалить и применить", "Delete and apply"), role: .destructive) { apply(snapshot) }
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
        } message: { snapshot in
            let amount = snapshot.removal.copies + " · " + snapshot.removal.size
            Text(tr("Будет удалено безвозвратно — \(amount). Защищённые копии останутся.",
                    "Permanently remove \(amount). Protected copies will stay."))
        }
    }

    private func refresh() async {
        plan = nil
        attempted = false
        guard let bytes else { return }
        do {
            let next = try await library.previewSizeLimit(bytes)
            guard !Task.isCancelled else { return }
            plan = next
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
            attempted = true
        }
    }

    private func apply(_ value: HistorySizePlan) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await confirm(value)
                dismiss()
            } catch {
                message = error is HistoryConflict ? tr("История изменилась. Проверьте новый расчёт.",
                                                       "History changed. Review the new estimate.") : error.localizedDescription
                reload += 1
            }
        }
    }
}

struct SizePreview: View {
    let plan: HistorySizePlan
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let retained = plan.retained
            HStack {
                amount(tr("Останется", "Remaining"), retained)
                amount(tr("Будет удалено", "To remove"), plan.removal)
            }
            GeometryReader { frame in
                let ratio = Double(retained.bytes) / Double(max(1, plan.usage.total.bytes))
                ZStack(alignment: .leading) {
                    Capsule().fill(plan.removal.count == 0 ? Color.secondary.opacity(0.14) : Color.orange)
                    Capsule().fill(.teal).frame(width: frame.size.width * ratio)
                }
            }
            .frame(height: 8)
            Label(tr("Защищено", "Protected") + " · " + plan.usage.protected.copies + " · " + plan.usage.protected.size,
                  systemImage: "lock.fill").font(.callout).foregroundStyle(.secondary)
            if plan.usage.protected.bytes > plan.limit {
                Text(tr("Защищённые копии превышают лимит. Для новых копий места не останется.",
                        "Protected items exceed the limit. New copies won’t fit."))
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func amount(_ label: String, _ value: HistoryAmount) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value.size).font(.title.bold()).monospacedDigit()
            Text(value.copies).font(.callout)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
