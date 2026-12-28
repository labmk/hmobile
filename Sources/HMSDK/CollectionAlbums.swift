import Foundation

/// The ordered collection shape delivered by hmfoto. No archive/gallery reader is replaced.
public struct CollectionAlbum: Sendable, Equatable {
    public let uri: String
    public let title: String
    public let members: [String]
    public let resources: [SyncResource]

    /// Kinds that are never a picture: a collection holds photographs, not other collections,
    /// places or people, whatever an app declares first.
    static let refusedMemberKinds: Set<String> = ["collection", "place", "person"]

    /// `memberKind` is the item kind hmfoto declares (hm-app.json `entities[0]`): the live
    /// deployment calls it `photograph`, an invented fixture `photo`. A literal here refused every
    /// live album with "Invalid collection member" (hmobile#193, 0.90.0 on the phone).
    public static func manifest(_ snapshot: CarriedSnapshot, identity: CarriedIdentity, memberKind: String) throws -> [CollectionAlbum] {
        guard !memberKind.isEmpty, !refusedMemberKinds.contains(memberKind) else {
            throw CarriedError.protocolViolation("HMFoto declares no photo kind")
        }
        guard snapshot.identity == identity, identity.app == "hmfoto",
              snapshot.declaration.kinds == ["collection"],
              snapshot.items.allSatisfy({ $0.key == $0.value.uri && $0.value.rev <= snapshot.asOf }) else { throw CarriedError.protocolViolation("Wrong album account, origin or declaration") }
        var byMember: [String: SyncResource] = [:]
        var byPath: [String: SyncResource] = [:], byHash: [String: SyncResource] = [:]
        return try snapshot.items.values.sorted { $0.uri < $1.uri }.map { change in
            guard change.identity.app == identity.app, change.identity.kind == "collection", !change.isDeleted,
                  let item = change.item, let title = item["title"]?.string, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .array(let raw)? = item["items"], let resources = change.resources,
                  raw.count == resources.count, item["count"]?.int == raw.count else {
                throw CarriedError.protocolViolation("Incomplete collection or misaligned originals")
            }
            let members = try raw.map { value -> String in
                guard let uri = value.string, let id = ItemURI(uri), id.app == identity.app, id.kind == memberKind else {
                    throw CarriedError.protocolViolation("Invalid collection member")
                }
                return uri
            }
            guard Set(members).count == members.count else { throw CarriedError.protocolViolation("Repeated collection member") }
            for (member, resource) in zip(members, resources) {
                if let held = byMember[member], held != resource { throw CarriedError.protocolViolation("Misaligned originals for a repeated collection member") }
                byMember[member] = resource
                guard resource.optional, resource.mime.hasPrefix("image/") || resource.mime.hasPrefix("video/") else {
                    throw CarriedError.protocolViolation("Unsupported collection original")
                }
                if let held = byPath[resource.path], held != resource { throw CarriedError.protocolViolation("Conflicting collection resource path") }
                if let held = byHash[resource.sha256], held.bytes != resource.bytes || held.mime != resource.mime { throw CarriedError.protocolViolation("Conflicting original hash") }
                byPath[resource.path] = resource; byHash[resource.sha256] = resource
            }
            return CollectionAlbum(uri: change.uri, title: title, members: members, resources: resources)
        }
    }
}

public enum AlbumCreation: Sendable { case album(String), asset(URL, String) }
public enum AlbumMutationError: Error, LocalizedError, Sendable {
    public var errorDescription: String? {
        switch self { case .refused(let reason), .uncertain(let reason): reason }
    }
    /// PhotoKit explicitly refused the transaction. A later attempt may safely create again.
    case refused(String)
    /// Completion/ownership could not be established. Keep the intent; never create a duplicate.
    case uncertain(String)
}
public protocol AlbumPhotoLibrary: Sendable {
    func authorized() async -> Bool
    func assetExists(_ id: String) async -> Bool
    func albumExists(_ id: String) async -> Bool
    func albumContents(_ id: String) async -> LocalAlbumContents?
    func resolve(source: String) async -> String?
    /// Persist the placeholder BEFORE submitting the PhotoKit transaction.
    func create(_ creation: AlbumCreation, reserve: @escaping @Sendable (String) throws -> Void) async throws -> String
    func replaceAlbum(_ id: String, title: String, assets: [String]) async throws
    func deleteAlbum(_ id: String) async throws
}

