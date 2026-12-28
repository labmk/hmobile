import HMSDK
import Photos
import SwiftUI

/// Free up space (hmobile#41, docs/architecture.md): deletes from the phone the photos and
/// videos HMC already holds, by hand only. A photo goes only when its original, read from the
/// phone, hashes to one of HMC's live uploads, and so does each other part it has (a Live Photo's
/// motion, an edit's rendering); `FreeUp` holds the rule. iOS asks its own
/// confirmation for the batch, and the photos go to Recently Deleted.
struct FreeUpView: View {
    static let route = "hm:freeup"
    static let albumsKey = "hmFreeUpKeepAlbums"
    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos
    @AppStorage("hmFreeUpDays") private var days = 30
    @AppStorage("hmFreeUpFavorites") private var keepFavorites = true
    @AppStorage("hmFreeUpPhotos") private var keepPhotos = false
    @AppStorage("hmFreeUpVideos") private var keepVideos = false
    @State private var keptAlbums = Set(UserDefaults.standard.stringArray(forKey: albumsKey) ?? [])
    @State private var albums: [Album] = []
    @State private var scan: Scan?
    @State private var progress: (done: Int, of: Int)?
    @State private var work: Task<Void, Never>?
    @State private var deleting = false
    @State private var deleted: Int?
    @State private var error: String?

    struct Scan {
        let queue: UploadQueue
        var go: [(id: String, bytes: Int)] = []
        var kept: [FreeUp.Kept: Int] = [:]
        var bytes: Int { go.reduce(0) { $0 + $1.bytes } }
    }

