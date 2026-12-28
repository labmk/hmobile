import HMSDK
import Photos
import SwiftUI
import UIKit

/// App settings › Uploads › Fix metadata (hmobile#193), formerly Fix dates:
/// one screen for the repairs a phone can make to what it already sent, each behind its own toggle.
///
/// - Fix dates: a one-off pass for photos sent before 0.91 without `taken`. Pictures with no EXIF
///   date of their own (screenshots, messenger pictures) sorted under their upload day in hmfoto.
///   Resends only those, with the Photos creation date, as duplicates of what HMC already holds
///   (DateRepair), so no item is added and no date an item already has changes. Edits are
///   included; an item deleted in the app is resolved first and skipped, since its receipt still
///   reads live.
/// - Fix geo, Overwrite hmfoto metadata and Overwrite manually changed metadata: contract 1.56
///   (hmkit#484, HMC 2.78.0): `place` sends the Photos location, `overwrite` lets the sent date
///   and place replace what the item holds, and `overwrite_manual` also replaces a date or place a
///   person set in the app (a separate toggle, not implied by Overwrite).
///   Every change is undoable via its receipt (HMC sends `restore=1`). The three stay disabled
///   while HMC answers an older contract.
/// - No Fix faces (removed in 0.93.1): iOS gives apps no access to its People
///   album or face names (PhotoKit has no public person API), Vision finds unnamed faces only, and
///   hmfoto already finds faces itself. See docs/architecture.md.
///
/// Explicit and visible, not automatic: it may download iCloud originals to check them.
struct FixMetadataView: View {
    static let route = "hm:fixmetadata"
    static let datesKey = "hmFixDates"
    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos
    @State private var model = DateFix()
    @AppStorage(datesKey) private var fixDates = true
    @AppStorage("hmFixGeo") private var fixGeo = false
    @AppStorage("hmFixOverwrite") private var overwrite = false
    @AppStorage("hmFixOverwriteManual") private var overwriteManual = false
    /// HMC answers contract 1.56 or later; nil while unknown.
    @State private var supported: Bool?
    private var options: DateFix.Options {
        let open = supported == true
        return .init(dates: fixDates, geo: open && fixGeo,
                     overwrite: !open || !overwrite ? .none : overwriteManual ? .manual : .machine)
    }

    var body: some View {
        List {
            Section {
                Toggle("Fix dates", isOn: $fixDates)
                if supported == true {
                    Toggle("Fix geo", isOn: $fixGeo)
                    Toggle(isOn: $overwrite) {
                        Text("Overwrite hmfoto metadata")
                        Text("The date and place from Photos replace what the photo holds.")
                    }
                    Toggle(isOn: $overwriteManual) {
                        Text("Overwrite manually changed metadata")
                        Text("Also replaces a date or place set by hand in hmfoto.")
                    }
                    .disabled(!overwrite)
                } else {
                    let why = supported == nil ? translated("Checking HMC.") : translated("Needs a newer HMC.")
                    Placeholder(title: translated("Fix geo"), why: why)
                    Placeholder(title: translated("Overwrite hmfoto metadata"), why: why)
                    Placeholder(title: translated("Overwrite manually changed metadata"), why: why)
                }
            } header: {
                Text("Fix")
            } footer: {
                Text("Photos already on HMC are sent again with the date (Fix dates) and the location (Fix geo) from Photos. Without Overwrite only missing values are filled: nothing is added and a value already set stays. Each change can be undone from Receipts.")
            }
            .disabled(model.running)
            Section {
                Button(model.running ? "Stop" : model.total == 0 ? "Start" : model.done < model.total ? "Continue" : "Check again") {
                    if model.running { model.stop() } else { model.start(client: uploads.client, options: options) }
                }
                .disabled(!model.running && (!options.any || photos.status != .authorized || uploads.client == nil))
            } footer: {
                Text("Keep this screen open; a later run continues where this one stopped.")
            }
            if model.total > 0 || model.running {
                Section("Progress") {
                    if model.total > 0 {
                        ProgressView(value: Double(model.done), total: Double(model.total))
                        LabeledContent(translated("Checked"), value: translated("\(model.done) of \(model.total)"))
                    }
                    LabeledContent("Fixed", value: "\(model.fixed)")
                    LabeledContent("Nothing to fix", value: "\(model.dated)")
                    if model.notOnHMC > 0 { LabeledContent("Changed since sent, skipped", value: "\(model.notOnHMC)") }
                    if model.gone > 0 { LabeledContent("Deleted in the app, skipped", value: "\(model.gone)") }
                    if model.unreadable > 0 { LabeledContent("Could not be read, try again", value: "\(model.unreadable)") }
                    if model.failed > 0 { LabeledContent("Not answered, try again", value: "\(model.failed)") }
                    if model.running { WorkProgress() }
                }
            }
            if let note = model.note { Section { Text(note).font(.footnote).foregroundStyle(.secondary) } }
            if let error = model.error { Section { Text(error).foregroundStyle(.red) } }
        }
        .paperPageTitle(translated("Fix metadata"))
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .onDisappear { model.stop() }
        .onChange(of: overwrite) { _, on in if !on { overwriteManual = false } }
        .task {
            guard supported == nil, let client = uploads.client else { return }
            supported = (try? await client.home())?.supportsIngestOverwrite ?? false
        }
    }
}

