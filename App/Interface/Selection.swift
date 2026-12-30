import Foundation

/// The primary item drives the preview. The anchor stays put as a range changes direction.
struct CardSelection: Equatable {
    private(set) var ids: Set<UUID> = []
    private(set) var primary: UUID?
    private var anchor: UUID?

    mutating func select(_ id: UUID?) {
        anchor = id
        primary = id
        ids = id.map { [$0] } ?? []
    }

    mutating func click(_ id: UUID, order: [UUID], toggle: Bool = false, range: Bool = false) {
        guard let i = order.firstIndex(of: id) else { return }
        if range, let anchor, let j = order.firstIndex(of: anchor) {
            ids = Set(order[min(i, j)...max(i, j)])
            primary = id
        } else if toggle {
            if ids.remove(id) == nil {
                ids.insert(id)
                primary = id
            } else if primary == id {
                primary = order.first(where: ids.contains)
            }
            anchor = primary
        } else {
            select(id)
        }
    }

    mutating func move(_ delta: Int, order: [UUID], extend: Bool) {
        guard !order.isEmpty else { select(nil); return }
        let i = primary.flatMap(order.firstIndex) ?? -1
        click(order[max(0, min(order.count - 1, i + delta))], order: order, range: extend)
    }

    mutating func reconcile(_ order: [UUID], fallbackIndex: Int = 0) {
        ids.formIntersection(order)
        if ids.isEmpty {
            select(order.isEmpty ? nil : order[min(max(0, fallbackIndex), order.count - 1)])
        } else {
            if primary.map(ids.contains) != true { primary = order.first(where: ids.contains) }
            if anchor.map(ids.contains) != true { anchor = primary }
        }
    }
}
