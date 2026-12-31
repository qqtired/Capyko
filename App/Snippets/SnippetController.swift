import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine

@MainActor
final class SnippetController: ObservableObject {
    @Published private(set) var items: [Snippet] = []
    @Published private(set) var unavailable = false
    @Published private(set) var localPaused = false
    @Published private(set) var trusted = false
    @Published var local: Bool { didSet { store.set(local, forKey: "snippets.local"); refresh() } }
    @Published var external: Bool { didSet { store.set(external, forKey: "snippets.external"); refresh() } }

    private let store: UserDefaults
    private var skip: ((String) -> Bool)?
    private var activation: AnyCancellable?
    private var localMonitor: Any?
    private var externalMonitor: Any?
    private var pending: Task<Void, Never>?
    private static let key = "snippets.v1"

    init(store: UserDefaults = .standard) {
        self.store = store
        local = store.bool(forKey: "snippets.local")
        external = store.bool(forKey: "snippets.external")
        guard let data = store.object(forKey: Self.key) else { return }
        do {
            guard let data = data as? Data else { throw SnippetIssue.storage }
            let decoded = try JSONDecoder().decode([Snippet].self, from: data)
            var seen = Set<UUID>()
            var names = Set<String>()
            for item in decoded {
                guard seen.insert(item.id).inserted, names.insert(item.trigger.lowercased()).inserted,
                      try item.validated(among: []) == item else { throw SnippetIssue.storage }
            }
            items = decoded
        } catch { unavailable = true }
    }

    func save(_ item: Snippet) throws {
        let checked = try item.validated(among: items)
        var next = items
        if let index = next.firstIndex(where: { $0.id == item.id }) { next[index] = checked }
        else { next.append(checked) }
        try persist(next)
    }

    func delete(_ item: Snippet) throws {
        try persist(items.filter { $0.id != item.id })
    }

    private func persist(_ next: [Snippet]) throws {
        guard !unavailable else { throw SnippetIssue.storage }
        store.set(try JSONEncoder().encode(next), forKey: Self.key)
        items = next
        refresh()
    }

    func start(skip: @escaping (String) -> Bool) {
        self.skip = skip
        refresh()
    }

    func stop() {
        skip = nil
        activation = nil
        refresh()
    }

    func refresh() {
        pending?.cancel()
        pending = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let externalMonitor { NSEvent.removeMonitor(externalMonitor); self.externalMonitor = nil }
        guard let skip else { return }
        if external, activation == nil {
            activation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }
        } else if !external { activation = nil }
        let access = external && AXIsProcessTrusted()
        if access != trusted { trusted = access }
        let paused = Bundle.main.bundleIdentifier.map(skip) ?? true
        if localPaused != paused { localPaused = paused }
        guard items.contains(where: \.enabled) else { return }
        if local && !paused {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if Self.closesTrigger(event) { self?.scheduleLocal(event) }
                return event
            }
        }
        guard trusted, let app = eligibleApp() else { return }
        externalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.closesTrigger(event) else { return }
            self?.scheduleExternal(app)
        }
    }

    private static func closesTrigger(_ event: NSEvent) -> Bool {
        // Check only physical keys used for ')' on common layouts, including Russian and US.
        guard [kVK_ANSI_0, kVK_ANSI_9, kVK_ANSI_Minus].contains(Int(event.keyCode)),
              !event.isARepeat, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              !IsSecureEventInputEnabled() else { return false }
        return event.characters == ")"
    }

    private func eligibleApp() -> NSRunningApplication? {
        guard external, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              let id = app.bundleIdentifier, ControlKeys.eligible(id), skip?(id) == false else { return nil }
        return app
    }

    private func scheduleExternal(_ app: NSRunningApplication) {
        pending?.cancel()
        pending = Task { [weak self] in
            // A global monitor sees the event asynchronously. Let the original editor commit the keystroke.
            do { try await Task.sleep(for: .milliseconds(22)) } catch { return }
            guard let self, !app.isTerminated, self.eligibleApp() == app else { return }
            SnippetAccessibility.expand(in: app.processIdentifier, snippets: self.items)
        }
    }

    private func scheduleLocal(_ event: NSEvent) {
        guard let window = event.window, !window.isSheet,
              let editor = window.firstResponder as? NSTextView, Self.eligible(editor) else { return }
        let before = editor.selectedRange()
        guard before.location != NSNotFound, before.length == 0 else { return }
        pending?.cancel()
        pending = Task { [weak self, weak window, weak editor] in
            guard let self, let editor, let window, window.isKeyWindow, window.firstResponder === editor,
                  let id = Bundle.main.bundleIdentifier, self.local, self.skip?(id) == false,
                  !Task.isCancelled, !IsSecureEventInputEnabled(), Self.eligible(editor),
                  editor.selectedRange() == NSRange(location: before.location + 1, length: 0) else { return }
            Self.expand(in: editor, snippets: self.items)
        }
    }

    static func eligible(_ editor: NSTextView) -> Bool {
        guard editor.isEditable, !editor.hasMarkedText(), editor.selectedRanges.count == 1,
              editor.accessibilitySubrole() != .secureTextField else { return false }
        if editor.isFieldEditor {
            guard let field = editor.delegate as? NSTextField, !(field is NSSecureTextField),
                  !(field.cell is NSSecureTextFieldCell), field.accessibilitySubrole() != .secureTextField
            else { return false }
        }
        return true
    }

    static func expand(in editor: NSTextView, snippets: [Snippet]) {
        guard eligible(editor), let storage = editor.textStorage else { return }
        let selected = editor.selectedRange()
        guard selected.length == 0, selected.location <= storage.length else { return }
        let count = min(Snippet.lookBehind, selected.location)
        let range = NSRange(location: selected.location - count, length: count)
        let suffix = storage.mutableString.substring(with: range)
        guard let match = Snippet.match(suffix, caret: selected.location, in: snippets) else { return }
        editor.insertText(match.text, replacementRange: match.range)
    }
}
