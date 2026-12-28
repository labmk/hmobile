import CryptoKit
import Foundation
import HMSDK
import MapKit
import QuartzCore
import os

// State kept beyond one screen's life (hmobile#270: "the map always loads
// all new", "where can we have more state to smooth it out"). Lists and thumbnails were in the
// screen's @State and an ephemeral URLSession, so every visit and every launch fetched them again.

/// Signposts for Instruments (Points of Interest and os_signpost): a list page, an image read,
/// its decode, the gallery's sections. Free when nothing records (docs/development.md).
enum Perf {
    static let log = OSSignposter(subsystem: "hm.hmobile", category: .pointsOfInterest)
    static let gallery = OSSignposter(subsystem: "hm.hmobile", category: "Gallery")

    static func interval<T, E: Error>(_ name: StaticString, in s: OSSignposter = log, _ body: () throws(E) -> T) throws(E) -> T {
        let state = s.beginInterval(name, id: s.makeSignpostID())
        defer { s.endInterval(name, state) }
        return try body()
    }

    static func interval<T, E: Error>(_ name: StaticString, in s: OSSignposter = log, _ body: () async throws(E) -> T) async throws(E) -> T {
        let state = s.beginInterval(name, id: s.makeSignpostID())
        defer { s.endInterval(name, state) }
        return try await body()
    }
}

/// A screen holds the lease it opened with. Never resolve a late response against
/// whoever happens to be signed in when the request finishes.
@MainActor final class WarmCache {
    private static let marker = "warm-cache-owner-v1"
    private(set) static var current: WarmCache?
    private weak var client: HMCClient?
    let namespace: String
    let lists: ListSnapshots
    var regions: [String: MKCoordinateRegion] = [:]
    /// The pins Places last drew from a carried copy: a visit draws them at once and reads behind
    /// (hmobile#455). One set, in memory only; the carried copy itself is what stays on disk.
    var pins: (key: String, items: [Item])?
    let images = ImageStore()

    private init(_ client: HMCClient, namespace: String) {
        self.client = client
        self.namespace = namespace
        lists = ListSnapshots(namespace: namespace)
    }

    static func lease(for app: AppClient) -> WarmCache? {
        guard let owner = app.auth as? HMCClient, let current, current.client === owner else { return nil }
        return current
    }

    static func activate(_ client: HMCClient, account: String) {
        let owner = CarriedIdentity(origin: client.origin, account: account, app: "_warm").storageKey
        let saved = UserDefaults.standard.stringArray(forKey: marker)
        if current?.client === client, saved?.first == owner { return }
        // An installation without a marker may have unowned files from older builds.
        if current != nil || saved?.count != 2 || saved?.first != owner { retire() }
        let namespace = UserDefaults.standard.stringArray(forKey: marker)?.last ?? UUID().uuidString
        UserDefaults.standard.set([owner, namespace], forKey: marker)
        current = WarmCache(client, namespace: namespace)
    }

    /// Counts the clears: a read that began before one must not store what it brings (hmobile#467).
    private(set) var clears = 0

    /// Drops pictures and lists of one app, or of every app, and stays signed in. The decoded
    /// pictures in memory go for all: they are drawn again from the disk or the network.
    func clear(_ base: URL? = nil) async {
        clears += 1
        let scope = base?.absoluteString
        pins = nil
        images.clear()
        lists.drop(scope)
        await ImageDisk.clear(scope)
        await ListSnapshots.erase(scope)
    }

    /// Bytes on disk, by the scope an app's files carry in their name.
    static func sizes() async -> [String: Int] {
        await Task.detached(priority: .utility) {
            var sizes: [String: Int] = [:]
            for directory in [ImageDisk.directory, ListSnapshots.directory] {
                for file in CacheName.files(directory) {
                    sizes[CacheName.scope(of: file), default: 0] += CarriedRemoval.size(file)
                }
            }
            return sizes
        }.value
    }

    static func retire() {
        UserDefaults.standard.removeObject(forKey: marker)
        current?.lists.invalidate()
        current?.regions.removeAll()
        current?.pins = nil
        current?.images.clear()
        current = nil
        ListSnapshots.purge()
        ImageDisk.clear()
    }
}

