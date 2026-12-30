import HMSDK
import Observation
import Photos
import SwiftUI
import UIKit
import BackgroundTasks
import UserNotifications

struct PhotoCorrectionEndpoint: Sendable {
    let app: AppClient
    let declaration: PhotoSyncDeclaration
    let directory: URL
}

/// The upload queue as the app holds it (docs/architecture.md). One ledger per HMC and person,
/// so a different sign-in never sends someone else's queued files.
@MainActor @Observable
final class Uploads {
    nonisolated static let identifier = (Bundle.main.bundleIdentifier ?? "hmobile") + ".uploads"
    /// One background session per identifier per process: iOS hands the answers it held while
    /// the app was gone to the session made with the same identifier.
    nonisolated static let transport = URLSessionTransport(identifier: identifier)
    /// Large files on a session of their own, so a long video does not hold back the wake for
    /// the photos' answers (UploadQueue.large).
    nonisolated static let largeIdentifier = identifier + ".large"
    nonisolated static let largeTransport = URLSessionTransport(identifier: largeIdentifier)
    /// The share extension's session, made only when iOS wakes the app for it: while the
    /// extension runs, the session is the extension's (docs/architecture.md).
    nonisolated static let shareTransport = URLSessionTransport(identifier: Shared.shareSession, sharedContainer: Shared.appGroup)
    private var hearingShare = false

    private(set) var snapshot: UploadQueue.Snapshot?
    private(set) var queue: UploadQueue?
    /// The signed-in client the queue sends with (photo sync reads HMC's upload index through it).
    private(set) var client: HMCClient?
    private var owner: String?
    private(set) var pendingDeviceDeletionCount = 0
    private var deviceDeleteApp: AppEntry?
    private var deviceDeleteAppSupportsBoard = false
    private var verifiedDeletionAccount: String?
    private var uploadAccount: String?
    private(set) var archiveDeleteReview: ArchiveDeleteReview?
    private(set) var cleanupProgress: (completed: Int, total: Int)?
    private(set) var lastCleanupRun: PhotoCleanupRun?
    private var nextCleanupCheck = Date.distantPast
    private var checkingCleanup = false
    private var reportingPhotoRun = false
    private var nextPhotoRunReport = Date.distantPast
    private(set) var correctionEndpoint: PhotoCorrectionEndpoint?
    private(set) var correctionResult: PhotoCorrectionResult?
    private var nextCorrectionCheck = Date.distantPast
    private var correctionStore: PhotoCorrectionStore?
    private var checkingCorrections = false
    private var nextDeviceDeleteDiscovery = Date.distantPast
    private var nextDeliveryRefresh = Date.distantPast
    private let failedAlbum = FailedUploadsAlbum()
    private(set) var failedAlbumID: String?
    private(set) var failedAlbumRevision = 0
    private var watching: Task<Void, Never>?
    /// Called when the queue has room again (photo sync tops it up).
    var onDrain: (() -> Void)?
    /// Below this many waiting the queue counts as having room: `PhotoSync.low`, deeper while
    /// forced sync runs.
    var drainBelow = PhotoSync.low

    var waiting: Int { snapshot?.waiting ?? 0 }
    static let history = 50

    /// The last upload limit HMC gave, for a background relaunch that has not asked yet. On a
    /// network change it drops to the smallest seen until HMC answers on the new path, so a file
    /// allowed on the LAN is not sent into Cloudflare's cap.
    private static let limitKey = "hmUploadLimit", smallestKey = "hmUploadLimitSmallest"
    static var storedLimit: Int? { Shared.defaults.object(forKey: limitKey) as? Int }
    /// Uploads in parts (1.60): above this a file goes in parts on every path, so it is kept as
    /// HMC last said, for a relaunch in the background before HMC is asked again.
    private static let splitKey = Shared.partsAboveKey, hmcMaxKey = "hmUploadHMCMax"
    static var storedSplit: (above: Int?, hmcMax: Int?) {
        (Shared.defaults.object(forKey: splitKey) as? Int, Shared.defaults.object(forKey: hmcMaxKey) as? Int)
    }

