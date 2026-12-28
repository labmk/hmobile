import HMSDK
import Photos
import SwiftUI
import UIKit

/// The Uploads screen (docs/architecture.md): auto upload settings, the queue, recent results
/// with undo. No routing step: HMC chooses where each file goes, and every delivery can be undone.
struct UploadsView: View {
    /// Its value on the app list's navigation stack, beside the app ids.
    static let route = "hm:uploads"

    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos
    @Environment(ForcedSync.self) private var forced
    @Environment(\.openURL) private var openURL
    @State private var search = ""
    @State private var showingFailedAlbum = false
    @State private var preview: FailedAssetSelection?
    @State private var problem: String?
    @State private var deletingRequestedPhotos = false
    @State private var changingPause = false
    @State private var archiveReview: ArchiveDeleteReview?
    @State private var confirmingArchiveDeletes = false
    @State private var resending = false
    @State private var exportInProgress: String?
    @State private var hmfotoTypes: Set<String> = []
    @State private var photoBacklog: (scope: BacklogScope, count: Int)?

    private struct BacklogScope: Equatable {
        let queue: UploadQueue
        let albums: [String]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.queue === rhs.queue && lhs.albums == rhs.albums
        }
    }

    private struct BacklogRequest: Equatable {
        let scope: BacklogScope
        let revision: Int
    }

    private var backlogRequest: BacklogRequest? {
        guard photos.enabled, let queue = uploads.queue else { return nil }
        return BacklogRequest(scope: BacklogScope(queue: queue, albums: photos.albums),
                              revision: photos.backlogRevision)
    }

    private func queueTitle(waiting: Int) -> String {
        if let photoBacklog, photoBacklog.scope == backlogRequest?.scope, waiting > 0 || photoBacklog.count > 0 {
            return translated("\(waiting) waiting (\(photoBacklog.count) left)")
        }
        return waiting > 0 ? translated("\(waiting) waiting") : translated("Recent")
    }

    var body: some View {
        List {
            if let snapshot = uploads.snapshot {
                searchSection
                failuresSection(snapshot)
            }

            Section {
                access
                Text("Uploads when iOS lets it, a few at a time. HMC chooses where each file goes.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Auto upload") }

            if photos.enabled {
                Section {
                    Toggle("Forced sync", isOn: Binding(get: { forced.on }, set: { forced.set($0) }))
                        .accessibilityIdentifier("hm.uploads.forced")
                    if forced.on {
                        LabeledContent("Now", value: ForcedSync.text(forced.state).capitalizedFirst)
                            .accessibilityIdentifier("hm.uploads.forced.state")
                    }
                } footer: {
                    Text("On Wi-Fi, plugged in and with HMobile open, sends the whole library without pausing. The screen stays on while it runs.")
                }
            }

            if uploads.pendingDeviceDeletionCount > 0 {
                Section {
                    Button("Review HMFoto deletions (\(uploads.pendingDeviceDeletionCount))", role: .destructive) {
                        deletingRequestedPhotos = true
                        Task {
                            defer { deletingRequestedPhotos = false }
                            do { try await uploads.applyDeviceDeletions() }
                            catch { problem = translated("Photos deletion did not finish. You can try again here.") }
                        }
                    }
                    .disabled(deletingRequestedPhotos)
                    if deletingRequestedPhotos {
                        WorkProgress(value: nil).accessibilityLabel("Checking and applying Photos deletions")
                    }
                } footer: {
                    Text("HMFoto requested removal of these originals. Photos asks for confirmation before deleting them from your library.")
                }
            }

            if let review = uploads.archiveDeleteReview {
                Section {
                    Button("Review HMFoto bin (\(review.count))") { archiveReview = review }
                        .disabled(confirmingArchiveDeletes)
                    if confirmingArchiveDeletes { WorkProgress(value: nil) }
                } footer: {
                    Text("A large number of photos disappeared from this iPhone. Confirm before they move to the HMFoto bin.")
                }
            }

            if uploads.cleanupProgress != nil || uploads.lastCleanupRun != nil {
                Section("Automatic cleanup") {
                    if let progress = uploads.cleanupProgress {
                        WorkProgress(value: progress.total > 0 ? Double(progress.completed) : nil,
                                     total: Double(max(1, progress.total)))
                            .accessibilityLabel("Checking automatic cleanup")
                    } else if let run = uploads.lastCleanupRun {
                        Text("Last run freed \(run.freed) photos (\(ByteCountFormatter.string(fromByteCount: Int64(run.bytes), countStyle: .file))).")
                    }
                }
            }

            if let endpoint = uploads.correctionEndpoint {
                Section {
                    NavigationLink("Photo corrections") { PhotoCorrectionReview(endpoint: endpoint) }
                        .accessibilityIdentifier("hm.uploads.corrections")
                }
            }

            if let s = uploads.snapshot {
                let dismissed = s.entries.reversed().filter { $0.dismissed == true }
                let history = s.entries.reversed().filter {
                    $0.state != .failed && $0.dismissed != true && matches($0)
                }
                Section {
                    if s.entries.isEmpty { Text("Nothing uploaded yet.").foregroundStyle(.secondary) }
                    if !search.isEmpty && !s.entries.contains(where: { $0.dismissed != true && matches($0) }) {
                        Text("No matching uploads").foregroundStyle(.secondary)
                    }
                    ForEach(search.isEmpty ? Array(history.prefix(Uploads.history)) : history) { e in
                        EntryRow(entry: e, progress: s.progress[e.id]) { EmptyView() }
                        .swipeActions {
                            if e.state == .sent {
                                Button("Undo", role: .destructive) { act { try await uploads.queue?.undo(e.id) } }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(queueTitle(waiting: s.waiting))
                            .accessibilityIdentifier("hm.uploads.queue-title")
                        Spacer()
                        Button {
                            guard !changingPause else { return }
                            changingPause = true
                            Task {
                                defer { changingPause = false }
                                do throws(HMError) { try await uploads.setPaused(!s.paused) }
                                catch { problem = SignInView.message(error) }
                            }
                        } label: {
                            Image(systemName: s.paused ? "play.fill" : "pause.fill").frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(s.paused ? "Resume uploads" : "Pause uploads")
                        .accessibilityIdentifier("hm.uploads.pause")
                        .buttonStyle(.borderless).disabled(changingPause)
                    }
                }
                if !dismissed.isEmpty {
                    Section {
                        DisclosureGroup("Dismissed (\(dismissed.count))") {
                            ForEach(dismissed.filter(matches)) { entry in
                                EntryRow(entry: entry, progress: nil) {
                                    Button("Restore") { act { try await uploads.queue?.reviewFailures(restore: [entry.id]) } }
                                        .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
            }
            Section {
                // Built when tapped, so it holds the lines up to now.
                ShareLink(item: UploadLog.export()) { Label("Share upload log", systemImage: "doc.text") }
            } footer: {
                Text("Times, sizes and answers from HMC, no file names.")
            }
        }
        .confirmationDialog("Move these photos to the HMFoto bin?", isPresented: Binding(
            get: { archiveReview != nil }, set: { if !$0 { archiveReview = nil } }
        ), titleVisibility: .visible, presenting: archiveReview) { review in
            Button("Move \(review.count) to Bin", role: .destructive) {
                confirmingArchiveDeletes = true
                Task {
                    defer { confirmingArchiveDeletes = false }
                    do { try await uploads.confirmArchiveDeletes(review) }
                    catch { problem = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("HMFoto keeps these photos in its bin for 30 days.")
        }
        .paperPageTitle(translated("Uploads"))
        .sheet(isPresented: $showingFailedAlbum) {
            NavigationStack {
                FailedUploadsReview { entry in
                    if CompatibleUpload.canConvert(entry) { compatibleCopyButton(entry) }
                    failedMenu(entry, allowsPreview: false)
                }
                .modifier(UploadProblemAlert(problem: $problem, active: showingFailedAlbum))
                .toolbar { PaperHeaderItem(placement: .cancellationAction) {
                    Button("Done") { showingFailedAlbum = false }
                } }
            }
        }
        .sheet(item: $preview) { selection in
            NavigationStack {
                FailedAssetPreview(asset: selection.asset)
                    .paperHeaderTitle(selection.filename)
                    .toolbar { PaperHeaderItem(placement: .cancellationAction) {
                        Button("Done") { preview = nil }
                    } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .modifier(UploadProblemAlert(problem: $problem, active: !showingFailedAlbum))
        .task { await photos.run() }
        .task(id: backlogRequest) {
            guard let request = backlogRequest else { photoBacklog = nil; return }
            let count = await photos.countBacklog(albums: request.scope.albums, queue: request.scope.queue)
            guard !Task.isCancelled, request == backlogRequest else { return }
            photoBacklog = count.map { (request.scope, $0) }
        }
        .task(id: uploads.snapshot?.entries.contains(where: \.permanentFormatRefusal) == true) {
            guard uploads.snapshot?.entries.contains(where: \.permanentFormatRefusal) == true,
                  let client = uploads.client else { return }
            if let app = try? await client.apps().first(where: { $0.app == "hmfoto" }),
               let ingest = try? await client.app(app).contract().ingest, ingest.intoOnly != true {
                hmfotoTypes = Set(ingest.accepts)
            }
        }
    }

    private var searchSection: some View {
        Section {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search by file name", text: $search)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("hm.uploads.search")
                if !search.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder private func failuresSection(_ snapshot: UploadQueue.Snapshot) -> some View {
        let failures = snapshot.entries.filter { $0.state == .failed && $0.dismissed != true }
        let visible = failures.reversed().filter(matches)
        let retryable = failures.filter(canRetry)
        if !visible.isEmpty {
            Section {
                ForEach(visible) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        EntryRow(entry: entry, progress: nil) { failedMenu(entry) }
                        if CompatibleUpload.canConvert(entry) { compatibleCopyButton(entry) }
                    }
                }
                if photos.status == .authorized, failures.contains(where: { FailedUploadsAlbum.assetID(for: $0) != nil }) {
                    Button("Review failed uploads", systemImage: "photo.on.rectangle") {
                        showingFailedAlbum = true
                    }
                    .accessibilityIdentifier("hm.uploads.failedAlbum")
                }
                if !retryable.isEmpty {
                    Button("Resend failed (\(retryable.count))") { resend(retryable) }
                        .disabled(resending)
                        .accessibilityIdentifier("hm.uploads.resend")
                    if resending { WorkProgress(value: nil) }
                }
            } header: {
                Text("\(visible.count) failed")
            } footer: {
                if retryable.count < failures.count {
                    Text("Some files need a compatible copy or another action.")
                }
            }
        }
    }

    @ViewBuilder private var access: some View {
        switch photos.status {
        case .notDetermined:
            Button("Allow Photos access") { Task { await photos.requestAccess() } }
        case .authorized:
            NavigationLink {
                AlbumPicker()
            } label: {
                LabeledContent(translated("Albums"), value: photos.albums.isEmpty ? translated("None") : translated("\(photos.albums.count) chosen"))
            }
        case .limited:
            Text("HMC sees only some photos. Choose Full Access to upload albums.")
            settings
        default:
            Text("Photos access is off.")
            settings
        }
    }

    private var settings: some View {
        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
    }

    private func matches(_ entry: UploadQueue.Entry) -> Bool {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || entry.filename.localizedStandardContains(term)
    }

    private func resend(_ entries: [UploadQueue.Entry]) {
        guard !resending else { return }
        resending = true
        Task {
            defer { resending = false }
            let accepted = Set(entries.filter { $0.unsupportedMIME && canRetry($0) }.map(\.mime))
            let missing = await uploads.queue?.resendFailed(entries, nowAccepted: accepted, restore: PhotoSync.restoreForResend) ?? []
            if !missing.isEmpty { problem = translated("Could not resend:\n") + missing.joined(separator: "\n") }
        }
    }

    @ViewBuilder private func compatibleCopyButton(_ entry: UploadQueue.Entry) -> some View {
        let original = entry.recoveryOf ?? entry.id
        if let copy = uploads.snapshot?.entries.last(where: {
            $0.recoveryOf == original && $0.state != .failed && $0.state != .undone && $0.recoveryState != .lapsed
        }) {
            VStack(alignment: .leading, spacing: 4) {
                if copy.recoveryState == .refused {
                    Text("The copy arrived, but HMC could not link it to this failure.")
                } else if copy.state == .queued || copy.state == .uploading || copy.awaitingDelivery == true {
                    QueueUploadProgress(entry: copy, measured: uploads.snapshot?.progress[copy.id])
                    if copy.state == .queued {
                        Text("Compatible copy queued")
                    } else {
                        Text(copy.awaitingDelivery == true ? "Awaiting compatible copy delivery" : "Sending compatible copy")
                    }
                } else {
                    Text("Confirming recovery with HMC")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
            Button("Send compatible copy", systemImage: "square.and.arrow.up") { recover(entry, send: true) }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .disabled(exportInProgress != nil)
        }
    }

    private func failedMenu(_ entry: UploadQueue.Entry, allowsPreview: Bool = true) -> some View {
        Menu {
            if allowsPreview, let id = FailedUploadsAlbum.assetID(for: entry), photos.status == .authorized {
                Button("Preview original", systemImage: "photo.on.rectangle") {
                    if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
                        preview = FailedAssetSelection(asset: asset, filename: entry.filename)
                    } else {
                        problem = translated("The original is unavailable in Photos.")
                    }
                }
            }
            if canRetry(entry) {
                Button("Retry", systemImage: "arrow.clockwise") { resend([entry]) }
                    .disabled(resending)
            }
            if CompatibleUpload.canConvert(entry) {
                Button("Check original", systemImage: "doc.text.magnifyingglass") { recover(entry, send: false) }
                    .disabled(exportInProgress != nil)
            }
            Button("Dismiss", systemImage: "tray.and.arrow.down") {
                act { try await uploads.queue?.reviewFailures(dismiss: [entry.id]) }
            }
        } label: {
            Group {
                if exportInProgress == entry.id { ProgressView() }
                else { Image(systemName: "ellipsis.circle") }
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Actions for \(entry.filename)")
    }

    private func canRetry(_ entry: UploadQueue.Entry) -> Bool {
        !entry.permanentFormatRefusal || (entry.unsupportedMIME && entry.mime == "video/3gpp" && acceptsInHMFoto(entry.mime))
    }

    private func acceptsInHMFoto(_ mime: String) -> Bool {
        hmfotoTypes.contains(mime) || mime.split(separator: "/").first.map { hmfotoTypes.contains($0 + "/*") } == true
    }

    private func recover(_ entry: UploadQueue.Entry, send: Bool) {
        guard let queue = uploads.queue, exportInProgress == nil else { return }
        exportInProgress = entry.id
        Task {
            defer { exportInProgress = nil }
            do {
                let staged = await queue.failedBytes(entry.id)
                let result = try await Task.detached(priority: .utility) {
                    try await CompatibleUpload.prepare(entry, staged: staged)
                }.value
                defer { result.clean() }
                guard uploads.queue === queue else { return }
                if send {
                    let mime = result.mime
                    if !hmfotoTypes.isEmpty && !acceptsInHMFoto(mime) {
                        problem = translated("HMFoto does not accept this compatible format.")
                        return
                    }
                    try await queue.sendCompatibleCopy(of: entry.id, file: result.file, filename: result.filename, mime: mime)
                } else {
                    problem = translated("A compatible copy can be made. The technical details are in the upload log.")
                }
            } catch {
                problem = translated("Could not make a compatible copy. See the upload log for details.")
            }
        }
    }

    private func act(_ f: @escaping () async throws -> Void) {
        Task {
            do { try await f() } catch let e as HMError { problem = SignInView.message(e) } catch { problem = "\(error)" }
        }
    }
}

private struct EntryRow<Actions: View>: View {
    let entry: UploadQueue.Entry
    let progress: Double?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(entry.filename).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(label)
                        .fixedSize(horizontal: showsProgress, vertical: false)
                        .foregroundStyle(entry.state == .failed ? .red : .secondary)
                }
                if showsProgress { QueueUploadProgress(entry: entry, measured: progress) }
                if !entry.detail.isEmpty { Text(entry.detail).font(.caption).foregroundStyle(.secondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hm.uploads.entry")
            actions()
        }
        .font(.subheadline)
        .frame(minHeight: 44)
    }

    private var showsProgress: Bool { entry.state == .uploading || entry.state == .queued }

    private var label: String {
        switch entry.state {
        case .queued: return translated("Waiting")
        case .uploading: return translated("Sending")
        case .sent where entry.awaitingDelivery == true: return translated("Awaiting delivery")
        case .sent: return entry.app.map { translated("In \($0)") } ?? translated("Sent")
        case .duplicate: return entry.app.map { translated("Already in \($0)") } ?? translated("Already there")
        case .failed: return translated("Failed")
        case .undone: return translated("Undone")
        }
    }
}

private struct QueueUploadProgress: View {
    let entry: UploadQueue.Entry
    let measured: Double?

    var body: some View {
        // Between parts, only HMC's confirmed bytes are known. With no bytes yet, keep the same
        // determinate bar and percentage layout at zero.
        let confirmed = entry.parts.map { Double($0.receivedBytes) / Double(max(1, $0.bytes)) } ?? 0
        WorkProgress(value: entry.awaitingDelivery == true ? 1 : max(confirmed, measured ?? 0))
    }
}

private struct AlbumPicker: View {
    @Environment(PhotoSync.self) private var photos
    @Environment(Session.self) private var session
    @State private var albums: [Album] = []
    @State private var setup: Album?
    @State private var canReviewBoard = false
    @State private var reviewingBoard = false
    @State private var checking = false
    @State private var problem: String?

    var body: some View {
        List {
            if checking { WorkProgress() }
            ForEach(albums) { album in
                Button {
                    if photos.albums.isEmpty { Task { await check(album) } }
                    else { photos.toggle(album.id) }
                } label: {
                    HStack {
                        Text(album.title)
                        Spacer()
                        Text("\(album.count)").foregroundStyle(.secondary)
                        if photos.albums.contains(album.id) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .frame(minHeight: 44)
                }
                .foregroundStyle(.primary)
                .accessibilityAddTraits(photos.albums.contains(album.id) ? .isSelected : [])
                .disabled(checking)
            }
        }
        .paperPageTitle(translated("Albums"))
        .task { albums = photos.available() }
        .sheet(item: $setup) { album in
            NavigationStack {
                List {
                    Section {
                        Button("Upload only") { Task { await check(album, saveUploadOnly: true) } }
                            .accessibilityIdentifier("hm.photoSync.uploadOnly")
                        if canReviewBoard {
                            Button("Review sync settings") { reviewingBoard = true }
                        }
                        if checking { WorkProgress() }
                    } footer: {
                        Text("Choose how this account handles photos before starting uploads from \(album.title).")
                    }
                }
                .paperHeaderTitle(translated("Photo sync setup"))
                .navigationDestination(isPresented: $reviewingBoard) {
                    PhotoSyncBoardView(backLabel: translated("Photo sync setup"))
                }
                .toolbar { PaperHeaderItem(placement: .cancellationAction) { Button("Cancel") { setup = nil } } }
                .disabled(checking)
                .interactiveDismissDisabled(checking)
                .onChange(of: reviewingBoard) { wasReviewing, nowReviewing in
                    if wasReviewing, !nowReviewing, setup?.id == album.id { Task { await check(album) } }
                }
                .modifier(UploadProblemAlert(problem: $problem, active: setup != nil && !reviewingBoard))
            }
        }
        .modifier(UploadProblemAlert(problem: $problem, active: setup == nil))
    }

    private func check(_ album: Album, saveUploadOnly: Bool = false) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let client = session.client, identity = session.recoveryID
        do throws(HMError) {
            guard let raw = try await client.syncBoard() else {
                if session.client === client, session.recoveryID == identity, !Task.isCancelled {
                    select(album)
                }
                return
            }
            let board = try SyncBoardSetup(raw)
            guard session.client === client, session.recoveryID == identity, !Task.isCancelled else { return }
            if board.revision > 0 {
                select(album)
            } else if saveUploadOnly {
                let result = try await client.saveSyncBoard(revision: 0, changes: ["sync": .bool(false)])
                let reply: JSONValue
                switch result {
                case .saved(let value): reply = value
                case .conflict(let current): reply = current
                }
                let current = try SyncBoardSetup(reply)
                guard session.client === client, session.recoveryID == identity, !Task.isCancelled else { return }
                // A concurrent first choice applies to every device. Do not send a second PUT.
                if current.revision > 0 { select(album) }
                else { problem = translated("HMC did not save the photo sync choice. Try again.") }
            } else {
                canReviewBoard = board.hasPhotoApp
                setup = album
            }
        } catch {
            guard session.client === client, session.recoveryID == identity, !Task.isCancelled else { return }
            if case .unauthenticated = error { session.expired() }
            else { problem = SignInView.message(error) }
        }
    }

    private func select(_ album: Album) {
        guard !photos.albums.contains(album.id), photos.status == .authorized else { return }
        setup = nil
        photos.toggle(album.id)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

private struct UploadProblemAlert: ViewModifier {
    @Binding var problem: String?
    let active: Bool

    func body(content: Content) -> some View {
        content.alert("Upload", isPresented: Binding(
            get: { active && problem != nil },
            set: { if active && !$0 { problem = nil } }
        )) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }
}

struct PhotoCorrectionReview: View {
    let endpoint: PhotoCorrectionEndpoint
    @Environment(Uploads.self) private var uploads
    @State private var state = "proposed"
    @State private var rows: [PhotoCorrectionFinding] = []
    @State private var next: Int?
    @State private var loading = false
    @State private var appliedThreshold = false
    @State private var threshold = 95.0
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Picker("Photo corrections", selection: $state) {
                    Text("Proposed").tag("proposed")
                    Text("Accepted").tag("accepted")
                }
                .pickerStyle(.segmented)
                .disabled(loading)
                if state == "proposed", rows.contains(where: \.auto) {
                    LabeledContent("Minimum confidence", value: "\(Int(threshold))%")
                    Slider(value: $threshold, in: 0...100, step: 1) { Text("Minimum confidence") }
                    Button(translated("Accept eligible corrections above \(Int(threshold))%")) { appliedThreshold = true }
                        .disabled(loading)
                }
                if loading { WorkProgress(value: nil).accessibilityLabel("Loading photo corrections") }
                if let error { Text(error).foregroundStyle(.red) }
                if let result = uploads.correctionResult {
                    if result.written > 0 { Text("Applied in Photos: \(result.written)") }
                    if result.reverted > 0 { Text("Reverted in Photos: \(result.reverted)") }
                    if result.leftAlone > 0 { Text("Left unchanged in Photos: \(result.leftAlone)") }
                    if let notice = result.notice { Text(notice).foregroundStyle(.secondary) }
                }
            }
            if !loading, rows.isEmpty, error == nil {
                Text(state == "proposed" ? "No proposed corrections" : "No accepted corrections")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { finding in
                NavigationLink {
                    PhotoCorrectionDetail(endpoint: endpoint, finding: finding) {
                        await load(reset: true)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(finding.kind.capitalized)
                        Text(finding.uri).font(.caption).foregroundStyle(.secondary)
                        Text("\(Int(finding.confidence * 100))% confidence · \(eligibility(finding))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("hm.corrections.finding.\(finding.id)")
            }
            if next != nil, !loading { Button("More corrections") { Task { await load(reset: false) } } }
        }
        .paperPageTitle(translated("Photo corrections"))
        .task(id: state) { await load(reset: true) }
        .refreshable { await load(reset: true) }
        .confirmationDialog("Accept eligible corrections?", isPresented: $appliedThreshold, titleVisibility: .visible) {
            Button("Accept eligible corrections") { Task { await acceptAbove() } }
        } message: {
            Text(translated("HMFoto will accept eligible findings at or above \(Int(threshold))% confidence."))
        }
    }

    private func eligibility(_ finding: PhotoCorrectionFinding) -> String {
        if !finding.correctable { return translated("No correction available") }
        if finding.review { return translated("Review individually") }
        return finding.auto ? translated("Eligible for bulk acceptance") : translated("Individual acceptance")
    }

    private func load(reset: Bool) async {
        guard !loading, uploads.holdsPhotoCorrectionEndpoint(endpoint) else { return }
        loading = true
        defer { loading = false }
        error = nil
        let after = reset ? nil : next
        do {
            let page = try await endpoint.app.correctionFindings(state: state, after: after, using: endpoint.declaration)
            guard !Task.isCancelled, uploads.holdsPhotoCorrectionEndpoint(endpoint) else { return }
            var last = after ?? 0
            for finding in page.items {
                guard finding.id > last, (0...1).contains(finding.confidence) else {
                    throw CarriedError.protocolViolation("Invalid correction findings")
                }
                last = finding.id
            }
            if let cursor = page.next, cursor != String(last) || last <= (after ?? 0) {
                throw CarriedError.protocolViolation("Correction findings did not advance")
            }
            rows = reset ? page.items : rows + page.items
            next = page.next.flatMap(Int.init)
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func acceptAbove() async {
        guard !loading, uploads.holdsPhotoCorrectionEndpoint(endpoint) else { return }
        loading = true
        error = nil
        do {
            _ = try await endpoint.app.acceptCorrectionsAbove(threshold / 100, key: UUID().uuidString,
                                                              using: endpoint.declaration)
            await uploads.checkPhotoCorrections(force: true)
            loading = false
            await load(reset: true)
        } catch {
            loading = false
            self.error = error.localizedDescription
        }
    }
}

private struct PhotoCorrectionDetail: View {
    let endpoint: PhotoCorrectionEndpoint
    let finding: PhotoCorrectionFinding
    let updated: () async -> Void
    @Environment(Uploads.self) private var uploads
    @Environment(\.dismiss) private var dismiss
    @State private var before: UIImage?
    @State private var after: UIImage?
    @State private var showingCorrection = false
    @State private var reviewedCorrection = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Preview", selection: $showingCorrection) {
                    Text("Before").tag(false)
                    Text("After").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(!finding.correctable)
                .onChange(of: showingCorrection) { _, shown in
                    if shown, after != nil { reviewedCorrection = true }
                }
                if let shown = showingCorrection ? after : before {
                    Image(uiImage: shown).resizable().scaledToFit()
                        .accessibilityLabel(showingCorrection ? "Corrected detail" : "Original detail")
                } else if busy { WorkProgress(value: nil).accessibilityLabel("Loading preview") }
                Text("\(Int(finding.confidence * 100))% confidence")
                if finding.review { Text("Review this finding individually.") }
                if !finding.correctable { Text("HMFoto has no correction for this finding yet.") }
                if let error { Text(error).foregroundStyle(.red) }
                HStack {
                    if finding.correctable, finding.state != "accepted" {
                        Button("Accept") { Task { await decide("accept") } }
                            .buttonStyle(.borderedProminent)
                            .disabled(before == nil || after == nil || (finding.review && !reviewedCorrection))
                    }
                    Button("Reject", role: .destructive) { Task { await decide("reject") } }
                        .buttonStyle(.bordered)
                }
                .disabled(busy)
            }
            .padding()
        }
        .paperPageTitle(finding.kind.capitalized)
        .task { await loadPreview() }
    }

    private func loadPreview() async {
        guard uploads.holdsPhotoCorrectionEndpoint(endpoint) else { return }
        busy = true
        defer { busy = false }
        do {
            before = UIImage(data: try await endpoint.app.correctionPreview(id: finding.id, after: false, using: endpoint.declaration))
            if finding.correctable {
                after = UIImage(data: try await endpoint.app.correctionPreview(id: finding.id, after: true, using: endpoint.declaration))
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func decide(_ decision: String) async {
        guard !busy, uploads.holdsPhotoCorrectionEndpoint(endpoint) else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let response = try await endpoint.app.decideCorrections([
                .object(["id": .number(Double(finding.id)), "decision": .string(decision)])
            ], key: UUID().uuidString, using: endpoint.declaration)
            guard case .array(let rows)? = response["items"], rows.count == 1, rows[0]["id"]?.int == finding.id,
                  rows[0]["result"]?.string == "done" else {
                throw AlbumMutationError.refused(translated("HMFoto declined this correction decision."))
            }
            await uploads.checkPhotoCorrections(force: true)
            await updated()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
