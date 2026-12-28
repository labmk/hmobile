import HMSDK
import SwiftUI

/// A trip's own files, notes and first photos, read through the declared entities and their trip
/// filter, never private routes. Shared by the Timeline's end and Documents, so they are read once.
@Observable @MainActor final class TripContents {
    private(set) var documents: [Item] = []
    private(set) var notes: [Item] = []
    private(set) var photos: [Item] = []
    private(set) var loaded: String?
    var error: String?

    static func filtered(_ kind: String, _ model: AppViewsModel) -> ViewEntity? {
        model.all.entity(kind).flatMap { e in e.filters.contains { $0.id == "trip" } ? e : nil }
    }

    static func all(_ e: ViewEntity, trip: String, q: String? = nil, client: AppClient) async throws -> [Item] {
        var out: [Item] = [], cursor: String?, seen: Set<String> = []
        repeat {
            let page = try await client.items(e, after: cursor, q: q, filters: ["trip": trip])
            try Task.checkCancellation()
            out += page.items.filter { item in !out.contains { $0.id == item.id } }
            cursor = page.next
            if let cursor, !seen.insert(cursor).inserted { throw HMError.decoding("Repeated cursor") }
        } while cursor != nil
        return out
    }

    func load(_ trip: String, model: AppViewsModel) async {
        if loaded != trip { documents = []; notes = []; photos = []; loaded = nil }
        error = nil
        do {
            let client = model.client
            if let e = Self.filtered("document", model) { documents = try await Self.all(e, trip: trip, client: client) }
            if let e = Self.filtered("note", model) { notes = try await Self.all(e, trip: trip, client: client) }
            if let e = Self.filtered("photo", model) {
                let page = try await client.items(e, filters: ["trip": trip], limit: 6)
                try Task.checkCancellation()
                photos = Array(page.items.prefix(6))
            }
            loaded = trip
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription
        }
    }
}

/// One thing that opens, as a row.
struct TripRow: View {
    let title: String
    var detail: String?
    var end: String?
    let symbol: String
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 18)).frame(width: 24).foregroundStyle(Theme.muted).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 0)
                if let end { Text(end).foregroundStyle(Theme.muted) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 0.5) }
        }
        .buttonStyle(.plain).accessibilityIdentifier(id)
    }
}

/// Rows in one frame, a line between them.
struct TripRows<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border))
    }
}

struct TripHeading: View {
    let text: String
    var body: some View {
        Text(text).font(.headline).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 22).padding(.bottom, 8)
    }
}

