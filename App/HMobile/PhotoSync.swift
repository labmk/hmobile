import CoreLocation
import BackgroundTasks
import HMSDK
import Observation
import Photos
import UniformTypeIdentifiers

/// Auto upload from chosen albums (docs/architecture.md). Photos are staged into the queue
/// lazily, a few at a time, so a large album never copies itself onto the phone at once; HMC
/// chooses where each goes, including declared automatic routes for provenance hints.
@MainActor @Observable
final class PhotoSync: NSObject, PHPhotoLibraryChangeObserver {
    nonisolated static let task = (Bundle.main.bundleIdentifier ?? "hmobile") + ".uploads.sync"
    /// Top the queue up when fewer than this wait, by at most `batch`.
    nonisolated static let low = 10, batch = 20

    private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var albums: [String] = UserDefaults.standard.stringArray(forKey: "hmPhotoAlbums") ?? []
    private(set) var running = false
    private(set) var backlogRevision = 0
    /// The last pass found nothing new: no pass until the library or the albums change.
    var exhausted = false
    /// Forced sync is running (ForcedSync): the queue is kept `ForcedSync.low` deep, not `low`.
    var forced = false
    private var lowMark: Int { forced ? ForcedSync.low : Self.low }
    private let uploads: Uploads
    private let importedAssetIDs: @MainActor () async throws -> Set<String>
    /// The sha256 of every live upload on HMC (its index, 1.10), read once per launch: an asset
    /// whose original hashes to one of them is already there and is claimed, not sent.
    private var remoteHashes: Set<String> = []
    /// When to read the index again: never once read, ten minutes after a failed read.
    private var indexDue = Date.distantPast
    static let indexedKey = "hmIndexed"

    init(uploads: Uploads, importedAssetIDs: @escaping @MainActor () async throws -> Set<String>) {
        self.uploads = uploads
        self.importedAssetIDs = importedAssetIDs
        super.init()
        if status == .authorized { PHPhotoLibrary.shared().register(self) }
        uploads.onDrain = { [weak self] in Task { await self?.run() } }
    }

    var enabled: Bool { status == .authorized && !albums.isEmpty }

    func requestAccess() async {
        status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if status == .authorized {
            PHPhotoLibrary.shared().register(self)
            await uploads.reviewFailedAlbum()
        }
    }

