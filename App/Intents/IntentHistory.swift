import Foundation

/// Shortcuts use the same capture queue and clipboard writer as the running app.
/// A demo, a pending welcome screen and a stopped session have no active history.
@MainActor
struct IntentHistory {
    let library: ClipLibrary
    let transfer: ClipTransfer
    var flushCapture: () async -> Void = {}
    var isActive: () -> Bool = { true }

    static func current() async throws -> Self? {
        // A background launch can deliver perform() just before the app delegate starts the session.
        for _ in 0..<10 where Session.active == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let session = Session.active else { return nil }
        return Self(library: session.library, transfer: session.transfer,
                    flushCapture: { await session.flushCapture() },
                    isActive: { Session.active === session })
    }

    func first(board: String? = nil) async throws -> String {
        guard isActive() else { return "" }
        try Task.checkCancellation()
        await flushCapture()
        guard isActive() else { return "" }
        let value = try await library.firstIntentText(board: board)
        return isActive() ? value : ""
    }

    func search(_ query: String) async throws -> [String] {
        guard isActive(), !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        try Task.checkCancellation()
        await flushCapture()
        guard isActive() else { return [] }
        let values = try await library.intentMatches(query)
        return isActive() ? values : []
    }

    func copyPlain(board: String? = nil) async throws -> Bool {
        guard isActive() else { return false }
        let original = transfer.changeCount
        let text = try await first(board: board)
        guard !text.isEmpty, isActive() else { return false }
        try Task.checkCancellation()
        guard transfer.changeCount == original else { throw TransferFailure.changed }
        try transfer.write([ClipContent(kind: .text, text: text)], plain: true)
        return true
    }
}

private extension ClipLibrary {
    // Resolve the cards and their full payloads in one actor turn. Never expose a
    // file path or silently substitute an older clip when the first card isn't text.
    static var intentTextTypes: Set<ClipType> { [.text, .link, .code, .color] }

    func firstIntentText(board: String?) throws -> String {
        let first: Card?
        if let board {
            let name = board.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return "" }
            let matches = try boards().filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            let exact = matches.filter { $0.name == name }
            let candidates = exact.isEmpty ? matches : exact
            guard candidates.count == 1, let id = candidates.first?.id else { return "" }
            first = try cards(ClipQuery(board: id), offset: 0, limit: 1).first
        } else {
            first = try latest(limit: 1).first
        }
        guard let first, first.isTemplate != true, Self.intentTextTypes.contains(first.kind) else { return "" }
        return try content(first.id).text
    }

    func intentMatches(_ text: String) throws -> [String] {
        let query = ClipQuery(search: text, types: Self.intentTextTypes)
        return try cards(query, offset: 0, limit: 10).filter { $0.isTemplate != true }.map { card in
            try Task.checkCancellation()
            return try content(card.id).text
        }
    }
}