/// The Documents section: passes, the kit and the calendar file, every file by the day of its
/// booking, the files nothing was read from, and the trip's notes.
struct TripDocuments: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let entity: ViewEntity
    let itinerary: Itinerary
    let contents: TripContents
    let order: TripFileOrder
    let edit: (ViewAction, Item?) -> Void
    let add: (() -> Void)?
    let open: (ItemRoute) -> Void
    let retry: () -> Void

    private var trip: Item { itinerary.trip }
    private struct Filed { let file: Item; let record: Item }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            kept
            let split = filed
            if order == .day {
                ForEach(Array(groups(split.filed).enumerated()), id: \.offset) { _, g in
                    TripHeading(text: ItineraryView.dayTitle(g.day))
                    TripRows { ForEach(g.files, id: \.file.id) { row($0.file, record: $0.record) } }
                }
            } else if !split.filed.isEmpty {
                TripHeading(text: translated("Files"))
                TripRows { ForEach(sorted(split.filed), id: \.file.id) { row($0.file, record: $0.record) } }
            }
            if !split.loose.isEmpty {
                TripHeading(text: translated("Not read yet"))
                TripRows { ForEach(split.loose) { row($0, record: nil) } }
            }
            if contents.loaded == trip.id, contents.documents.isEmpty, TripContents.filtered("document", model) != nil {
                VStack(spacing: 10) {
                    Text("No files yet").font(.headline)
                    Text("Add a ticket or a confirmation. The days build themselves.").foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    if let add { Button("Add a document", action: add).buttonStyle(AccentButtonStyle()) }
                }.frame(maxWidth: .infinity).padding(.vertical, 40)
            }
            notes
            if let error = contents.error {
                Text(error).foregroundStyle(Theme.danger).padding(.top, 16)
                Button("Retry", action: retry).buttonStyle(.bordered)
            }
        }
    }

    // MARK: what comes with the trip

    private var kept: some View {
        TripRows {
            if let (pass, ids) = TripPass.deck(trip: trip, entity: entity, views: model.all, app: model.app), !ids.isEmpty {
                TripRow(title: translated("Boarding passes"), end: "\(ids.count)", symbol: "wallet.pass", id: "hm.trip.passes") {
                    let deck = model.boardingPasses(pass, trip: trip.id, ids: ids)
                    push(NativePage { TripPassCarousel(model: model, deck: deck).appTheme(model.all.theme) })
                }
            } else {
                file("passes", translated("Wallet passes"), nil, "wallet.pass")
            }
            file("kit", translated("PDF kit"), translated("The whole trip in one file"), "doc.richtext")
            if entity.fields.contains(where: { $0.key == "map" && $0.type == .image }), let path = trip["map"]?.string {
                TripRow(title: translated("Trip map"), detail: translated("A picture, for without a network"), symbol: "map", id: "hm.trip.map") {
                    push(NativePage { DeclaredMapImage(client: model.client, path: path, title: translated("Trip map")).appTheme(model.all.theme) })
                }
            }
            file("calendar", translated("Calendar file"), translated("For another calendar"), "calendar")
        }
    }

    @ViewBuilder private func file(_ key: String, _ name: String, _ detail: String?, _ symbol: String) -> some View {
        let found = entity.fields.contains { $0.key == key && $0.type == .file } ? FileResource.values(trip[key]) : []
        if !found.isEmpty {
            TripRow(title: name, detail: detail, symbol: symbol, id: "hm.trip." + key) {
                push(NativePage {
                    if found.count == 1 { DeclaredFileView(client: model.client, file: found[0]).appTheme(model.all.theme) }
                    else { TripFileList(model: model, title: name, files: found).appTheme(model.all.theme) }
                })
            }
        }
    }

    // MARK: files

    private var filed: (filed: [Filed], loose: [Item]) {
        guard let e = model.all.entity("document") else { return ([], []) }
        var owner: [String: Item] = [:]
        for r in itinerary.records {
            for id in FamilyTree.ids(r["documents"], app: model.app, kind: e.kind) where owner[id] == nil { owner[id] = r }
        }
        let place = Dictionary(uniqueKeysWithValues: itinerary.records.enumerated().map { ($1.id, $0) })
        let files = model.current(e.kind, contents.documents)
        let filed = files.compactMap { f in owner[f.id].map { Filed(file: f, record: $0) } }
            .enumerated().sorted { (place[$0.element.record.id] ?? 0, $0.offset) < (place[$1.element.record.id] ?? 0, $1.offset) }.map(\.element)
        return (filed, files.filter { owner[$0.id] == nil })
    }

    private func groups(_ all: [Filed]) -> [(day: String?, files: [Filed])] {
        var out: [(day: String?, files: [Filed])] = []
        for f in all {
            let day = f.record["day"]?.string
            if let i = out.firstIndex(where: { $0.day == day }) { out[i].files.append(f) } else { out.append((day, [f])) }
        }
        return out
    }

    private func sorted(_ all: [Filed]) -> [Filed] {
        order == .name ? all.sorted { name($0.file).localizedStandardCompare(name($1.file)) == .orderedAscending }
            : all.sorted { ($0.file["added"]?.string ?? "") > ($1.file["added"]?.string ?? "") }
    }

    private func name(_ f: Item) -> String { model.all.entity("document").map { f.contentTitle(in: $0) } ?? f.id }

    private func row(_ f: Item, record: Item?) -> some View {
        let name = name(f), low = name.lowercased()
        return TripRow(title: name, detail: record.map(TripBookingCard.headline),
                       symbol: low.hasSuffix(".pkpass") ? "wallet.pass" : low.hasSuffix(".pdf") ? "doc.richtext" : "doc", id: "hm.trip.file." + f.id) {
            open(ItemRoute(kind: "document", id: f.id, title: name))
        }
    }

    // MARK: notes

    @ViewBuilder private var notes: some View {
        if let note = TripContents.filtered("note", model) {
            let all = model.current(note.kind, contents.notes)
            TripHeading(text: note.title.text(in: model.lang))
            if !all.isEmpty {
                TripRows {
                    ForEach(all) { item in
                        TripRow(title: item["body"]?.string ?? item.contentTitle(in: note), symbol: "note.text", id: "hm.trip.note." + item.id) {
                            open(ItemRoute(kind: note.kind, id: item.id, title: translated("Note"), ids: []))
                        }
                    }
                }.padding(.bottom, 8)
            }
        }
        if let add = entity.itemActions(for: trip).first(where: { $0.id == "note" }) {
            Button(add.label.text(in: model.lang)) { edit(add, trip) }.buttonStyle(.bordered).controlSize(.large)
                .accessibilityIdentifier("hm.trip.note.add")
        }
    }
}

/// The first photos, after the last day.
struct TripPhotos: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let trip: String
    let contents: TripContents
    let open: (ItemRoute) -> Void
    var body: some View {
        if let photo = TripContents.filtered("photo", model) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    push(NativePage { EntityView(model: model, entity: photo, fixed: ["trip": trip], heading: translated("Trip photos"), preferredLayout: .gallery).appTheme(model.all.theme) })
                } label: {
                    HStack { Text("Photos").font(.headline); Spacer(); Image(systemName: "chevron.right").foregroundStyle(Theme.faint) }
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("hm.trip.photos")
                if !contents.photos.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(model.current(photo.kind, contents.photos)) { item in
                                Button {
                                    open(ItemRoute(kind: photo.kind, id: item.id, title: item.contentTitle(in: photo), ids: contents.photos.map(\.id)))
                                } label: {
                                    AuthImage(client: model.client, rel: photo.field(.thumb).flatMap { item[$0.key]?.string })
                                        .frame(width: 88, height: 88).clipShape(RoundedRectangle(cornerRadius: 8))
                                }.accessibilityLabel(item.contentTitle(in: photo))
                            }
                        }
                    }
                }
            }.padding(.top, 16)
        }
    }
}