    /// Albums to choose from: the person's own, plus Recents and Favorites.
    func available() -> [Album] {
        var out: [Album] = []
        let smart = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
        smart.enumerateObjects { c, _, _ in
            if [.smartAlbumUserLibrary, .smartAlbumFavorites].contains(c.assetCollectionSubtype) { out.append(Album(c)) }
        }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            out.append(Album(c))
        }
        return out
    }

    func toggle(_ id: String) {
        if let i = albums.firstIndex(of: id) { albums.remove(at: i) } else { albums.append(id) }
        UserDefaults.standard.set(albums, forKey: "hmPhotoAlbums")
        exhausted = false
        Task { await run() }
    }

    /// One pass: when fewer than `low` wait, stage up to `batch` assets not yet known, newest
    /// first, then back through history: a photo taken since the last pass is
    /// staged before the backlog, and the queue sends it first (`UploadQueue.newestFirst`). Exporting an iCloud original can download it, so a pass is bounded.
    /// `pump: false` when the caller hands the queue over itself (`Uploads.leaving`).
    /// Passes go on while fewer than `low` wait: one HMC's index answers in full enqueues
    /// nothing, and nothing else would start the next. An asset that cannot be exported is left
    /// for the next run, not retried in this one.
    func run(pump: Bool = true) async {
        guard enabled, uploads.snapshot?.paused != true, !running, !exhausted,
              let q = uploads.queue, let client = uploads.client else { return }
        running = true
        defer { running = false }
        do {
            if let board = try await client.syncBoard(), try !SyncBoardSetup(board).uploadsNewItems { return }
        } catch {
            UploadLog.write("sync: photo policy unavailable; wait before staging new library items")
            return
        }
        guard !Task.isCancelled, uploads.queue === q, uploads.client === client else { return }
        await readIndex()
        let selection = await Self.candidates(albums)
        do {
            try await q.remember(hint: "favorite", sources: selection.assets.filter {
                selection.favorites.contains($0.localIdentifier)
            }.flatMap { asset in Self.parts(asset).map { Self.key(asset, $0) } })
        } catch {
            UploadLog.write("sync: cannot retain Favorites provenance; try again")
            return
        }
        var skipped = Set<String>()
        while !Task.isCancelled, await q.snapshot.waiting < lowMark {
            do { skipped.formUnion(try await importedAssetIDs()) }
            catch { UploadLog.write("sync: album import provenance unavailable; wait before staging"); return }
            guard !Task.isCancelled, uploads.queue === q, uploads.client === client else { return }
            let known = await q.known
            let picked = await Self.pick(selection, known: known, skipped: skipped)
            exhausted = picked.isEmpty
            if exhausted { break }
            let heldCorrections: Set<String>
            do { heldCorrections = try PhotoCorrectionStore.heldAssets(in: q.directory) }
            catch { UploadLog.write("sync: correction provenance unavailable; wait before staging"); return }
            for asset in picked where heldCorrections.contains(asset.localIdentifier) {
                let edit = try? await OwnedPhotoLibrary().correctionEdit(asset.localIdentifier)
                if case .correction? = edit { skipped.insert(asset.localIdentifier) }
                if edit == nil { skipped.insert(asset.localIdentifier) }
            }
            let remotes = await Self.remotes(picked.map(\.localIdentifier))
            var claims: [(sha256: String, source: String)] = [], held: [String] = [], absent: [String] = []
            for asset in picked where !skipped.contains(asset.localIdentifier) {
                let base = remotes[asset.localIdentifier] ?? Self.localPrefix + asset.localIdentifier
                // Each part not yet known: the original, a Live Photo's motion, an edit's rendering.
                for part in Self.parts(asset) where !known.contains(Self.key(asset, part)) {
                    if Task.isCancelled { break }
                    let remote = part.key(base)
                    let staged = await Self.stage(asset, part, hashes: remoteHashes)
                    guard case .file(let file, let name, let mime, let sha) = staged else {
                        if case .absent = staged { absent.append(Self.key(asset, part)); continue }
                        skipped.insert(asset.localIdentifier); break
                    }
                    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                    if let sha {
                        claims.append((sha, remote))
                        held.append(Self.key(asset, part))
                        continue
                    }
                    _ = try? await q.enqueue(file: file, filename: name, mime: mime, source: Self.key(asset, part), remote: remote,
                                         taken: asset.creationDate.map { IngestTaken.string($0) },
                                         place: PhotoSync.place(asset))
                }
            }
            // Parts Photos' flags promised and the asset does not have: never looked for again.
            if !absent.isEmpty { await q.adopt(absent) }
            if !held.isEmpty {
                await q.adopt(held)
                // Best effort: without it a later phone finds these by hash instead of by id.
                let n = (try? await uploads.client?.claim(claims).count) ?? 0
                UploadLog.write("sync: \(held.count) already on HMC, \(n) claimed")
            }
            backlogRevision += 1
        }
        if pump { await q.pump() }
    }

    /// HMC's upload index (1.10, hmobile#39), once per launch, or again after a failed read: a
    /// source HMC holds becomes known to the queue, so a reinstall or a new phone sends nothing
    /// HMC has. A 404 is a 1.9 HMC, and sync carries on as before.
    private func readIndex() async {
        guard let q = uploads.queue, let client = uploads.client, Date() >= indexDue else { return }
        indexDue = Date().addingTimeInterval(600)
        let rows: [IndexRow]?
        do { rows = try await client.uploadIndex() } catch {
            UploadLog.write("index: \(error)")
            return
        }
        indexDue = .distantFuture
        Shared.defaults.set(rows != nil, forKey: Self.indexedKey)
        await q.setIndexed(rows != nil)
        guard let rows else { UploadLog.write("index: none on HMC (1.9)"); return }
        let parts = await Self.locals(rows.compactMap(\.source))
        await q.adopt(parts.map { $0.part.key(Self.prefix + $0.id) })
        remoteHashes = Set(rows.map(\.sha256))
        exhausted = false
        backlogRevision += 1
        UploadLog.write("index: \(rows.count) on HMC, \(parts.count) on this phone by id")
    }

    /// The newest `n` assets of the chosen albums the queue already knows, with the name they went
    /// as (Take back).
    func recent(_ n: Int) async -> [(source: String, filename: String, remote: String?)] {
        guard let q = uploads.queue else { return [] }
        let known = await q.known
        var picked: [PHAsset] = []
        for asset in await Self.candidates(albums).assets where picked.count < n {
            if known.contains(Self.source(asset)) { picked.append(asset) }
        }
        let remotes = await Self.remotes(picked.map(\.localIdentifier))
        // Every part that went, so a Live Photo's motion and an edit go back with the original.
        var out: [(source: String, filename: String, remote: String?)] = []
        for asset in picked {
            for part in PhotoPart.allCases where known.contains(Self.key(asset, part)) {
                guard let (_, name) = Self.resource(asset, part) else { continue }
                out.append((Self.key(asset, part), name, remotes[asset.localIdentifier].map(part.key)))
            }
        }
        return out
    }

    #if DEBUG
    /// The whole library (Recents) as the one album, for `-hmSyncLibrary`.
    func chooseLibrary() {
        let lib = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil)
        guard let id = lib.firstObject?.localIdentifier, !albums.contains(id) else { return }
        toggle(id)
    }
    #endif

    /// After a take back: the forgotten assets are new again.
    func again() {
        exhausted = false
        backlogRevision += 1
        Task { await run() }
    }

    /// Counts selected assets still to stage, even when paused or the queue is full. Only reads
    /// Photos metadata and the local ledgers. Originals already on HMC by hash are removed from
    /// the count when normal staging checks their bytes.
    func countBacklog(albums: [String], queue: UploadQueue) async -> Int? {
        guard let imported = try? await importedAssetIDs(), uploads.queue === queue,
              !Task.isCancelled else { return nil }
        let scan = Task.detached(priority: .utility) { () -> Int? in
            guard let held = try? PhotoCorrectionStore.heldAssets(in: queue.directory) else { return nil }
            let selection = Self.collect(albums, newestFirst: false)
            let known = await queue.known
            var count = 0
            for asset in selection.assets {
                if Task.isCancelled { return nil }
                let id = asset.localIdentifier
                guard !imported.contains(id), Self.hasUnstagedPart(asset, known: known) else { continue }
                if held.contains(id) {
                    switch try? await OwnedPhotoLibrary().correctionEdit(id) {
                    case .correction?, nil: continue
                    default: break
                    }
                }
                count += 1
            }
            return count
        }
        return await withTaskCancellationHandler {
            await scan.value
        } onCancel: {
            scan.cancel()
        }
    }

    /// The chosen albums' assets, newest first, and which came from Favorites.
    struct Selection: @unchecked Sendable {
        var assets: [PHAsset]
        var favorites: Set<String>
    }

    /// Album overlap is merged before the known/index filter. Only the selected Favorites
    /// smart album grants provenance; a translated title or an asset's flag alone does not.
    /// Off the main thread, as all of a pass's Photos and file work: Photos answers synchronously,
    /// and a whole library's fetch and sort, run on every drain, froze the map and the gallery
    /// for 0.4 s each time while uploads ran (report 20261122T205212Z).
    nonisolated static func candidates(_ albums: [String]) async -> Selection {
        await Task.detached(priority: .utility) { Perf.interval("sync candidates") { collect(albums) } }.value
    }

    nonisolated private static func collect(_ albums: [String], newestFirst: Bool = true) -> Selection {
        let cols = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: albums, options: nil)
        let opts = PHFetchOptions()
        if newestFirst { opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)] }
        opts.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                     PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        var seen = Set<String>(), favorites = Set<String>(), out: [PHAsset] = []
        cols.enumerateObjects { c, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            PHAsset.fetchAssets(in: c, options: opts).enumerateObjects { a, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                if c.assetCollectionSubtype == .smartAlbumFavorites { favorites.insert(a.localIdentifier) }
                if seen.insert(a.localIdentifier).inserted { out.append(a) }
            }
        }
        guard newestFirst else { return Selection(assets: out, favorites: favorites) }
        let dated = out.map { ($0, $0.creationDate ?? .distantPast) }.sorted { $0.1 > $1.1 }
        return Selection(assets: dated.map(\.0), favorites: favorites)
    }

    /// Up to `batch` assets with a part the queue does not know, newest first.
    nonisolated static func pick(_ selection: Selection, known: Set<String>, skipped: Set<String>) async -> [PHAsset] {
        let picked = await Task.detached(priority: .utility) {
            Selection(assets: Array(selection.assets.lazy.filter { a in
                !skipped.contains(a.localIdentifier) && hasUnstagedPart(a, known: known)
            }.prefix(batch)), favorites: [])
        }.value
        return picked.assets
    }

    nonisolated private static func hasUnstagedPart(_ asset: PHAsset, known: Set<String>) -> Bool {
        parts(asset).contains { !known.contains(key(asset, $0)) }
    }

    /// One part read from Photos into a file of its own: `absent` when the asset has no such
    /// part, `unreadable` when Photos cannot give it, else the file, with the sha256 when HMC
    /// already holds those bytes (`hashes`, its index).
    enum Staged: @unchecked Sendable {
        case absent, unreadable
        case file(URL, name: String, mime: String, onHMC: String?)
    }

    nonisolated static func stage(_ asset: PHAsset, _ part: PhotoPart, hashes: Set<String>) async -> Staged {
        let a = Selection(assets: [asset], favorites: [])
        return await Task.detached(priority: .utility) {
            await Perf.interval("sync stage") {
                guard let (r, name) = resource(a.assets[0], part) else { return Staged.absent }
                guard let (file, mime) = await export(r, as: name) else { return .unreadable }
                let sha = hashes.isEmpty ? nil : (try? UploadQueue.sha256(file)).flatMap { hashes.contains($0) ? $0 : nil }
                return .file(file, name: name, mime: mime, onHMC: sha)
            }
        }.value
    }

    nonisolated static func restoreForResend(_ entry: UploadQueue.Entry) async -> URL? {
        let local: (id: String, part: PhotoPart)
        if let source = entry.source, source.hasPrefix(prefix) {
            let key = PhotoPart.split(String(source.dropFirst(prefix.count)))
            local = (key.base, key.part)
        } else if let remote = entry.remote, let match = await locals([remote]).first {
            local = match
        } else {
            return nil
        }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [local.id], options: nil).firstObject,
              case let .file(file, _, _, _) = await stage(asset, local.part, hashes: []) else { return nil }
        return file
    }

    /// The queue's key for an asset: this phone's own id, unchanged since 0.6 so a ledger from
    /// before the index still knows its photos.
    nonisolated static let prefix = "photos:"
    nonisolated static func source(_ a: PHAsset) -> String { prefix + a.localIdentifier }
    /// The asset's location as contract 1.56 `place`; nil when Photos holds none (or 0,0, which
    /// is how a stripped location reads).
    nonisolated static func place(_ a: PHAsset) -> String? {
        guard let c = a.location?.coordinate, CLLocationCoordinate2DIsValid(c), c.latitude != 0 || c.longitude != 0 else { return nil }
        return IngestPlace.string(latitude: c.latitude, longitude: c.longitude)
    }
    nonisolated static func key(_ a: PHAsset, _ p: PhotoPart) -> String { p.key(source(a)) }

    /// The parts an asset should go as, from its flags alone (no resource read): a Live Photo adds
    /// its motion, an edit its rendering (docs/architecture.md).
    nonisolated static func parts(_ a: PHAsset) -> [PhotoPart] {
        PhotoPart.expected(live: a.mediaSubtypes.contains(.photoLive), edited: a.hasAdjustments)
    }

    /// What HMC records (hmkit#218 comment 6496): the iCloud Photos id, the same on every device of
    /// the person, else this phone's id, which only a reinstall on this phone can use.
    nonisolated static let cloudPrefix = "ios-cloud:", localPrefix = "ios-local:"

    /// Wire sources by local id, in one call. Off the main thread: Photos answers synchronously.
    nonisolated static func remotes(_ ids: [String]) async -> [String: String] {
        await Task.detached {
            var out: [String: String] = [:]
            for (id, r) in PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: ids) {
                if case .success(let c) = r { out[id] = cloudPrefix + c.stringValue }
            }
            for id in ids where out[id] == nil { out[id] = localPrefix + id }
            return out
        }.value
    }

    /// The local id and part of each of HMC's sources that is in this library. A source of
    /// another kind (a share, an Android phone) is not a photo here and is passed over.
    nonisolated static func locals(_ sources: [String]) async -> [(id: String, part: PhotoPart)] {
        await Task.detached {
            let split = sources.map(PhotoPart.split)
            var ids: [String: String] = [:]
            for (base, _) in split where base.hasPrefix(localPrefix) { ids[base] = String(base.dropFirst(localPrefix.count)) }
            let cloud = Set(split.map(\.base).filter { $0.hasPrefix(cloudPrefix) })
                .map { PHCloudIdentifier(stringValue: String($0.dropFirst(cloudPrefix.count))) }
            if !cloud.isEmpty {
                for (c, r) in PHPhotoLibrary.shared().localIdentifierMappings(for: cloud) {
                    if case .success(let id) = r { ids[cloudPrefix + c.stringValue] = id }
                }
            }
            // An ios-local id from another phone names nothing here; keep only assets that exist.
            var have = Set<String>()
            PHAsset.fetchAssets(withLocalIdentifiers: Array(Set(ids.values)), options: nil)
                .enumerateObjects { a, _, _ in have.insert(a.localIdentifier) }
            return split.compactMap { s in ids[s.base].flatMap { have.contains($0) ? ($0, s.part) : nil } }
        }.value
    }

    /// The resource a part is read from and the name it goes as; nil, the asset has no such part.
    /// Photos names every rendering `FullSizeRender`, so an edit goes as `<original>-edited`.
    nonisolated static func resource(_ a: PHAsset, _ part: PhotoPart) -> (PHAssetResource, String)? {
        let rs = PHAssetResource.assetResources(for: a)
        let main = rs.first { $0.type == .photo || $0.type == .video } ?? rs.first
        let r: PHAssetResource? = switch part {
        case .main: main
        case .motion: rs.first { $0.type == .pairedVideo }
        case .edit: rs.first { $0.type == .fullSizePhoto || $0.type == .fullSizeVideo }
        case .editMotion: rs.first { $0.type == .fullSizePairedVideo }
        }
        guard let r else { return nil }
        switch part {
        case .main, .motion: return (r, r.originalFilename)
        case .edit, .editMotion:
            return (r, PhotoPart.editedName(original: main?.originalFilename ?? r.originalFilename, rendered: r.originalFilename))
        }
    }

    /// A resource as Photos holds it (HEIC stays HEIC), into its own temporary directory as
    /// `name`, with its MIME type; it runs where its caller runs. `network: false` only reads what is on the phone (Free up
    /// space): nil when iCloud keeps it.
    nonisolated(nonsending) static func export(_ r: PHAssetResource, as name: String, network: Bool = true) async -> (URL, String)? {
        guard let file = try? await exportExact(r, as: name, network: network) else { return nil }
        let mime = UTType(r.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream"
        return (file, mime)
    }

    nonisolated(nonsending) static func exportExact(_ resource: PHAssetResource, as name: String, network: Bool = true) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = network
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
            return file
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    nonisolated func photoLibraryDidChange(_ change: PHChange) {
        Task { @MainActor in
            exhausted = false
            backlogRevision += 1
            await uploads.reviewFailedAlbum()
            await run()
        }
    }

    // MARK: background

    /// Asks iOS for a processing window to keep staging while the app is not open.
    func schedule() {
        guard enabled else { return }
        let r = BGProcessingTaskRequest(identifier: Self.task)
        r.requiresNetworkConnectivity = true
        r.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(r)
    }

    /// The window: passes until nothing new is left or iOS takes the window back. The uploads
    /// themselves run in the background URLSession and outlive it.
    func runInBackground(_ task: BGProcessingTask) {
        let work = Task { @MainActor in
            while !Task.isCancelled, enabled, uploads.queue != nil {
                exhausted = false
                await run()
                if exhausted { break }
                try? await Task.sleep(for: .seconds(5))
            }
            await uploads.handOff()
            schedule()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }
}

struct Album: Identifiable, Hashable {
    let id: String
    let title: String
    let count: Int

    init(_ c: PHAssetCollection) {
        id = c.localIdentifier
        title = c.localizedTitle ?? "Album"
        count = PHAsset.fetchAssets(in: c, options: nil).count
    }
}
