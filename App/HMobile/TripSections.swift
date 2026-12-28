import HMSDK
import MapKit
import SwiftUI

/// The three parts of an open trip (refs #481, hmkit design/maui.md).
enum TripSection: String { case timeline, map, docs }

/// HMTrip under the same bars as HMFoto, HMeme and HMBI. The section is held here, so that it
/// outlives the list being read again.
struct TripHome: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let account: () -> AnyView
    let tools: () -> AnyView
    @State private var section = TripSection.timeline.rawValue

    var body: some View {
        EntityView(model: model, entity: entity, floating: FloatingHost(title: "HMTrip", sections: [
            .init(id: TripSection.timeline.rawValue, title: translated("Timeline"), symbol: "calendar.day.timeline.left"),
            .init(id: TripSection.map.rawValue, title: translated("Map"), symbol: "map"),
            .init(id: TripSection.docs.rawValue, title: translated("Documents"), symbol: "doc"),
        ], section: $section, account: account, tools: tools))
    }
}

/// Which bookings the view options leave in.
enum TripKind: String, CaseIterable {
    case all, journeys, stays, activities
    var title: LocalizedStringKey {
        switch self {
        case .all: "All bookings"
        case .journeys: "Journeys"
        case .stays: "Stays"
        case .activities: "Activities"
        }
    }
    func has(_ r: Item) -> Bool {
        switch self {
        case .all: true
        case .journeys: r["type"]?.string == "transport"
        case .stays: r["type"]?.string == "lodging"
        case .activities: !["transport", "lodging"].contains(r["type"]?.string ?? "")
        }
    }
}

enum TripFileOrder: String, CaseIterable {
    case day, newest, name
    var title: LocalizedStringKey {
        switch self {
        case .day: "By day"
        case .newest: "Newest first"
        case .name: "By name"
        }
    }
}

/// The trips as tabs, the next one first. With a single trip there is nothing to switch.
struct TripStrip: View {
    let trips: [Item]
    let current: String?
    let name: (Item) -> String
    let pick: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(trips) { t in
                        let on = t.id == current
                        Button { pick(t.id) } label: {
                            Text(name(t)).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                .foregroundStyle(on ? Theme.accentText : Theme.muted)
                                .padding(.horizontal, 16).frame(minHeight: 44)
                                .background(on ? Theme.raised : .clear)
                                .overlay(alignment: .bottom) { if on { Rectangle().fill(Theme.accentText).frame(height: 3) } }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(t.id)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("hm.trip.choice." + t.id)
                    }
                }
            }
            .onAppear { if let current { proxy.scrollTo(current) } }
            .onChange(of: current) { _, id in if let id { withAnimation { proxy.scrollTo(id) } } }
        }
        .frame(height: 44)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain).accessibilityLabel("Trips")
        .accessibilityIdentifier("hm.trip.strip")
    }
}

/// The trip's places in the order of the days, joined by a line. A place met twice is one pin.
struct TripMap: View {
    struct Stop: Identifiable, Hashable {
        let id: String, lat: Double, lon: Double, number: Int
        var items: [String]
        func hash(into h: inout Hasher) { h.combine(id) }
        static func == (a: Stop, b: Stop) -> Bool { a.id == b.id }
    }
    let records: [Item]
    let geo: String
    let title: (Item) -> String
    @Binding var position: MapCameraPosition
    let open: (Item) -> Void
    @State private var picked: Stop?
    @State private var choosing: Stop?

    static func stops(_ records: [Item], geo: String) -> [Stop] {
        var out: [Stop] = []
        for r in records {
            guard let g = Geo(r[geo]) else { continue }
            let key = String(format: "%.3f/%.3f", g.lat, g.lon)
            if let i = out.firstIndex(where: { $0.id == key }) { out[i].items.append(r.id) }
            else { out.append(Stop(id: key, lat: g.lat, lon: g.lon, number: out.count + 1, items: [r.id])) }
        }
        return out
    }

