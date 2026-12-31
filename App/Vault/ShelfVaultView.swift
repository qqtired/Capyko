import SwiftUI

struct ShelfVaultView: View {
    @ObservedObject var vault: ShelfVault
    let metrics: ShelfMetrics
    let singleClick: Bool

    var body: some View {
        Group {
            switch vault.phase {
            case .inactive:
                EmptyView()
            case .authenticating, .returning:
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
                cards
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

    @ViewBuilder private var cards: some View {
        let entries = vault.entries
        let stack = metrics.vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        let side = max(84, metrics.side - (metrics.vertical ? 0 : 10))
        if vault.expanded, let item = entries.first(where: { $0.id == vault.selected }) {
            VStack(spacing: 8) {
                ScrollView {
                    VaultItemBody(entry: item, preview: true).frame(maxWidth: .infinity)
                }
                HStack {
                    Button(tr("Назад", "Back")) { vault.closePreview() }
                    Button(tr("Копировать", "Copy")) { vault.copy(item.id) }.buttonStyle(.borderedProminent)
                    lockButton
                }
            }.padding(.horizontal, 18).padding(.bottom, 12)
        } else {
            stack {
                VStack(spacing: 9) {
                    if metrics.vertical || metrics.height > 260 {
                        Label(tr("Защищено", "Protected"), systemImage: "lock.open.fill")
                            .font(.callout.weight(.medium)).foregroundStyle(.orange)
                    }
                    Button { vault.manage(add: true) } label: {
                        Label(tr("Новый текст", "New Text"), systemImage: "plus")
                    }
                    .accessibilityIdentifier("vault.newText")
                    HStack {
                        Button { vault.manage(add: false) } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .help(tr("Управление доской", "Manage board"))
                        .accessibilityLabel(tr("Управление доской", "Manage board"))
                        lockButton
                    }
                }
                .padding(.horizontal, 8)
                if entries.isEmpty {
                    Text(tr("Здесь пока нет карточек", "No cards yet"))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { reader in
                        ScrollView(metrics.vertical ? .vertical : .horizontal) {
                            cardRow(entries, side: side).padding(7)
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of: vault.selected) {
                            if let id = vault.selected { reader.scrollTo(id) }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var lockButton: some View {
        Button { if let id = vault.tabID { vault.lock(id) } } label: {
            Image(systemName: "lock.fill")
        }
        .help(tr("Заблокировать", "Lock"))
        .accessibilityLabel(tr("Заблокировать", "Lock"))
        .accessibilityIdentifier("vault.lock")
    }

    @ViewBuilder private func cardRow(_ entries: [VaultEntry], side: CGFloat) -> some View {
        if metrics.vertical {
            LazyVStack(spacing: 14) { cells(entries, side: side) }
        } else {
            LazyHStack(spacing: 15) { cells(entries, side: side) }
        }
    }

    private func cells(_ entries: [VaultEntry], side: CGFloat) -> some View {
        ForEach(entries) { item in
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label(item.title ?? item.content.kind.label, systemImage: "lock.fill")
                        .font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Button { vault.copy(item.id) } label: {
                        Image(systemName: "doc.on.doc").frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tr("Копировать", "Copy"))
                    .accessibilityLabel(tr("Копировать", "Copy"))
                }
                VaultItemBody(entry: item, preview: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { vault.select(item.id); vault.copy(item.id) }
                    .onTapGesture { vault.select(item.id); if singleClick { vault.copy(item.id) } }
            }
            .padding(min(14, side * 0.075))
            .frame(width: side, height: side)
            .background(.background.opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 19).stroke(.orange.opacity(item.id == vault.selected ? 0.95 : 0), lineWidth: 2)
                    .padding(-4).allowsHitTesting(false)
            }
            .id(item.id)
        }
    }
}

/// Avoid the normal artwork/link caches, drag providers, and public library.
private struct VaultItemBody: View {
    let entry: VaultEntry
    let preview: Bool

    var body: some View {
        let value = entry.content
        if let png = value.png, let image = NSImage(data: png) {
            Image(nsImage: image).resizable().scaledToFit()
                .accessibilityLabel(tr("Изображение", "Image"))
        } else {
            let text = value.kind == .files ? value.paths.joined(separator: "\n") : value.text
            Text(verbatim: preview ? text : String(text.prefix(1024)))
                .font(.system(size: preview ? 16 : 13))
                .lineLimit(preview ? nil : 8)
                .multilineTextAlignment(.leading)
        }
    }
}
