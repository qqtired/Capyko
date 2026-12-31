import SwiftUI
import UniformTypeIdentifiers

private struct PreferencesHost: View {
    @ObservedObject var session: Session
    @ObservedObject var options: Options

    var body: some View {
        PreferencesView(options: options, center: session.shortcuts, library: session.library, imageText: session.imageText,
                        revision: session.revision, onClear: { try await session.clear($0, changeNumber: $1) },
                        onSizeLimit: { try await session.applySizeLimit($0) },
                        onImport: { session.archive(importing: true) },
                        onExport: { session.archive(importing: false) },
                        onWelcome: { session.showTour() }, page: $session.settingsPage)
    }
}

struct AppearanceLayout {
    let previousFrame: CGRect
    let minimum: CGSize
    let shelfWasOpen: Bool

    // Reserve space for the normal card strip. The settings form scrolls on
    // short displays, so no part of it has to sit underneath the floating panel.
    static func frame(_ preferred: CGRect, above shelf: CGRect, in visible: CGRect,
                      position: ShelfPosition = .bottom) -> CGRect {
        if position.isSide {
            let left = position == .left ? shelf.maxX + 12 : visible.minX
            let right = position == .right ? shelf.minX - 12 : visible.maxX
            let width = min(preferred.width, max(1, right - left))
            let height = min(preferred.height, visible.height)
            return CGRect(x: min(max(left, preferred.minX), right - width),
                          y: min(max(visible.minY, preferred.minY), visible.maxY - height),
                          width: width, height: height)
        }
        let bottom = shelf.maxY + 12
        let height = min(preferred.height, max(1, visible.maxY - bottom - 8))
        let width = min(preferred.width, visible.width)
        return CGRect(x: min(max(visible.minX, preferred.minX), visible.maxX - width),
                      y: min(max(bottom, preferred.minY), visible.maxY - height - 8),
                      width: width, height: height)
    }
}

extension Session {
    func showSettings() {
        endTour(openHistory: false)
        if appearanceLayout == nil && !options.shelfPinned { hideShelf(restore: false, immediate: true) }
        else { closePreview() }
        if let settings { settings.bringForward(); return }
        let window = UtilityWindow(tr("Настройки", "Settings"),
                                   content: PreferencesHost(session: self, options: options),
                                   size: .init(width: 940, height: 718), options: options, resizable: true)
        settings = window
        if options.shelfPinned && model.isPresented { window.level = .floating }
        window.screenChanged = { [weak self] in self?.arrangeAppearancePreview() }
        window.didClose = { [weak self] in
            self?.settingsPage = .general
            self?.settings = nil
        }
        window.bringForward()
    }

    func updateAppearancePreview() {
        guard let settings else { return }
        if settingsPage == .appearance {
            guard appearanceLayout == nil else { return }
            appearanceLayout = AppearanceLayout(previousFrame: settings.frame, minimum: settings.minSize,
                                                shelfWasOpen: model.isPresented)
            pendingPaste?.cancel()
            if options.showExamplesWhileEmpty && !model.isPresented {
                arrangeAppearancePreview()
                presentSamples(.appearance)
                return
            }
            if !model.isPresented {
                hideShelf(restore: false, immediate: true) // cancel any pending opening
                model.masked = options.hideDuringScreenSharing
                model.open()
            }
            panel.hidesOnDeactivate = !options.shelfPinned
            panel.companion = settings
            model.hints = options.showHints
            arrangeAppearancePreview()
            if settings.isVisible && (appearanceLayout?.shelfWasOpen == false || !panel.isVisible) {
                panel.present(options: options, alongside: settings)
            }
        } else if let layout = appearanceLayout {
            if samplePurpose == .appearance { endTour(openHistory: false) }
            appearanceLayout = nil
            panel.companion = nil
            panel.hidesOnDeactivate = false
            model.hints = false
            if !layout.shelfWasOpen && !options.shelfPinned { hideShelf(restore: false, immediate: true) }
            else if model.isPresented, let screen = panel.screen {
                panel.align(options: options, on: screen)
                if !offline && !layout.shelfWasOpen { observeOutside() }
            }
            settings.minSize = layout.minimum
            settings.setFrame(settings.constrainFrameRect(layout.previousFrame, to: settings.screen), display: true)
        }
    }

    func arrangeAppearancePreview(height: CGFloat? = nil) {
        guard let layout = appearanceLayout, let settings, let screen = settings.screen else { return }
        let area = screen.visibleFrame
        let position = options.shelfPosition
        let shelf = FloatingShelf.placement(visible: area, height: height ?? options.shelfExtent,
                                            reserved: position.isSide ? layout.minimum.width : 330, position: position)
        let frame = AppearanceLayout.frame(layout.previousFrame, above: shelf, in: area, position: position)
        settings.minSize = CGSize(width: min(layout.minimum.width, frame.width), height: min(layout.minimum.height, frame.height))
        if settings.frame != frame { settings.setFrame(frame, display: true) }
        let shelfPanel = samplePurpose == .appearance ? tour?.panel : panel
        if height == nil { shelfPanel?.align(options: options, on: screen) }
    }

    func applySizeLimit(_ plan: HistorySizePlan) async throws {
        await flushCapture()
        try await library.confirmSizeLimit(plan)
        options.maxBytes = plan.limit
        contentChanged(checkPolicy: false)
        model.update()
        await refreshQueue()
    }

    func clear(_ kind: ClipType?, changeNumber: Int64) async throws -> Int {
        let number = try await library.clearConfirmed(kind, changeNumber: changeNumber)
        contentChanged()
        model.update()
        await refreshQueue()
        return number
    }

