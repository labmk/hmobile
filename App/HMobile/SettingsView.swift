import HMSDK
import SwiftUI

/// This app's own settings, from the account menu: who is signed in where, uploads, and advanced
/// mode with the diagnostic report (for the test period). HMC's household
/// Settings is HMC's page, on the home screen.
struct SettingsView: View {
    @Environment(Session.self) private var session
    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos
    let person: Home.Person?
    let supportsPhotoSync: Bool
    /// Contract 2.35, and an administrator: HMC sends nobody else a message yet.
    var offersPush = false
    @State private var advanced = Telemetry.enabled
    @State private var confirmClear = false
    @State private var sending = false
    @State private var transfer = TransferStatus()
    @State private var sent: String?
    @AppStorage(AppBar.setting) private var showAppBar = false
    /// HMC's diagnostics drop: kept a day, admins read it (HMC#265).
    static let diagTarget = "diag"

    var body: some View {
        List {
            Section("Account") {
                LabeledContent("Signed in as", value: person.map { "\($0.display) (\($0.handle))" } ?? (Shared.lastUser ?? "-"))
                LabeledContent("Server", value: session.origin.host() ?? session.origin.absoluteString)
                if person?.isAdmin == true { LabeledContent("Role", value: translated("Administrator")) }
                LabeledContent("App version", value: Build.version)
            }
            Section("Uploads") {
                NavigationLink(value: UploadsView.route) {
                    LabeledContent("Uploads", value: photos.enabled ? translated("\(photos.albums.count) albums") : translated("Off"))
                }
                if supportsPhotoSync {
                    NavigationLink("Photo sync", value: PhotoSyncBoardView.route)
                }
                NavigationLink(value: ReceiptsView.route) { Text("Receipts") }
                if photos.status == .authorized, uploads.client != nil {
                    NavigationLink(value: FixMetadataView.route) { Text("Fix metadata") }
                }
                if let limit = uploads.queue.flatMap({ _ in Uploads.storedLimit }) {
                    LabeledContent("Largest file now", value: Int64(limit).formatted(.byteCount(style: .file).locale(AppLanguage.locale)))
                }
            }
            if offersPush || session.push.on { PushSettings(push: session.push) }
            Section("Storage") {
                NavigationLink(value: StorageView.route) { Text("Storage on this phone") }
                    .accessibilityIdentifier("hm.storage.open")
                NavigationLink(value: FreeUpView.route) { Text("Free up space") }
            }
            if let albums = session.collectionAlbums { CollectionAlbumsSettings(model: albums) }
            TripWidgetSettings()
            Section {
                Toggle("App bar at the bottom", isOn: $showAppBar)
            } header: {
                Text("Layout")
            } footer: {
                Text("The HMC mark top left always goes home; the bar adds one tap between apps.")
            }
            Section {
                Toggle("Advanced mode", isOn: $advanced)
                    .onChange(of: advanced) { _, on in Telemetry.set(on) }
                if advanced {
                    ShareLink(item: Report(session: session, uploads: uploads, photos: photos),
                              preview: SharePreview("HMC diagnostic report")) {
                        Label("Share diagnostic report", systemImage: "stethoscope")
                    }
                    Button { Task { await sendReport() } } label: {
                        Label("Send report to HMC", systemImage: "arrow.up.doc")
                    }
                    .disabled(sending)
                    if let sent { Text(sent).font(.footnote).foregroundStyle(.secondary) }
                    ShareLink(item: UploadLog.export()) { Label("Share upload log", systemImage: "doc.text") }
                    NavigationLink(value: TakeBackView.route) {
                        Label("Take back uploads", systemImage: "arrow.uturn.backward")
                    }
                    Button("Clear upload log", role: .destructive) { confirmClear = true }
                }
            } header: {
                Text("Advanced")
            } footer: {
                Text(advanced
                     ? "For the test period. Every upload's timings, network, token, headers and errors go into the log. The report adds the device, queue, background sessions, files, iOS crash reports and the process log; it contains file names and addresses."
                     : "Detailed upload telemetry and a diagnostic report, for the test period.")
            }
            Section {
                Button("Sign out", role: .destructive) { session.asksSignOut = true }
            }
        }
        .paperPageTitle(translated("App settings"))
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .safeAreaInset(edge: .top, spacing: 0) {
            if transfer.active { TransferProgressBar(status: transfer).padding(12).background(.bar) }
        }
        .confirmationDialog("Clear the upload log?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { UploadLog.clear() }
        }
    }

    /// The same report as Share, through HMC's normal upload, to the diagnostics target.
    private func sendReport() async {
        sending = true
        transfer.begin(translated("Preparing diagnostic report"))
        sent = nil
        defer { sending = false; transfer.finish() }
        let file = await Report(session: session, uploads: uploads, photos: photos).build()
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let rs = try await session.client.ingest(file: file, filename: file.lastPathComponent, mime: "text/plain",
                                                     targets: .apps([IngestTarget(app: Self.diagTarget)]), progress: transfer.uploadProgress())
            sent = rs.first.map { translated("Sent, receipt \($0.id): \($0.result)") } ?? translated("Sent")
        } catch {
            sent = translated("Not sent: \(error)")
        }
    }
}
