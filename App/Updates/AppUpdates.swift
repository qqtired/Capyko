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
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        VStack(spacing: 16) {
            Text(tr("Обновления Capyko", "Capyko updates")).font(.title2.bold())
            UpdateConsent()
            Text(tr("Раз в сутки Capyko проверяет GitHub. Если есть новая версия, приложение скачает её, проверит подпись и установит при выходе. История остаётся на Mac.",
                    "Capyko checks GitHub once a day. It downloads new releases, verifies the signature and installs on quit. History stays on this Mac."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(status).font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack { actions }
            }
        }
        .padding(28).frame(width: 440)
    }

    @ViewBuilder private var actions: some View {
        if case .ready = updates.phase {
            Button(tr("Отменить обновление", "Cancel update")) { updates.discard() }
            Button(tr("Завершить и обновить", "Quit and update")) { NSApp.terminate(nil) }
        } else {
            Button(tr("Проверить и подготовить", "Check and prepare")) { updates.check() }
                .disabled(updates.busy)
        }
        Button(tr("Готово", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
    }

    @Environment(\.dismiss) private var dismiss

    private var status: String {
        switch updates.phase {
        case .idle: tr("Установлена сборка \(Product.build)", "Installed build \(Product.build)")
        case .checking: tr("Проверяем выпуск…", "Checking for updates…")
        case .downloading(let n): tr("Скачиваем сборку \(n) на этом Mac…", "Downloading build \(n)…")
        case .ready(let n): tr("Сборка \(n) готова. После выхода откройте Capyko снова.",
                               "Build \(n) is ready. Open Capyko again after quitting.")
        case .current: tr("Установлена последняя версия.", "Capyko is up to date.")
        case .failed(.integrity): tr("Выпуск не прошёл проверку. Установка остановлена.",
                                     "Release verification failed. Installation stopped.")
        case .failed(.installation): tr("Не удалось заменить приложение. Проверьте права на папку «Программы».",
                                        "Could not replace the app. Check Applications folder permissions.")
        case .failed(.network): tr("Не удалось получить выпуск. Проверьте соединение и повторите попытку.",
                                   "Couldn’t fetch the release. Check your connection and try again.")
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
