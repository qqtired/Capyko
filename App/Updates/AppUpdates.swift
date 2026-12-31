import SwiftUI

@MainActor
final class AppUpdates: ObservableObject {
    static let shared = AppUpdates()
    enum Phase: Equatable {
        case idle, checking, downloading(Int), ready(Int), current, failed(UpdateFailure)
    }

    private let defaults: UserDefaults
    private let installed: URL
    private let current: Int
    private let enabledKey = "updates.binary.automatic"
    private let checkedKey = "updates.binary.lastCheck"
    private let failureKey = "updates.binary.failedSwap"
    private var timer: Timer?
    private var job: Task<Void, Never>?
    private var prepared: PreparedUpdate?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var automatic: Bool
    @Published private(set) var available = false
    var busy: Bool { job != nil }

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        installed = bundle.bundleURL
        current = Int(bundle.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        automatic = defaults.bool(forKey: enabledKey)
    }

    func start() {
        guard Bundle.main.bundleIdentifier == BinaryRelease.identifier, current > 0,
              installed.lastPathComponent == "Capyko.app",
              FileManager.default.urls(for: .applicationDirectory, in: [.userDomainMask, .localDomainMask])
                .contains(where: { $0.standardizedFileURL == installed.deletingLastPathComponent().standardizedFileURL })
        else { return }
        available = true
        if defaults.bool(forKey: failureKey) {
            phase = .failed(.installation)
            defaults.removeObject(forKey: failureKey)
        }
        if automatic { schedule() }
    }

    private func schedule() {
        timer?.invalidate()
        guard automatic, available, prepared == nil else { return }
        let last = defaults.object(forKey: checkedKey) as? Date ?? .distantPast
        let interval = max(1, min(86400, last.timeIntervalSinceNow + 86400))
        let next = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.automatic else { return }
                self.check()
            }
        }
        next.tolerance = min(300, interval / 10)
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    func setAutomatic(_ enabled: Bool) {
        guard available else { return }
        automatic = enabled
        defaults.set(enabled, forKey: enabledKey)
        if enabled { check() }
        else { cancel() }
    }

    func cancel() {
        timer?.invalidate()
        job?.cancel()
        job = nil
        prepared = nil
        phase = .idle
    }

    func discard() {
        cancel()
        schedule()
    }

    func check() {
        guard available, !busy, prepared == nil else { return }
        timer?.invalidate()
        phase = .checking
        job = Task {
            defer {
                if !Task.isCancelled {
                    job = nil
                    defaults.set(Date(), forKey: checkedKey)
                    schedule()
                }
            }
            do {
                guard let release = try await BinaryUpdate.check(after: current) else {
                    if !Task.isCancelled { phase = .current }
                    return
                }
                try Task.checkCancellation()
                phase = .downloading(release.build)
                let update = try await BinaryUpdate.prepare(release, for: installed)
                try Task.checkCancellation()
                prepared = update
                phase = .ready(release.build)
            } catch {
                if !Task.isCancelled { phase = .failed(error as? UpdateFailure ?? .network) }
            }
        }
    }

    func finish() {
        defer { cancel() }
        guard let prepared else { return }
        do { try prepared.install(replacing: current) }
        catch { defaults.set(true, forKey: failureKey) }
    }
}

struct UpdateSettings: View {
    let phase: AppUpdates.Phase
    @Binding var automatic: Bool
    let check: () -> Void
    let discard: () -> Void
    let install: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                statusIcon.frame(width: 20)
                Text(status)
                    .fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("updates.status")
                Spacer(minLength: 0)
                actions
            }
            .frame(minHeight: 44)
            .help(detail)
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary).frame(width: 20)
                Text(tr("Обновлять при выходе", "Update on quit"))
                Spacer()
                Toggle(tr("Обновлять при выходе", "Update on quit"), isOn: $automatic)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("updates.automatic")
            }
            .frame(minHeight: 44)
            .help(tr("Проверять раз в день и устанавливать обновления при выходе.",
                     "Check daily and install updates when you quit."))
        }
        .padding(.horizontal, 15)
        .frame(width: 420)
        .background(.primary.opacity(0.048), in: .rect(cornerRadius: 15))
    }

    @ViewBuilder private var statusIcon: some View {
        switch phase {
        case .checking, .downloading: ProgressView().controlSize(.small)
        case .ready: Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .current: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .idle: Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch phase {
        case .ready:
            Button(tr("Отменить", "Cancel"), action: discard)
                .buttonStyle(.borderless)
                .accessibilityLabel(tr("Отменить обновление", "Cancel update"))
                .accessibilityIdentifier("updates.cancel")
            Button(tr("Выйти и обновить", "Quit and update"), action: install)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("updates.install")
        case .failed:
            Button(tr("Повторить", "Retry"), action: check)
                .accessibilityIdentifier("updates.retry")
        case .idle, .current:
            Button(tr("Проверить", "Check now"), action: check)
                .accessibilityLabel(tr("Проверить обновления", "Check for updates"))
                .accessibilityIdentifier("updates.check")
        case .checking, .downloading: EmptyView()
        }
    }

    private var status: String {
        switch phase {
        case .idle: tr("Обновления", "Updates")
        case .checking: tr("Проверяем…", "Checking…")
        case .downloading(let n): tr("Загружаем Beta \(n)…", "Downloading Beta \(n)…")
        case .ready(let n): tr("Beta \(n) готова", "Beta \(n) is ready")
        case .current: tr("У вас последняя версия", "You’re up to date")
        case .failed(.network): tr("Не удалось подключиться", "Couldn’t connect")
        case .failed(.integrity): tr("Обновление не прошло проверку", "Update verification failed")
        case .failed(.installation): tr("Не удалось установить обновление", "Couldn’t install the update")
        }
    }

    private var detail: String {
        switch phase {
        case .ready:
            tr("После выхода откройте Capyko снова.", "Open Capyko again after quitting.")
        case .failed(.installation):
            tr("Проверьте доступ к папке «Программы».", "Check access to the Applications folder.")
        case .failed(.network):
            tr("Проверьте подключение к интернету.", "Check your internet connection.")
        case .idle, .current:
            tr("Проверить и загрузить новую версию, если она доступна.",
               "Check for an update and download it if available.")
        default: status
        }
    }
}

struct UpdateConsent: View {
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        Toggle(tr("Обновлять автоматически при выходе", "Automatically update on quit"),
               isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
        .toggleStyle(.checkbox)
    }
}
