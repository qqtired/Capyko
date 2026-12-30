import AppIntents

struct LatestClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Latest Clipboard Item"
    static let description = IntentDescription("Returns the latest history item as text, or empty text for a file or image.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let text = try await IntentHistory.current()?.first() ?? ""
        return .result(value: text)
    }
}

struct FirstPinboardClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Get First Pinboard Item"
    static let description = IntentDescription("Returns the first item on the named pinboard as text. Favorites come first.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Pinboard Name")
    var board: String

    static var parameterSummary: some ParameterSummary {
        Summary("Get the first item from \(\.$board)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let text = try await IntentHistory.current()?.first(board: board) ?? ""
        return .result(value: text)
    }
}

struct SearchClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Clipboard History"
    static let description = IntentDescription("Returns up to 10 matching texts, including links, code and colors.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Search Term")
    var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search clipboard history for \(\.$query)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let matches = try await IntentHistory.current()?.search(query) ?? []
        return .result(value: matches)
    }
}

struct CopyPlainClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy as Plain Text"
    static let description = IntentDescription("Copies the first pinboard item without formatting. Leave the name unset for the latest history item. Returns whether text was copied.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Pinboard Name")
    var board: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Copy as plain text") { \.$board }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let copied = try await IntentHistory.current()?.copyPlain(board: board) ?? false
        return .result(value: copied)
    }
}

struct ClipboardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LatestClipIntent(), phrases: ["Get the latest item from \(.applicationName)"],
                    shortTitle: "Latest Item", systemImageName: "clock")
        AppShortcut(intent: FirstPinboardClipIntent(), phrases: ["Get a pinboard item from \(.applicationName)"],
                    shortTitle: "First Pinboard Item", systemImageName: "pin")
        AppShortcut(intent: SearchClipboardIntent(), phrases: ["Search clipboard history in \(.applicationName)"],
                    shortTitle: "Search History", systemImageName: "magnifyingglass")
        AppShortcut(intent: CopyPlainClipIntent(), phrases: ["Copy plain text with \(.applicationName)"],
                    shortTitle: "Copy as Plain Text", systemImageName: "doc.on.doc")
    }
}
