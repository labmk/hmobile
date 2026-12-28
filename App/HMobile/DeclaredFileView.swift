import HMSDK
import ImageIO
import PassKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Open a declared attachment from its filename in the item detail.
struct DeclaredFileRow: View {
    let client: AppClient
    let file: FileResource
    @State private var storage = TemporaryOriginal()
    @State private var preview: URL?
    @State private var sharing = false
    @State private var error: String?
    @State private var attempt = 0
    @State private var loading = false

    var body: some View {
        Button(action: open) {
            HStack {
                Label(file.name, systemImage: "doc")
                if loading {
                    Spacer()
                    ProgressView().accessibilityLabel("Downloading original")
                }
            }
            .frame(minHeight: 44)
        }
        .disabled(loading)
        .quickLookPreview($preview)
        .sheet(isPresented: $sharing) {
            if let url = storage.url { OriginalFileShare(url: url) }
        }
        .alert("Couldn’t open file", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }),
               presenting: error) { _ in
            Button("Retry", action: open)
            Button("Cancel", role: .cancel) { }
        } message: { Text($0) }
        .task(id: attempt) {
            if loading { await load() }
        }
    }

    private func open() {
        guard !loading else { return }
        loading = true
        attempt += 1
    }

    private func load() async {
        defer { loading = false }
        do {
            let url = try await storage.download(file, using: client)
            if QLPreviewController.canPreview(url as NSURL) { preview = url }
            else { sharing = true }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription
        }
    }
}

/// Temporary authenticated originals. Durable carried copies belong to the sync store.
struct DeclaredFileView: View {
    let client: AppClient
    let file: FileResource
    @State private var local: URL?
    @State private var storage = TemporaryOriginal()
    @State private var preview: URL?
    @State private var sharing = false
    @State private var pass: PKPass?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        List {
            Section {
                Text(file.name).textSelection(.enabled)
                Text(format).font(.caption).foregroundStyle(.secondary)
                if let local {
                    if QLPreviewController.canPreview(local as NSURL) {
                        Button { preview = local } label: { Label("Preview", systemImage: "doc.text.magnifyingglass") }.frame(minHeight: 44)
                    }
                    Button { sharing = true } label: { Label("Share or save file", systemImage: "square.and.arrow.up") }.frame(minHeight: 44)
                    if file.mime == "application/vnd.apple.pkpass", PKAddPassesViewController.canAddPasses() {
                        Button("Add to Wallet") { addPass(local) }.frame(minHeight: 44)
                    }
                } else if error == nil { WorkProgress(translated("Downloading original")) }
                if let error {
                    Text(error).foregroundStyle(Theme.danger)
                    Button("Retry") { local = nil; storage.clear(); attempt += 1 }.frame(minHeight: 44)
                }
            }
        }
        .paperPageTitle(translated("File"))
        .quickLookPreview($preview)
        .sheet(isPresented: $sharing) { if let local { OriginalFileShare(url: local) } }
        .sheet(isPresented: Binding(get: { pass != nil }, set: { if !$0 { pass = nil } })) {
            if let pass { WalletPass(pass: pass) }
        }
        .task(id: attempt) { await load() }
    }
    private var format: String {
        switch file.mime {
        case "application/pdf": "PDF document"
        case "text/calendar": translated("Calendar")
        case "application/vnd.apple.pkpass": translated("Wallet pass")
        default: translated("Original file")
        }
    }
    private func load() async {
        guard local == nil else { return }
        error = nil
        do {
            local = try await storage.download(file, using: client)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription
        }
    }
    private func addPass(_ url: URL) {
        do { pass = try PKPass(data: Data(contentsOf: url)); error = nil }
        catch { self.error = translated("This file could not be opened as a Wallet pass.") }
    }
}

private struct WalletPass: UIViewControllerRepresentable {
    let pass: PKPass
    func makeUIViewController(context: Context) -> UIViewController {
        PKAddPassesViewController(pass: pass) ?? UIViewController()
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) { }
}

/// Keep the original alive while Quick Look, Wallet or the share sheet uses it.
final class TemporaryOriginal {
    var directory: URL?
    private(set) var url: URL?

    @MainActor
    func download(_ file: FileResource, using client: AppClient) async throws -> URL {
        let data = try await client.file(file)
        try Task.checkCancellation()
        clear()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hm-original-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(file.name)
        do { try data.write(to: url, options: [.atomic, .completeFileProtection]) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        self.directory = directory
        self.url = url
        return url
    }

    func clear() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        url = nil
    }
    deinit { if let directory { try? FileManager.default.removeItem(at: directory) } }
}

struct OriginalFileShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

/// The files of several picked photos, one folder each so that equal names both arrive, kept
/// while the share sheet reads them.
@MainActor final class SharedOriginals: Identifiable {
    private(set) var urls: [URL] = []
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hm-originals-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func add(_ id: String, of entity: ViewEntity, from client: AppClient) async throws {
        // The carried copy has the small picture only; the server's item names the file.
        let item: Item
        do throws(HMError) { item = try await client.liveItem(entity, id) }
        catch .transport { item = try await client.item(entity, id) }
        guard let rel = Self.original(entity, item) else { throw CocoaError(.fileNoSuchFile) }
        let data = try await client.data(rel)
        try Task.checkCancellation()
        let folder = directory.appendingPathComponent("\(urls.count)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Self.name(item.contentTitle(in: entity), data))
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        urls.append(url)
    }

    /// The video of a video, else the full picture. A Live Photo is its still: its motion alone
    /// is not what was picked.
    static func original(_ entity: ViewEntity, _ item: Item) -> String? {
        func value(_ f: ViewField) -> String? { item[f.key]?.string }
        if let clip = entity.fields.first(where: { $0.type == .video && $0.key != "motion" && value($0) != nil }) { return value(clip) }
        if let file = entity.fields.first(where: { $0.key == "file" && $0.type == .image }), let rel = value(file) { return rel }
        return Marks.picture(entity, item)?.rel
    }

    /// The item's name with the ending its bytes have, whatever the name said.
    static func name(_ title: String, _ data: Data) -> String {
        let image = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType)
            .flatMap { UTType($0 as String)?.preferredFilenameExtension }
        // A film names its kind at byte 8: QuickTime's is "qt  ".
        let film = data.count > 12 && data.dropFirst(8).prefix(4).elementsEqual("qt  ".utf8) ? "mov" : "mp4"
        let clean = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)).joined(separator: " ")
        let known = UTType(filenameExtension: (clean as NSString).pathExtension).map { $0.conforms(to: .image) || $0.conforms(to: .movie) } ?? false
        let base = String((known ? (clean as NSString).deletingPathExtension : clean).trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "."))).prefix(80))
        return (base.isEmpty ? "photo" : base) + "." + (image ?? film)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct OriginalFilesShare: UIViewControllerRepresentable {
    let urls: [URL]
    /// True when something took them, false when the person closed the sheet.
    let done: (Bool) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        sheet.completionWithItemsHandler = { kind, completed, _, _ in
            // An activity the person backed out of leaves the sheet open.
            if completed || kind == nil { done(completed) }
        }
        return sheet
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