    /// Every stop with room around it, so that no pin or name stands at the edge.
    static func whole(_ stops: [Stop]) -> MapCameraPosition {
        guard let first = stops.first else { return .automatic }
        let lat = stops.reduce((first.lat, first.lat)) { (min($0.0, $1.lat), max($0.1, $1.lat)) }
        let lon = stops.reduce((first.lon, first.lon)) { (min($0.0, $1.lon), max($0.1, $1.lon)) }
        return .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (lat.0 + lat.1) / 2, longitude: (lon.0 + lon.1) / 2),
            span: MKCoordinateSpan(latitudeDelta: min(max((lat.1 - lat.0) * 1.4, 0.02), 170),
                                   longitudeDelta: min(max((lon.1 - lon.0) * 1.6, 0.02), 350))))
    }

    var body: some View {
        let stops = Self.stops(records, geo: geo)
        if stops.isEmpty {
            Text("No booking has a place on the map yet. A journey typed in by hand has only the names of its places.").foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // The map selects its pins itself: a Button in each would take the touch of a pinch.
            Map(position: $position, selection: $picked) {
                MapPolyline(coordinates: stops.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                    .stroke(TripCategory.travel, lineWidth: 3)
                ForEach(stops) { s in
                    let first = records.first { $0.id == s.items[0] }
                    Annotation(first.map(title) ?? "", coordinate: CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon), anchor: .center) {
                        Text("\(s.number)").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.bg)
                            .frame(width: 28, height: 28)
                            .background(first.map { TripCategory($0).tone } ?? TripCategory.travel, in: Circle())
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2)).padding(8).contentShape(Rectangle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(s.items.compactMap { id in records.first { $0.id == id }.map(title) }.joined(separator: ", "))
                            .accessibilityAddTraits(.isButton).accessibilityAction { tap(s) }
                            .accessibilityIdentifier("hm.trip.stop.\(s.number)")
                    }
                    .tag(s)
                }
            }
            .mapControlVisibility(.hidden)
            .onChange(of: stops.map(\.id), initial: true) { position = Self.whole(stops) }
            .onChange(of: picked) { _, s in if let s { picked = nil; tap(s) } }
            .confirmationDialog("Bookings here", isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }), presenting: choosing) { s in
                ForEach(records.filter { s.items.contains($0.id) }) { r in Button(title(r)) { open(r) } }
            }
            .accessibilityIdentifier("hm.trip.mapview")
        }
    }

    private func tap(_ s: Stop) {
        if s.items.count == 1, let r = records.first(where: { $0.id == s.items[0] }) { open(r) } else { choosing = s }
    }
}

/// What Search found in the open trip, in groups, while the person types.
struct TripSearchResults: View {
    let model: AppViewsModel
    let trip: String
    let query: String
    let open: (ItemRoute) -> Void
    @State private var results: [String: [Item]] = [:]
    @State private var error: String?
    @State private var loading = true
    @State private var attempt = 0
    private struct Key: Hashable { let query: String; let attempt: Int }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func kinds(_ model: AppViewsModel) -> [ViewEntity] {
        ["record", "document", "note"].compactMap { model.all.entity($0) }
            .filter { $0.list.searchable && $0.filters.contains { $0.id == "trip" } }
    }

    var body: some View {
        List {
            ForEach(Self.kinds(model), id: \.kind) { e in
                if let found = results[e.kind], !found.isEmpty {
                    Section(e.title.text(in: model.lang)) {
                        ForEach(found) { item in
                            let title = item.contentTitle(in: e)
                            Button {
                                // A keyboard that comes back with the page covers the field: nothing is told to make room.
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                open(ItemRoute(kind: e.kind, id: item.id, title: title, ids: []))
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title).foregroundStyle(.primary).lineLimit(3)
                                    if e.kind == "record", let day = item["day"]?.string {
                                        Text(ItineraryView.dayTitle(day)).font(.subheadline).foregroundStyle(Theme.muted)
                                    }
                                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            if loading { WorkProgress(translated("Searching")) }
            if !loading, error == nil, results.values.allSatisfy(\.isEmpty) { Text("No results").foregroundStyle(Theme.muted) }
            if let error { Text(error).foregroundStyle(Theme.danger); Button("Retry") { attempt += 1 } }
        }
        .scrollContentBackground(.hidden).background(Theme.bg).scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("hm.trip.results")
        .task(id: Key(query: term, attempt: attempt)) { await load() }
    }

    private func load() async {
        loading = true; error = nil
        do {
            try await Task.sleep(for: .milliseconds(300))
            var found: [String: [Item]] = [:]
            for e in Self.kinds(model) {
                found[e.kind] = try await TripContents.all(e, trip: trip, q: term, client: model.client)
            }
            results = found; loading = false
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            loading = false
            self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription
        }
    }
}