/// A fix that cannot run yet: an off toggle that cannot be switched on, with the reason under it.
private struct Placeholder: View {
    let title: String
    let why: String

    var body: some View {
        Toggle(isOn: .constant(false)) {
            Text(title)
            Text(why)
        }
        .disabled(true)
    }
}

/// The pass itself. Progress is kept per asset (`checkedKey`), so a stopped run continues and a
/// finished one does nothing again; an asset that failed to read or send stays unchecked.
@MainActor @Observable
final class DateFix {
    /// What a run sends. Progress is kept per choice: a photo checked for dates alone is not
    /// checked for its place, nor for an overwrite.
    struct Options: Equatable {
        var dates: Bool
        var geo: Bool
        var overwrite: IngestOverwrite
        var any: Bool { dates || geo }
        var checkedKey: String {
            dates && !geo && overwrite == .none ? DateFix.checkedKey
                : "hmMetaChecked.d\(dates ? 1 : 0)g\(geo ? 1 : 0)o\(overwrite == .none ? 0 : overwrite == .machine ? 1 : 2)"
        }
    }
    nonisolated static let checkedKey = "hmDatesChecked"
    private(set) var running = false
    private(set) var total = 0
    private(set) var done = 0
    private(set) var fixed = 0
    private(set) var dated = 0
    private(set) var notOnHMC = 0
    private(set) var gone = 0
    private(set) var unreadable = 0
    private(set) var failed = 0
    private(set) var note: String?
    private(set) var error: String?
    private var work: Task<Void, Never>?

    func start(client: HMCClient?, options: Options) {
        guard !running, let client, options.any else { return }
        running = true
        error = nil
        note = nil
        ScreenAwake.hold("fix metadata")
        work = Task { await run(client, options) }
    }

    func stop() { work?.cancel() }

