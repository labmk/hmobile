import HMSDK
import SwiftUI

/// The web's subject-matter vectors, not a second icon vocabulary. Source and token mapping:
/// docs/architecture.md. Unknown modes use the same transfer fallback as HMTrip.
struct TripCategory {
    let kind: String
    let icon: String

    init(_ item: Item) {
        kind = item["type"]?.string ?? "wish"
        if kind == "transport" {
            let mode = item["mode"]?.string?.lowercased() ?? ""
            let modes = ["flight", "train", "bus", "car", "ferry", "taxi", "tram", "metro", "walk", "bike", "shuttle"]
            icon = modes.contains(mode) ? mode : "transfer"
        } else {
            icon = ["lodging", "activity", "wish", "docref"].contains(kind) ? kind : "docref"
        }
    }

    static let travel = Theme.pair(0x1a5fb4, 0x7fb0f0)

    var tone: Color {
        switch kind {
        case "transport": Self.travel
        case "lodging": Theme.pair(0xa6570f, 0xe0a76a)
        case "activity": Theme.pair(0x6b3fa0, 0xc0a0ee)
        case "docref": Theme.pair(0x337a5b, 0x7fceaa)
        default: Theme.pair(0x5a6270, 0x9aa3b0)
        }
    }
}

struct TripBookingCard: View {
    let model: AppViewsModel
    let record: Item
    let recordKind: String
    let recordIDs: [String]
    let documentKind: String?
    @Binding var expanded: Bool
    /// Opens this journey's pass; nil where it has none.
    var boardingPass: (() -> Void)?
    let open: (ItemRoute) -> Void

    private var category: TripCategory { TripCategory(record) }
    private var title: String { record["title"]?.string ?? record.id }

    /// Where a journey goes, what a stay or a visit is called. The number is the card's own row.
    static func headline(_ r: Item) -> String {
        if r["type"]?.string == "transport", let from = r["from"]?.string, let to = r["to"]?.string, !from.isEmpty, !to.isEmpty {
            return from + " → " + to
        }
        return r["title"]?.string ?? r.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 8) {
                        Image("Trip-" + category.icon).resizable().scaledToFit()
                            .frame(width: 18, height: 18).foregroundStyle(category.tone)
                            .accessibilityHidden(true)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) { clock; length }
                                .fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 4) { clock; length }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.faint)
                            .accessibilityHidden(true)
                    }
                    Text(Self.headline(record)).font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Show or hide booking details")
            .accessibilityIdentifier("hm.trip.disclosure." + record.id)
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    if let confirmation = record["confirmation"]?.string, !confirmation.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.all.entity(recordKind)?.fields.first { $0.key == "confirmation" }?.title(in: model.lang) ?? translated("Reference"))
                                .font(.caption).foregroundStyle(Theme.muted)
                            Text(confirmation).font(.body.monospaced().weight(.semibold)).textSelection(.enabled)
                        }
                    }
                    if let entity = model.all.entity(recordKind) {
                        ForEach(entity.fields.filter { expandedField($0) }, id: \.key) { field in
                            if let value = record[field.key], value != .null {
                                FieldRow(model: model, field: field, value: value)
                            }
                        }
                    }
                    if let documentKind, let entity = model.all.entity(documentKind) {
                        TripBookingDocuments(model: model, entity: entity,
                            ids: FamilyTree.ids(record["documents"], app: model.app, kind: documentKind), open: open)
                    }
                    if let boardingPass {
                        Button(action: boardingPass) { Label("Boarding pass", systemImage: "wallet.pass").frame(maxWidth: .infinity, minHeight: 32) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("hm.trip.boarding." + record.id)
                    }
                    HStack {
                        Button("Details") {
                            open(ItemRoute(kind: recordKind, id: record.id, title: title, ids: recordIDs))
                        }
                        .font(.subheadline).frame(minHeight: 44)
                        .accessibilityIdentifier("hm.trip.open." + record.id)
                        Spacer(minLength: 8)
                        // The household's short handle: the bot answers to it.
                        if let ref = record["ref"]?.string, !ref.isEmpty {
                            Text(ref).font(.caption.monospaced().weight(.semibold)).foregroundStyle(category.tone)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
        .background(Theme.raised)
        .overlay(alignment: .leading) { Rectangle().fill(category.tone).frame(width: 4).accessibilityHidden(true) }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
    }

    private func expandedField(_ field: ViewField) -> Bool {
        // The declared detail-only rows retain their order and labels. The card header and
        // framed documents already present the core fields; geo has the trip map tool.
        let presented: Set<String> = ["title", "clock", "day", "type", "mode", "duration", "nights", "from", "to", "place", "confirmation", "starts", "ends", "trip", "documents", "ref", "route", "where"]
        return field.role == nil && !presented.contains(field.key)
    }

    @ViewBuilder private var clock: some View {
        if let text = record["clock"]?.string, !text.isEmpty {
            Text(text).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.primary)
        }
    }

    @ViewBuilder private var length: some View {
        if let text = ItineraryView.length(record) {
            Text("(" + text + ")").font(.subheadline).foregroundStyle(Theme.muted)
        }
    }
}

/// Read only when the card is open. Sequential reads keep a family booking's attachments from
/// fanning out without limit. Missing documents have their own retry, not a silent empty fold.
private struct TripBookingDocuments: View {
    @Environment(Session.self) private var session
    let model: AppViewsModel
    let entity: ViewEntity
    let ids: [String]
    let open: (ItemRoute) -> Void
    @State private var documents: [String: Item] = [:]
    @State private var attempt = 0
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 6) {
            ForEach(ids, id: \.self) { id in
                Group {
                    if let item = documents[id] {
                        let title = entity.field(.title).flatMap { item[$0.key]?.string } ?? id
                        Button { open(ItemRoute(kind: entity.kind, id: id, title: title)) } label: {
                            HStack(spacing: 8) {
                                Image("Trip-" + (title.lowercased().hasSuffix(".pdf") ? "pdf" : "docref"))
                                    .resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
                                Text(title).font(.subheadline).multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image("Trip-chev").resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
                            }
                            .foregroundStyle(Theme.muted).padding(10).frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("hm.trip.document." + id)
                    } else if loaded {
                        Button("Document unavailable. Retry") { loaded = false; attempt += 1 }
                            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(10)
                            .accessibilityIdentifier("hm.trip.retry." + id)
                    } else {
                        WorkProgress(translated("Loading document…")).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(10)
                    }
                }
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
            }
        }
        .task(id: attempt) {
            guard !loaded, !ids.isEmpty else { return }
            let client = model.client
            let missing = ids.filter { documents[$0] == nil }
            do {
                var found: [String: Item] = [:]
                for id in missing {
                    guard !Task.isCancelled else { return }
                    do {
                        found[id] = try await client.item(entity, id)
                    } catch {
                        if case HMError.unauthenticated = error { throw error }
                    }
                }
                guard !Task.isCancelled else { return }
                documents.merge(found) { _, new in new }
                loaded = true
            } catch {
                guard !Task.isCancelled else { return }
                loaded = true
                if case HMError.unauthenticated = error { session.expired() }
            }
        }
    }
}
