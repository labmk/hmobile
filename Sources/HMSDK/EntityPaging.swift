import Foundation

/// State for one entity list. Its caller owns requests, account scope, persistence and presentation.
public struct EntityPaging: Sendable {
    private static let initialLimit = 150
    public private(set) var items: [Item] = []
    public private(set) var next: String?
    public private(set) var generation = UUID()
    public private(set) var loadingMore = false
    public private(set) var metadataLimit = initialLimit
    private var seenCursors: Set<String> = []
    private var visibleIDs: Set<String> = []

    public init() {}

    /// Keep the established rows visible while a replacement query is loading.
    @discardableResult public mutating func begin() -> UUID {
        generation = UUID()
        next = nil
        loadingMore = false
        metadataLimit = Self.initialLimit
        seenCursors.removeAll()
        visibleIDs.removeAll()
        return generation
    }

    public mutating func restore(_ items: [Item], next: String?) {
        self.items = items
        self.next = next
        metadataLimit = max(Self.initialLimit, items.count)
        visibleIDs = Set(items.map(\.id))
    }

    public mutating func replaceUnpaged(_ items: [Item]) {
        self.items = items
        next = nil
    }

    @discardableResult public mutating func raiseLimit(to limit: Int) -> Bool {
        guard limit > metadataLimit else { return false }
        metadataLimit = limit
        return true
    }

    /// The saved tail survives only when the returned prefix matches and both
    /// snapshots advertise a continuation. A terminal server response is authoritative.
    public static func extending(_ kept: [Item], cursor: String?, with first: [Item], next: String?) -> [Item]? {
        guard next != nil, cursor != nil, !first.isEmpty, kept.count > first.count,
              zip(kept, first).allSatisfy({ $0.id == $1.id }) else { return nil }
        return first + kept.dropFirst(first.count)
    }

    /// Returns whether persistence can keep a previously recorded full page boundary.
    @discardableResult public mutating func receiveFirst(
        _ rows: [Item], next: String?, keeping kept: (items: [Item], next: String?)? = nil
    ) -> Bool {
        var ids: Set<String> = []
        let first = rows.filter { ids.insert($0.id).inserted }
        if let kept, let combined = Self.extending(kept.items, cursor: kept.next, with: first, next: next) {
            items = combined
            self.next = kept.next
            visibleIDs = Set(items.map(\.id))
            return true
        }
        items = first
        self.next = next
        visibleIDs = ids
        metadataLimit = Self.initialLimit
        return false
    }

    public mutating func claimNext() -> String? {
        guard let next, !loadingMore else { return nil }
        loadingMore = true
        return next
    }

    public mutating func finishNext(generation: UUID) {
        if self.generation == generation { loadingMore = false }
    }

    /// Returns false for a cursor cycle, retaining the already loaded structure.
    @discardableResult public mutating func receiveNext(_ rows: [Item], after cursor: String, next: String?) -> Bool {
        seenCursors.insert(cursor)
        let distinct = rows.filter { visibleIDs.insert($0.id).inserted }
        items.append(contentsOf: distinct)
        let repeated = next.map(seenCursors.contains) ?? false
        self.next = repeated ? nil : next
        return !repeated
    }
}