    var body: some View {
        List {
            if photos.status != .authorized {
                Section {
                    Button("Allow full photo access") { Task { await photos.requestAccess() } }
                } footer: {
                    Text(photos.status == .limited
                         ? "With limited access HMC sees only the chosen photos. Allow full access in Settings to free up space."
                         : "Free up space needs full access to the photo library.")
                }
            }
            Section {
                Picker("Older than", selection: $days) {
                    Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365); Text("Any date").tag(0)
                }
                Toggle("Keep favourites", isOn: $keepFavorites)
                Toggle("Keep all photos", isOn: $keepPhotos)
                Toggle("Keep all videos", isOn: $keepVideos)
            } header: {
                Text("What may go")
            } footer: {
                Text("Only photos HMC already holds, checked by file content. A Live Photo goes once its motion is on HMC too, an edited photo once its edit is.")
            }
            if !albums.isEmpty {
                Section("Keep albums") {
                    ForEach(albums) { a in
                        Button { toggle(a.id) } label: {
                            HStack {
                                Text(a.title).foregroundStyle(.primary)
                                Spacer()
                                if keptAlbums.contains(a.id) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                }
            }
            Section {
                if let progress {
                    HStack {
                        WorkProgress(value: Double(progress.done), total: Double(max(progress.of, 1)))
                        Text("\(progress.done) of \(progress.of)").font(.footnote.monospacedDigit())
                    }
                    Button("Stop", role: .cancel) { work?.cancel() }
                } else {
                    Button("Check") { start() }.disabled(deleting || photos.status != .authorized || uploads.queue == nil)
                }
            }
            if let scan, progress == nil { review(scan) }
            if let deleted {
                Section { Text("Deleted \(deleted). They stay in Recently Deleted for 30 days.") }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .paperPageTitle(translated("Free up space"))
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .onChange(of: [days, keepFavorites ? 1 : 0, keepPhotos ? 1 : 0, keepVideos ? 1 : 0]) { scan = nil }
        .task { albums = photos.status == .authorized ? Self.userAlbums() : [] }
        .onChange(of: photos.status) { _, s in albums = s == .authorized ? Self.userAlbums() : [] }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private func review(_ s: Scan) -> some View {
        Section {
            LabeledContent("Can go", value: "\(s.go.count)")
            LabeledContent("Space freed", value: ByteCountFormatter.string(fromByteCount: Int64(s.bytes), countStyle: .file))
            Button("Delete \(s.go.count) from this phone", role: .destructive) { Task { await delete(s) } }
                .disabled(deleting || s.go.isEmpty)
        } header: {
            Text("Review")
        } footer: {
            Text("iOS asks once for the whole batch. They go to Recently Deleted for 30 days. With iCloud Photos on they leave every device too, and HMC holds the only copy. HEIC photos are stored as JPEG on HMC; the original HEIC files are not retained.")
        }
        if !s.kept.isEmpty {
            Section("Staying") {
                ForEach(s.kept.keys.sorted(), id: \.self) { k in
                    LabeledContent(Self.label(k), value: "\(s.kept[k]!)")
                }
            }
        }
    }

    static func label(_ k: FreeUp.Kept) -> String {
        switch k {
        case .newer: translated("Newer than the cutoff")
        case .favorite: translated("Favourites")
        case .album: translated("In a kept album")
        case .photo: translated("Photos kept")
        case .video: translated("Videos kept")
        case .notLocal: translated("Original only in iCloud")
        case .unconfirmed: translated("Not confirmed by HMC")
        case .live: translated("Live Photo motion not on HMC yet")
        case .edited: translated("Edit not on HMC yet")
        }
    }

    private func toggle(_ id: String) {
        if !keptAlbums.insert(id).inserted { keptAlbums.remove(id) }
        UserDefaults.standard.set(Array(keptAlbums), forKey: Self.albumsKey)
        scan = nil
    }

    /// The person's own albums: Recents holds everything, so keeping it would keep all.
    static func userAlbums() -> [Album] {
        var out: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            out.append(Album(c))
        }
        return out
    }

    private func start() {
        deleted = nil; error = nil; scan = nil
        let filter = FreeUp.Filter(before: days > 0 ? Calendar.current.date(byAdding: .day, value: -days, to: Date()) : nil,
                                   keepFavorites: keepFavorites, keepPhotos: keepPhotos, keepVideos: keepVideos)
        progress = (0, 0)
        work = Task {
            defer { progress = nil }
            do {
                scan = try await run(filter)
                if scan != nil { await uploads.reportPhotoRun(kind: .check, allowEmpty: true) }
            } catch { self.error = "\(error)" }
        }
    }

    /// Candidates are the assets HMC's live uploads name; each that passes the filter is read
    /// from the phone (never downloaded) and hashed.
    private func run(_ filter: FreeUp.Filter) async throws -> Scan? {
        guard let client = uploads.client, let queue = uploads.queue else { return nil }
        guard let rows = try await client.uploadIndex() else {
            error = translated("This HMC keeps no upload index yet.")
            return nil
        }
        let held = FreeUp.held(rows)
        let ids = Array(Set(await PhotoSync.locals(rows.filter { held[$0.sha256] != nil }.compactMap(\.source)).map(\.id)))
        let inKept = Self.members(of: keptAlbums)
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { a, _, _ in assets.append(a) }
        var s = Scan(queue: queue)
        progress = (0, assets.count)
        for (i, a) in assets.enumerated() {
            try Task.checkCancellation()
            progress = (i, assets.count)
            let desc = FreeUp.Asset(created: a.creationDate, video: a.mediaType == .video, favorite: a.isFavorite,
                                    inKeptAlbum: inKept.contains(a.localIdentifier))
            if let k = FreeUp.keep(desc, filter) { s.kept[k, default: 0] += 1; continue }
            // Every part the asset has, the original first: a later part is not read once one fails.
            var parts: [PhotoPart: (sha256: String, bytes: Int)?] = [:]
            let expected = PhotoSync.parts(a)
            for part in expected {
                guard let (r, name) = PhotoSync.resource(a, part) else {
                    parts[part] = .some(nil)
                    break
                }
                let read = await Self.hash(r, name)
                parts[part] = .some(read)
                if read == nil || !FreeUp.confirms(held, sha256: read!.sha256, bytes: read!.bytes) { break }
            }
            if let k = FreeUp.check(held, parts: parts, expected: expected) {
                s.kept[k, default: 0] += 1
            } else {
                s.go.append((a.localIdentifier, parts.values.reduce(0) { $0 + ($1?.bytes ?? 0) }))
            }
        }
        UploadLog.write("free up: \(rows.count) on HMC, \(assets.count) here, \(s.go.count) can go")
        return s
    }

    /// A resource read from the phone only (never downloaded) and hashed off the main actor.
    static func hash(_ r: PHAssetResource, _ name: String) async -> (sha256: String, bytes: Int)? {
        guard let (file, _) = await PhotoSync.export(r, as: name, network: false) else { return nil }
        return await Task.detached { () -> (sha256: String, bytes: Int)? in
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            guard let sha = try? UploadQueue.sha256(file),
                  let n = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int else { return nil }
            return (sha, n)
        }.value
    }

    static func members(of albums: Set<String>) -> Set<String> {
        var out = Set<String>()
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: Array(albums), options: nil).enumerateObjects { c, _, _ in
            PHAsset.fetchAssets(in: c, options: nil).enumerateObjects { a, _, _ in out.insert(a.localIdentifier) }
        }
        return out
    }

    /// Nonisolated on purpose: a change block written inside this MainActor view inherits its
    /// isolation, PhotoKit runs it on its own transaction queue, and Swift's executor check traps
    /// (EXC_BREAKPOINT in `dispatch_assert_queue`, seen on the simulator).
    nonisolated static func deleteAssets(_ ids: [String]) async throws {
        try Task.checkCancellation()
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            throw CancellationError()
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
            }
        } catch let error as PHPhotosError where error.code == .userCancelled {
            throw CancellationError()
        }
    }

    /// One change for the whole batch, so iOS asks once. Declining it deletes nothing.
    private func delete(_ s: Scan) async {
        guard !deleting, uploads.queue === s.queue, photos.status == .authorized else { return }
        deleting = true
        defer { deleting = false }
        let ids = OwnedPhotoLibrary().existingAssets(Set(s.go.map(\.id)))
        error = nil; deleted = nil
        do {
            try await s.queue.freePhotos(ids) {
                try await Self.deleteAssets(Array(ids))
            }
            let remaining = try await OwnedPhotoLibrary().visibleAssetsForDeleteHistory(ids)
            try await s.queue.reconcileRestoredCleanupIDs(remaining)
            let removed = ids.subtracting(remaining)
            deleted = removed.count
            scan = nil
            let bytes = s.go.filter { removed.contains($0.id) }.reduce(0) { $0 + $1.bytes }
            try await s.queue.countManualPhotoCleanup(count: removed.count, bytes: bytes)
            await uploads.reportPhotoRun(kind: .check, allowEmpty: true)
            UploadLog.write("free up: deleted \(removed.count)")
        } catch is CancellationError {
            error = translated("Nothing deleted.")
        } catch {
            self.error = translated("Could not finish freeing space: \(error.localizedDescription)")
        }
    }
}


/// A board cleanup uses live HMFoto proof for the exact receipts of each part.
@MainActor enum BoardPhotoCleanup {
    private struct Ready {
        let id: String
        let modified: Date?
        let bytes: Int
        let receipts: Set<PhotoCleanupReceipt>
    }

