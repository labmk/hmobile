import HMSDK
import SwiftUI
import WebKit

/// What every app keeps on this phone, and dropping it for all at once (hmobile#467). One app's
/// own choices are its Offline mode screen, opened from its row.
struct StorageView: View {
    static let route = "hm:storage"
    @Environment(Session.self) private var session
    @State private var rows: [Row] = []
    @State private var web = 0
    @State private var other = 0
    @State private var loaded = false
    @State private var working = false
    @State private var ask: Ask?
    @State private var error: String?

    private enum Ask { case clear, remove }
    private struct Row: Identifiable {
        let entry: AppEntry
        let copy, cached, unsent: Int
        let removed: Bool
        var id: String { entry.app }
        var bytes: Int { copy + cached }
        var note: String? {
            let parts = [removed ? translated("Online only") : nil, unsent > 0 ? translated("\(unsent) changes not sent") : nil].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
    }
    private struct Reading: Equatable { let account: String?; let syncing, working: Bool }

    private var library: CarriedLibrary? { session.carried }
    private var copies: Int { rows.reduce(0) { $0 + $1.copy } }
    private var cached: Int { rows.reduce(0) { $0 + $1.cached } + web + other }
    private var unsent: Int { rows.reduce(0) { $0 + $1.unsent } }

    var body: some View {
        List {
            Section { LabeledContent("Total", value: size(copies + cached)).accessibilityIdentifier("hm.storage.total") }
            Section("Apps") {
                if let library {
                    ForEach(rows) { row in
                        NavigationLink(value: NativePage {
                            OfflineModeView(entry: row.entry, library: library, lang: HouseholdLanguage.offline(session.client.origin))
                        }) {
                            LabeledContent {
                                Text(size(row.bytes))
                            } label: {
                                Text(row.entry.name ?? row.entry.app)
                                if let note = row.note { Text(note) }
                            }
                        }
                        .accessibilityIdentifier("hm.storage.app." + row.entry.app)
                    }
                }
                if other > 0 { LabeledContent("Other cached files", value: size(other)) }
                LabeledContent("Web pages", value: size(web)).accessibilityIdentifier("hm.storage.web")
            }
            Section("All apps") {
                Button { ask = .clear } label: { LabeledContent { Text(size(cached)) } label: { Text("Clear cached data").foregroundStyle(Theme.accentText) } }
                    .disabled(cached == 0).accessibilityIdentifier("hm.storage.clear")
                Button { ask = .remove } label: { LabeledContent { Text(size(copies)) } label: { Text("Remove all offline copies").foregroundStyle(Theme.danger) } }
                    .disabled(copies == 0).accessibilityIdentifier("hm.storage.remove")
            }
            if let error { Text(error).foregroundStyle(Theme.danger).accessibilityIdentifier("hm.storage.error") }
        }
        .disabled(working)
        .overlay { if working || !loaded { ProgressView() } }
        .paperPageTitle(translated("Storage on this phone"))
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .task(id: Reading(account: library?.account, syncing: library?.syncing == true, working: working)) { await load() }
        .alert(ask == .clear ? "Clear cached data?" : "Remove all offline copies?",
               isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), presenting: ask) { ask in
            switch ask {
            case .clear: Button("Clear cached data") { run(clear) }
            case .remove:
                if unsent > 0, library?.networkAvailable != false { Button("Send changes first") { run(send) } }
                Button("Remove all offline copies", role: .destructive) { run(remove) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            switch ask {
            case .clear: Text(translated("\(size(cached)) leaves this phone. It is downloaded again when needed. You stay signed in and offline copies stay."))
            case .remove: Text(translated("\(size(copies)) leaves this phone. The apps then work only with a connection. Nothing on the server changes.") + UnsentChanges.stay(unsent))
            }
        }
    }

    private func size(_ bytes: Int) -> String { StorageSize.text(bytes) }

    private func clear() async throws {
        await WarmCache.current?.clear()
        await WebFiles.clear()
    }

    private func send() async throws {
        guard let library else { return }
        var left = 0
        for row in rows where row.unsent > 0 { left += await library.send(row.entry) }
        await load()
        if left == 0 { ask = .remove } else { error = UnsentChanges.waiting(left) }
    }

    /// One copy that cannot be removed does not keep the others.
    private func remove() async throws {
        guard let library else { return }
        var failed: [String] = []
        for row in rows where row.copy > 0 {
            do { try await library.removeCopy(row.entry) }
            catch { failed.append((row.entry.name ?? row.entry.app) + ": " + error.localizedDescription) }
        }
        if !failed.isEmpty { error = failed.joined(separator: "\n") }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true; error = nil
        Task {
            do { try await work() } catch { self.error = error.localizedDescription }
            working = false
        }
    }

    private func load() async {
        guard let library else { return }
        let copies = await library.copySizes()
        var caches = await WarmCache.sizes()
        var found: [Row] = []
        for entry in library.home?.apps ?? [] {
            let scope = CacheName.scope(session.client.app(entry).base.absoluteString)
            let row = Row(entry: entry, copy: copies[entry.app] ?? 0, cached: caches.removeValue(forKey: scope) ?? 0,
                          unsent: await library.unsent(entry), removed: library.isRemoved(entry))
            if row.bytes > 0 || row.unsent > 0 || row.removed { found.append(row) }
        }
        let files = await WebFiles.size()
        guard !Task.isCancelled else { return }
        rows = found.sorted { $0.bytes > $1.bytes }
        other = caches.values.reduce(0, +)
        web = files
        loaded = true
    }
}

/// Files WebKit keeps of the web pages. It records them by server, and every app is on one server,
/// so they cannot be split by app. Cookies and what a page itself stored stay: the person stays signed in.
enum WebFiles {
    private static let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]

    static func size() async -> Int {
        await Task.detached(priority: .utility) {
            CarriedRemoval.size(URL.cachesDirectory.appendingPathComponent("WebKit", isDirectory: true))
        }.value
    }

    @MainActor static func clear() async {
        await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
    }
}
