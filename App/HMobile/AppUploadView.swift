import HMSDK
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// An app's own Upload, as hmedia's web has (hmobile#74): files the person picks, from Photos or
/// Files, sent through HMC's ingest to this app only (`targets: [app]`), with the app's hint
/// when it declares any. The library's automatic upload stays HMC's silent routing; this is the
/// hand-picked case the web's Upload view is for.
struct AppUploadView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let app: String
    let title: String
    let ingest: AppContract.Ingest
    /// Called once something was delivered, so the list behind can reload.
    let delivered: () -> Void
    var into: String? = nil
    var requiredHint: String? = nil

    @MainActor struct Row: Identifiable {
        let id = UUID()
        var name: String
        var state: String
        var failed = false
        var done = false
        let transfer = TransferStatus()
    }

    @State private var picks: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var hint: String?
    @State private var rows: [Row] = []
    @State private var sending = false
    @State private var totalItems = 0
    @State private var completedItems = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(selection: $picks, matching: photosFilter) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { importing = true } label: { Label("Choose from Files", systemImage: "folder") }
                    if let hints = ingest.hints, !hints.isEmpty, requiredHint == nil {
                        Picker("This is", selection: $hint) {
                            Text("Let \(title) decide").tag(String?.none)
                            ForEach(hints, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
                        }
                    }
                } footer: {
                    Text(limits).font(.footnote)
                }
                .disabled(sending)
                if !rows.isEmpty {
                    Section("Uploads") {
                        if sending {
                            VStack(alignment: .leading) {
                                Text("\(completedItems) of \(totalItems) processed")
                                WorkProgress(value: Double(completedItems), total: Double(max(1, totalItems)))
                            }
                        }
                        ForEach(rows) { r in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(r.name).lineLimit(2)
                                if r.done || r.failed {
                                    Text(r.state).font(.footnote).foregroundStyle(r.failed ? Theme.danger : Theme.muted)
                                } else {
                                    TransferProgressBar(status: r.transfer)
                                }
                            }
                        }
                    }
                }
            }
            .paperHeaderTitle(translated("Upload to \(title)"))
            .toolbar { PaperHeaderItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: types, allowsMultipleSelection: true) { r in
                guard case .success(let urls) = r else { return }
                Task { await sendFiles(urls) }
            }
            .onChange(of: picks) { _, p in
                guard !p.isEmpty else { return }
                Task { await sendPicks(p) }
            }
        }
    }

    // MARK: what the app takes

    private var types: [UTType] {
        let t = ingest.accepts.compactMap { a -> UTType? in
            if a.hasSuffix("/*") { return UTType(String(a.dropLast(2))) ?? (a.hasPrefix("image") ? .image : a.hasPrefix("video") ? .movie : nil) }
            return UTType(mimeType: a)
        }
        return t.isEmpty ? [.item] : t
    }

    private var photosFilter: PHPickerFilter {
        let img = ingest.accepts.contains { $0.hasPrefix("image/") }
        let vid = ingest.accepts.contains { $0.hasPrefix("video/") }
        switch (img, vid) {
        case (true, false): return .images
        case (false, true): return .videos
        default: return .any(of: [.images, .videos])
        }
    }

    private var limits: String {
        var s = translated("Goes to \(title) only.")
        if let m = ingest.maxBytes { s += " " + translated("Up to \(StorageSize.text(m)) a file.") }
        return s
    }

    // MARK: sending

    private func sendPicks(_ p: [PhotosPickerItem]) async {
        picks = []
        sending = true
        totalItems = p.count; completedItems = 0
        defer { sending = false }
        for item in p {
            let i = add(item.itemIdentifier ?? translated("Photo"))
            defer { completedItems += 1 }
            do {
                guard let f = try await item.loadTransferable(type: PickedFile.self) else {
                    fail(i, translated("Could not read it")); continue
                }
                rows[i].name = f.url.lastPathComponent
                await send(f.url, row: i)
                try? FileManager.default.removeItem(at: f.url)
            } catch {
                fail(i, translated("Could not read it"))
            }
        }
    }

    private func sendFiles(_ urls: [URL]) async {
        sending = true
        totalItems = urls.count; completedItems = 0
        defer { sending = false }
        for u in urls {
            let i = add(u.lastPathComponent)
            defer { completedItems += 1 }
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            await send(u, row: i)
        }
    }

    private func add(_ name: String) -> Int {
        rows.append(Row(name: name, state: ""))
        rows[rows.count - 1].transfer.begin(translated("Preparing file"))
        return rows.count - 1
    }

    private func fail(_ i: Int, _ why: String) {
        rows[i].state = why
        rows[i].failed = true
        rows[i].transfer.finish()
    }

    private func send(_ url: URL, row i: Int) async {
        let name = url.lastPathComponent
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        if let m = ingest.maxBytes, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > m {
            return fail(i, translated("Too large"))
        }
        do throws(HMError) {
            let receipts = try await session.client.ingest(file: url, filename: name, mime: mime,
                                                           targets: .apps([IngestTarget(app: app, hint: requiredHint ?? hint, into: into)]),
                                                           progress: rows[i].transfer.uploadProgress())
            let r = receipts.first { $0.app == app } ?? receipts.first
            switch r?.result {
            case .delivered?: rows[i].state = translated("Added"); delivered()
            case .duplicate?: rows[i].state = translated("Already there")
            case .pending?: rows[i].state = translated("Sent")
            default: return fail(i, r?.detail.isEmpty == false ? r!.detail : translated("Not taken"))
            }
            rows[i].done = true
            rows[i].transfer.finish()
        } catch {
            fail(i, SignInView.message(error))
        }
    }
}

/// A picked photo or video as a file of its own, with its original name and bytes.
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { PickedFile(url: try copy($0.file)) }
    }

    /// The received file lives only as long as the transfer; the copy has a folder of its own.
    static func copy(_ file: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: out)
        return out
    }
}
