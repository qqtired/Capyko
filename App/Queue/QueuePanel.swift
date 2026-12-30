import AppKit
import SwiftUI

enum QueuePlacement {
    static func frame(count: Int, visible: CGRect, anchor: CGPoint?) -> CGRect {
        let width = min(280, visible.width)
        let fittingHeight = count == 0 ? 155 : min(420, max(180, 126 + CGFloat(count) * 36))
        let height = min(visible.height, fittingHeight)
        let left = anchor?.x ?? visible.maxX - width - 16
        let top = anchor?.y ?? visible.maxY - 16
        return CGRect(x: max(visible.minX, min(left, visible.maxX - width)),
                      y: max(visible.minY, min(top - height, visible.maxY - height)),
                      width: width, height: height)
    }
}

@MainActor
final class QueuePanel: NSPanel {
    private var host: NSHostingView<QueueBody>?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        let glass = NSVisualEffectView()
        glass.state = .active
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 18
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        contentView = glass
    }

    func present(_ queue: PasteQueue) {
        let body = QueueBody(queue)
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        guard let screen = (isVisible ? self.screen : pointerScreen) ?? NSScreen.main else { return }
        let anchor = isVisible ? CGPoint(x: frame.minX, y: frame.maxY) : nil
        let desired = QueuePlacement.frame(count: body.cards.count, visible: screen.visibleFrame, anchor: anchor)
        title = tr("Очередь вставки", "Paste queue")
        sharingType = queue.hiddenFromSharing ? .none : .readOnly
        appearance = queue.dark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
        if frame != desired { setFrame(desired, display: true) }
        if let host {
            host.rootView = body
        } else if let contentView {
            let host = QueueHost(rootView: body)
            host.frame = contentView.bounds
            host.autoresizingMask = [.width, .height]
            host.sizingOptions = []
            contentView.addSubview(host)
            self.host = host
        }
        if !isVisible { orderFrontRegardless() }
    }
}

private final class QueueHost: NSHostingView<QueueBody> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Only the title initiates window movement. Dragging a card reorders it instead.
private struct QueueHandle: NSViewRepresentable {
    final class Grip: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ nsView: Grip, context: Context) {}
}

@MainActor
private struct QueueBody: View {
    weak var queue: PasteQueue?
    let cards: [Card]
    let mode: PasteQueue.Mode
    let shortcut: String
    let newestFirst: Bool
    let loading: Bool
    let fetching: Bool
    let tint: Color

    init(_ queue: PasteQueue) {
        self.queue = queue
        cards = queue.ordered
        mode = queue.mode
        shortcut = queue.shortcut
        newestFirst = queue.newestFirst
        loading = queue.loading != nil
        fetching = queue.fetching != nil
        tint = queue.dark == true ? Color(red: 76 / 255, green: 157 / 255, blue: 1) : Color(nsColor: .controlAccentColor)
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 12).padding(.top, 10)
            if cards.isEmpty {
                Spacer(minLength: 4)
                Image(systemName: "square.stack.3d.up").font(.title2).foregroundStyle(tint)
                Text(tr("Копируйте с ⌘C или нажмите «+»,\nчтобы взять карточку из истории.",
                        "Copy with ⌘C or click + to add\na card from history."))
                    .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                Spacer(minLength: 8)
            } else {
                Picker(tr("Порядок вставки", "Paste order"), selection: Binding(
                    get: { newestFirst }, set: { queue?.setNewestFirst($0) }
                )) {
                    Text(tr("Сначала старые", "Oldest first")).tag(false)
                    Text(tr("Сначала новые", "Newest first")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().disabled(loading)
                .padding(.horizontal, 12).padding(.vertical, 7)
                list
                Divider().padding(.horizontal, 12)
                footer.frame(height: 42)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(tint)
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false))
    }

