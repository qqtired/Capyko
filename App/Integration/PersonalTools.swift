import Combine
import SwiftUI

extension Session {
    func installToolObservers(in tokens: inout Set<AnyCancellable>) {
        let center = NotificationCenter.default
        center.publisher(for: Notification.Name("Capyko.showSnippets"))
            .sink { [weak self] _ in self?.showSnippets() }.store(in: &tokens)
        center.publisher(for: Notification.Name("Capyko.protectCard"))
            .sink { [weak self] note in
                if let id = note.object as? UUID { self?.protectCard(id) }
            }.store(in: &tokens)
        center.publisher(for: Notification.Name("Capyko.protectBoard"))
            .sink { [weak self] note in
                if let id = note.object as? UUID { self?.protectBoard(id) }
            }.store(in: &tokens)
        vault.$isUnlocked.combineLatest(vault.$isUnlocking)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.snippets.refresh() }.store(in: &tokens)
    }

    func showSnippets() {
        guard !demo else { return }
        dismissForTool()
        if let snippetWindow {
            snippetWindow.level = toolsLevel
            snippetWindow.bringForward()
            return
        }
        let window = UtilityWindow(tr("Сниппеты", "Snippets"),
                                   content: SnippetPage(controller: snippets, options: options),
                                   size: .init(width: 800, height: 542), options: options, resizable: true)
        window.level = toolsLevel
        window.contentMinSize = .init(width: 680, height: 452)
        snippetWindow = window
        window.didClose = { [weak self] in self?.snippetWindow = nil }
        window.bringForward()
    }

    private func dismissForTool() {
        endTour(openHistory: false)
        closePreview()
        if !options.shelfPinned { hideShelf(restore: false, immediate: true) }
    }

    private var toolsLevel: NSWindow.Level {
        options.shelfPinned && model.isPresented ? .floating : .normal
    }

    func copyPrivate(_ value: ClipContent) -> Bool {
        guard vault.isUnlocked, vault.scope.map(vault.hasGrant(for:)) ?? true else { return false }
        pendingPaste?.cancel()
        copyTask?.cancel()
        do {
            try transfer.writeProtected(value)
            return true
        } catch { return false }
    }

    func privateBoards() -> VaultWindow {
        if let protectedWindow {
            protectedWindow.level = toolsLevel
            return protectedWindow
        }
        let window = VaultWindow(store: vault) { [weak self] value in
            self?.copyPrivate(value) ?? false
        }
        window.level = toolsLevel
        window.appearance = options.appearance.dark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
        protectedWindow = window
        return window
    }

    func showProtectedBoards() {
        guard !demo, !model.protection.busy else { return }
        model.protection.leave()
        closePreview()
        privateBoards().show()
    }

    private func protectCard(_ id: UUID) {
        guard !demo, !model.protection.active else { return }
        closePreview()
        privateBoards().showForMove { [weak self] board in
            guard let self else { throw CancellationError() }
            try await self.transferToVault(card: id, destination: board)
        }
    }

    private func protectBoard(_ id: UUID) {
        guard !demo, let board = model.header.boards.first(where: { $0.id == id }) else { return }
        model.protection.confirm(board)
    }

    func restoreFromVault(_ tab: VaultTab) async throws {
        guard vault.isUnlocked, vault.removalTarget == tab.id, archiveTask == nil, tool == nil else { throw ProtectionError.busy }
        await flushCapture()
        try Task.checkCancellation()
        let header = model.header
        guard vault.isUnlocked, vault.removalTarget == tab.id, archiveTask == nil, tool == nil,
              header.privateTab(tab.id) == tab,
              let saved = vault.boards.first(where: { $0.id == tab.id && $0.tab == tab }) else {
            throw LibraryError.missingBoard
        }
        let position = header.displayBoards.prefix { $0.id != tab.id }.filter { header.privateTab($0.id) == nil }.count
        let transfer = try await library.restoreBoard(saved, position: position)
        do {
            try Task.checkCancellation()
            guard vault.isUnlocked, vault.removalTarget == tab.id, vault.boards.contains(saved) else { throw VaultError.locked }
            try vault.removeBoard(tab.id)
        } catch {
            do { try await library.undoRestoration(transfer) }
            catch { model.refreshLists(); throw ProtectionError.incomplete }
            throw error
        }
        if !header.boards.contains(where: { $0.id == tab.id }) {
            header.boards.insert(tab.board, at: min(position, header.boards.count))
        }
        contentChanged(checkPolicy: false)
        model.refreshLists()
    }

    func transferToVault(card: UUID? = nil, destination: UUID? = nil, board: Board? = nil) async throws {
        guard vault.isUnlocked, archiveTask == nil, tool == nil else {
            throw ProtectionError.busy
        }
        await flushCapture()
        let batch: ProtectionBatch
        if let board {
            batch = try await library.protectionBatch(board: board.id)
            guard batch.board == board else { throw LibraryError.missingBoard }
        } else if let card {
            batch = try await library.protectionBatch(card: card)
        } else { throw LibraryError.missingClip }

        try Task.checkCancellation()
        guard vault.isUnlocked, archiveTask == nil, tool == nil else { throw ProtectionError.busy }
        pendingPaste?.cancel()
        copyTask?.cancel()
        closePreview()
        let undoAddition: () throws -> Void
        if let board {
            let index = model.header.displayBoards.firstIndex { $0.id == board.id }
            let tab = VaultTab(board: board, position: index)
            let id = try vault.createBoard(name: board.name, contents: batch.contents, metadata: batch.cards, tab: tab)
            undoAddition = { try self.vault.removeBoard(id) }
        } else if let destination, let value = batch.contents.first, let record = batch.cards.first {
            let id = try vault.add(value, to: destination, title: record.title, date: record.date)
            undoAddition = { try self.vault.removeEntry(id, from: destination) }
        } else { throw LibraryError.missingBoard }

        do {
            try await library.removeProtected(batch)
        } catch {
            // Never consider a failed cleanup a successful private transfer.
            do { try undoAddition() } catch { throw ProtectionError.incomplete }
            throw error
        }
        let ids = batch.cards.map(\.id)
        queue.forget(ids)
        let removed = Set(ids)
        latest.removeAll { removed.contains($0.id) }
        statusMenu?.removeAllItems()
        CardArtwork.forget(removed)
        model.redact(removed, board: board?.id)
        if let board { model.header.boards.removeAll { $0.id == board.id } }
        contentChanged(checkPolicy: false)
        model.refreshLists()
        if model.isPresented { model.update() }
    }
}

private enum ProtectionError: LocalizedError {
    case busy, incomplete

    var errorDescription: String? {
        switch self {
        case .busy:
            tr("Закройте редактор, дождитесь завершения импорта или экспорта и повторите попытку.",
               "Close the editor, wait for any import or export to finish and try again.")
        case .incomplete:
            tr("Перенос не завершён. Проверьте обычную и защищённую доски.",
               "Move incomplete. Check the original and protected boards.")
        }
    }
}
