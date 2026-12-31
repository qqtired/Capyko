import SwiftUI

struct ShelfVaultView: View {
    @ObservedObject var vault: ShelfVault
    let metrics: ShelfMetrics

    var body: some View {
        Group {
            switch vault.phase {
            case .inactive:
                EmptyView()
            case .authenticating:
                ProgressView().controlSize(.small)
            case .moving(.unprotect):
                progress(tr("Снимаем защиту…", "Removing protection…"))
            case .moving:
                progress(tr("Защищаем карточки…", "Protecting cards…"))
            case .failed(let request, let message):
                prompt("lock.trianglebadge.exclamationmark", errorTitle(request), message, action: tr("Повторить", "Retry"))
            case .locked(let tab):
                prompt("touchid", tr("«\(tab.board.name)» под защитой", "“\(tab.board.name)” is locked"),
                       vault.deadlines[tab.id] != nil
                       ? tr("До конца таймера можно вернуться без пароля.", "Reopen without a password until the timer ends.")
                       : tr("Touch ID или пароль Mac откроет доску на 5 минут.", "Use Touch ID or your Mac password for 5 minutes of access."),
                       action: tr("Открыть", "Open"))
            case .open:
                if let editor = vault.editor { edit(editor) } else { empty }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .privacySensitive()
        .transaction { $0.disablesAnimations = true }
    }

    private func errorTitle(_ request: ShelfVault.Request) -> String {
        switch request {
        case .protect: tr("Не удалось защитить доску", "Couldn’t protect board")
        case .open: tr("Не удалось открыть доску", "Couldn’t open board")
        case .unprotect: tr("Не удалось снять защиту", "Couldn’t remove protection")
        }
    }

    private func progress(_ title: String) -> some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(title).font(.headline)
        }
    }

    private func prompt(_ symbol: String, _ title: String, _ subtitle: String, action: String) -> some View {
        VStack(spacing: metrics.height < 270 ? 5 : 10) {
            if metrics.vertical || metrics.height >= 270 {
                Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.orange)
            }
            Text(title).font(.headline).lineLimit(2)
            Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button(tr("К истории", "History")) { vault.returnToHistory() }
                Button(action) { vault.proceed() }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("vault.continue")
            }
            .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 18)
        .frame(maxWidth: 560)
        .padding(.bottom, 10)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "pin").font(.title2).foregroundStyle(.secondary)
            Text(tr("На доске пока пусто", "This board is empty")).font(.headline)
            Button(tr("Новый текст…", "New Text…")) { vault.beginEditor(.text) }
        }
    }

    private func edit(_ editor: ShelfVault.Editor) -> some View {
        let title = editor == .text ? tr("Новый текст", "New Text") : tr("Название", "Title")
        return VStack(spacing: 9) {
            VaultEditor(text: $vault.draft, label: title, singleLine: editor != .text)
                .frame(minHeight: 34, maxHeight: editor == .text ? .infinity : 36)
                .background(.background, in: RoundedRectangle(cornerRadius: 9))
            if let error = vault.editError { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button(tr("Отмена", "Cancel")) { vault.cancelEditor() }
                Button(tr("Сохранить", "Save")) { vault.saveEditor() }
                    .buttonStyle(.borderedProminent)
                    .disabled(editor == .text && vault.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(maxWidth: 640)
        .padding(.horizontal, 18)
        .padding(.bottom, 15)
    }
}