    func confirmClear() {
        Task {
            do {
                let usage = try await library.historyUsage()
                try await confirmClear(usage)
            } catch { model.report(error) }
        }
    }

    private func confirmClear(_ usage: HistoryUsage) async throws {
        let alert = NSAlert()
        alert.messageText = tr("Очистить историю?", "Clear history?")
        alert.informativeText = tr("Избранное и карточки на досках останутся. Другие записи будут удалены без возможности отмены.",
                                   "Favorites and items on boards will stay. Other items will be removed permanently.")
        alert.informativeText = usage.clearable.copies + " · " + usage.clearable.size + "\n" + alert.informativeText
        alert.addButton(withTitle: tr("Отмена", "Cancel"))
        alert.addButton(withTitle: tr("Очистить", "Clear")).hasDestructiveAction = true
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            Task {
                do {
                    let n = try await clear(nil, changeNumber: usage.changeNumber)
                    notice(tr("Удалено: \(n)", "Removed: \(n)"))
                } catch { model.report(error) }
            }
        }
    }

    func archive(importing: Bool) {
        guard archiveTask == nil else { notice(tr("Операция уже выполняется", "An operation is already running")); return }
        NSApp.activate()
        let panel: NSSavePanel
        if importing {
            let open = NSOpenPanel()
            open.canChooseDirectories = false
            open.allowsMultipleSelection = false
            open.message = tr("Объединить архив Capyko или экспорт Copy в формате JSON с историей на этом Mac. После импорта действуют ваши правила автоочистки.",
                              "Merge a Capyko archive or a Copy JSON export with this Mac’s history. Your retention settings apply after import.")
            panel = open
        } else {
            panel = NSSavePanel()
            panel.nameFieldStringValue = "Capyko-\(Date().ISO8601Format().prefix(10)).capyko"
            panel.message = tr("Архив содержит все копии без шифрования. Сохраните его в надёжном месте.",
                               "The archive contains all items without encryption. Store it somewhere safe.")
        }
        if let type = UTType(filenameExtension: "capyko") { panel.allowedContentTypes = importing ? [type, .json] : [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let progress = NSPanel(contentRect: .init(x: 0, y: 0, width: 370, height: 136),
                               styleMask: [.titled], backing: .buffered, defer: false)
        progress.isReleasedWhenClosed = false
        progress.title = Product.name
        progress.contentView = NSHostingView(rootView: ArchiveActivity(importing: importing) { [weak self] in
            self?.archiveTask?.cancel()
        })
        progress.apply(options)
        progress.center()
        progress.makeKeyAndOrderFront(nil)
        progressWindow = progress
        archiveTask = Task {
            defer {
                progress.orderOut(nil)
                progressWindow = nil
                archiveTask = nil
            }
            do {
                if importing {
                    let result = try await restoreArchive(url)
                    progress.orderOut(nil)
                    let report = NSAlert()
                    report.messageText = tr("Импорт завершён", "Import complete")
                    report.informativeText = result
                    report.runModal()
                } else {
                    try await library.exportArchive(to: url)
                    notice(tr("Архив сохранён", "Archive saved"))
                }
            } catch {
                progress.orderOut(nil)
                guard !Task.isCancelled else {
                    notice(tr("Операция отменена", "Operation canceled"))
                    return
                }
                let alert = NSAlert(error: error)
                alert.messageText = importing ? tr("Импорт не выполнен", "Import failed") : tr("Экспорт не выполнен", "Export failed")
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: tr("Закрыть", "Close"))
                alert.addButton(withTitle: tr("Повторить", "Retry"))
                if alert.runModal() == .alertSecondButtonReturn {
                    Task { self.archive(importing: importing) }
                }
            }
        }
    }
}

private struct ArchiveActivity: View {
    let importing: Bool
    let cancel: () -> Void
    @State private var cancelling = false

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ProgressView().controlSize(.small)
                Text(cancelling ? tr("Отмена…", "Canceling…") : importing
                     ? tr("Импорт истории…", "Importing history…") : tr("Создание архива…", "Preparing archive…"))
                    .font(.headline)
            }
            Button(tr("Отмена", "Cancel")) { cancelling = true; cancel() }
                .disabled(cancelling)
        }
        .frame(width: 370, height: 136)
    }
}

extension Session {
    func restoreArchive(_ url: URL) async throws -> String {
        let added: Int
        var extra = ""
        if url.pathExtension.lowercased() == "json" {
            let result = try await library.importLegacy(from: url)
            added = result.added
            if result.skipped + result.missing > 0 {
                extra = tr("\nПропущено карточек: \(result.skipped). Не найдено связей с досками: \(result.missing).",
                           "\nSkipped cards: \(result.skipped). Unresolved board links: \(result.missing).")
            }
        } else {
            added = try await library.importArchive(from: url, reservedBoards: Set(vault.tabs.map(\.id)))
        }
        // The merge has committed. Report any later cleanup failure separately.
        defer {
            contentChanged(checkPolicy: false)
            model.refreshLists()
            model.update()
        }
        do {
            let removed = try await enforceRetention()
            let count = try await library.stats().count
            await refreshQueue()
            return tr("Добавлено: \(added). Автоочистка удалила: \(removed). Сейчас в истории: \(count).",
                      "Added: \(added). Removed by retention: \(removed). Now in history: \(count).") + extra
        } catch {
            return tr("Добавлено: \(added). Не удалось проверить автоочистку. ", "Added: \(added). Could not verify retention. ")
                + error.localizedDescription + extra
        }
    }
}