/// A cache file is named "<app>-<entry>", both hashed: one app's files can be counted and dropped
/// without reading them (hmobile#467). A name without an app is from before 1.59.0.
enum CacheName {
    static func hash(_ text: String, bytes: Int = 16) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }
    /// `app` is the address the app is mounted at.
    static func scope(_ app: String) -> String { hash(app, bytes: 8) }
    static func name(app: String, key: String) -> String { scope(app) + "-" + hash(key) }
    static func scope(of file: URL) -> String {
        let parts = file.lastPathComponent.split(separator: "-")
        return parts.count == 2 ? String(parts[0]) : ""
    }
    static func files(_ directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }
    /// One app's files, or the whole folder.
    static func erase(_ directory: URL, app: String?) {
        guard let app else { try? FileManager.default.removeItem(at: directory); return }
        let own = CacheName.scope(app)
        for file in files(directory) where scope(of: file) == own { try? FileManager.default.removeItem(at: file) }
    }
}

/// Image bytes on disk, under Caches (iOS may purge it; the app's default file protection),
/// keyed by app base and rel: a relaunch draws thumbnails without the network. Capped by bytes,
/// oldest first. A rel is stable for its picture (homesrv, 2026-11-22: it names the item, an hmfoto
/// picture never changes, a regeneration bumps `?o=`, a face crop changes rel), so an entry is
/// never read again. Cleared on sign-out. A carried copy reads its own files and skips this.
enum ImageDisk {
    static let cap = 400 << 20
    static let largest = 8 << 20
    nonisolated(unsafe) static var directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("hm-images", isDirectory: true)
    }()
    private static let queue = DispatchQueue(label: "hm.image.disk", qos: .utility)

    static func read(_ key: String, app: String) async -> Data? {
        let url = directory.appendingPathComponent(CacheName.name(app: app, key: key))
        return await withCheckedContinuation { c in
            queue.async {
                c.resume(returning: try? Data(contentsOf: url))
            }
        }
    }

    static func write(_ key: String, app: String, _ data: Data) {
        guard data.count <= largest else { return }
        let url = directory.appendingPathComponent(CacheName.name(app: app, key: key))
        queue.async {
            try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Oldest first until under the cap; once per launch, off the main thread. A file of no app
    /// (before 1.59.0) is never read again and goes first.
    static func trim() {
        queue.async {
            for file in CacheName.files(directory) where CacheName.scope(of: file).isEmpty { try? FileManager.default.removeItem(at: file) }
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
            var all = files.compactMap { u -> (URL, Date, Int)? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
                return (u, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
            }
            var total = all.reduce(0) { $0 + $1.2 }
            guard total > cap else { return }
            all.sort { $0.1 < $1.1 }
            for (u, _, n) in all where total > cap * 3 / 4 {
                try? FileManager.default.removeItem(at: u)
                total -= n
            }
        }
    }

    static func clear() {
        queue.async { try? FileManager.default.removeItem(at: directory) }
    }

    /// After the writes already queued.
    static func clear(_ app: String?) async {
        await withCheckedContinuation { done in
            queue.async { CacheName.erase(directory, app: app); done.resume() }
        }
    }
}

/// A list as last drawn, per app, entity and query (`EntityView.loadKey`): the screen opens on
/// it at once and reads its first page behind (stale while revalidate). In memory for the
/// session, and the first `kept` items on disk for the next launch. Cleared on sign-out.
struct ListSnapshot: Codable, Sendable {
    var items: [Item]
    var next: String?
    var at: Date

    func extending(_ first: [Item], next firstCursor: String?) -> (items: [Item], next: String?)? {
        EntityPaging.extending(items, cursor: next, with: first, next: firstCursor).map { ($0, next) }
    }

}

@MainActor final class ListSnapshots {
    private static let queue = DispatchQueue(label: "hm.snapshot.disk", qos: .utility)
    private let namespace: String
    private var active = true
    init(namespace: String) { self.namespace = namespace }

    /// The Places map draws every pin; a gallery reopens near its top.
    static let kept = 2500
    private static let retainedEntries = 24
    private static let retainedRows = 10_000
    private nonisolated static let diskBytes = 128 << 20

    private enum Snapshot: Encodable, Sendable {
        case list(ListSnapshot), map(MapIndex)

        var rows: Int {
            switch self {
            case .list(let list): list.items.count
            case .map(let index): index.items.count
            }
        }

        func encode(to encoder: Encoder) throws {
            switch self {
            case .list(let list): try list.encode(to: encoder)
            case .map(let index): try index.encode(to: encoder)
            }
        }
    }

    private var memory: [String: Snapshot] = [:]
    private var recent: [String] = []
    private var revision = 0
    private var pending: [String: Snapshot] = [:]
    private var flush: Task<Void, Never>?
    nonisolated(unsafe) static var directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("hm-lists", isDirectory: true)
    }()

    func get(_ key: String) async -> ListSnapshot? {
        guard active else { return nil }
        if case .list(let list)? = memory[key] { touch(key); return list }
        let version = revision
        let restored = await read(ListSnapshot.self, key)
        guard active, !Task.isCancelled else { return nil }
        if case .list(let latest)? = memory[key] { touch(key); return latest }
        guard revision == version, let restored else { return nil }
        remember(.list(restored), key: key)
        return restored
    }

    func put(_ key: String, items: [Item], next: String?, extending: Bool = false) {
        guard active else { return }
        let list = ListSnapshot(items: items, next: next, at: Date())
        revision += 1
        remember(.list(list), key: key)
        // When an append crosses the cap, leave the prior complete page on disk.
        if items.count > Self.kept, extending { return }
        let disk = ListSnapshot(items: Array(items.prefix(Self.kept)), next: items.count > Self.kept ? nil : next, at: list.at)
        schedule(.list(disk), key: key)
    }

    /// A map index keeps its full set of pins and its ETag, even above the list cap.
    func index(_ key: String) async -> MapIndex? {
        guard active else { return nil }
        let key = key + "|map"
        if case .map(let index)? = memory[key] { touch(key); return index }
        let version = revision
        let restored = await read(MapIndex.self, key)
        guard active, !Task.isCancelled else { return nil }
        if case .map(let latest)? = memory[key] { touch(key); return latest }
        guard revision == version, let restored else { return nil }
        remember(.map(restored), key: key)
        return restored
    }

    func put(_ key: String, index: MapIndex) {
        guard active else { return }
        let key = key + "|map"
        revision += 1
        remember(.map(index), key: key)
        schedule(.map(index), key: key)
    }

    private func touch(_ key: String) {
        if let position = recent.firstIndex(of: key) { recent.remove(at: position) }
        recent.append(key)
    }

    private func remember(_ snapshot: Snapshot, key: String) {
        memory[key] = snapshot
        touch(key)
        var rows = memory.values.reduce(0) { $0 + $1.rows }
        while recent.count > 1, recent.count > Self.retainedEntries || rows > Self.retainedRows {
            rows -= memory.removeValue(forKey: recent.removeFirst())?.rows ?? 0
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private(set) var probeDiskReads = 0
    #endif

    private func read<Value: Decodable & Sendable>(_ type: Value.Type, _ key: String) async -> Value? {
        let url = Self.file(namespace, key)
        #if DEBUG && targetEnvironment(simulator)
        probeDiskReads += 1
        #endif
        return await withCheckedContinuation { done in
            Self.queue.async {
                let value: Value? = Perf.interval("snapshot read") {
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return try? JSONDecoder().decode(type, from: data)
                }
                done.resume(returning: value)
            }
        }
    }

    private func schedule(_ snapshot: Snapshot, key: String) {
        pending[key] = snapshot
        if flush != nil { return }
        flush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled { self?.commitPending() }
        }
    }

    private func commitPending() {
        flush?.cancel()
        flush = nil
        guard active, !pending.isEmpty else { return }
        let writes = pending.map { key, value in (Self.file(namespace, key), value) }
        pending.removeAll()
        Self.queue.async {
            try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            for (file, value) in writes {
                if let data = try? JSONEncoder().encode(value) {
                    try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
            Self.trim()
        }
    }

    nonisolated private static func trim() {
        for file in CacheName.files(directory) where CacheName.scope(of: file).isEmpty { try? FileManager.default.removeItem(at: file) }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let stored = files.compactMap { file -> (URL, Date, Int)? in
            guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var bytes = 0
        for (i, entry) in stored.enumerated() {
            bytes += entry.2
            if i > 0, i >= 96 || bytes > diskBytes {
                try? FileManager.default.removeItem(at: entry.0)
            }
        }
    }

    func invalidate() {
        active = false
        flush?.cancel()
        flush = nil
        pending.removeAll()
        memory.removeAll()
        recent.removeAll()
    }

    /// Forgets one app's lists, or all, with the writes not started yet.
    func drop(_ app: String?) {
        guard let app else {
            pending.removeAll(); memory.removeAll(); recent.removeAll(); revision += 1
            return
        }
        let own = memory.keys.filter { Self.app($0) == app }
        for key in own { memory[key] = nil }
        recent.removeAll { Self.app($0) == app }
        pending = pending.filter { Self.app($0.key) != app }
        revision += 1
    }

    static func erase(_ app: String?) async {
        await withCheckedContinuation { done in
            queue.async { CacheName.erase(directory, app: app); done.resume() }
        }
    }

    /// Enqueued after older writes, before any new lease can write.
    static func purge() {
        queue.async { try? FileManager.default.removeItem(at: directory) }
    }

    #if DEBUG && targetEnvironment(simulator)
    var cachedEntryCount: Int { memory.count }

    static func holdDiskForProbe() -> @Sendable () -> Void {
        let semaphore = DispatchSemaphore(value: 0)
        queue.async { semaphore.wait() }
        return { semaphore.signal() }
    }

    func drainWrites() async {
        commitPending()
        await withCheckedContinuation { done in Self.queue.async { done.resume() } }
    }
    #endif

    /// A list's key starts with its app's address (`EntityView.snapshotKey`).
    nonisolated static func app(_ key: String) -> String { String(key.prefix { $0 != "|" }) }

    nonisolated static func file(_ namespace: String, _ key: String) -> URL {
        directory.appendingPathComponent(CacheName.name(app: app(key), key: namespace + "|" + key) + ".json")
    }
}

/// Hitches while a gallery scrolls, measured on the device itself (hmobile#270): a display link
/// runs only while the scroll view moves, adds up how late each frame came against the one it
/// was due as, and writes one line per scroll to the upload log, which a diagnostic report
/// carries: "gallery scroll 4 col: 2.1 s, 118 frames, hitch 14 ms/s". Apple's own measure is the
/// same ratio (ms of hitch per s of scrolling; under 5 is good, over 10 is felt).
@MainActor final class ScrollHitchMeter: NSObject {
    private var link: CADisplayLink?
    private var due: CFTimeInterval = 0
    private var started: CFTimeInterval = 0
    private var hitch: CFTimeInterval = 0
    private var frames = 0
    var label = "gallery"

    func moving(_ on: Bool) {
        if on, link == nil {
            let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
            l.add(to: .main, forMode: .common)
            (link, due, started, hitch, frames) = (l, 0, CACurrentMediaTime(), 0, 0)
        } else if !on, let l = link {
            l.invalidate(); link = nil
            let seconds = CACurrentMediaTime() - started
            guard seconds > 0.3, frames > 10 else { return }
            let ratio = hitch * 1000 / seconds
            UploadLog.write(String(format: "%@ scroll: %.1f s, %d frames, hitch %.0f ms/s", label, seconds, frames, ratio))
            Perf.gallery.emitEvent("scroll hitch", "\(Int(ratio)) ms/s")
        }
    }

    @objc private func frame(_ l: CADisplayLink) {
        if due > 0 { hitch += max(0, l.timestamp - due - 0.001) }
        due = l.targetTimestamp
        frames += 1
    }
}