    func setLimit(_ limit: HMSDK.Home.UploadLimit?) async {
        let bytes = limit?.maxBytes
        Shared.defaults.set(bytes, forKey: Self.limitKey)
        if let bytes {
            let low = Shared.defaults.object(forKey: Self.smallestKey) as? Int ?? bytes
            Shared.defaults.set(min(low, bytes), forKey: Self.smallestKey)
        }
        Telemetry.trace("limit from HMC: \(limit.map { "max \($0.maxBytes), hmc \($0.hmcMaxBytes ?? -1), via edge \($0.viaEdge ?? false), parts above \($0.splitAbove ?? -1)" } ?? "none")")
        await queue?.setLimit(bytes)
        if let limit {
            Shared.defaults.set(limit.splitAbove, forKey: Self.splitKey)
            Shared.defaults.set(limit.hmcMaxBytes, forKey: Self.hmcMaxKey)
            await queue?.setParts(above: limit.splitAbove, hmcMax: limit.hmcMaxBytes)
        }
    }

    /// The path changed: the smallest limit seen holds until HMC is asked again.
    func networkChanged() async {
        guard let low = Shared.defaults.object(forKey: Self.smallestKey) as? Int else { return }
        Shared.defaults.set(low, forKey: Self.limitKey)
        await queue?.setLimit(low)
    }

    func setPaused(_ value: Bool) async throws(HMError) {
        guard let queue else { throw .unauthenticated(translated("Sign in to change uploads")) }
        try await queue.setUserPaused(value)
        snapshot = await queue.snapshot
        if !value { onDrain?() }
    }

    /// Follows the session: a queue while signed in, none otherwise.
    func follow(_ session: Session) async {
        if case .signedIn(let user) = session.state, !user.isEmpty {
            await attach(session.client, origin: session.origin, user: user)
        } else {
            await detach()
        }
    }

    /// iOS relaunched the app for upload answers, maybe before any scene: open the queue from the
    /// stored session so the answers reach the ledger.
    func wake(_ session: Session) async {
        guard queue == nil, let client = session.server, await client.isSignedIn,
              session.server === client, let user = Session.lastUser else { return }
        await attach(client, origin: client.origin, user: user)
    }

    private func attach(_ client: HMCClient, origin: URL, user: String) async {
        let key = QueueOwner.canonical(origin) + "/" + user
        if owner == key, let queue { await queue.resume(); return }
        await detach()
        let dir = Shared.queueDirectory(origin: origin, user: user)
        do {
            // 50 settled entries on the screen and in the ledger ("I don't
            // want to see upload history for the past 100 years"); sources.json still knows the rest.
            let q = try UploadQueue(directory: dir, client: client, transport: Self.transport, large: Self.largeTransport,
                                   keep: Self.history, log: UploadLog.write, trace: Telemetry.trace)
            await q.setLimit(Self.storedLimit)
            await q.setParts(above: Self.storedSplit.above, hmcMax: Self.storedSplit.hmcMax)
            // Until this launch has read the index: what the last one found (PhotoSync.readIndex).
            await q.setIndexed(Shared.defaults.bool(forKey: PhotoSync.indexedKey))
            queue = q
            self.client = client
            owner = key
            uploadAccount = user
            watching = Task { [weak self] in
                var reviewed: [UploadQueue.Entry] = []
                for await s in q.updates {
                    guard let self else { return }
                    let before = self.snapshot?.waiting ?? 0
                    self.snapshot = s
                    let failures = s.entries.filter { $0.state == .failed }
                    if failures != reviewed {
                        reviewed = failures
                        Task { await self.reviewFailedAlbum(q) }
                    }
                    if s.waiting < before && s.waiting < self.drainBelow { self.onDrain?() }
                }
            }
            snapshot = await q.snapshot
            await q.start()
            onDrain?()
            #if DEBUG
            await seed(q)
            #endif
        } catch {
            snapshot = nil
        }
    }

