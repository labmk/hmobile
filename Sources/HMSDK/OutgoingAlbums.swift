import Foundation

/// A full-access PhotoKit observation. Missing collections only count as
/// deletions when Photos supplied a deleted identifier in its change history.
public struct AlbumLibraryChanges: Sendable {
    public let token: Data
    public let baseline: Bool
    public let inserted: Set<String>
    public let deleted: Set<String>
    public let current: [String: LocalAlbumContents]

    public init(token: Data, baseline: Bool, inserted: Set<String> = [], deleted: Set<String> = [],
                current: [String: LocalAlbumContents]) {
        self.token = token; self.baseline = baseline; self.inserted = inserted
        self.deleted = deleted; self.current = current
    }
}

struct OutgoingAlbums: Codable, Equatable, Sendable {
    struct Operation: Codable, Equatable, Sendable {
        let local: String
        let kind: String
        var album: String?
        var title: String?
        var items: [String]?

        var wire: JSONValue {
            var fields: [String: JSONValue] = ["op": .string(kind)]
            if kind == "create" { fields["source"] = .string(local) }
            if let album { fields["album"] = .string(album) }
            if let title { fields["title"] = .string(title) }
            if let items { fields["items"] = .array(items.map(JSONValue.string)) }
            return .object(fields)
        }
    }

    struct Batch: Codable, Equatable, Sendable {
        let key: String
        let operations: [Operation]

        init(operations: [Operation]) {
            key = UUID().uuidString
            self.operations = operations
        }
    }

    let policy: AlbumDirectionPolicy
    let scope: String
    var token: Data?
    var observed: [String: LocalAlbumContents] = [:]
    var waitingForDelivery: [String: [String]] = [:]
    var operations: [Operation] = []
    var batch: Batch?
    // Suppress an incoming transaction whose outcome was uncertain at app exit.
    var incoming: Set<String> = []

    mutating func collect(_ changes: AlbumLibraryChanges, owned: [String: String], known: Set<String>,
                          receipts: [String: String], available: Set<String>, excluded: Set<String>) {
        token = changes.token
        if changes.baseline {
            observed = changes.current.filter { !excluded.contains($0.key) }
            waitingForDelivery = [:]
            return
        }
        for id in changes.deleted.sorted() {
            if policy.deletion != nil, !excluded.contains(id), !incoming.contains(id),
               observed[id] != nil, let uri = owned[id] {
                operations.append(.init(local: id, kind: "delete", album: uri))
            }
            observed[id] = nil
            waitingForDelivery[id] = nil
        }
        for id in changes.current.keys.sorted() {
            guard let local = changes.current[id], !excluded.contains(id) else {
                observed[id] = nil
                waitingForDelivery[id] = nil
                continue
            }
            let previous = observed.updateValue(local, forKey: id)
            guard !incoming.contains(id) else { continue }
            if let uri = owned[id], let previous, policy.contents != nil {
                if previous.title != local.title {
                    operations.append(.init(local: id, kind: "rename", album: uri, title: local.title))
                }
                let current = Set(local.assets)
                let removed = previous.assets.filter { !current.contains($0) && available.contains($0) }
                let remainingLinks = Set(local.assets.compactMap { receipts[$0] })
                let members = Self.unique(removed.compactMap { receipts[$0] }).filter { !remainingLinks.contains($0) }
                if !members.isEmpty { operations.append(.init(local: id, kind: "remove", album: uri, items: members)) }
                let prior = Set(previous.assets)
                let waiting = Set(waitingForDelivery[id] ?? [])
                waitingForDelivery[id] = local.assets.filter { waiting.contains($0) || !prior.contains($0) }
            } else if previous == nil, changes.inserted.contains(id), !known.contains(id), policy.creation != nil,
                      (1...200).contains(id.count), (1...200).contains(local.title.count) {
                operations.append(.init(local: id, kind: "create", title: local.title,
                                        items: Self.unique(local.assets.compactMap { receipts[$0] })))
                if policy.contents != nil { waitingForDelivery[id] = local.assets.filter { receipts[$0] == nil } }
            }
        }
        for id in waitingForDelivery.keys.sorted() where !excluded.contains(id) && !incoming.contains(id) {
            guard let uri = owned[id], let waiting = waitingForDelivery[id] else { continue }
            let members = Self.unique(waiting.compactMap { receipts[$0] })
            if !members.isEmpty { operations.append(.init(local: id, kind: "add", album: uri, items: members)) }
            let remaining = waiting.filter { receipts[$0] == nil }
            waitingForDelivery[id] = remaining.isEmpty ? nil : remaining
        }
    }

    private static func unique(_ members: [String]) -> [String] {
        var seen: Set<String> = []
        return members.filter { seen.insert($0).inserted }
    }

}