    static func run(queue: UploadQueue, client: HMCClient, app: AppClient, declaration: PhotoSyncDeclaration,
                    policy: PhotoCleanupPolicy, current: () -> Bool,
                    progress: (Int, Int) -> Void) async throws -> PhotoCleanupRun {
        let library = OwnedPhotoLibrary()
        guard current(), await library.authorized() else { throw CancellationError() }
        let delivered = try await queue.cleanupReceipts()
        let visible = try await library.visibleAssetsForDeleteHistory(Set(delivered.keys))
        try await queue.reconcileRestoredCleanupIDs(visible)
        let ids = visible.sorted()
        var ready: [Ready] = []
        let cutoff = policy.deliveryCutoff(now: Date())
        for start in stride(from: 0, to: ids.count, by: 40) {
            try Task.checkCancellation()
            guard current(), await library.authorized() else { throw CancellationError() }
            let batch = Array(ids[start..<min(start + 40, ids.count)])
            progress(start, ids.count)
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: batch, options: nil)
            var assets: [PHAsset] = []
            fetched.enumerateObjects { asset, _, _ in
                if !asset.isHidden && (!policy.keepFavourites || !asset.isFavorite) { assets.append(asset) }
            }
            let wanted = Set(assets.flatMap { asset in
                PhotoSync.parts(asset).flatMap { delivered[asset.localIdentifier]?[$0] ?? [] }
            })
            var eligible: Set<PhotoCleanupReceipt> = []
            let ordered = Array(wanted)
            for i in stride(from: 0, to: ordered.count, by: 500) {
                let proof = try await app.eligibleCleanupReceipts(Set(ordered[i..<min(i + 500, ordered.count)]),
                                                                  deliveredBy: cutoff, using: declaration)
                eligible.formUnion(proof)
            }
            for asset in assets {
                let expected = PhotoSync.parts(asset)
                guard let parts = delivered[asset.localIdentifier],
                      expected.allSatisfy({ !(parts[$0] ?? []).isDisjoint(with: eligible) }) else { continue }
                var matched: Set<PhotoCleanupReceipt> = []
                var count = 0, bytes = 0
                for part in expected {
                    try Task.checkCancellation()
                    guard let (resource, filename) = PhotoSync.resource(asset, part),
                          let local = await FreeUpView.hash(resource, filename) else { break }
                    let exact = (parts[part] ?? []).intersection(eligible).filter { $0.sha256 == local.sha256 }
                    guard exact.count == 1, let receipt = exact.first else { break }
                    matched.insert(receipt)
                    count += 1
                    bytes += local.bytes
                }
                if count == expected.count {
                    ready.append(.init(id: asset.localIdentifier, modified: asset.modificationDate, bytes: bytes, receipts: matched))
                }
            }
            if ready.count >= 80 { break }
        }
        try Task.checkCancellation()
        guard current(), await library.authorized() else { throw CancellationError() }
        let fresh = try PhotoCleanupPolicy(board: try await client.readSyncBoard())
        guard fresh == policy else { throw AlbumMutationError.refused(translated("Photo cleanup settings changed. The library was left alone.")) }
        let chosen = Array(ready.prefix(80))
        let wanted = Set(chosen.flatMap(\.receipts))
        let proof = try await app.eligibleCleanupReceipts(wanted, deliveredBy: policy.deliveryCutoff(now: Date()), using: declaration)
        let selected = chosen.filter { row in
            guard row.receipts.isSubset(of: proof),
                  let now = PHAsset.fetchAssets(withLocalIdentifiers: [row.id], options: nil).firstObject else { return false }
            return !now.isHidden && (!policy.keepFavourites || !now.isFavorite) && now.modificationDate == row.modified
        }
        let idsToFree = Set(selected.map(\.id))
        guard current(), await library.authorized() else { throw CancellationError() }
        if idsToFree.isEmpty { return try await queue.saveAutomaticCleanup(policy, count: 0, bytes: 0) }
        do {
            try await queue.freePhotos(idsToFree) {
                try await FreeUpView.deleteAssets(idsToFree.sorted())
            }
        } catch is CancellationError {
            try Task.checkCancellation()
            return try await queue.saveAutomaticCleanup(policy, count: 0, bytes: 0)
        }
        guard await library.authorized() else { throw CancellationError() }
        let remaining = try await library.visibleAssetsForDeleteHistory(idsToFree)
        try await queue.reconcileRestoredCleanupIDs(remaining)
        let freed = selected.filter { !remaining.contains($0.id) }
        return try await queue.saveAutomaticCleanup(policy, count: freed.count, bytes: freed.reduce(0) { $0 + $1.bytes })
    }
}
