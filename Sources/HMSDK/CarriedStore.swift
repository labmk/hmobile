import CryptoKit
import Foundation

public struct CarriedIdentity: Sendable, Equatable, Codable, Hashable {
    public let origin: String
    public let account: String
    public let app: String
    public let mount: String?
    public init(origin: URL, account: String, app: String, mount: String? = nil) {
        self.origin = origin.absoluteURL.absoluteString; self.account = account; self.app = app
        // Preserve the canonical namespace for copies created before instances.
        self.mount = mount == "/" + app ? nil : mount
    }
    public var storageKey: String {
        let parts = ([origin, account, app] + [mount].compactMap { $0 }).map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(parts.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct CarriedMetadata: Sendable, Equatable, Codable {
    public let contract: Data
    public let views: Data
    public init(contract: Data, views: Data) { self.contract = contract; self.views = views }
}

public struct CarriedSnapshot: Sendable, Equatable, Codable {
    public let identity: CarriedIdentity
    public let declaration: AppContract.Sync
    public let metadata: CarriedMetadata?
    public let asOf: Int
    public let scope: String
    public let completedAt: Date
    public let items: [String: SyncChange]
    // Kept only for the owned Photos album consumer. A full walk clears this
    // history, because disappearance after an access or cursor reset is ambiguous.
    var ownedAlbumTombstones: [String: Int]? = nil
}

public struct CarriedProgress: Sendable, Equatable {
    public enum State: String, Sendable { case ready, syncing, offline, authentication, refused, failed, locked }
    public let state: State
    /// Access permits store reads; completedAt separately identifies a complete copy.
    public let readable: Bool
    public let completedAt: Date?
    public let stagedItems: Int
    public let missingResources: Int
    public let error: String?
}

/// A complete copy stays readable while an independently durable stage is being filled.
public actor CarriedStore {
    public nonisolated let identity: CarriedIdentity
    public nonisolated let directory: URL
    nonisolated let completeProtection: Bool
    private let disk: CarriedDisk
    private var preferences: [String: OfflineStorageClass.Preference]
    private var byPath: [String: SyncResource]
    private var windowFields: [String: String]
    private var storageRevision = 0
    private var snapshot: CarriedSnapshot?
    private var stage: Stage?
    private var locked = false
    private enum Access: String, Codable { case allowed, authentication, refused }
    private var access: Access = .allowed
    private var state: CarriedProgress.State = .ready
    private var message: String?
    private var running: Task<CarriedSnapshot, Error>?
    /// Switched off by the person: nothing is read or written until `keep()` (hmobile#467).
    public private(set) var removed: Bool
    private var removedDeclaration: AppContract.Sync?
    /// Objects hashed and found whole in this process, keyed `sha256:bytes`. Objects are
    /// content-addressed and written by rename, so one check per process is enough: hashing
    /// every object after every download made a sync quadratic, and the Home spinner ran for
    /// minutes on the operator's phone (hmobile#238).
    private var verified: Set<String> = []
    /// Concurrent resource downloads in one walk: serial transfers paid one round trip per file.
    static let downloads = 4
    private struct Stage: Codable {
        let declaration: AppContract.Sync
        let metadata: CarriedMetadata?
        var since: Int?
        var asOf: Int?
        var scope: String?
        var after: String?
        var metadataComplete = false
        var seen: Set<String> = []
        var changes: [String: SyncChange] = [:]
    }
    public init(root: URL, identity: CarriedIdentity, completeProtection: Bool = false) throws {
        self.identity = identity
        self.completeProtection = completeProtection
        directory = root.appendingPathComponent(identity.storageKey, isDirectory: true)
        disk = CarriedDisk(directory: directory, completeProtection: completeProtection)
        do { try disk.makeDirectory(directory) }
        catch { throw CarriedError.storage("Cannot create carried data directory") }
        if let held = try disk.read(CarriedIdentity.self, "identity.json") {
            guard held == identity else { throw CarriedError.storage("Carried data belongs to another account") }
        } else { try disk.write(identity, "identity.json") }
        removed = CarriedRemoval.isRemoved(root: root, identity: identity)
        if removed {
            removedDeclaration = (try? disk.read(AppContract.Sync?.self, CarriedRemoval.marker)) ?? nil
            try CarriedRemoval.erase(directory)
        }
        let loadedSnapshot = try disk.read(CarriedSnapshot.self, "snapshot.json")
        if let loadedSnapshot, loadedSnapshot.identity != identity { throw CarriedError.storage("Snapshot identity mismatch") }
        snapshot = loadedSnapshot
        byPath = try Self.index(loadedSnapshot?.items ?? [:])
        windowFields = Self.dateFields(loadedSnapshot?.metadata)
        preferences = try disk.read([String: OfflineStorageClass.Preference].self, "offline.json") ?? [:]
        // Refusal deliberately clears the resumable stage with a durable JSON null.
        stage = try disk.read(Stage?.self, "stage.json") ?? nil
        let loadedAccess = try disk.read(Access.self, "access.json") ?? .allowed
        access = loadedAccess
        if loadedAccess == .authentication { state = .authentication }
        if loadedAccess == .refused { state = .refused }
    }
    public func lock() {
        locked = true; state = .locked; running?.cancel()
    }
    /// Metadata and launcher authorization failures precede the sync route too.
    public func refuse(authentication: Bool = false) throws {
        access = authentication ? .authentication : .refused
        state = authentication ? .authentication : .refused
        running?.cancel()
        try disk.write(access, "access.json")
        stage = nil
        if !removed { try disk.write(Optional<Stage>.none, "stage.json") }
    }
    /// Drops the copy and its files; unsent changes stay. The download is stopped and has ended
    /// before anything is erased, so it cannot write into the emptied store.
    public func remove() async throws {
        guard !locked else { throw CarriedError.locked }
        removed = true
        if let running { running.cancel(); _ = try? await running.value }
        guard !locked else { throw CarriedError.locked }
        removedDeclaration = snapshot?.declaration ?? removedDeclaration
        snapshot = nil; stage = nil; byPath = [:]; windowFields = [:]; verified = []
        storageRevision += 1; message = nil
        if access == .allowed { state = .ready }
        try CarriedRemoval.remove(disk, declaration: removedDeclaration)
    }
    /// Allows a copy again; the next synchronize fills it from the start.
    public func keep() throws {
        guard !locked else { throw CarriedError.locked }
        guard removed else { return }
        try CarriedRemoval.erase(directory)
        do { try FileManager.default.removeItem(at: directory.appendingPathComponent(CarriedRemoval.marker)) }
        catch CocoaError.fileNoSuchFile { }
        catch { throw CarriedError.storage("Cannot keep carried data") }
        removed = false; removedDeclaration = nil
    }
    public func progress(includeResources: Bool = true) -> CarriedProgress {
        let missing: Int
        if includeResources {
            var pending = stage?.since == nil ? [:] : snapshot?.items ?? [:]
            for (uri, change) in stage?.changes ?? [:] {
                if change.isDeleted { pending[uri] = nil } else { pending[uri] = change }
            }
            missing = resources(pending).filter { !$0.optional && !presentObject($0) }.count
        } else {
            missing = 0
        }
        return CarriedProgress(state: state, readable: !locked && access == .allowed, completedAt: snapshot?.completedAt, stagedItems: stage?.changes.count ?? 0,
                               missingResources: missing, error: message)
    }
    public func current() throws -> CarriedSnapshot? { try readable(); return snapshot }
    /// What the outbox sends by: the copy's, or the one it had when it was removed.
    func declaration() throws -> AppContract.Sync? { try readable(); return snapshot?.declaration ?? removedDeclaration }
    public func item(_ uri: String) throws -> Item? {
        try readable()
        guard let change = snapshot?.items[uri], let snapshot,
              isWithinWindow(change, declaration: snapshot.declaration, now: Date()) else { return nil }
        return change.item
    }
    public func items(_ kind: String) throws -> [Item] {
        try readable()
        guard let snapshot else { return [] }
        let now = Date()
        return snapshot.items.values
            .filter { $0.identity.kind == kind && isWithinWindow($0, declaration: snapshot.declaration, now: now) }.sorted { $0.uri < $1.uri }.compactMap(\.item)
    }
    public func resource(_ path: String) throws -> Data? {
        try readable()
        guard let resource = byPath[path] else { return nil }
        if let id = resource.storageClass,
           let preference = preference(id, in: snapshot?.declaration) {
            guard OnlineResourceAge(resource).fits(preference, now: Date()) else { return nil }
            let url = classObject(id, resource.sha256)
            guard let data = try? Data(contentsOf: url) else { return nil }
            guard Self.matches(data, resource) else {
                try? FileManager.default.removeItem(at: url)
                storageRevision += 1
                return nil
            }
            return data
        }
        // A read hashes what it returns: it reads the whole file anyway, and a damaged object
        // must not reach a screen just because it was whole earlier in this process.
        verified.remove(resource.sha256 + ":" + String(resource.bytes))
        guard validObject(resource) else {
            if resource.optional { return nil }
            throw CarriedError.integrity("A carried resource is missing or damaged")
        }
        do { return try Data(contentsOf: object(resource)) }
        catch { throw CarriedError.storage("Cannot read a carried resource") }
    }
    public func synchronize(using client: AppClient, declaration: AppContract.Sync,
                            metadata: CarriedMetadata? = nil, pageSize: Int = 200,
                            progress: @escaping @Sendable (CarriedProgress) async -> Void = { _ in }) async throws -> CarriedSnapshot {
        guard !locked else { throw CarriedError.locked }
        guard !removed else { throw CarriedError.unavailable }
        if let running { return try await running.value }
        if let metadata {
            let contract = try AppContract.parse(metadata.contract, fetchedFrom: client.base)
            let views = try JSONDecoder().decode(ViewsDocument.self, from: metadata.views)
            guard contract.app == identity.app, contract.sync == declaration,
                  Set(declaration.kinds).isSubset(of: Set(views.entities.map(\.kind))) else {
                throw CarriedError.protocolViolation("Carried metadata does not match its declaration")
            }
        }
        let fields = Self.dateFields(metadata ?? snapshot?.metadata)
        guard (declaration.window ?? [:]).keys.allSatisfy({ fields[$0] != nil }) else {
            throw CarriedError.protocolViolation("Each offline window needs the kind's date field")
        }
        if stage?.declaration != nil && stage?.declaration != declaration || stage?.metadata != nil && metadata != nil && stage?.metadata != metadata {
            stage = nil
        }
        let task = Task { try await self.fill(using: client, declaration: declaration, metadata: metadata, pageSize: pageSize, progress: progress) }
        running = task
        defer { running = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    private func readable() throws {
        guard !locked else { throw CarriedError.locked }
        guard access == .allowed else { throw CarriedError.unavailable }
    }
    private func object(_ resource: SyncResource) -> URL { directory.appendingPathComponent("objects", isDirectory: true).appendingPathComponent(resource.sha256) }
    private func validObject(_ resource: SyncResource) -> Bool {
        let key = resource.sha256 + ":" + String(resource.bytes)
        if verified.contains(key) {
            if FileManager.default.fileExists(atPath: object(resource).path) { return true }
            verified.remove(key)
        }
        guard let (hash, bytes) = try? CarriedDisk.hash(object(resource)) else { return false }
        guard hash == resource.sha256 && bytes == resource.bytes else { return false }
        verified.insert(key); return true
    }
    /// Progress counts without hashing: verified, or present at the declared size.
    private func presentObject(_ resource: SyncResource) -> Bool {
        if verified.contains(resource.sha256 + ":" + String(resource.bytes)) { return true }
        let size = (try? FileManager.default.attributesOfItem(atPath: object(resource).path)[.size] as? NSNumber)?.intValue
        return size == resource.bytes
    }
    private func downloaded(_ resource: SyncResource) { verified.insert(resource.sha256 + ":" + String(resource.bytes)) }
    private func resources(_ changes: [String: SyncChange]) -> [SyncResource] {
        var held: [String: SyncResource] = [:]
        for change in changes.values { for resource in change.resources ?? [] { held[resource.path + "\n" + resource.sha256] = resource } }
        return held.values.sorted { $0.path == $1.path ? $0.sha256 < $1.sha256 : $0.path < $1.path }
    }
    public func offlinePreferences() throws -> [String: OfflineStorageClass.Preference] {
        try readable()
        return (snapshot?.declaration.offline ?? []).reduce(into: [:]) { values, storage in
            values[storage.id] = preferences[storage.id] ?? storage.preference
        }
    }

    public func setOfflinePreference(_ value: OfflineStorageClass.Preference, for id: String) throws {
        try readable()
        guard preference(id, in: snapshot?.declaration) != nil,
              value.days.map({ $0 > 0 }) ?? true, value.bytes.map({ $0 >= 0 }) ?? true else {
            throw CarriedError.protocolViolation("Invalid offline storage preference")
        }
        var updated = preferences
        updated[id] = value
        try disk.write(updated, "offline.json")
        preferences = updated
        storageRevision += 1
        try trimClasses()
    }

    /// Keep a shown resource only if its current manifest and class still allow it.
    func rememberResource(_ data: Data, path: String, expected: SyncResource) throws {
        try readable()
        guard byPath[path] == expected else { throw CarriedError.unavailable }
        guard Self.matches(data, expected) else { throw CarriedError.integrity("Downloaded resource differs from its manifest") }
        guard let id = expected.storageClass, let value = preference(id, in: snapshot?.declaration),
              OnlineResourceAge(expected).fits(value, now: Date()) else { return }
        let retained = try trimClass(id, preference: value, adding: expected.sha256)
        if retained.contains(expected.sha256) {
            try CarriedDisk.atomic(data, to: classObject(id, expected.sha256), completeProtection: completeProtection)
            storageRevision += 1
        }
    }

    func classedResource(_ path: String) throws -> SyncResource? {
        try readable()
        guard let resource = byPath[path], resource.storageClass != nil else { return nil }
        return resource
    }

    private func preference(_ id: String, in declaration: AppContract.Sync?) -> OfflineStorageClass.Preference? {
        declaration?.offline?.first(where: { $0.id == id }).map { preferences[id] ?? $0.preference }
    }

    private func classFolder(_ id: String) -> URL {
        directory.appendingPathComponent("classes", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    private func classObject(_ id: String, _ hash: String) -> URL { classFolder(id).appendingPathComponent(hash) }

    private static func matches(_ data: Data, _ resource: SyncResource) -> Bool {
        data.count == resource.bytes && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == resource.sha256
    }

    private static func index(_ items: [String: SyncChange]) throws -> [String: SyncResource] {
        var index: [String: SyncResource] = [:]
        for change in items.values {
            for resource in change.resources ?? [] {
                if let held = index[resource.path] {
                    guard held.sha256 == resource.sha256, held.storageClass == resource.storageClass,
                          held.bytes == resource.bytes, held.mime == resource.mime else {
                        throw CarriedError.protocolViolation("Resource path has conflicting revisions")
                    }
                    if !held.optional || (resource.optional && OnlineResourceAge(held) >= OnlineResourceAge(resource)) { continue }
                }
                index[resource.path] = resource
            }
        }
        return index
    }

    private static func dateFields(_ metadata: CarriedMetadata?) -> [String: String] {
        guard let metadata, let views = try? JSONDecoder().decode(ViewsDocument.self, from: metadata.views) else { return [:] }
        return views.entities.reduce(into: [:]) { fields, entity in
            fields[entity.kind] = entity.field(.date)?.key
        }
    }

    private func isWithinWindow(_ change: SyncChange, declaration: AppContract.Sync, now: Date) -> Bool {
        let kind = change.identity.kind
        guard let days = declaration.window?[kind], let key = windowFields[kind] else { return true }
        return OfflineWindow.includes(change.item?[key]?.string, days: days, now: now)
    }

    public func maintainOfflineFiles() throws {
        try readable()
        try trimClasses()
    }

    private func trimClasses() throws {
        let root = directory.appendingPathComponent("classes", isDirectory: true)
        let active = snapshot?.declaration.offline ?? []
        if FileManager.default.fileExists(atPath: root.path) {
            for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where !active.contains(where: { $0.id == folder.lastPathComponent }) {
                try FileManager.default.removeItem(at: folder)
            }
        }
        for storage in active {
            _ = try trimClass(storage.id, preference: preferences[storage.id] ?? storage.preference)
        }
    }

    private func trimClass(_ id: String, preference: OfflineStorageClass.Preference, adding: String? = nil,
                           carry: Bool = false) throws -> Set<String> {
        let folder = classFolder(id)
        let files = FileManager.default.fileExists(atPath: folder.path)
            ? try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) : []
        var candidates = Set(files.map(\.lastPathComponent))
        if let adding { candidates.insert(adding) }
        let selection = retainedClass(id, preference: preference, candidates: carry ? nil : candidates)
        for file in files where !selection.contains(file.lastPathComponent) {
            try FileManager.default.removeItem(at: file)
        }
        return selection
    }

    private func retainedClass(_ id: String, preference: OfflineStorageClass.Preference, candidates: Set<String>?) -> Set<String> {
        let now = Date()
        let eligible = byPath.values.filter {
            $0.storageClass == id && (candidates?.contains($0.sha256) ?? true) && OnlineResourceAge($0).fits(preference, now: now)
        }.sorted { a, b in
            let ageA = OnlineResourceAge(a), ageB = OnlineResourceAge(b)
            return ageA == ageB ? a.path < b.path : ageA > ageB
        }
        var retained: Set<String> = []
        var left = preference.bytes ?? Int.max
        for resource in eligible {
            guard !retained.contains(resource.sha256) else { continue }
            guard resource.bytes <= left else { break }
            left -= resource.bytes
            retained.insert(resource.sha256)
        }
        return retained
    }

    public func downloadOfflineFiles(using client: AppClient) async throws {
        try readable()
        let revision = storageRevision
        try trimClasses()
        for storage in snapshot?.declaration.offline ?? [] {
            let value = preferences[storage.id] ?? storage.preference
            guard value.mode == .carry else { continue }
            let targets = try trimClass(storage.id, preference: value, carry: true)
            var seen: Set<String> = []
            let ordered = byPath.values.filter { $0.storageClass == storage.id && targets.contains($0.sha256) }
                .sorted { OnlineResourceAge($0) > OnlineResourceAge($1) }
            for resource in ordered where seen.insert(resource.sha256).inserted {
                try Task.checkCancellation()
                guard !removed else { return }
                let destination = classObject(storage.id, resource.sha256)
                if let size = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size == resource.bytes { continue }
                let temporary = directory.appendingPathComponent(".class-download-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: temporary) }
                do {
                    try await client.syncResource(resource, to: temporary, completeProtection: completeProtection)
                } catch {
                    try Task.checkCancellation()
                    continue
                }
                try readable()
                guard byPath[resource.path] == resource, let current = preference(storage.id, in: snapshot?.declaration),
                      current.mode == .carry, OnlineResourceAge(resource).fits(current, now: Date()) else { continue }
                if revision != storageRevision,
                   try !trimClass(storage.id, preference: current, adding: resource.sha256).contains(resource.sha256) { continue }
                try disk.makeDirectory(destination.deletingLastPathComponent())
                try CarriedDisk.finish(temporary, to: destination, completeProtection: completeProtection)
            }
        }
    }

    private func fill(using client: AppClient, declaration: AppContract.Sync, metadata: CarriedMetadata?, pageSize: Int,
                      progress: @escaping @Sendable (CarriedProgress) async -> Void) async throws -> CarriedSnapshot {
        state = .syncing; message = nil
        var resets = 0
        do {
            if stage == nil { stage = Stage(declaration: declaration, metadata: metadata, since: access == .allowed && snapshot?.declaration == declaration ? snapshot?.asOf : nil); try disk.write(stage, "stage.json") }
            while true {
                try Task.checkCancellation(); guard !locked else { throw CarriedError.locked }
                while stage?.metadataComplete != true {
                    let prior = stage ?? Stage(declaration: declaration, metadata: metadata, since: access == .allowed && snapshot?.declaration == declaration ? snapshot?.asOf : nil)
                    let page: SyncPage
                    do { page = try await client.syncPage(declaration, app: identity.app, since: prior.since.map(String.init), after: prior.after, limit: pageSize) }
                    catch HMError.http(410, _) {
                        guard resets == 0 else { throw CarriedError.protocolViolation("A fresh snapshot was refused") }
                        resets += 1; stage = Stage(declaration: declaration, metadata: metadata, since: nil); try disk.write(stage, "stage.json"); continue
                    }
                    try Task.checkCancellation(); guard !locked else { throw CarriedError.locked }
                    if let expected = prior.scope, page.scope != expected { throw CarriedError.protocolViolation("Scope changed within a sync walk") }
                    if let expected = prior.asOf, page.asOf != expected { throw CarriedError.protocolViolation("Revision changed within a sync walk") }
                    if prior.asOf == nil, prior.since != nil, let snapshot, page.scope != snapshot.scope {
                        stage = Stage(declaration: declaration, metadata: metadata, since: nil); try disk.write(stage, "stage.json"); continue
                    }
                    var next = prior; next.asOf = page.asOf; next.scope = page.scope
                    for change in page.changes {
                        guard next.changes[change.uri] == nil else { throw CarriedError.protocolViolation("Item repeated within a sync walk") }
                        next.changes[change.uri] = change
                    }
                    next.after = page.next; next.metadataComplete = page.next == nil
                    if let after = page.next, !next.seen.insert(after).inserted { throw CarriedError.protocolViolation("Cursor repeated within a sync walk") }
                    try disk.write(next, "stage.json"); stage = next; await progress(self.progress())
                }
                guard let full = stage, let revision = full.asOf, let scope = full.scope else { throw CarriedError.protocolViolation("Incomplete sync boundary") }
                var items = full.since == nil ? [:] : snapshot?.items ?? [:]
                var albumTombstones = full.since == nil ? [:] : snapshot?.ownedAlbumTombstones ?? [:]
                for (uri, change) in full.changes {
                    if change.isDeleted {
                        if change.reason == nil, identity.app == "hmfoto", change.identity.kind == "collection",
                           items[uri]?.item?["mine"]?.bool == true {
                            albumTombstones[uri] = change.rev
                        }
                        items[uri] = nil
                    } else {
                        albumTombstones[uri] = nil
                        items[uri] = change
                    }
                }
                let fields = Self.dateFields(full.metadata ?? snapshot?.metadata)
                let now = Date()
                items = items.filter { _, change in
                    let kind = change.identity.kind
                    guard let key = fields[kind], let days = declaration.window?[kind] else { return true }
                    return OfflineWindow.includes(change.item?[key]?.string, days: days, now: now)
                }
                let index = try Self.index(items)
                let classIDs = Set((declaration.offline ?? []).map(\.id))
                guard index.values.allSatisfy({ $0.storageClass.map(classIDs.contains) ?? true }) else {
                    throw CarriedError.protocolViolation("Resource has an undeclared storage class")
                }
                let required = index.values.filter { !$0.optional }.sorted { $0.path < $1.path }
                // One download per object: two paths with the same bytes share one file, and two
                // concurrent writers to it would race on the final rename.
                var objects = Set<String>()
                let missing = required.filter { !validObject($0) && objects.insert($0.sha256).inserted }
                if !missing.isEmpty {
                    let targets = missing.map { ($0, object($0)) }
                    try await withThrowingTaskGroup(of: SyncResource.self) { group in
                        var next = 0
                        func start() {
                            guard next < targets.count else { return }
                            let (resource, destination) = targets[next]; next += 1
                            group.addTask { [completeProtection] in
                                try await client.syncResource(resource, to: destination, completeProtection: completeProtection)
                                return resource
                            }
                        }
                        for _ in 0..<Self.downloads { start() }
                        while let done = try await group.next() {
                            downloaded(done)
                            try Task.checkCancellation(); guard !locked else { throw CarriedError.locked }
                            await progress(self.progress())
                            start()
                        }
                    }
                }
                let ready = CarriedSnapshot(identity: identity, declaration: declaration, metadata: full.metadata ?? snapshot?.metadata, asOf: revision, scope: scope, completedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)), items: items, ownedAlbumTombstones: albumTombstones.isEmpty ? nil : albumTombstones)
                try disk.write(ready, "snapshot.json"); snapshot = ready; byPath = index; windowFields = fields
                storageRevision += 1
                try? trimClasses()
                try disk.write(Access.allowed, "access.json"); access = .allowed
                // Persist the next delta boundary with the snapshot. A crash before this write
                // can only replay the completed stage, never expose an incomplete manifest.
                stage = Stage(declaration: declaration, metadata: metadata, since: revision); try disk.write(stage, "stage.json")
                await progress(self.progress())
                // Catch changes that left the bounded walk, then stop once caught up.
                let check = try await client.syncPage(declaration, app: identity.app, since: String(revision), limit: pageSize)
                try Task.checkCancellation(); guard !locked else { throw CarriedError.locked }
                if check.scope == scope && check.asOf == revision && check.changes.isEmpty && check.next == nil {
                    state = .ready; await progress(self.progress()); return ready
                }
                // Replay the first delta page through the ordinary durable stage path. A
                // scope change restarts a snapshot; no response is patched into a live copy.
            }
        } catch {
            if locked || Task.isCancelled {
                state = locked ? .locked : access == .authentication ? .authentication : access == .refused ? .refused : .offline
                await progress(self.progress())
                if locked { throw CarriedError.locked }
                throw CancellationError()
            }
            switch error {
            case HMError.unauthenticated: state = .authentication; access = .authentication; try? disk.write(access, "access.json")
            case HMError.forbidden, HMError.http(404, _): state = .refused; access = .refused; try? disk.write(access, "access.json"); stage = Stage(declaration: declaration, metadata: metadata, since: nil); try? disk.write(stage, "stage.json")
            case HMError.http(let code, _) where code == 429 || code >= 500: state = .offline
            case HMError.transport: state = .offline
            case is URLError: state = .offline
            default: state = .failed
            }
            if error is CarriedError {
                // Integrity/protocol failures need a new manifest, while ordinary interrupted
                // transport preserves its cursor and already verified content objects.
                if case CarriedError.integrity = error { stage = Stage(declaration: declaration, metadata: metadata, since: nil); try? disk.write(stage, "stage.json") }
                if case CarriedError.protocolViolation = error { stage = Stage(declaration: declaration, metadata: metadata, since: nil); try? disk.write(stage, "stage.json") }
            }
            message = String(describing: error); await progress(self.progress()); throw error
        }
    }
}