    private func run(_ client: HMCClient, _ options: Options) async {
        defer {
            running = false
            ScreenAwake.release("fix metadata")
        }
        let rows: [IndexRow]
        do {
            guard let r = try await client.uploadIndex() else { error = translated("This HMC has no upload index."); return }
            rows = r
        } catch {
            self.error = translated("Cannot read HMC's uploads: \(error)")
            return
        }
        let live = DateRepair.live(rows)
        // Where each content was filed: an item deleted inside the app keeps its receipt live,
        // and a resend of it would be taken as new, so every send first resolves its item.
        let items: [String: Set<String>]
        do { items = DateRepair.items(try await client.receipts(pages: 100)) } catch {
            self.error = translated("Cannot read HMC's receipts: \(error)")
            return
        }
        // The original and an edit's rendering (an edit of a screenshot carries no date either);
        // a Live Photo's motion is a video, dated by its own metadata.
        let parts = await PhotoSync.locals(rows.compactMap(\.source)).filter { $0.part == .main || $0.part == .edit }
        var checked = Set(UserDefaults.standard.stringArray(forKey: options.checkedKey) ?? [])
        // Images with something to send: a Photos date, or a location when Fix geo is on.
        var byID: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: Array(Set(parts.map(\.id))), options: nil).enumerateObjects { a, _, _ in
            let date = options.dates && a.creationDate != nil, place = options.geo && PhotoSync.place(a) != nil
            if a.mediaType == .image, date || place { byID[a.localIdentifier] = a }
        }
        var seen = Set<String>()
        let work: [(asset: PHAsset, part: PhotoPart, key: String)] = parts.compactMap { p in
            guard let a = byID[p.id], seen.insert(p.part.key(p.id)).inserted else { return nil }
            return (a, p.part, p.part.key(p.id))
        }
        total = work.count
        done = work.filter { checked.contains($0.key) }.count
        fixed = 0; dated = 0; notOnHMC = 0; gone = 0; unreadable = 0; failed = 0
        UploadLog.write("dates: \(rows.count) on HMC, \(total) photos here, \(done) checked before, \(options.checkedKey)")
        scan: for (asset, part, key) in work where !checked.contains(key) {
            if Task.isCancelled { break }
            let taken = options.dates ? asset.creationDate.map { IngestTaken.string($0) } : nil
            let place = options.geo ? PhotoSync.place(asset) : nil
            guard let (r, name) = PhotoSync.resource(asset, part),
                  let (file, mime) = await PhotoSync.export(r, as: name) else { unreadable += 1; continue }
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let decision: DateRepair.Decision
            let sha: String
            do {
                decision = try DateRepair.decide(file: file, live: live, date: taken != nil, place: place != nil,
                                                 overwrite: options.overwrite != .none)
                sha = try UploadQueue.sha256(file)
            } catch { unreadable += 1; continue }
            switch decision {
            case .ownDate: dated += 1
            case .notOnHMC: notOnHMC += 1
            case .send:
                switch await Self.filed(items[sha] ?? [], client) {
                case .none:
                    if Task.isCancelled { break scan }
                    failed += 1
                    continue
                case .some(false):
                    UploadLog.write("dates: \(name) skipped, its item is gone from the app")
                    gone += 1
                case .some(true):
                    do {
                        let receipts = try await client.ingest(file: file, filename: name, mime: mime, targets: .auto,
                                                               taken: taken, place: place, overwrite: options.overwrite)
                        // A delivered receipt means an app took it as new: logged, since a fix
                        // should only ever meet duplicates.
                        let added = receipts.filter { $0.result == .delivered }.map { "\($0.app) receipt \($0.id)" }
                        if !added.isEmpty { UploadLog.write("dates: \(name) added as new to \(added.joined(separator: ", "))") }
                        guard receipts.contains(where: { [.duplicate, .delivered, .pending].contains($0.result) }) else {
                            UploadLog.write("dates: \(name) not taken: \(receipts.map { "\($0.app) \($0.result)" })")
                            failed += 1
                            continue
                        }
                        fixed += 1
                    } catch {
                        if Task.isCancelled { break scan }
                        UploadLog.write("dates: \(name) \(error)")
                        failed += 1
                        continue
                    }
                }
            }
            checked.insert(key)
            UserDefaults.standard.set(Array(checked), forKey: options.checkedKey)
            done += 1
        }
        UploadLog.write("dates: fixed \(fixed), dated \(dated), skipped \(notOnHMC), gone \(gone), unreadable \(unreadable), failed \(failed)")
        if done == total, !Task.isCancelled { note = translated("All photos on HMC are checked.") }
    }

    /// Whether any item the content was filed as still exists: true, false when every one is
    /// gone (404) or none is known, nil when HMC could not tell (try again later).
    private static func filed(_ uris: Set<String>, _ client: HMCClient) async -> Bool? {
        for uri in uris.sorted() {
            do {
                _ = try await client.resolve(uri: uri)
                return true
            } catch .http(404, _) {
                continue
            } catch {
                UploadLog.write("dates: resolve \(uri) \(error)")
                return nil
            }
        }
        return false
    }
}