public struct LocalAlbumContents: Sendable, Codable, Equatable {
    public let title: String
    public let assets: [String]

    public init(title: String, assets: [String]) {
        self.title = title
        self.assets = assets
    }
}

public struct CollectionAlbumProgress: Sendable {
    public let label: String
    public let completed: Int
    public let total: Int
    public init(_ label: String, completed: Int = 0, total: Int = 0) {
        self.label = label; self.completed = completed; self.total = total
    }
}
public struct CollectionAlbumState: Sendable, Codable, Equatable {
    public let identity: CarriedIdentity
    public var enabled = false
    public var albums: [String: String] = [:]
    public var assets: [String: String] = [:]
    public var completedAt: Date?
    fileprivate var outgoing: OutgoingAlbums?
    fileprivate var imports: Set<String>?
    fileprivate var incomingContents: [String: AppliedContents]?
    fileprivate var deletionBoundary: DeletionBoundary?
    fileprivate struct AppliedContents: Sendable, Codable, Equatable {
        let scope: String
        let revision: Int
        let activation: String
        let remote: LocalAlbumContents
    }
    fileprivate struct DeletionBoundary: Sendable, Codable, Equatable {
        let scope: String
        let revision: Int
        let activation: String
        let boardRevision: Int
    }
    fileprivate var pending: Pending?
    fileprivate struct Pending: Sendable, Codable, Equatable {
        let token: String
        let album: Bool
        let key: String
    }
}