    /// iOS woke the app with the extension's answers: the queue hears that session too.
    func wakeForShare(_ session: Session) async {
        await wake(session)
        guard let queue, !hearingShare else { return }
        hearingShare = true
        await queue.listen(Self.shareTransport)
    }

    /// The app came to the front: take in what the share extension left meanwhile.
    func collect() async {
        await queue?.collect()
        await reviewFailedAlbum()
    }

    func reviewFailedAlbum() async {
        guard let queue else { return }
        await reviewFailedAlbum(queue)
    }

    private func reviewFailedAlbum(_ queue: UploadQueue) async {
        await failedAlbum.reconcile(queue)
        guard self.queue === queue else { return }
        failedAlbumID = FailedUploadsAlbum.albumID(in: queue.directory)
        failedAlbumRevision += 1
    }

    /// The app has left the screen: new photos are staged and handed over inside the half minute
    /// iOS grants to finish up. The main hand-off already ran while the scene was inactive; what
    /// is handed over from here iOS starts at its own moment, and `reclaim` resends it on return.
    func leaving(_ photos: PhotoSync) {
        UploadLog.write("app: background, \(waiting) waiting")
        var id = UIBackgroundTaskIdentifier.invalid
        let work = Task { @MainActor in
            await queue?.handOff(ahead: UploadQueue.longestRetryAfter)
            await photos.run(pump: false)
            await queue?.handOff(ahead: UploadQueue.longestRetryAfter)
            UIApplication.shared.endBackgroundTask(id)
        }
        id = UIApplication.shared.beginBackgroundTask(withName: "hand off uploads") {
            work.cancel()
            UploadLog.write("app: background time ran out")
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    func reclaim() async {
        guard let queue else { return }
        await queue.reclaim()
        if Date() >= nextDeliveryRefresh {
            nextDeliveryRefresh = Date().addingTimeInterval(30)
            await syncDeviceDeletions(queue)
        }
    }

    private func syncDeviceDeletions(_ queue: UploadQueue) async {
        do { try await queue.refreshDeliveryFailures() } catch {}
        guard self.queue === queue, let client,
              (try? await queue.hasPhotoDeleteMappings()) == true else { return }
        if let app = try? await photoDeletionApp(using: client, queue: queue) {
            do { try await queue.pollPhotoDeletes(app) } catch {
                // Older HMFoto versions have no explicit feed.
            }
            do {
                if let (declaration, policy) = try await boardDeletionContext(app: app, client: client, queue: queue) {
                    do { try await queue.pollBoardPhotoDeletes(app, using: declaration, activation: policy.toDeviceSince) }
                    catch { UploadLog.write("Photo sync: HMFoto's deletion feed will retry") }
                    try await syncArchiveChanges(queue, app: app, declaration: declaration, policy: policy)
                }
            } catch {
                // A failed board poll never clears durable pending work.
            }
        }
        if self.queue === queue { archiveDeleteReview = try? await queue.archiveDeleteReview() }
        await refreshDeviceDeletionCount(queue)
    }

    private func refreshDeviceDeletionCount(_ queue: UploadQueue) async {
        let photos = OwnedPhotoLibrary()
        guard self.queue === queue else { return }
        let explicit = (try? await queue.pendingPhotoDeletes()) ?? []
        let pending = explicit.union((try? await queue.cachedBoardPhotoDeletes()) ?? [])
        guard await photos.authorized(), self.queue === queue else {
            if self.queue === queue { pendingDeviceDeletionCount = pending.count }
            return
        }
        let present = photos.existingAssets(pending)
        if present != pending { try? await queue.completePhotoDeletes(pending.subtracting(present)) }
        if self.queue === queue { pendingDeviceDeletionCount = present.count }
    }

    private func photoDeletionApp(using client: HMCClient, queue: UploadQueue) async throws -> AppClient? {
        if Date() >= nextDeviceDeleteDiscovery {
            let home = try await client.home()
            guard self.queue === queue else { throw CancellationError() }
            deviceDeleteApp = home.apps.first(where: { $0.app == "hmfoto" })
            deviceDeleteAppSupportsBoard = home.supportsSyncBoard
            nextDeviceDeleteDiscovery = Date().addingTimeInterval(300)
        }
        guard let deviceDeleteApp else {
            _ = try await queue.pendingBoardPhotoDeletes(activation: nil)
            try await queue.resetArchiveDeleteHistory()
            return nil
        }
        return client.app(deviceDeleteApp).withoutReadRecovery()
    }

    private func boardDeletionContext(app: AppClient, client: HMCClient,
                                      queue: UploadQueue) async throws -> (PhotoSyncDeclaration, BoardPhotoDeletePolicy)? {
        guard deviceDeleteAppSupportsBoard else {
            _ = try await queue.pendingBoardPhotoDeletes(activation: nil)
            try await queue.resetArchiveDeleteHistory()
            return nil
        }
        let board = try await client.readSyncBoard()
        _ = try SyncBoardSetup(board)
        guard board["sync"]?.bool == true, board["app"]?.string == "hmfoto",
              ["both", "to_device", "to_hmfoto"].contains(board["rows"]?["deleted_items"]?["value"]?.string ?? "") else {
            _ = try await queue.pendingBoardPhotoDeletes(activation: nil)
            try await queue.resetArchiveDeleteHistory()
            return nil
        }
        let contract = try await app.contract()
        guard self.queue === queue else { throw CancellationError() }
        guard contract.app == "hmfoto", let declaration = contract.photoSync else {
            _ = try await queue.pendingBoardPhotoDeletes(activation: nil)
            try await queue.resetArchiveDeleteHistory()
            return nil
        }
        let policy = try BoardPhotoDeletePolicy(board: board, declaration: declaration)
        return (declaration, policy)
    }

    func checkAutomaticCleanup(kind: PhotoRunKind) async {
        guard !checkingCleanup, Date() >= nextCleanupCheck, let queue, let client,
              (try? await queue.hasPhotoDeleteMappings()) == true,
              await queue.snapshot.waiting == 0 else { return }
        checkingCleanup = true
        nextCleanupCheck = Date().addingTimeInterval(60)
        defer { checkingCleanup = false; cleanupProgress = nil }
        do {
            guard let app = try await photoDeletionApp(using: client, queue: queue), deviceDeleteAppSupportsBoard,
                  let policy = try PhotoCleanupPolicy(board: try await client.readSyncBoard()) else {
                lastCleanupRun = nil
                nextCleanupCheck = Date().addingTimeInterval(300)
                return
            }
            let contract = try await app.contract()
            guard contract.app == "hmfoto", let declaration = contract.photoSync, let uploadAccount,
                  try await client.me().sub == uploadAccount, self.queue === queue,
                  await OwnedPhotoLibrary().authorized() else { return }
            if let reported = try await queue.lastAutomaticCleanup(policy: policy),
               Date().timeIntervalSince(reported.finished) < 86_400 {
                lastCleanupRun = reported
            } else {
                cleanupProgress = (0, 0)
                let run = try await BoardPhotoCleanup.run(queue: queue, client: client, app: app, declaration: declaration,
                                                          policy: policy, current: { self.queue === queue },
                                                          progress: { self.cleanupProgress = ($0, $1) })
                if self.queue === queue {
                    lastCleanupRun = run
                    await reportPhotoRun(kind: kind, allowEmpty: true)
                }
            }
            nextCleanupCheck = Date().addingTimeInterval(300)
        } catch is CancellationError {
            // Foreground ended or Photos turned off during the check.
        } catch {
            if self.queue === queue { UploadLog.write("Photo sync: automatic cleanup will retry") }
        }
    }

    func reportPhotoRun(kind: PhotoRunKind, allowEmpty: Bool = false) async {
        guard !reportingPhotoRun, allowEmpty || Date() >= nextPhotoRunReport, let queue, let client else { return }
        if !allowEmpty, (try? await queue.hasPhotoRunWork()) != true { return }
        guard !reportingPhotoRun, self.queue === queue else { return }
        reportingPhotoRun = true
        nextPhotoRunReport = Date().addingTimeInterval(20)
        defer { reportingPhotoRun = false }
        do {
            _ = try await photoDeletionApp(using: client, queue: queue)
            guard deviceDeleteAppSupportsBoard, self.queue === queue else { return }
            if let run = try await queue.preparePhotoRun(kind, allowEmpty: allowEmpty) {
                try await submitPhotoRun(run, queue: queue, client: client)
                if allowEmpty, run.kind != kind, self.queue === queue,
                   let requested = try await queue.preparePhotoRun(kind, allowEmpty: true) {
                    try await submitPhotoRun(requested, queue: queue, client: client)
                }
            }
        } catch {
            if self.queue === queue { UploadLog.write("Photo sync: device report will retry") }
        }
    }

    private func submitPhotoRun(_ run: PhotoDeviceRun, queue: UploadQueue, client: HMCClient) async throws {
        guard self.queue === queue else { throw CancellationError() }
        _ = try await client.reportPhotoSync(device: Shared.photoSyncDeviceID(), name: String(UIDevice.current.name.prefix(80)),
                                             lastRun: run.report)
        try await queue.completePhotoRun(run)
    }

    func photoReceiptStates(refreshBin: Bool) async throws -> PhotoReceiptStates {
        guard let queue, let client else { return .init() }
        let freed = try await queue.freedPhotoAssetIDs()
        if !freed.isEmpty, let restored = try? await OwnedPhotoLibrary().visibleAssetsForDeleteHistory(freed) {
            try await queue.reconcileRestoredCleanupIDs(restored)
        }
        if refreshBin, let app = try await photoDeletionApp(using: client, queue: queue), deviceDeleteAppSupportsBoard {
            let contract = try await app.contract()
            if contract.app == "hmfoto", let declaration = contract.photoSync {
                let current = try await app.binnedPhotoURIs(using: declaration)
                guard self.queue === queue else { throw CancellationError() }
                try await queue.saveBinnedReceiptURIs(current)
            }
        }
        guard self.queue === queue else { throw CancellationError() }
        return try await queue.photoReceiptStates()
    }

    func restorePhotoReceipt(_ uri: String) async throws {
        guard let id = ItemURI(uri), id.app == "hmfoto", let queue, let client,
              let app = try await photoDeletionApp(using: client, queue: queue) else { throw CarriedError.unavailable }
        let contract = try await app.contract()
        guard contract.app == "hmfoto", let declaration = contract.photoSync, self.queue === queue,
              try await queue.photoReceiptStates().binned.contains(uri) else { throw CarriedError.unavailable }
        let response = try await app.restoreBinnedPhotos([uri], key: UUID().uuidString, using: declaration)
        guard case .array(let results)? = response["items"], results.count == 1, results[0]["uri"]?.string == uri,
              ["restored", "not_binned"].contains(results[0]["result"]?.string ?? "") else {
            throw AlbumMutationError.refused(translated("HMFoto could not restore this photo from its bin."))
        }
        try await queue.restoreBinnedReceipt(uri)
    }

    func checkPhotoCorrections(force: Bool = false) async {
        guard !checkingCorrections, force || Date() >= nextCorrectionCheck,
              let queue, let client, let uploadAccount else { return }
        nextCorrectionCheck = Date().addingTimeInterval(60)
        checkingCorrections = true
        defer { checkingCorrections = false }
        do {
            if correctionEndpoint == nil {
                guard let app = try await photoDeletionApp(using: client, queue: queue) else { return }
                let contract = try await app.contract()
                guard self.queue === queue, contract.app == "hmfoto", let declaration = contract.photoSync,
                      declaration.corrections == true, try await client.me().sub == uploadAccount, self.queue === queue else { return }
                correctionEndpoint = .init(app: app, declaration: declaration, directory: queue.directory)
            }
            guard let endpoint = correctionEndpoint, endpoint.directory == queue.directory,
                  self.queue === queue, await OwnedPhotoLibrary().authorized(),
                  try await queue.hasPhotoDeleteMappings() else { return }
            if correctionStore == nil { correctionStore = PhotoCorrectionStore(directory: queue.directory) }
            guard let store = correctionStore else { return }
            let sources = try await queue.photoCorrectionSources()
            guard !sources.isEmpty else { return }
            for _ in 0..<2 {
                let result = try await store.synchronize(app: endpoint.app, declaration: endpoint.declaration, sources: sources,
                                                         library: OwnedPhotoLibrary(), current: {
                    await self.holdsPhotoCorrectionEndpoint(endpoint)
                })
                if self.queue === queue, result.written + result.reverted + result.leftAlone > 0 || result.notice != nil {
                    correctionResult = result
                }
                if !result.changed { break }
            }
        } catch {
            if self.queue === queue { UploadLog.write("Photo sync: corrections will retry") }
        }
    }

    func holdsPhotoCorrectionEndpoint(_ endpoint: PhotoCorrectionEndpoint) -> Bool {
        queue?.directory == endpoint.directory && correctionEndpoint?.directory == endpoint.directory && !Task.isCancelled
    }

    private func syncArchiveChanges(_ queue: UploadQueue, app: AppClient, declaration: PhotoSyncDeclaration,
                                    policy: BoardPhotoDeletePolicy, confirmation: ArchiveDeleteReview? = nil) async throws {
        let photos = OwnedPhotoLibrary()
        guard policy.toHMFotoSince != nil, await photos.authorized() else {
            try await queue.resetArchiveDeleteHistory()
            return
        }
        guard let uploadAccount, let client, self.queue === queue else { return }
        if verifiedDeletionAccount != uploadAccount {
            let actual = try await client.me().sub
            guard actual == uploadAccount, self.queue === queue else { throw CancellationError() }
            let key = "photoSync.deletedHistoryOwner"
            let identity = CarriedIdentity(origin: client.origin, account: uploadAccount, app: "hmfoto")
            if Shared.defaults.string(forKey: key) != identity.storageKey {
                try await queue.resetArchiveDeleteHistory()
                guard self.queue === queue else { return }
                Shared.defaults.set(identity.storageKey, forKey: key)
            }
            verifiedDeletionAccount = uploadAccount
        }
        try await queue.syncArchiveDeletes(app: app, using: declaration, policy: policy,
                                           device: Shared.photoSyncDeviceID(), confirmation: confirmation,
                                           readHistory: { token in try await photos.deletionHistory(since: token) },
                                           visibleAssets: { ids in try await photos.visibleAssetsForDeleteHistory(ids) })
    }

    func confirmArchiveDeletes(_ review: ArchiveDeleteReview) async throws {
        guard let queue, let client else { return }
        if let app = try await photoDeletionApp(using: client, queue: queue),
           let (declaration, policy) = try await boardDeletionContext(app: app, client: client, queue: queue) {
            try await syncArchiveChanges(queue, app: app, declaration: declaration, policy: policy, confirmation: review)
        }
        if self.queue === queue { archiveDeleteReview = try await queue.archiveDeleteReview() }
    }

    func applyDeviceDeletions() async throws {
        guard let queue, let client else { return }
        let explicit = try await queue.pendingPhotoDeletes()
        let board = try await queue.cachedBoardPhotoDeletes()
        var permitted: Set<String> = []
        if !board.isEmpty {
            do {
                if let app = try await photoDeletionApp(using: client, queue: queue),
                   let (_, policy) = try await boardDeletionContext(app: app, client: client, queue: queue) {
                    permitted = try await queue.pendingBoardPhotoDeletes(activation: policy.toDeviceSince).intersection(board)
                }
            } catch {
                // Deliberate explicit requests can be confirmed while the board cannot be verified.
                if explicit.isEmpty { throw error }
            }
        }
        _ = try await removePhotos(explicit.union(permitted), queue: queue)
    }

    /// Keep a gallery action scoped to the items it just sent. Other pending
    /// requests still belong to Review HMFoto deletions in Uploads.
    func reviewSelectedDeviceDeletions(_ uris: Set<String>, app: AppClient) async -> String? {
        guard let queue else { return translated("Check Uploads to review deletion from this iPhone.") }
        do {
            try await queue.pollPhotoDeletes(app)
            let pending = try await queue.pendingPhotoDeletes(for: uris)
            guard self.queue === queue else { throw CancellationError() }
            guard !pending.isEmpty else { return translated("No matching Photos original is pending on this iPhone. Check Uploads for any later request.") }
            let count = try await removePhotos(pending, queue: queue)
            return count > 0 ? nil : translated("The matching originals are already absent from Photos.")
        } catch {
            await refreshDeviceDeletionCount(queue)
            if error is CancellationError {
                return translated("Photos deletion did not finish. You can try again in Uploads → Review HMFoto deletions.")
            }
            return translated("Photos deletion did not finish. Check Photos access and try again in Uploads → Review HMFoto deletions.")
        }
    }

    private func removePhotos(_ requested: Set<String>, queue: UploadQueue) async throws -> Int {
        guard self.queue === queue else { throw CancellationError() }
        var count = 0
        if !requested.isEmpty {
            let photos = OwnedPhotoLibrary()
            guard await photos.authorized() else { throw AlbumMutationError.refused(translated("Full Photos access is required")) }
            guard self.queue === queue else { throw CancellationError() }
            let present = photos.existingAssets(requested)
            try await queue.completePhotoDeletes(requested.subtracting(present))
            if !present.isEmpty {
                let deleted = try await queue.applyHMFotoDeletion(present) {
                    do { return try await photos.deleteAssets(present) }
                    catch let error as PHPhotosError where error.code == .userCancelled { throw CancellationError() }
                }
                guard deleted == present else { throw AlbumMutationError.refused(translated("Some Photos items are still on this device")) }
                count = deleted.count
            }
        }
        await refreshDeviceDeletionCount(queue)
        return count
    }

    /// A background wake: answers are in, so iOS gets the next uploads before the app sleeps again.
    func handOff() async {
        await queue?.handOff(ahead: UploadQueue.longestRetryAfter)
    }

    private func detach() async {
        await queue?.shutdown()
        watching?.cancel()
        queue = nil
        failedAlbumID = nil
        nextDeliveryRefresh = .distantPast
        pendingDeviceDeletionCount = 0
        deviceDeleteApp = nil
        deviceDeleteAppSupportsBoard = false
        nextDeviceDeleteDiscovery = .distantPast
        client = nil
        owner = nil
        uploadAccount = nil
        verifiedDeletionAccount = nil
        archiveDeleteReview = nil
        lastCleanupRun = nil
        nextCleanupCheck = .distantPast
        nextPhotoRunReport = .distantPast
        correctionEndpoint = nil
        correctionStore = nil
        correctionResult = nil
        nextCorrectionCheck = .distantPast
        cleanupProgress = nil
        snapshot = nil
    }

    #if DEBUG
    /// `-hmSeedUploads N`: queue N small text files, for the Part C check on the simulator
    /// against mock-hmc (kill mid-way, relaunch without the argument, all sent).
    private func seed(_ q: UploadQueue) async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-hmSeedUploads"), i + 1 < args.count, let n = Int(args[i + 1]) else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        for k in 0..<n {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(stamp)-\(k).txt")
            try? Data("seed \(stamp) \(k) \(String(repeating: "x", count: 200_000))".utf8).write(to: f)
            _ = try? await q.enqueue(file: f, filename: "seed-\(stamp)-\(k).txt", mime: "text/plain")
        }
        await q.pump()
    }
    #endif
}