    private var header: some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(tr("Очередь", "Paste queue")).font(.headline)
                Text("\(cards.count)").monospacedDigit().font(.caption.weight(.medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.primary.opacity(0.08), in: Capsule())
                Spacer(minLength: 0)
            }
            .overlay(QueueHandle())
            QueueButton(icon: "trash", label: tr("Очистить очередь", "Clear queue")) { queue?.clear() }
                .disabled(cards.isEmpty)
            QueueButton(icon: "plus", label: tr("Добавить из недавних", "Add most recent available card")) {
                queue?.addLatest()
            }
            .disabled(fetching)
            QueueButton(icon: "xmark", label: tr("Закрыть очередь", "Close queue")) { queue?.stop() }
        }
        .frame(height: 26)
    }

    private var list: some View {
        List {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                QueueRow(queue: queue, card: card, index: index, count: cards.count, tint: tint)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            .onMove { queue?.move($0, to: $1) }
        }
        .environment(\.defaultMinListRowHeight, 36)
        .listStyle(.plain).scrollContentBackground(.hidden)
        .contentMargins(.vertical, 0, for: .scrollContent)
        .disabled(loading)
    }

    @ViewBuilder private var footer: some View {
        switch mode {
        case .automatic:
            Label(tr("⌘V вставит следующую карточку", "⌘V pastes the next card"), systemImage: "keyboard")
                .font(.callout).foregroundStyle(.secondary)
        case .waitingForApp:
            Text(tr("Выберите приложение для вставки", "Switch to the destination app"))
                .font(.callout).foregroundStyle(.secondary)
        case .manual, .unavailable, .needsAccess:
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(manualReason).font(.caption).foregroundStyle(.secondary)
                    Text(shortcut.isEmpty ? tr("Подготовьте, затем ⌘V", "Prepare, then ⌘V") : "\(shortcut) → ⌘V")
                        .font(.callout.weight(.medium))
                }
                Spacer(minLength: 0)
                Button(tr("Подготовить", "Prepare")) { queue?.takeNext() }
                    .controlSize(.small).disabled(loading)
            }
            .padding(.horizontal, 12).lineLimit(1).minimumScaleFactor(0.85)
            .help(tr("Подготовьте карточку и нажмите ⌘V в нужном приложении. Чтобы снова включить автоматическую вставку, закройте и откройте очередь при разрешённом универсальном доступе.",
                     "Prepare a card, then press ⌘V in the target app. To resume automatic paste, allow Accessibility and reopen the queue."))
        }
    }

    private var manualReason: String {
        switch mode {
        case .needsAccess: tr("Нет универсального доступа", "Accessibility is off")
        case .unavailable: tr("⌘V занято", "⌘V is unavailable")
        default: tr("Вручную до закрытия", "Manual until closed")
        }
    }
}

@MainActor
private struct QueueButton: View {
    let icon: String
    let label: String
    var size: CGFloat = 24
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
                .frame(width: size, height: size).contentShape(Rectangle())
                .background(.primary.opacity(hover ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

@MainActor
private struct QueueRow: View {
    weak var queue: PasteQueue?
    let card: Card
    let index: Int
    let count: Int
    let tint: Color
    @State private var hovered = false

    var editable: Bool { [.text, .link, .code].contains(card.kind) }
    var name: String {
        if queue?.hiddenFromSharing == true { return card.kind.label }
        let text = (card.title ?? card.excerpt).prefix(180).split(whereSeparator: \.isNewline).joined(separator: " ")
        return text.isEmpty ? card.kind.label : text
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("\(index + 1)").monospacedDigit().font(.caption)
                .foregroundStyle(.secondary).frame(minWidth: 15, alignment: .trailing)
            Image(systemName: card.kind.symbol).frame(width: 16)
                .foregroundStyle(index == 0 ? tint : .secondary)
                .accessibilityLabel(card.kind.label)
            Text(verbatim: name).font(.callout).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if hovered {
                if editable {
                    QueueButton(icon: "pencil", label: tr("Изменить оригинал", "Edit original"), size: 20) {
                        queue?.onEdit?(card)
                    }
                }
                QueueButton(icon: "xmark", label: tr("Убрать из очереди", "Remove from queue"), size: 20) {
                    queue?.forget([card.id])
                }
            } else if index == 0 {
                Text(tr("Далее", "Next")).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(tint.opacity(0.18), in: Capsule())
            }
        }
        .padding(.horizontal, 7).frame(height: 36)
        .background(index == 0 ? tint.opacity(0.08) : .primary.opacity(hovered ? 0.05 : 0),
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { if editable { queue?.onEdit?(card) } }
        .contextMenu {
            if editable {
                Button(tr("Изменить оригинал", "Edit original")) { queue?.onEdit?(card) }
            }
            Button(tr("Выше", "Move up")) { queue?.move([index], to: index - 1) }.disabled(index == 0)
            Button(tr("Ниже", "Move down")) { queue?.move([index], to: index + 2) }.disabled(index + 1 >= count)
            Divider()
            Button(tr("Убрать из очереди", "Remove from queue")) { queue?.forget([card.id]) }
        }
    }
}