/// The durable ledger is scoped by the full origin and verified account. It contains ONLY IDs
/// created by this integration (and hash-validated upload-index reuse), never title adoption.
public actor CollectionAlbumStore {
    public nonisolated let identity: CarriedIdentity
    public nonisolated let directory: URL
    private let disk: CarriedDisk
    private var state: CollectionAlbumState
    private var locked = false
    private var running = false

    public init(root: URL, identity: CarriedIdentity) throws {
        guard identity.app == "hmfoto", !identity.account.isEmpty else { throw CarriedError.locked }
        self.identity = identity
        directory = root.appendingPathComponent(identity.storageKey, isDirectory: true)
        disk = CarriedDisk(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        state = try disk.read(CollectionAlbumState.self, "albums.json") ?? CollectionAlbumState(identity: identity)
        guard state.identity == identity else { throw CarriedError.storage("Album ledger belongs to another account or origin") }
    }
    public func status() -> CollectionAlbumState { state }
    public func enable(_ enabled: Bool) throws {
        guard !locked else { throw CarriedError.locked }
        var next = state; next.enabled = enabled
        try save(next)
    }
    public func lock() { locked = true }
    public func resetDeletionBoundary() throws {
        guard !locked else { throw CarriedError.locked }
        guard state.deletionBoundary != nil else { return }
        var next = state
        next.deletionBoundary = nil
        try save(next)
    }

    public func resetOutgoingAlbums() throws {
        guard !locked else { throw CarriedError.locked }
        guard state.outgoing != nil else { return }
        var next = state
        next.outgoing = nil
        try save(next)
    }

    /// Keep observations and pending network operations together. A lost
    /// response retries the same operation list with the same idempotency key.
    public func publishChanges(_ snapshot: CarriedSnapshot, memberKind: String, policy: AlbumDirectionPolicy,
                               receipts: @Sendable (Set<String>) async throws -> [String: Set<String>], excludedAlbums: @Sendable () -> Set<String>, library: any AlbumPhotoLibrary,
                               readHistory: @Sendable (Data?) async throws -> AlbumLibraryChanges,
                               write: @Sendable ([JSONValue], String) async throws -> PhotoSyncWrite) async throws -> Bool {
        guard !running else { throw CarriedError.storage("Album sync is already running") }
        running = true; defer { running = false }
        try await check(library, board: true)
        let albums = try CollectionAlbum.manifest(snapshot, identity: identity, memberKind: memberKind)
            .filter { snapshot.items[$0.uri]?.item?["mine"]?.bool == true }
        try await recover(library)
        if state.outgoing?.policy != policy || state.outgoing?.scope != snapshot.scope {
            var next = state
            next.outgoing = OutgoingAlbums(policy: policy, scope: snapshot.scope)
            try save(next)
        }
        let history = try await readHistory(state.outgoing?.token)
        try await check(library, board: true)
        var next = state
        guard var outgoing = next.outgoing else { throw CarriedError.locked }
        if history.baseline {
            outgoing.batch = nil
            outgoing.operations = []
        } else if outgoing.batch != nil || !outgoing.operations.isEmpty {
            // Complete the prior operation before advancing the token. A change to a
            // just-created album must see the returned URI and the refreshed carried copy.
            return try await sendPendingAlbums(library: library, write: write)
        }
        let removed = Set(history.current.flatMap { id, local in
            let current = Set(local.assets)
            return (outgoing.observed[id]?.assets ?? []).filter { !current.contains($0) }
        })
        let assets = history.baseline ? Set<String>() : removed
            .union(history.current.values.flatMap(\.assets))
            .union(outgoing.waitingForDelivery.values.flatMap { $0 })
        var candidates = try await receipts(assets)
        var ownership: [String: Set<String>] = [:]
        for album in albums {
            if let local = state.albums[album.uri] { ownership[local, default: []].insert(album.uri) }
            for (member, resource) in zip(album.members, album.resources) {
                if let local = state.assets[resource.sha256], assets.contains(local) {
                    candidates[local, default: []].insert(member)
                }
            }
        }
        let owned = ownership.compactMapValues { $0.count == 1 ? $0.first : nil }
        let known = Set(state.albums.values)
        let links = candidates.compactMapValues { values -> String? in
            guard values.count == 1, let value = values.first, let id = ItemURI(value),
                  id.app == identity.app, id.kind == memberKind else { return nil }
            return value
        }
        var available: Set<String> = []
        for id in removed where await library.assetExists(id) { available.insert(id) }
        try await check(library, board: true)
        // HMC's diagnostics album reserves its identifier before PhotoKit commits it.
        // Read exclusions after capturing the observation so a concurrent creation is covered.
        outgoing.collect(history, owned: owned, known: known, receipts: links, available: available, excluded: excludedAlbums())
        next.outgoing = outgoing
        if next != state { try save(next) }
        return try await sendPendingAlbums(library: library, write: write)
    }

    private func sendPendingAlbums(library: any AlbumPhotoLibrary,
                                   write: @Sendable ([JSONValue], String) async throws -> PhotoSyncWrite) async throws -> Bool {
        guard var outgoing = state.outgoing else { return false }
        if outgoing.batch == nil, !outgoing.operations.isEmpty {
            let count = min(100, outgoing.operations.count)
            outgoing.batch = .init(operations: Array(outgoing.operations.prefix(count)))
            outgoing.operations.removeFirst(count)
            var next = state
            next.outgoing = outgoing
            try save(next)
        }
        guard let batch = outgoing.batch else { return false }
        try await check(library, board: true)
        switch try await write(batch.operations.map(\.wire), batch.key) {
        case .boardChanged:
            throw AlbumMutationError.refused(translated("Photo sync settings changed. Sync again with the latest settings."))
        case .confirmationRequired:
            throw CarriedError.protocolViolation("Unexpected confirmation for album sync")
        case .applied(let reply):
            guard case .array(let results)? = reply["ops"], results.count == batch.operations.count else {
                throw CarriedError.protocolViolation("Incomplete photo album write results")
            }
            var next = state
            var refused = false
            for (op, result) in zip(batch.operations, results) {
                if result["result"]?.string == "refused" {
                    guard ["row_off", "unknown", "gone", "invalid"].contains(result["reason"]?.string ?? "") else {
                        throw CarriedError.protocolViolation("Unrecognized photo album refusal")
                    }
                    refused = true
                    continue
                }
                guard let uri = result["uri"]?.string, let id = ItemURI(uri),
                      id.app == identity.app, id.kind == "collection",
                      result["result"]?.string == "done" || (result["result"]?.string == "existing" && op.kind == "create"),
                      op.album == nil || op.album == uri else {
                    throw CarriedError.protocolViolation("Invalid photo album write result")
                }
                if op.kind == "create" { next.albums[uri] = op.local }
            }
            outgoing.batch = nil
            next.outgoing = outgoing
            try save(next)
            if refused { throw AlbumMutationError.refused(translated("HMFoto declined one or more album changes.")) }
            return true
        }
    }

    public func importedAssetIDs() throws -> Set<String> {
        var ids = state.imports ?? []
        if let pending = state.pending, !pending.album, let id = try disk.read(String.self, pending.token + ".json") {
            ids.insert(id)
        }
        return ids
    }

    private func save(_ next: CollectionAlbumState) throws { try disk.write(next, "albums.json"); state = next }
    private func check(_ library: any AlbumPhotoLibrary, board: Bool) async throws {
        try Task.checkCancellation()
        guard !locked, board || state.enabled else { throw CarriedError.locked }
        guard await library.authorized() else { throw CarriedError.unavailable }
        try Task.checkCancellation()
        guard !locked, board || state.enabled else { throw CarriedError.locked }
    }
    private func recover(_ library: any AlbumPhotoLibrary) async throws {
        guard let pending = state.pending else { return }
        let reserved = try disk.read(String.self, pending.token + ".json")
        guard let reserved else { throw AlbumMutationError.uncertain(translated("A Photos creation has no confirmed identifier. No duplicate will be created.")) }
        let exists = pending.album ? await library.albumExists(reserved) : await library.assetExists(reserved)
        guard exists else { throw AlbumMutationError.uncertain(translated("A pending Photos change is not visible yet. Retry when Photos is ready.")) }
        var next = state
        if pending.album {
            next.albums[pending.key] = reserved
            next.outgoing?.incoming.insert(reserved)
        }
        else {
            next.assets[pending.key] = reserved
            next.imports = (next.imports ?? []).union([reserved])
        }
        next.pending = nil; try save(next)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(pending.token + ".json"))
    }
    private func create(_ creation: AlbumCreation, key: String, album: Bool, library: any AlbumPhotoLibrary, board: Bool) async throws -> String {
        try await check(library, board: board)
        let pending = CollectionAlbumState.Pending(token: UUID().uuidString, album: album, key: key)
        var next = state; next.pending = pending; try save(next)
        let disk = self.disk
        let id: String
        do {
            id = try await library.create(creation) { id in try disk.write(id, pending.token + ".json") }
        } catch AlbumMutationError.refused(let reason) {
            next = state; next.pending = nil; try save(next)
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(pending.token + ".json"))
            throw AlbumMutationError.refused(reason)
        }
        // Finish ownership even when consent/sign-out/cancellation changed during a submitted
        // transaction. It cannot be cancelled; the next write is gated separately.
        guard try disk.read(String.self, pending.token + ".json") == id else { throw AlbumMutationError.uncertain("Photos did not reserve its identifier") }
        next = state
        if album {
            next.albums[key] = id
            next.outgoing?.incoming.insert(id)
        }
        else {
            next.assets[key] = id
            next.imports = (next.imports ?? []).union([id])
        }
        next.pending = nil; try save(next)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(pending.token + ".json"))
        return id
    }

    /// Only a successfully completed and authorized walk is accepted. Account
    /// policy requires an explicit owned tombstone for any album removal.
    public func apply(_ snapshot: CarriedSnapshot, memberKind: String, index: [IndexRow], library: any AlbumPhotoLibrary,
                      policy: AlbumDirectionPolicy? = nil,
                      download: @escaping @Sendable (SyncResource, URL) async throws -> Void,
                      validatePolicy: @escaping @Sendable () async throws -> Void = {},
                      progress: @escaping @Sendable (CollectionAlbumProgress) async -> Void = { _ in }) async throws {
        guard !running else { throw CarriedError.storage("Album sync is already running") }
        running = true; defer { running = false }
        let board = policy != nil
        if let policy, !policy.isActive { try resetDeletionBoundary(); return }
        try await check(library, board: board)
        var albums = try CollectionAlbum.manifest(snapshot, identity: identity, memberKind: memberKind)
        if board { albums = albums.filter { snapshot.items[$0.uri]?.item?["mine"]?.bool == true } }
        try await recover(library)
        var updates: [CollectionAlbum] = []
        var fills: Set<String> = []
        for album in albums {
            if let policy {
                if let id = state.albums[album.uri] {
                    // A local removal may be awaiting a device-to-HMFoto pass.
                    guard await library.albumExists(id), let activation = policy.contents else { continue }
                    if let applied = state.incomingContents?[album.uri], applied.activation == activation,
                       applied.scope == snapshot.scope, applied.revision == snapshot.items[album.uri]?.rev { continue }
                    fills.insert(album.uri)
                } else {
                    guard policy.creation != nil else { continue }
                    if policy.contents != nil { fills.insert(album.uri) }
                }
            } else { fills.insert(album.uri) }
            updates.append(album)
        }
        // Validate the WHOLE manifest before ANY Photos mutation. Download all missing originals
        // first; a failed transfer must not partly replace an existing album.
        var resources: [String: SyncResource] = [:]
        for album in updates where fills.contains(album.uri) {
            for resource in album.resources { resources[resource.sha256] = resource }
        }
        var resolved: [String: String] = [:], files: [String: URL] = [:]
        let ordered = resources.keys.sorted()
        for (n, hash) in ordered.enumerated() {
            try await check(library, board: board)
            let r = resources[hash]!
            await progress(CollectionAlbumProgress(translated("Preparing original \(n + 1) of \(ordered.count)"), completed: n, total: ordered.count))
            if let id = state.assets[hash], await library.assetExists(id) { resolved[hash] = id; continue }
            for row in index where row.sha256 == hash && (row.result == nil || row.result == "live") && (row.bytes == nil || row.bytes == r.bytes) {
                guard let source = row.source, let id = await library.resolve(source: source), await library.assetExists(id) else { continue }
                resolved[hash] = id; break
            }
            if resolved[hash] != nil { continue }
            let file = directory.appendingPathComponent("originals", isDirectory: true).appendingPathComponent(hash)
            let held = try? CarriedDisk.hash(file)
            if held?.0 != hash || held?.1 != r.bytes {
                try await download(r, file)
            }
            let (actual, bytes) = try CarriedDisk.hash(file)
            guard actual == hash, bytes == r.bytes else { throw CarriedError.integrity("Album original failed its integrity check") }
            files[hash] = file
        }
        try await validatePolicy()
        for (n, hash) in ordered.enumerated() {
            try await check(library, board: board)
            await progress(CollectionAlbumProgress(translated("Saving originals to Photos"), completed: n, total: ordered.count))
            if resolved[hash] == nil {
                resolved[hash] = try await create(.asset(files[hash]!, resources[hash]!.mime), key: hash, album: false, library: library, board: board)
            } else if state.assets[hash] != resolved[hash] {
                var next = state; next.assets[hash] = resolved[hash]; try save(next)
            }
            // The Photos identifier is now durable. Keep interrupted pre-import files, but
            // do not retain a second full original after a confirmed library import/reuse.
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("originals").appendingPathComponent(hash))
        }
        for (n, album) in updates.enumerated() {
            try await check(library, board: board)
            await progress(CollectionAlbumProgress(translated("Updating \(album.title)"), completed: n, total: updates.count))
            var id = state.albums[album.uri]
            if let held = id, !(await library.albumExists(held)) {
                if board { continue }
                id = nil
            }
            if id == nil { id = try await create(.album(album.title), key: album.uri, album: true, library: library, board: board) }
            guard let id else { continue }
            if !fills.contains(album.uri) {
                if state.outgoing?.incoming.contains(id) == true, let local = await library.albumContents(id) {
                    var next = state
                    next.outgoing?.observed[id] = local
                    next.outgoing?.incoming.remove(id)
                    try save(next)
                }
                continue
            }
            // Photos albums contain each asset once, even if distinct remote photos share bytes.
            var seen: Set<String> = []
            let assets = album.resources.compactMap { resolved[$0.sha256] }.filter { seen.insert($0).inserted }
            let remote = LocalAlbumContents(title: album.title, assets: assets)
            var desired = remote
            if let activation = policy?.contents, let revision = snapshot.items[album.uri]?.rev {
                guard let local = await library.albumContents(id) else { throw CarriedError.unavailable }
                if let old = state.incomingContents?[album.uri]?.remote {
                    let removed = Set(old.assets).subtracting(local.assets)
                    let oldIDs = Set(old.assets)
                    let remoteIDs = Set(assets)
                    let added = local.assets.filter { !oldIDs.contains($0) && !remoteIDs.contains($0) }
                    desired = LocalAlbumContents(title: local.title == old.title ? remote.title : local.title,
                                                 assets: assets.filter { !removed.contains($0) } + added)
                } else {
                    let remoteIDs = Set(assets)
                    desired = LocalAlbumContents(title: remote.title, assets: assets + local.assets.filter { !remoteIDs.contains($0) })
                }
                try await check(library, board: board)
                if local != desired {
                    if state.outgoing != nil {
                        var next = state
                        next.outgoing?.incoming.insert(id)
                        try save(next)
                    }
                    try await library.replaceAlbum(id, title: desired.title, assets: desired.assets)
                }
                var next = state
                var applied = next.incomingContents ?? [:]
                applied[album.uri] = .init(scope: snapshot.scope, revision: revision, activation: activation, remote: remote)
                next.incomingContents = applied
                if local != desired || next.outgoing?.incoming.contains(id) == true {
                    next.outgoing?.observed[id] = desired
                    next.outgoing?.incoming.remove(id)
                }
                try save(next)
            } else {
                try await check(library, board: board)
                try await library.replaceAlbum(id, title: desired.title, assets: desired.assets)
            }
        }
        let current = Set(albums.map(\.uri))
        let removals: [String]
        if let policy {
            if let boundary = state.deletionBoundary, boundary.activation == policy.deletion, boundary.boardRevision == policy.revision,
               boundary.scope == snapshot.scope, boundary.revision <= snapshot.asOf {
                removals = (snapshot.ownedAlbumTombstones ?? [:]).filter { $0.value > boundary.revision && !current.contains($0.key) }.keys.sorted()
                if !removals.isEmpty { try await validatePolicy() }
            } else { removals = [] }
        } else { removals = state.albums.keys.filter { !current.contains($0) }.sorted() }
        for uri in removals {
            guard let id = state.albums[uri] else { continue }
            try await check(library, board: board)
            await progress(CollectionAlbumProgress(translated("Removing an album; confirm if Photos asks")))
            if await library.albumExists(id) { try await check(library, board: board); try await library.deleteAlbum(id) }
            var next = state
            next.albums[uri] = nil
            next.outgoing?.observed[id] = nil
            next.outgoing?.waitingForDelivery[id] = nil
            next.outgoing?.incoming.remove(id)
            next.incomingContents?[uri] = nil
            try save(next)
        }
        try await check(library, board: board)
        var next = state
        next.completedAt = Date()
        next.deletionBoundary = policy.flatMap { rule in
            rule.deletion.map { .init(scope: snapshot.scope, revision: snapshot.asOf, activation: $0, boardRevision: rule.revision) }
        }
        try save(next)
        await progress(CollectionAlbumProgress(translated("Albums are up to date"), completed: albums.count, total: albums.count))
    }
}