/// Owns the one Session and the one Uploads, so iOS's background relaunch reaches the same
/// objects the UI uses: two HMCClients on one refresh token would revoke each other.
@MainActor final class AppDelegate: NSObject, UIApplicationDelegate {
    let session = Session()
    let uploads = Uploads()
    lazy var photos = PhotoSync(uploads: uploads, importedAssetIDs: { [weak session] in
        guard let albums = session?.collectionAlbums else { throw CarriedError.unavailable }
        return try await albums.importedAssetIDs()
    })
    lazy var forced = ForcedSync(photos: photos, uploads: uploads)

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Before launch ends, or iOS drops the tap that started the app.
        UNUserNotificationCenter.current().delegate = self
        // Registered before launch ends, as iOS requires; the window may come with no scene.
        Telemetry.apply()
        Net.shared.start()
        Diagnostics.shared.start()
        UploadLog.write("app: launched \(Build.version)")
        Net.shared.onChange = { [weak self] in
            guard let self else { return }
            Task {
                await self.uploads.networkChanged()
                // On screen, ask HMC at once what this path allows.
                if UIApplication.shared.applicationState == .active, let client = self.session.server,
                   await client.isSignedIn, let h = try? await client.home(), self.session.server === client {
                    await self.uploads.setLimit(h.upload)
                }
            }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: CarriedLibrary.backgroundTask, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                // The window and its end go to the upload log, so a shared diagnostic report proves
                // that iOS ran the carried sync in the background (hmobile#165's last gate).
                let started = Date()
                UploadLog.write("carried: background window")
                let work = Task { @MainActor in
                    await self.session.resume()
                    guard let library = self.session.carried else {
                        UploadLog.write("carried: background window without a signed-in library")
                        task.setTaskCompleted(success: false); return
                    }
                    let success = await library.backgroundSync()
                    UploadLog.write("carried: background window ended " + (success ? "complete" : "incomplete") + String(format: " after %.1f s", Date().timeIntervalSince(started)))
                    library.scheduleBackground()
                    task.setTaskCompleted(success: success)
                }
                task.expirationHandler = { UploadLog.write("carried: background window expired"); work.cancel() }
            }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: PhotoSync.task, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                Task {
                    UploadLog.write("app: processing window")
                    await self.uploads.wake(self.session)
                    self.photos.runInBackground(task)
                }
            }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        session.push.received(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        session.push.failed(error)
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        switch identifier {
        case Uploads.identifier, Uploads.largeIdentifier:
            UploadLog.write("app: woken for upload answers\(identifier == Uploads.largeIdentifier ? " (large)" : "")")
            let t = identifier == Uploads.largeIdentifier ? Uploads.largeTransport : Uploads.transport
            // iOS may suspend the app once the handler runs, so it runs after the next hand-off.
            t.whenBackgroundEventsDelivered { [uploads] in
                Task { @MainActor in
                    await uploads.handOff()
                    completionHandler()
                }
            }
            Task { @MainActor in await uploads.wake(session) }
        case Shared.shareSession:
            Uploads.shareTransport.whenBackgroundEventsDelivered(completionHandler)
            Task { @MainActor in await uploads.wakeForShare(session) }
        default:
            completionHandler()
        }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// An item raised while the app is open is as new as one raised while it is closed.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in self.session.badges.refresh() }
        done([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let key = PushMessage.attentionKey(response.notification.request.content.userInfo) {
            Task { @MainActor in self.session.push.tap = AttentionTap(key: key) }
        }
        done()
    }
}
