import Foundation
import HMSDK
import Observation
import Photos
import SwiftUI

@MainActor @Observable final class CollectionAlbums {
    private let hmc: HMCClient
    private let identity: CarriedIdentity
    private let root: URL
    private let queueDirectory: URL
    private static let historyOwnerKey = "photoSync.albumHistoryOwner"
    private var receiptLinks: [String: Set<String>] = [:]
    private var receiptLinksReadAt = Date.distantPast
    private var ledger: CollectionAlbumStore?
    private var metadata: CarriedStore?
    private var job: Task<Void, Never>?
    private var locked = false
    private var verifiedAccount = false
    private var needsAccountBaseline = false
    private var lastAttempt = Date.distantPast
    private(set) var enabled = false
    private(set) var usesBoard = false
    private(set) var needsPhotosAccess = false
    private(set) var boardAlbumsActive = false
    private(set) var busy = false
    private(set) var progress = CollectionAlbumProgress(translated("Not enabled"))
    private(set) var message: String?
    private(set) var completedAt: Date?

    init(account: String, hmc: HMCClient) {
        self.hmc = hmc
        identity = CarriedIdentity(origin: hmc.origin, account: account, app: "hmfoto")
        queueDirectory = Shared.queueDirectory(origin: hmc.origin, user: account)
        root = URL.applicationSupportDirectory.appendingPathComponent("CollectionAlbums", isDirectory: true)
    }
    func restore() async {
        let ownership = root.appendingPathComponent("ownership")
        let storage = root.appendingPathComponent("metadata")
        let scope = identity
        do {
            let (ledger, metadata) = try await Task.detached(priority: .utility) {
                try (CollectionAlbumStore(root: ownership, identity: scope),
                     CarriedStore(root: storage, identity: scope))
            }.value
            let status = await ledger.status()
            guard !locked else { await ledger.lock(); await metadata.lock(); return }
            self.ledger = ledger
            self.metadata = metadata
            enabled = status.enabled; completedAt = status.completedAt
            progress = CollectionAlbumProgress(enabled ? translated("Waiting to sync") : translated("Not enabled"))
            requestSync()
        } catch { if !locked { message = error.localizedDescription } }
    }
    func setEnabled(_ value: Bool) async {
        guard !locked, !usesBoard, let ledger else { return }
        // Off takes effect before any suspension/permission prompt, gating new Photos writes.
        if !value { enabled = false; job?.cancel(); try? await ledger.enable(false); message = translated("Sync is off. Existing albums and photos are kept."); return }
        guard verifiedAccount else { message = translated("Connect to verify this account before enabling Photos sync."); return }
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard !locked, permission == .authorized else { message = translated("Full Photos access is required. No albums were changed."); return }
        do { try await ledger.enable(true); enabled = true; requestSync(force: true) }
        catch { message = error.localizedDescription }
    }
    func requestPhotosAccess() async {
        needsPhotosAccess = await PHPhotoLibrary.requestAuthorization(for: .readWrite) != .authorized
        if !needsPhotosAccess { requestSync(force: true) }
    }
    func importedAssetIDs() async throws -> Set<String> {
        guard !locked, let ledger else { throw CarriedError.unavailable }
        return try await ledger.importedAssetIDs()
    }
    func confirmAccount() {
        guard !locked else { return }
        if !verifiedAccount {
            needsAccountBaseline = Shared.defaults.string(forKey: Self.historyOwnerKey) != identity.storageKey
        }
        verifiedAccount = true
        requestSync()
    }
    func cancel() { locked = true; job?.cancel() }
    func stop() async {
        let submitted = job
        cancel()
        await ledger?.lock(); await metadata?.lock()
        // Finish any already-submitted Photos transaction and its ownership record before
        // a new session can open this namespace through another store instance.
        await submitted?.value
    }
    func requestSync(force: Bool = false) {
        guard !locked, verifiedAccount, ledger != nil, metadata != nil, job == nil,
              force || Date().timeIntervalSince(lastAttempt) >= 60 else { return }
        lastAttempt = Date(); busy = true; message = nil
        job = Task { [weak self] in
            guard let self else { return }
            defer { self.busy = false; self.job = nil }
            do {
                guard let ledger = self.ledger, let metadata = self.metadata else { throw CarriedError.unavailable }
                if self.needsAccountBaseline {
                    try await ledger.resetOutgoingAlbums()
                    guard !self.locked else { return }
                    Shared.defaults.set(self.identity.storageKey, forKey: Self.historyOwnerKey)
                    self.needsAccountBaseline = false
                }
                let home = try await self.hmc.home()
                try Task.checkCancellation()
                self.usesBoard = home.supportsSyncBoard
                let board = self.usesBoard ? try await self.hmc.readSyncBoard() : nil
                if let board {
                    // Fail shut on unfamiliar policy; the legacy per-device switch cannot
                    // override an account board's upload-only choice.
                    _ = try SyncBoardSetup(board)
                    guard board["sync"]?.bool == true, board["app"]?.string == "hmfoto" else {
                        self.boardAlbumsActive = false
                        try await ledger.resetDeletionBoundary()
                        try await ledger.resetOutgoingAlbums()
                        return
                    }
                } else {
                    self.boardAlbumsActive = false
                    try await ledger.resetOutgoingAlbums()
                    guard self.enabled else { return }
                }
                guard let entry = home.apps.first(where: { $0.app == "hmfoto" }) else { throw AlbumMutationError.refused(translated("HMFoto is not available for this account.")) }
                let app = self.hmc.app(entry).withoutReadRecovery()
                let contract = try await app.contract()
                let policy = try board.map { try AlbumDirectionPolicy(board: $0, declaration: contract.photoSync) }
                let outgoing = try board.map {
                    try AlbumDirectionPolicy(board: $0, declaration: contract.photoSync, direction: .toHMFoto)
                }
                self.boardAlbumsActive = policy?.isActive == true || outgoing?.isActive == true
                if outgoing?.isActive != true { try await ledger.resetOutgoingAlbums() }
                if board != nil, !self.boardAlbumsActive {
                    try await ledger.resetDeletionBoundary()
                    return
                }
                self.progress = CollectionAlbumProgress(translated("Checking Photos access"))
                let library = OwnedPhotoLibrary()
                self.needsPhotosAccess = !(await library.authorized())
                guard !self.needsPhotosAccess else {
                    try await ledger.resetDeletionBoundary()
                    try await ledger.resetOutgoingAlbums()
                    throw AlbumMutationError.refused(translated("Full Photos access is required. Check HMC’s Photos permission in Settings."))
                }
                guard contract.app == "hmfoto", let declaration = contract.sync, declaration.kinds == ["collection"] else {
                    throw CarriedError.protocolViolation("HMFoto does not declare collection sync")
                }
                // hmfoto lists its item kind first (`photograph` live); members carry that kind.
                guard let memberKind = contract.entities?.first else {
                    throw CarriedError.protocolViolation("HMFoto declares no photo kind")
                }
                self.progress = CollectionAlbumProgress(translated("Reading complete collections"))
                var snapshot = try await metadata.synchronize(using: app, declaration: declaration)
                try Task.checkCancellation()
                let hmc = self.hmc
                if let outgoing, outgoing.isActive, let photoSync = contract.photoSync {
                    self.progress = CollectionAlbumProgress(translated("Checking album changes in Photos"))
                    let device = Shared.photoSyncDeviceID()
                    let directory = self.queueDirectory
                    let sent = try await ledger.publishChanges(snapshot, memberKind: memberKind, policy: outgoing,
                        receipts: { assets in try await self.albumReceipts(for: assets) },
                        excludedAlbums: { FailedUploadsAlbum.albumIDs(near: directory) }, library: library,
                        readHistory: { token in try await library.albumHistory(since: token) },
                        write: { operations, key in
                            let result = try await app.writePhotoAlbums(operations, device: device, revision: outgoing.revision,
                                                                         key: key, using: photoSync)
                            if case .boardChanged = result { _ = try? await hmc.readSyncBoard() }
                            return result
                        })
                    if sent, policy?.isActive == true {
                        snapshot = try await metadata.synchronize(using: app, declaration: declaration)
                    }
                }
                if let policy, !policy.isActive {
                    try await ledger.resetDeletionBoundary()
                    self.completedAt = Date()
                    self.message = translated("Album sync complete.")
                    return
                }
                // An authenticated index is required for device reuse. An absent old-server
                // index is a supported empty set; a failed index read stops ALL Photos changes.
                self.progress = CollectionAlbumProgress(translated("Finding existing photos"))
                let index = try await self.hmc.uploadIndex() ?? []
                try Task.checkCancellation()
                guard !self.locked, self.usesBoard || self.enabled else { throw CancellationError() }
                try await ledger.apply(snapshot, memberKind: memberKind, index: index, library: library, policy: policy, download: { resource, file in
                    try await app.syncResource(resource, to: file)
                }, validatePolicy: {
                    guard let policy else { return }
                    let fresh = try await hmc.readSyncBoard()
                    guard try AlbumDirectionPolicy(board: fresh, declaration: contract.photoSync) == policy else {
                        throw AlbumMutationError.refused(translated("Photo sync settings changed. Sync again with the latest settings."))
                    }
                }, progress: { [weak self] value in await self?.update(value) })
                let status = await ledger.status()
                guard !self.locked else { return }
                self.completedAt = status.completedAt
                self.message = translated("Albums are up to date.")
            } catch {
                if !self.locked, self.enabled || self.usesBoard {
                    let detail: String
                    if let failure = error as? HMError {
                        switch failure {
                        case .unauthenticated: detail = translated("Sign in again to sync Photos albums.")
                        case .transport: detail = translated("The connection was interrupted. Try again when connected.")
                        default: detail = SignInView.message(failure)
                        }
                    } else { detail = error.localizedDescription }
                    self.message = error is CancellationError ? translated("Sync paused. Retry continues safely.") : translated("Albums were not fully synced: \(detail)")
                }
            }
        }
    }
    private func albumReceipts(for assets: Set<String>) async throws -> [String: Set<String>] {
        guard !assets.isEmpty else { return [:] }
        var links = try UploadQueue.photoAlbumReceipts(in: queueDirectory).filter { assets.contains($0.key) }
        let missing = assets.subtracting(links.keys)
        guard !missing.isEmpty else { return links }
        // Older deliveries and content claims precede the local original-part journal.
        // Match their exact source, never the displayed filename, size, or just a hash.
        if Date().timeIntervalSince(receiptLinksReadAt) >= 1_800 {
            var next: Int?
            var received: [String: Set<String>] = [:]
            repeat {
                try Task.checkCancellation()
                let page = try await hmc.receiptPage(app: "hmfoto", before: next, limit: 1_000, result: "delivered")
                for receipt in page.receipts {
                    if receipt.app == "hmfoto", receipt.result == .delivered, let source = receipt.source,
                       PhotoPart.split(source).part == .main, let uri = receipt.uri {
                        received[source, default: []].insert(uri)
                    }
                }
                if let cursor = page.next, cursor <= 0 || next.map({ cursor >= $0 }) == true {
                    throw CarriedError.protocolViolation("HMFoto receipts did not advance")
                }
                next = page.next
            } while next != nil
            receiptLinks = received
            receiptLinksReadAt = Date()
        }
        let remotes = await PhotoSync.remotes(Array(missing))
        for id in missing {
            var exact = receiptLinks["ios-local:" + id] ?? []
            if let remote = remotes[id] { exact.formUnion(receiptLinks[remote] ?? []) }
            if !exact.isEmpty { links[id] = exact }
        }
        return links
    }

