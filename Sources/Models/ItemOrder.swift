import Foundation

enum ItemOrder {
    // A one-dimensional collection has equally spaced slots. Clamp empty space to its end slots.
    static func targetIndex(at coordinate: CGFloat, leading: CGFloat, extent: CGFloat,
                            spacing: CGFloat, count: Int) -> Int? {
        guard count > 0, extent > 0 else { return nil }
        let slot = max(1, extent + spacing)
        let index = ((coordinate - leading - extent / 2) / slot).rounded()
        return Int(min(CGFloat(count - 1), max(0, index)))
    }

    // Reorder only the items displayed during the drag, preserving the positions of other items.
    static func replacing<ID: Hashable>(_ ids: [ID], with orderedIDs: [ID]) -> [ID]? {
        let reordered = Set(orderedIDs)
        guard reordered.count == orderedIDs.count, reordered.isSubset(of: Set(ids)) else { return nil }
        var index = 0
        return ids.map { id in
            guard reordered.contains(id) else { return id }
            defer { index += 1 }
            return orderedIDs[index]
        }
    }

    static func replacing<Item, ID: Hashable>(_ items: [Item], with orderedIDs: [ID],
                                             id: (Item) -> ID) -> [Item]? {
        guard let ordered = replacing(items.map(id), with: orderedIDs) else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: items.map { (id($0), $0) })
        return ordered.compactMap { byID[$0] }
    }
}
