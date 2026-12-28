import HMSDK
import SwiftUI

/// One app's data on this phone: its offline copy and what is cached of it (hmobile#467). Opened
/// from the app's own menu and from Storage on this phone.
struct OfflineModeView: View {
    let entry: AppEntry
    let library: CarriedLibrary
    let lang: String

    @Environment(Session.self) private var session
    @State private var reader: CarriedReader?
    @State private var storage: [OfflineStorageClass] = []
    @State private var preferences: [String: OfflineStorageClass.Preference] = [:]
    @State private var copy = 0
    @State private var cached = 0
    @State private var unsent = 0
    @State private var working = false
    @State private var ask: Ask?
    @State private var error: String?

    private enum Ask { case clear, again, remove }
    private struct Reading: Equatable { let revision: Int; let syncing, working, removed: Bool }

    private var name: String { entry.name ?? entry.app }
    private var removed: Bool { library.isRemoved(entry) }
    private var carries: Bool { removed || reader != nil }
    private var base: URL { session.client.app(entry).base }

    var body: some View {
        List {
            if carries {
                Section {
                    if removed {
                        LabeledContent(translated("Offline copy"), value: translated("Off")).accessibilityIdentifier("hm.offline.off")
                    } else if let date = library.statuses[entry.app]?.completedAt {
                        LabeledContent("Last synced", value: date.formatted(.dateTime.day().month().year().hour().minute().locale(EuropeanFormat.locale())))
                    }
                    if let reader {
                        NavigationLink(value: NativePage {
                            CarriedChangesView(reader: reader, library: library, client: session.client.app(entry).carrying(reader))
                        }) { LabeledContent(translated("Offline changes"), value: unsent == 0 ? translated("None") : String(unsent)) }
                            .accessibilityIdentifier("hm.offline.changes")
                    }
                    if removed {
                        Button("Keep an offline copy") { run { try await library.keepCopy(entry) } }
                            .accessibilityIdentifier("hm.offline.keep")
                    } else {
                        Button("Sync now") { library.syncNow() }
                            .disabled(library.networkAvailable == false || library.syncing)
                            .accessibilityIdentifier("hm.offline.sync")
                    }
                }
            }
            Section("Kept on this phone") {
                if carries && !removed {
                    LabeledContent("Offline copy", value: copyValue).accessibilityIdentifier("hm.offline.copy")
                }
                LabeledContent("Cached pictures and lists", value: StorageSize.text(cached)).accessibilityIdentifier("hm.offline.cached")
                Button("Clear cached data") { ask = .clear }
                    .disabled(cached == 0).accessibilityIdentifier("hm.offline.clear")
                if carries && !removed {
                    Button("Download offline copy again") { ask = .again }
                        .disabled(library.networkAvailable == false).accessibilityIdentifier("hm.offline.again")
                    Button("Remove offline copy", role: .destructive) { ask = .remove }
                        .accessibilityIdentifier("hm.offline.remove")
                }
            }
            if !removed, let reader {
                ForEach(storage) { item in
                    Section(item.label.text(in: lang)) {
                        NavigationLink(value: NativePage {
                            OfflineFilesView(storage: item, reader: reader, library: library, lang: lang)
                        }) {
                            LabeledContent("Files", value: preferences[item.id]?.mode == .cache ? translated("When opened") : translated("For offline use"))
                        }
                        .accessibilityIdentifier("hm.offline.files." + item.id)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(Theme.danger).accessibilityIdentifier("hm.offline.error") }
        }
        .disabled(working)
        .overlay { if working { ProgressView() } }
        .paperPageTitle(carries ? name + " offline" : name)
        .task(id: Reading(revision: library.appRevisions[entry.app], syncing: library.isSyncing(entry), working: working, removed: removed)) { await load() }
        .alert(title, isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), presenting: ask) { ask in
            switch ask {
            case .clear: Button("Clear cached data") { run { await WarmCache.current?.clear(base) } }
            case .again:
                sendFirst(ask)
                Button("Download again") { run { try await library.removeCopy(entry, again: true) } }
            case .remove:
                sendFirst(ask)
                Button("Remove offline copy", role: .destructive) { run { try await library.removeCopy(entry) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(message($0)) }
    }

    private var copyValue: String {
        library.statuses[entry.app]?.completedAt == nil && library.isSyncing(entry) ? translated("Downloading") : StorageSize.text(copy)
    }

    private var title: String {
        switch ask {
        case .clear: translated("Clear \(name)'s cached data?")
        case .again: translated("Download \(name)'s offline copy again?")
        case .remove: translated("Remove \(name)'s offline copy?")
        case nil: ""
        }
    }

    private func message(_ ask: Ask) -> String {
        switch ask {
        case .clear: translated("\(StorageSize.text(cached)) leaves this phone. It is downloaded again when needed.")
        case .again: translated("\(StorageSize.text(copy)) leaves this phone and is downloaded from the start. Nothing on the server changes.") + UnsentChanges.stay(unsent)
        case .remove: translated("\(StorageSize.text(copy)) leaves this phone. \(name) then works only with a connection. Nothing on the server changes.") + UnsentChanges.stay(unsent)
        }
    }

    @ViewBuilder private func sendFirst(_ next: Ask) -> some View {
        if unsent > 0, library.networkAvailable != false {
            Button("Send changes first") {
                run {
                    unsent = await library.send(entry)
                    if unsent == 0 { ask = next } else { error = UnsentChanges.waiting(unsent) }
                }
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true; error = nil
        Task {
            do { try await work() } catch { self.error = error.localizedDescription }
            working = false
        }
    }

    private func load() async {
        reader = try? await library.held(entry)
        if let reader {
            storage = (try? await reader.store.current()?.declaration.offline) ?? []
            preferences = (try? await reader.store.offlinePreferences()) ?? [:]
        }
        unsent = await library.unsent(entry)
        copy = await library.copySizes()[entry.app] ?? 0
        cached = await WarmCache.sizes()[CacheName.scope(base.absoluteString)] ?? 0
    }
}

enum StorageSize {
    static func text(_ bytes: Int) -> String {
        bytes == 0 ? "0 MB" : Int64(bytes).formatted(.byteCount(style: .file, allowedUnits: [.kb, .mb, .gb], spellsOutZero: false).locale(AppLanguage.locale))
    }
}

enum UnsentChanges {
    static func count(_ n: Int) -> String { translated("\(n) changes") }
    /// For the confirmation; empty when nothing waits.
    static func stay(_ n: Int) -> String {
        n == 0 ? "" : "\n\n" + translated("\(n) changes are not sent yet. They stay on this phone.")
    }
    static func waiting(_ n: Int) -> String { translated("\(n) changes could not be sent. See Offline changes.") }
}

/// How one group of files is kept: with the copy or when opened, and its limits.
private struct OfflineFilesView: View {
    let storage: OfflineStorageClass
    let reader: CarriedReader
    let library: CarriedLibrary
    let lang: String
    @State private var preference: OfflineStorageClass.Preference?
    @State private var error: String?

    var body: some View {
        List {
            if let preference {
                OfflineStorageRow(storage: storage, preference: preference, lang: lang) { value in
                    try await reader.store.setOfflinePreference(value, for: storage.id)
                    self.preference = value
                    library.requestSync(force: true)
                }
            }
            if let error { Text(error).foregroundStyle(Theme.danger) }
        }
        .paperPageTitle(storage.label.text(in: lang))
        .task {
            do { preference = try await reader.store.offlinePreferences()[storage.id] }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct OfflineStorageRow: View {
    let storage: OfflineStorageClass
    let preference: OfflineStorageClass.Preference
    let lang: String
    let save: (OfflineStorageClass.Preference) async throws -> Void

    @State private var mode: OfflineStorageClass.Mode = .carry
    @State private var days = ""
    @State private var size = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        Section {
            Picker("How to keep files", selection: $mode) {
                Text("Download for offline use").tag(OfflineStorageClass.Mode.carry)
                Text("Cache when opened").tag(OfflineStorageClass.Mode.cache)
            }
            LabeledContent("Age limit in days") {
                TextField("All ages", text: $days)
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    .accessibilityLabel("Age limit in days")
            }
            LabeledContent("Size limit in MB") {
                TextField("No limit", text: $size)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityLabel("Size limit in MB")
            }
            if let error { Text(error).foregroundStyle(Theme.danger) }
            Button("Save") { Task { await apply() } }
                .disabled(saving || parsed == preference)
                .accessibilityIdentifier("hm.offline.save." + storage.id)
        } header: {
            Text(storage.label.text(in: lang))
        } footer: {
            Text("Leave a limit blank to remove it. Enter 0 MB to keep no files in this group.")
        }
        .onAppear {
            mode = preference.mode
            days = preference.days.map(String.init) ?? ""
            size = preference.bytes.map { (Decimal($0) / 1_000_000).formatted(.number.grouping(.never)) } ?? ""
        }
    }

    private var parsed: OfflineStorageClass.Preference? {
        let age = days.isEmpty ? nil : Int(days)
        let bytes = Decimal(string: size, locale: .current).map { $0 * 1_000_000 }
        guard days.isEmpty || age.map({ $0 > 0 }) == true,
              size.isEmpty || bytes.map({ $0 >= 0 && $0 <= Decimal(Int.max) }) == true else { return nil }
        return .init(mode: mode, days: age, bytes: bytes.map { NSDecimalNumber(decimal: $0).intValue })
    }

    private func apply() async {
        guard let parsed else { error = translated("Enter at least 1 day and a size of 0 MB or more."); return }
        saving = true
        defer { saving = false }
        do { try await save(parsed); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