    private func update(_ value: CollectionAlbumProgress) { if !locked { progress = value } }
}

struct CollectionAlbumsSettings: View {
    let model: CollectionAlbums
    @State private var confirmEnable = false
    @ScaledMetric(relativeTo: .caption) private var progressHeight: CGFloat = 28
    var body: some View {
        Section {
            if model.usesBoard {
                if model.boardAlbumsActive && model.needsPhotosAccess {
                    Button("Allow Photos access") { Task { await model.requestPhotosAccess() } }
                }
            } else {
                Toggle("HMFoto albums in Photos", isOn: Binding(get: { model.enabled }, set: { value in
                    if value { confirmEnable = true } else { Task { await model.setEnabled(false) } }
                })).accessibilityIdentifier("hm.albums.enabled")
            }
            if model.usesBoard ? model.boardAlbumsActive : model.enabled {
                Button(model.busy ? "Syncing albums" : "Sync albums now") { model.requestSync(force: true) }
                    .disabled(model.busy).accessibilityIdentifier("hm.albums.sync")
                VStack(alignment: .leading) {
                    Text(model.busy ? model.progress.label : (model.message ?? translated("Waiting to sync")))
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    // A permanent bar slot prevents foreground refreshes moving controls.
                    ZStack {
                        WorkProgress(value: 0, total: 1).hidden()
                        if model.busy {
                            WorkProgress(value: model.progress.total > 0 && model.progress.completed > 0 ? Double(model.progress.completed) : nil,
                                         total: Double(max(1, model.progress.total)))
                        }
                    }.frame(height: progressHeight, alignment: .top)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("hm.albums.progress")
                        .accessibilityHidden(!model.busy)
                }
                if let date = model.completedAt { Text(translated("Last complete sync: \(date.formatted(.dateTime.day().month().year().hour().minute().locale(EuropeanFormat.locale())))")).font(.footnote) }
            }
            if model.usesBoard ? !model.boardAlbumsActive : !model.enabled, let message = model.message {
                Text(message).font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
        } header: { Text("Photos albums") }
        footer: {
            if model.usesBoard {
                Text("Manage album directions in Photo sync. Removing an album keeps its photos.")
            } else {
                Text("Creates and updates albums from HMFoto collections. Originals missing from this library are downloaded. Only HMC-created albums are removed when collections disappear; photos are kept. Turning this off keeps existing albums.")
            }
        }
        .confirmationDialog("Sync HMFoto collections into Photos?", isPresented: $confirmEnable, titleVisibility: .visible) {
            Button("Enable album sync") { Task { await model.setEnabled(true) } }
        } message: { Text("HMC will create and reorder its own albums and download missing originals. It will never delete photos or adopt your existing albums by name. Full Photos access is required.") }
    }
}
