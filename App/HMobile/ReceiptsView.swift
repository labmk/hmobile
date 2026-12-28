import HMSDK
import SwiftUI

/// The person's receipts, native (hmobile#14: native now, the web view only
/// for what has no API yet). HMC's Activity page over `GET /_hmc/api/receipts`, newest
/// first, a page at a time; Undo is the same `POST .../undo` the page's button sends.
struct ReceiptsView: View {
    static let route = "hm:receipts"
    let home: Home?
    @Environment(Session.self) private var session
    @Environment(Uploads.self) private var uploads
    @Environment(\.pushNativePage) private var push
    @State private var rows: [Receipt] = []
    @State private var next: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var draft = Filters()
    @State private var filters = Filters()
    @State private var photoStates = PhotoReceiptStates()
    @FocusState private var editingQuery: Bool

    private static let page = 50
    private let methods = [("upload", translated("Upload")), ("auto", translated("Automatic copy")), ("ui", translated("In the app")),
                           ("bot", translated("Bot")), ("mail", translated("Email")), ("ingest", translated("Ingest"))]

    private struct Filters: Equatable {
        var app = ""
        var via = ""
        var result = ""
        var query = ""
    }

    private var contract: ContractVersion? { home?.contract.flatMap(ContractVersion.init) }
    private var supportsSearch: Bool {
        contract?.major == 2 || (contract?.major == 1 && (contract?.minor ?? 0) >= 69)
    }

