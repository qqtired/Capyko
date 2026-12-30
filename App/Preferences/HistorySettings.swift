import SwiftUI

private extension Expiry {
    var duration: String {
        switch self {
        case .day: tr("1 день", "1 day")
        case .week: tr("1 неделя", "1 week")
        case .month: tr("1 месяц", "1 month")
        case .quarter: tr("3 месяца", "3 months")
        case .forever: tr("Бессрочно", "Forever")
        }
    }
}

private enum HistoryConfirmation {
    case clear(ClipType?, HistoryAmount, Int64)
    case policy(HistoryPolicyChange)

    var title: String {
        switch self {
        case .clear(let kind?, _, _): tr("Очистить «\(kind.label)»?", "Clear “\(kind.label)”?")
        case .clear(nil, _, _): tr("Очистить историю?", "Clear history?")
        case .policy(.expiry(let expiry)): tr("Срок хранения — \(expiry.duration)?", "Keep copies for \(expiry.duration)?")
        case .policy(.limit(let value)):
            tr("Ограничить число копий до \(value)?", "Limit history to \(value) copies?")
        }
    }

    var message: String {
        let detail = switch self {
        case .clear(_, let amount, _):
            tr("\(amount.copies) (\(amount.size)). Отменить удаление нельзя.",
               "Permanently delete \(amount.copies) (\(amount.size)).")
        case .policy(.expiry):
            tr("Старые копии за пределами нового срока будут удалены безвозвратно.",
               "Copies older than this will be permanently removed.")
        case .policy(.limit):
            tr("Лишние копии будут удалены безвозвратно, начиная с самых старых.",
               "Excess copies will be permanently removed, oldest first.")
        }
        return detail + " " + tr("Избранное и копии на досках сохранятся.",
                                 "Favorites and copies on boards will be kept.")
    }

    var button: String {
        switch self {
        case .clear: tr("Удалить", "Delete")
        case .policy: tr("Применить", "Apply")
        }
    }
}

struct HistorySettings: View {
    @ObservedObject var options: Options
    let library: ClipLibrary
    let revision: Int
    let onClear: (ClipType?, Int64) async throws -> Int
    let onSizeLimit: (HistorySizePlan) async throws -> Void
    let onImport: () -> Void
    let onExport: () -> Void

    @State private var usage: HistoryUsage?
    @State private var readFailed = false
    @State private var clearing = false
    @State private var request: HistoryConfirmation?
    @State private var notice: String?
    @State private var reload = 0
    @State private var editingLimit = false

    var body: some View {
        Form {
            Section {
                if let usage {
                    HistoryChart(usage: usage) { kind in
                        request = .clear(kind, usage.amount(for: kind), usage.changeNumber)
                    }
                    .disabled(clearing)
                } else if readFailed {
                    HStack {
                        Text(tr("Не удалось прочитать историю.", "Couldn’t read history."))
                        Spacer()
                        Button(tr("Повторить", "Try Again")) { reload += 1 }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 140)
                }
                if let notice {
                    HStack {
                        Text(notice).foregroundStyle(.secondary)
                        Spacer()
                        Button { self.notice = nil } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(tr("Закрыть", "Dismiss"))
                    }
                }
            }
            retention
                .disabled(clearing)
            Section {
                HStack {
                    Label(tr("Архив истории", "History archive"), systemImage: "archivebox")
                    Spacer()
                    Button(tr("Импорт…", "Import…"), action: onImport)
                    Button(tr("Экспорт…", "Export…"), action: onExport)
                }
                .disabled(clearing)
            } footer: {
                Text(tr("Архив содержит копии и доски без шифрования. Для файлов сохраняются только пути. Можно импортировать JSON из Copy.",
                        "The archive includes copies and boards without encryption. Files are saved as paths only. You can import Copy JSON exports."))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task(id: [revision, reload]) { await refresh() }
        .sheet(isPresented: $editingLimit) {
            HistorySizeEditor(library: library, revision: revision, current: options.maxBytes,
                              confirm: onSizeLimit, disable: { options.maxBytes = 0 })
        }
        .onChange(of: revision) { _, _ in
            if case .clear = request {
                request = nil
                notice = tr("История изменилась. Проверьте данные и повторите очистку.",
                            "History changed. Review the updated figures before clearing.")
            }
        }
        .alert(request?.title ?? "", isPresented: Binding(
            get: { request != nil }, set: { if !$0 { request = nil } }
        ), presenting: request) { action in
            Button(action.button, role: .destructive) {
                switch action {
                case .clear(let kind, _, let token): clear(kind, changeNumber: token)
                case .policy(let change): apply(change)
                }
            }
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
        } message: { action in
            Text(action.message)
        }
    }

    private var retention: some View {
        Section {
            Picker(tr("Срок хранения", "Keep copies for"), selection: Binding(
                get: { options.expiry }, set: { propose(.expiry($0)) }
            )) {
                ForEach(Expiry.allCases, id: \.self) { expiry in
                    Text(expiry.duration).tag(expiry)
                }
            }
            Picker(tr("Лимит копий", "History limit"), selection: Binding(
                get: { options.maxCount }, set: { propose(.limit($0)) }
            )) {
                Text(tr("Без ограничений", "Unlimited")).tag(0)
                ForEach(limits, id: \.self) { value in
                    Text(value, format: .number).tag(value)
                }
            }
            LabeledContent(tr("Лимит объёма", "Storage limit")) {
                Button { editingLimit = true } label: {
                    HStack(spacing: 8) {
                        Text(options.maxBytes == 0 ? tr("Без ограничений", "Unlimited")
                             : HistorySizePlan.label(options.maxBytes))
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.sizeLimit")
            }
            if let usage, options.maxBytes > 0, usage.protected.bytes > options.maxBytes {
                Label(tr("Защищённые копии занимают больше лимита. Они останутся в истории.",
                         "Protected copies alone exceed the limit. They will be kept."), systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text(tr("Автоочистка", "Automatic cleanup"))
        } footer: {
            Text(tr("Защищённые копии входят в лимит и могут его превышать. Объём рассчитан по содержимому копий.",
                    "Protected copies count toward the limit and can exceed it. Sizes reflect the contents of saved copies."))
        }
    }

    private var limits: [Int] {
        Set([100, 250, 500, 1_000, 2_500, 5_000, 10_000, 25_000, 50_000, options.maxCount])
            .filter { $0 > 0 }.sorted()
    }

    private func propose(_ change: HistoryPolicyChange) {
        if change.tightens(expiry: options.expiry, limit: options.maxCount) {
            request = .policy(change)
        } else {
            apply(change)
        }
    }

    private func apply(_ change: HistoryPolicyChange) {
        notice = nil
        switch change {
        case .expiry(let expiry): options.expiry = expiry
        case .limit(let value): options.maxCount = value
        }
    }

    private func refresh() async {
        do {
            let current = try await library.historyUsage()
            guard !Task.isCancelled else { return }
            usage = current
            readFailed = false
        } catch {
            guard !Task.isCancelled else { return }
            usage = nil
            readFailed = true
        }
    }

    private func clear(_ kind: ClipType?, changeNumber: Int64) {
        clearing = true
        notice = nil
        Task { @MainActor in
            do {
                let removed = try await onClear(kind, changeNumber)
                notice = tr("Удалено копий — \(removed).", "Copies removed — \(removed).")
            } catch {
                notice = tr("Не удалось очистить историю. Проверьте данные и повторите попытку.",
                            "Couldn’t clear history. Check the updated figures and try again.")
            }
            reload += 1
            clearing = false
        }
    }
}
