import Foundation

struct HistoryAmount: Equatable, Sendable {
    let count: Int
    let bytes: Int

    var size: String {
        Int64(bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(AppLanguage.current.locale))
    }

    var quantity: String { count.formatted(.number.locale(AppLanguage.current.locale)) }

    var copies: String {
        let noun: String
        switch (count % 100, count % 10) {
        case (11...14, _): noun = "копий"
        case (_, 1): noun = "копия"
        case (_, 2...4): noun = "копии"
        default: noun = "копий"
        }
        return tr("\(quantity) \(noun)", "\(quantity) \(count == 1 ? "copy" : "copies")")
    }
}

struct HistoryUsage: Equatable, Sendable {
    let changeNumber: Int64
    let total: HistoryAmount
    let protected: HistoryAmount
    let clearable: HistoryAmount
    private let types: [ClipType: HistoryAmount]

    init(total: (count: Int, bytes: Int), byType: [ClipType: (count: Int, bytes: Int)], changeNumber: Int64 = 0) {
        self.changeNumber = changeNumber
        self.total = HistoryAmount(count: total.count, bytes: total.bytes)
        types = byType.mapValues { HistoryAmount(count: $0.count, bytes: $0.bytes) }
        clearable = HistoryAmount(count: types.values.reduce(0) { $0 + $1.count },
                                  bytes: types.values.reduce(0) { $0 + $1.bytes })
        protected = HistoryAmount(count: total.count - clearable.count, bytes: total.bytes - clearable.bytes)
    }

    func amount(for kind: ClipType?) -> HistoryAmount {
        guard let kind else { return clearable }
        return types[kind] ?? HistoryAmount(count: 0, bytes: 0)
    }
}

extension ClipLibrary {
    // Keep the actor occupied across both reads so a capture cannot split the snapshot.
    func historyUsage() throws -> HistoryUsage {
        try HistoryUsage(total: stats(), byType: usage(), changeNumber: db.changeNumber)
    }

    func clearConfirmed(_ kind: ClipType?, changeNumber: Int64) throws -> Int {
        guard db.changeNumber == changeNumber else { throw HistoryConflict.changed }
        if let kind { return try clearUnprotected(kind: kind) }
        return try clearUnprotected()
    }
}

enum HistoryConflict: LocalizedError {
    case changed
    var errorDescription: String? {
        tr("История изменилась. Проверьте данные и повторите очистку.", "History changed. Check the updated figures and try again.")
    }
}

enum HistoryPolicyChange {
    case expiry(Expiry)
    case limit(Int)

    func tightens(expiry: Expiry, limit: Int) -> Bool {
        switch self {
        case .limit(let value): return value > 0 && (limit == 0 || value < limit)
        case .expiry(let value):
            let now = Date()
            guard let cutoff = value.cutoff(now: now) else { return false }
            return cutoff > (expiry.cutoff(now: now) ?? .distantPast)
        }
    }
}