    var body: some View {
        List {
            Section {
                Button {
                    let url = session.origin.appendingPathComponent("_hmc/routing/activity")
                    push(NativePage { MountedWebPage(title: translated("Routing Activity"), url: url) })
                } label: {
                    Label("Routing Activity", systemImage: "calendar")
                }
            }
            filterControls
            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("Retry") { Task { await load(fresh: true) } }
                }
            }
            ForEach(rows) { r in
                NavigationLink {
                    if let uri = Self.liveURI(r), !photoStates.binned.contains(uri) {
                        ResolvedItemView(target: SearchTarget(uri: uri, label: Self.title(r)), receipt: r)
                    } else {
                        ReceiptDetails(receipt: r,
                                       itemProblem: photoLabel(r) == translated("In HMFoto bin") ? translated("This photo can be restored from the HMFoto bin.") : nil,
                                       displayStatus: photoLabel(r))
                    }
                } label: {
                    row(r)
                }
                .accessibilityIdentifier("hm.receipts.row.\(r.id)")
                .swipeActions {
                    if let uri = r.uri, photoStates.binned.contains(uri) {
                        Button("Restore") { Task { await restorePhoto(uri) } }.tint(Theme.accent)
                    } else if r.result == .delivered {
                        Button("Undo", role: .destructive) { Task { await undo(r) } }
                    }
                }
            }
            if loading { HStack { Spacer(); WorkProgress(); Spacer() } }
            if !loading && next != nil && error == nil {
                Button("Older receipts") { Task { await load() } }
            }
            if !loading && rows.isEmpty && next == nil && error == nil {
                if filters == Filters() {
                    ContentUnavailableView("No receipts", systemImage: "tray",
                                           description: Text("What you send to HMC shows here."))
                } else {
                    ContentUnavailableView("No matching receipts", systemImage: "magnifyingglass")
                }
            }
        }
        .paperPageTitle(translated("Receipts"))
        .refreshable { await load(fresh: true) }
        .task { if rows.isEmpty { await load(fresh: true) } }
    }

    private var filterControls: some View {
        Section {
            Picker("App", selection: $draft.app) {
                Text("All apps").tag("")
                ForEach(home?.apps ?? [], id: \.app) { entry in
                    Text(entry.name ?? entry.app).tag(entry.app)
                }
            }
            Picker("How", selection: $draft.via) {
                Text("All methods").tag("")
                ForEach(methods, id: \.0) { method in Text(method.1).tag(method.0) }
            }
            if supportsSearch {
                Picker("Status", selection: $draft.result) {
                    Text("All statuses").tag("")
                    Text("Not delivered").tag("failed,refused")
                    Text("Failed").tag("failed")
                    Text("Refused").tag("refused")
                    Text("Pending").tag("pending")
                    Text("Delivered").tag("delivered")
                    Text("Freed from this iPhone").tag("freed")
                    Text("In the HMFoto bin").tag("binned")
                    Text("Already there").tag("duplicate")
                    Text("Undone").tag("undone")
                }
                TextField("File name or label", text: $draft.query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($editingQuery)
                    .submitLabel(.search)
                    .onSubmit { apply(draft) }
            }
            HStack {
                Button("Apply filters") { apply(draft) }
                    .disabled(draft == filters || draft.query.unicodeScalars.count > 200)
                Spacer()
                Button("Clear filters") { apply(Filters()) }
                    .disabled(draft == Filters() && filters == Filters())
            }
            .buttonStyle(.borderless)
        } header: {
            Text("Filters")
        } footer: {
            if supportsSearch {
                if draft.query.unicodeScalars.count > 200 {
                    Text("Use 200 characters or fewer.")
                } else {
                    Text("Search by part of a name, or use * for any text and ? for one character, as in *.HEIC.")
                }
            }
        }
        .disabled(loading)
    }

    private func apply(_ value: Filters) {
        guard !loading, value.query.unicodeScalars.count <= 200 else { return }
        editingQuery = false
        draft = value
        guard filters != value else { return }
        filters = value
        next = nil
        rows = []
        Task { await load(fresh: true) }
    }

    private func row(_ r: Receipt) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.title(r)).font(.body).lineLimit(1)
                Spacer()
                Text(photoLabel(r) ?? Self.word(r.result)).font(.caption).foregroundStyle(Self.colour(r.result))
            }
            HStack(spacing: 6) {
                Text(r.app)
                if let hint = r.hint { Text("· \(hint)") }
                if r.isAutomaticCopy { Text("· copy") }
                Spacer()
                Text(Date(timeIntervalSince1970: TimeInterval(r.at)), style: .relative)
            }
            .font(.caption).foregroundStyle(.secondary)
            if !r.detail.isEmpty, !r.result.isFinal || r.result == .refused || r.result == .failed {
                Text(r.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private func photoLabel(_ receipt: Receipt) -> String? {
        guard receipt.app == "hmfoto", receipt.result == .delivered, let uri = receipt.uri else { return nil }
        if photoStates.binned.contains(uri) { return translated("In HMFoto bin") }
        if photoStates.freed.contains(uri) { return translated("Freed from iPhone") }
        return nil
    }

    /// Keep a single set of filters for the entire server cursor walk.
    private func load(fresh: Bool = false) async {
        guard !loading, fresh || next != nil else { return }
        loading = true
        defer { loading = false }
        do {
            if fresh, supportsSearch {
                if let current = try? await uploads.photoReceiptStates(refreshBin: home?.supportsSyncBoard == true) {
                    photoStates = current
                } else if let carried = try? await uploads.photoReceiptStates(refreshBin: false) {
                    photoStates = carried
                }
            }
            let matching: Set<String>?
            switch filters.result {
            case "freed": matching = photoStates.freed
            case "binned": matching = photoStates.binned
            default: matching = nil
            }
            if let matching, matching.isEmpty || (!filters.app.isEmpty && filters.app != "hmfoto") {
                rows = []; next = nil; error = nil
                return
            }
            let app = matching == nil ? filters.app : "hmfoto"
            let result = matching == nil ? filters.result : "delivered"
            var before = fresh ? nil : next
            var fetched: [Receipt] = []
            for _ in 0..<20 {
                let page = try await session.client.receiptPage(
                    app: app.isEmpty ? nil : app, via: filters.via.isEmpty ? nil : filters.via,
                    before: before, limit: Self.page, result: result.isEmpty ? nil : result,
                    query: filters.query.isEmpty ? nil : filters.query)
                guard !Task.isCancelled else { return }
                if let before, let first = page.receipts.first, first.id >= before {
                    next = nil
                    return
                }
                if let matching {
                    fetched.append(contentsOf: page.receipts.filter {
                        $0.result == .delivered && ($0.uri.map(matching.contains) ?? false)
                    })
                } else {
                    fetched = page.receipts
                }
                // Older HMCs did not advertise a cursor.
                let cursor = (contract?.major == 2 || (contract?.major == 1 && (contract?.minor ?? 0) >= 11))
                    ? page.next : page.next ?? (page.receipts.count == Self.page ? page.receipts.last?.id : nil)
                if let previous = before, let cursor, cursor >= previous {
                    throw HMError.transport(translated("Receipt pages did not advance"))
                }
                before = cursor
                if matching == nil || !fetched.isEmpty || before == nil { break }
            }
            rows = fresh ? fetched : rows + fetched
            next = before
            error = nil
        } catch let failure as HMError {
            guard !Task.isCancelled else { return }
            if case .unauthenticated = failure { session.expired(); return }
            self.error = SignInView.message(failure)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func restorePhoto(_ uri: String) async {
        do {
            try await uploads.restorePhotoReceipt(uri)
            await load(fresh: true)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func undo(_ r: Receipt) async {
        do {
            try await session.client.undo(receipt: r.id)
            await uploads.queue?.compatibleReceiptUndone(r.id)
            await session.client.activity.noteSuccessfulWrite()
            await load(fresh: true)
        } catch {
            if case .unauthenticated = error { session.expired(); return }
            self.error = SignInView.message(error)
        }
    }

    static func title(_ receipt: Receipt) -> String {
        if let label = receipt.label, !label.isEmpty { return label }
        return receipt.filename.isEmpty ? receipt.app : receipt.filename
    }

    private static func liveURI(_ receipt: Receipt) -> String? {
        switch receipt.result {
        case .delivered, .duplicate, .other("added"):
            return receipt.uri.flatMap { $0.hasPrefix("hm://") ? $0 : nil }
        default:
            return nil
        }
    }

    static func word(_ r: Receipt.Result) -> String {
        switch r {
        case .pending: return translated("Pending")
        case .delivered: return translated("Delivered")
        case .duplicate: return translated("Already there")
        case .refused: return translated("Refused")
        case .failed: return translated("Failed")
        case .undone: return translated("Undone")
        case .other("added"): return translated("Added")
        case .other("removed"): return translated("Removed")
        case .other(let s): return s
        }
    }

    static func colour(_ r: Receipt.Result) -> Color {
        switch r {
        case .delivered: return Theme.accentText
        case .refused, .failed: return .red
        default: return .secondary
        }
    }
}

struct ReceiptDetails: View {
    let receipt: Receipt
    var itemProblem: String? = nil
    var displayStatus: String? = nil

    var body: some View {
        List {
            Section {
                LabeledContent("Status", value: displayStatus ?? ReceiptsView.word(receipt.result))
                LabeledContent("Destination", value: receipt.app)
                if !receipt.filename.isEmpty { LabeledContent("File", value: receipt.filename) }
                if let hint = receipt.hint, !hint.isEmpty { LabeledContent("Filing label", value: hint) }
                if let original = receipt.recovers { LabeledContent("Recovers receipt", value: String(original)) }
                LabeledContent("Date", value: EuropeanFormat.string(Date(timeIntervalSince1970: TimeInterval(receipt.at)), .dateTime))
            } header: {
                Text(ReceiptsView.title(receipt))
            }
            if !receipt.detail.isEmpty {
                Section("Delivery details") { Text(receipt.detail) }
            }
            Section { Text(itemProblem ?? unavailableReason).foregroundStyle(.secondary) }
        }
        .paperPageTitle(translated("Receipt"))
    }

    private var unavailableReason: String {
        switch receipt.result {
        case .pending: return translated("Delivery is still pending.")
        case .refused, .failed: return translated("This delivery has no destination item to open.")
        case .undone, .other("removed"): return translated("This receipt no longer points to a live item.")
        default: return translated("The destination did not supply an item link.")
        }
    }
}
