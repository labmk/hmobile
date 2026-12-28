import HMSDK
import MapKit
import SwiftUI

/// `custom:hmtrip.itinerary` (hmobile#82; docs/architecture.md): hmtrip's web opens on the
/// trip on the go, so this does too. See docs/architecture.md.
/// A trip opened from a reference or a search hit: the same itinerary, on that trip alone.
/// The declared fields and every booking form as one icon each is not a page to use.
struct TripPage: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let entity: ViewEntity
    let id: String
    let title: String
    @State private var trip: Item?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let trip {
                ItineraryView(model: model, entity: entity, trips: [trip], host: nil, open: { route in
                    push(NativePage { ItemPager(model: model, route: route) })
                }, fixed: true)
            } else if let error {
                VStack(spacing: 12) {
                    Text(error).foregroundStyle(Theme.danger)
                    Button("Retry") { attempt += 1 }.buttonStyle(.bordered)
                }.padding()
            } else {
                WorkProgress()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .paperPageTitle(trip?.contentTitle(in: entity) ?? title)
        .appTheme(model.all.theme)
        .task(id: attempt) {
            guard trip == nil else { return }
            error = nil
            do throws(HMError) { trip = try await model.client.item(entity, id) }
            catch .unauthenticated { model.expired() }
            catch { if !Task.isCancelled { self.error = SignInView.message(error) } }
        }
    }
}

/// An open trip in three sections (refs #481, hmkit design/maui.md): the days with their bookings and
/// warnings, the map, and the files. `host` draws the bars; without one (`TripPage`) the days and
/// the files stand on one page.
struct ItineraryView: View {
    @Environment(\.pushNativePage) private var push
    @Environment(Session.self) private var session
    let model: AppViewsModel
    let entity: ViewEntity
    /// The trips as listed (hmtrip answers them all at once).
    let trips: [Item]
    /// The list was read. Before that, or after a failed read, nobody knows there are none.
    var known = true
    let host: FloatingHost?
    let open: (ItemRoute) -> Void
    var reload: () -> Void = {}
    /// One trip on its own page: no other trip to pick, and the remembered pick is left alone.
    var fixed = false
    /// The booking to unfold and scroll to once its trip is drawn (a widget's leg).
    @State private var wanted: String?
    @State private var form: TripActionSelection?
    @State private var working = false
    @State private var created: [Item] = []
    @State private var chosen: String?
    @State private var itinerary: Itinerary?
    @State private var error: String?
    @State private var expanded: Set<String> = []
    @State private var attempt = 0
    @State private var loadedTrip: String?
    @State private var contents = TripContents()
    @State private var importing = false
    @State private var delivered = false
    @State private var query = ""
    @State private var kind = TripKind.all
    @State private var day: String?
    @State private var order = TripFileOrder.day
    @State private var showIgnored = false
    @State private var camera: MapCameraPosition = .automatic
    /// A section opened once stays built, so it keeps its place.
    @State private var visited: Set<TripSection> = [.timeline]
    @State private var bars: [TripSection: FloatingState] = [.timeline: FloatingState(), .map: FloatingState(), .docs: FloatingState()]
    /// The day headers above the edge under the bars; the last of them is the day on top.
    @State private var passed: Set<String> = []
    @State private var todayShown = true
    @State private var openedAt: String?
    @State private var jumpToday = 0
    @State private var edge: CGFloat = 0

    private var key: String { "itinerary.\(model.app).\(entity.kind)" }

    private var trip: Item? {
        if let c = chosen, let t = available.first(where: { $0.id == c }) { return t }
        return Itinerary.current(available, today: Self.today())
    }

    private var available: [Item] {
        let current = model.current(entity.kind, trips)
        return current + created.filter { fresh in !current.contains { $0.id == fresh.id } }
    }

    private var section: TripSection { host.flatMap { TripSection(rawValue: $0.section.wrappedValue) } ?? .timeline }
    private var ordered: [Item] { Itinerary.order(available, today: Self.today()) }
    /// A single trip has nothing to switch to, unless an archived one is open beside it.
    private var tabs: Bool { ordered.count > 1 || !ordered.isEmpty && !ordered.contains { $0.id == trip?.id } }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private func state(_ s: TripSection) -> FloatingState { bars[s]! }

    var body: some View {
        Group {
            if let host { sections(host) } else { alone }
        }
        .background(Theme.bg)
        .onAppear { if !fixed, chosen == nil { chosen = remembered() } }
        .task(id: trips.isEmpty ? nil : model.tripFocus) { await focus() }
        .task(id: model.carriedRevision) { await resolveCreatedTrips() }
        .task(id: "\(trip?.id ?? "")/\(attempt)/\(model.carriedRevision)") { await load() }
        .onChange(of: model.changed) { _, _ in attempt += 1 }
        .onChange(of: model.removed) { _, _ in attempt += 1 }
        .sheet(item: $form) { selection in
            TripActionForm(model: model, selection: selection) { fresh in
                if let fresh {
                    model.changed[AppViewsModel.key(entity.kind, fresh.id)] = fresh
                    if selection.item == nil { created.append(fresh); pick(fresh.id) }
                }
                form = nil; attempt += 1; reload()
            }.appTheme(model.all.theme)
        }
        .sheet(isPresented: $importing, onDismiss: { if delivered { delivered = false; attempt += 1; reload() } }) {
            if let ingest = model.ingest {
                AppUploadView(app: model.app, title: translated("Trip"), ingest: ingest, delivered: { delivered = true },
                              into: trip.map { "hm://\(model.app)/\(entity.kind)/\($0.id)" }, requiredHint: "booking")
                    .appTheme(model.all.theme)
            }
        }
    }

    // MARK: the three sections

    private func sections(_ host: FloatingHost) -> some View {
        ZStack {
            ForEach([TripSection.timeline, .map, .docs], id: \.self) { s in
                if visited.contains(s) || s == section {
                    let on = s == section && !(searching && trip != nil)
                    part(s).opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on)
                }
            }
            if searching, let trip { TripSearchResults(model: model, trip: trip.id, query: query, open: open) }
        }
        .modifier(FloatingBars(host: host, state: state(section), subtitle: subtitle, overPictures: section == .map, ruled: section != .map,
                               query: trip == nil || TripSearchResults.kinds(model).isEmpty ? nil : $query, noun: translated("this trip"),
                               strip: tabs ? AnyView(TripStrip(trips: ordered, current: trip?.id, name: name) { pick($0) }) : nil,
                               act: section == .timeline && underway && !todayShown && !searching ? AnyView(todayButton) : nil,
                               corner: AnyView(corner(host)), hasOptions: true, filtered: narrowed) { options })
        .onChange(of: section) { _, s in visited.insert(s) }
        .animation(.snappy(duration: 0.2), value: todayShown)
    }

    @ViewBuilder private func part(_ s: TripSection) -> some View {
        switch s {
        case .timeline: timeline
        case .docs:
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    problem
                    if let itinerary { files(itinerary) } else { missing }
                }.frame(maxWidth: 832).padding(16).frame(maxWidth: .infinity)
            }
            .modifier(TuckOnScroll(state: state(.docs))).accessibilityIdentifier("hm.trip.docs")
            .refreshable { attempt += 1; reload() }
        case .map:
            if let itinerary, let picture = offlineMap {
                DeclaredMapImage(client: model.client, path: picture, title: translated("Trip map")).id(itinerary.trip.id)
            } else if let itinerary {
                TripMap(records: mapped(itinerary), geo: geoKey, title: TripBookingCard.headline,
                        position: $camera, open: details)
                    .ignoresSafeArea(edges: .bottom)
            } else { ScrollView { problem; missing }.frame(maxWidth: .infinity) }
        }
    }

    private func files(_ itinerary: Itinerary) -> some View {
        TripDocuments(model: model, entity: entity, itinerary: itinerary, contents: contents, order: order, edit: edit,
                      add: adder, open: open) { attempt += 1 }
    }

    /// A trip on a page of its own: the days, then its files.
    private var alone: some View {
        timeline
            .toolbar {
                PaperHeaderItem(placement: .topBarTrailing) {
                    Menu { toolItems(AnyView(EmptyView())) } label: {
                        Image(systemName: "wrench.and.screwdriver").frame(minWidth: PaperHeader.target, minHeight: PaperHeader.target)
                    }.accessibilityLabel("Trip tools").accessibilityIdentifier("hm.trip.tools")
                }
            }
    }

    private var subtitle: String {
        guard let trip else { return known ? translated("No trips yet") : "" }
        if section == .timeline, !searching, let top = itinerary?.days(today: Self.today()).last(where: { passed.contains($0.id) }) {
            return Self.dayTitle(top.day)
        }
        let line = Self.dates(trip)
        if trip["archived"]?.bool == true { return name(trip) + ", " + translated("archived") }
        return tabs ? line : name(trip) + ", " + line
    }

    @ViewBuilder private func corner(_ host: FloatingHost) -> some View {
        switch section {
        case .timeline:
            Menu { toolItems(host.tools()) } label: { FloatingIcon(label: "Trip tools", symbol: "wrench.and.screwdriver", size: 50) }.tint(.primary)
                .accessibilityIdentifier("hm.trip.tools")
        case .map:
            if offlineMap == nil { Button { withAnimation { camera = TripMap.whole(itinerary.map { TripMap.stops(mapped($0), geo: geoKey) } ?? []) } } label: { FloatingIcon(label: "Whole trip", symbol: "arrow.up.left.and.arrow.down.right", size: 50) }
                .accessibilityIdentifier("hm.trip.fit") }
        case .docs:
            if let adder { Button(action: adder) { FloatingIcon(label: "Add a document", symbol: "plus", size: 50) }.accessibilityIdentifier("hm.trip.docs.add") }
        }
    }

    private func toolItems(_ more: AnyView) -> some View {
        TripToolItems(model: model, entity: entity, trip: itinerary?.trip ?? trip,
                      start: fixed ? nil : entity.entityActions.first { $0.id == "start" },
                      add: adder, edit: edit, archive: archive, busy: working, more: more)
    }

    /// The trip's declared upload, else the app's upload point into this trip.
    private var adder: (() -> Void)? {
        if let trip = itinerary?.trip ?? trip, let own = entity.itemActions(for: trip).first(where: { a in
            a.id == "documents" && a.method == "POST" && a.form.contains { $0.type == .other("file") }
        }) { return { edit(own, trip) } }
        guard let ingest = model.ingest, ingest.hints?.contains("booking") == true, trip == nil || ingest.into?.contains(entity.kind) == true else { return nil }
        return { importing = true }
    }

    private var narrowed: Bool { section == .docs ? order != .day : kind != .all || section == .map && day != nil || section == .timeline && showIgnored }

    @ViewBuilder private var options: some View {
        if section == .docs {
            Picker("Order", selection: $order) { ForEach(TripFileOrder.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
        } else {
            Picker("Show", selection: $kind) { ForEach(TripKind.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
        }
        if section == .map, let itinerary {
            Picker("Day", selection: $day) {
                Text("All days").tag(String?.none)
                ForEach(itinerary.days.compactMap(\.day), id: \.self) { Text(Self.dayTitle($0)).tag(String?.some($0)) }
            }.pickerStyle(.menu)
        }
        if section == .timeline, itinerary?.gaps.contains(where: { $0["ignored"]?.bool == true }) == true {
            Toggle("Ignored warnings", isOn: $showIgnored).accessibilityIdentifier("hm.trip.ignored")
        }
        let away = available.filter { $0["archived"]?.bool == true }
        if !away.isEmpty {
            Menu("Archived trips") {
                ForEach(away) { t in Button(name(t)) { pick(t.id, keep: false) }.accessibilityIdentifier("hm.trip.choice." + t.id) }
            }
        }
    }

    private var underway: Bool { itinerary?.isUnderway(Self.today()) == true && kind == .all }

    private var todayButton: some View {
        Button { jumpToday += 1 } label: { FloatingText(text: translated("Today")) }.accessibilityIdentifier("hm.trip.today")
    }

    private func shown(_ itinerary: Itinerary) -> [Item] { itinerary.records.filter(kind.has) }

    /// Without a network the map itself is blank; the trip's own picture of it is on the phone.
    private var offlineMap: String? {
        guard session.carried?.networkAvailable == false, entity.fields.contains(where: { $0.key == "map" && $0.type == .image }) else { return nil }
        return itinerary?.trip["map"]?.string
    }

    private var geoKey: String { model.all.entity(recordKind)?.field(.geo)?.key ?? "where" }
    private func mapped(_ itinerary: Itinerary) -> [Item] {
        shown(itinerary).filter { day == nil || $0["day"]?.string?.prefix(10) == day?.prefix(10) }
    }

    private func details(_ r: Item) {
        open(ItemRoute(kind: recordKind, id: r.id, title: r["title"]?.string ?? r.id, ids: itinerary?.records.map(\.id) ?? []))
    }

    // MARK: the days

    private var unanswered: [Item] { itinerary?.gaps.filter { $0["ignored"]?.bool != true } ?? [] }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if host == nil, let trip { heading(trip) }
                    if working { WorkProgress(translated("Updating trip")).padding() }
                    problem
                    if let itinerary {
                        let drawn = Itinerary(trip: itinerary.trip, records: shown(itinerary),
                                              gaps: kind == .all ? itinerary.gaps.filter { showIgnored || $0["ignored"]?.bool != true } : [])
                        let days = drawn.days(today: kind == .all ? Self.today() : nil)
                        if kind == .all { check(days, proxy) }
                        if days.isEmpty { nothing(itinerary) }
                        ForEach(days) { dayView($0) }
                        if !itinerary.records.isEmpty || !contents.photos.isEmpty {
                            TripPhotos(model: model, trip: itinerary.trip.id, contents: contents, open: open)
                        }
                        if host == nil { TripHeading(text: translated("Documents")); files(itinerary) }
                    } else { missing }
                }
                .frame(maxWidth: 832).padding(16).frame(maxWidth: .infinity)
            }
            .modifier(TuckOnScroll(state: host == nil ? nil : state(.timeline)))
            .background { Color.clear.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { edge = $0 } }
            .accessibilityIdentifier("hm.trip.timeline")
            .refreshable { attempt += 1; reload() }
            .task(id: "\(wanted ?? "")/\(itinerary?.trip.id ?? "")") { await unfold(proxy) }
            .task(id: itinerary?.trip.id) { await openAtToday(proxy) }
            .onChange(of: jumpToday) { withAnimation { proxy.scrollTo(Self.today(), anchor: .top) } }
        }
    }

    @ViewBuilder private var problem: some View {
        if let error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).foregroundStyle(Theme.danger)
                Button("Retry") { attempt += 1 }.buttonStyle(.bordered)
            }.padding(.bottom, 16)
        }
    }

    /// No trip to draw: none there, or not read yet. The list's own overlay tells of its failure.
    @ViewBuilder private var missing: some View {
        if trip != nil { waiting } else if known, !trips.isEmpty || host != nil { nothing(nil) } else if known { waiting }
    }

    @ViewBuilder private var waiting: some View {
        if error == nil { WorkProgress().frame(maxWidth: .infinity).padding() }
    }

    @ViewBuilder private func nothing(_ itinerary: Itinerary?) -> some View {
        if itinerary?.records.isEmpty == false {
            Text("None on this trip.").foregroundStyle(Theme.muted)
        } else {
            VStack(spacing: 10) {
                Text(itinerary == nil ? "No trips yet" : "Nothing booked yet").font(.title3.weight(.semibold))
                Text("Add a ticket or a confirmation. The days build themselves.").foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                if let adder { Button("Add a document", action: adder).buttonStyle(AccentButtonStyle()) }
                if itinerary == nil, let start = entity.entityActions.first(where: { $0.id == "start" }) {
                    Button(start.label.text(in: model.lang)) { edit(start, nil) }.buttonStyle(.bordered).controlSize(.large)
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 80)
        }
    }

    /// How much still wants an answer, and the way to the first of it.
    @ViewBuilder private func check(_ days: [Itinerary.Day], _ proxy: ScrollViewProxy) -> some View {
        let left = unanswered.count
        if left > 0, let at = days.first(where: { $0.entries.contains { if case .gap(let g) = $0 { g["ignored"]?.bool != true } else { false } } }),
           let gap = at.entries.first(where: { if case .gap(let g) = $0 { g["ignored"]?.bool != true } else { false } }) {
            Button {
                // The day first: a warning in a day not drawn yet has no place to scroll to.
                proxy.scrollTo(at.id, anchor: .top)
                Task { try? await Task.sleep(for: .milliseconds(150)); withAnimation { proxy.scrollTo(gap.id, anchor: .center) } }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    let count = Text("\(left) to check").fontWeight(.semibold), day = Text(Self.dayTitle(at.day)).foregroundStyle(Theme.muted)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { count; Spacer(minLength: 0); day }.fixedSize(horizontal: false, vertical: true).lineLimit(1)
                        VStack(alignment: .leading, spacing: 2) { count; day }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                }
                .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 44)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.bottom, 14).accessibilityIdentifier("hm.trip.attention")
        }
    }

    private func dayView(_ d: Itinerary.Day) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            dayHeader(d)
            VStack(spacing: 8) {
                if d.entries.isEmpty {
                    Text("Nothing planned").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }
                ForEach(d.entries) { e in
                    switch e {
                    case .record(let r): recordCard(r)
                    case .gap(let g): gapRow(g).id(e.id)
                    }
                }
            }
            .padding(.leading, 24)
            .background(alignment: .leading) {
                Rectangle().fill(Theme.border).frame(width: 2).padding(.vertical, 8).offset(x: 5)
            }
        }
        .padding(.top, 8).padding(.bottom, 16).id(d.id)
    }

    private func dayHeader(_ d: Itinerary.Day) -> some View {
        let today = d.day == Self.today()
        let route = d.entries.compactMap { $0.item["route"]?.string }.first { !$0.isEmpty }
        let name = Text(Self.dayTitle(d.day)).font(.headline).accessibilityIdentifier("hm.trip.day." + d.id)
        let title = HStack(spacing: 7) { if today { TodayBadge() }; name }
        let way = Text(route ?? "").font(.subheadline).foregroundStyle(Theme.muted).accessibilityIdentifier("hm.trip.route." + d.id)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) { title.fixedSize(); Spacer(minLength: 12); way.lineLimit(1).fixedSize() }
            VStack(alignment: .leading, spacing: 4) { title.fixedSize(); if route != nil { way } }
            VStack(alignment: .leading, spacing: 4) { if today { TodayBadge() }; name; if route != nil { way } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isHeader)
        .onGeometryChange(for: CGFloat.self) { ($0.frame(in: .global).minY / 4).rounded() * 4 } action: { y in
            // On top once its header reaches the bars. At the page's start it stands lower than that.
            let above = y < edge + 16
            if above != passed.contains(d.id) { if above { passed.insert(d.id) } else { passed.remove(d.id) } }
            if today { let there = y > edge - 60 && y < edge + 560; if there != todayShown { todayShown = there } }
        }
        .onDisappear { if today { todayShown = false } }
    }

    private struct TodayBadge: View {
        @Environment(\.appAccent) private var accent
        @Environment(\.onAccent) private var onAccent
        var body: some View {
            Text("Today").font(.subheadline.weight(.bold)).foregroundStyle(onAccent)
                .padding(.horizontal, 9).padding(.vertical, 2).background(accent, in: Capsule())
        }
    }

    private func heading(_ t: Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name(t)).font(.title2.weight(.semibold))
            Text(t["archived"]?.bool == true ? Self.dates(t) + ", " + translated("archived") : Self.dates(t))
                .font(.subheadline).foregroundStyle(Theme.muted)
        }.padding(.bottom, 16)
    }

    /// A calendar day at the phone's midnight; bookings and trips name days without a zone.
    static func date(_ day: String?) -> Date? {
        guard let day else { return nil }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(day.prefix(10)))
    }

    /// `12 – 18 June`, as the web's header says it.
    static func dates(_ t: Item) -> String {
        guard let start = date(t["start"]?.string) else { return translated("No dates yet") }
        let end = date(t["end"]?.string) ?? start
        let cal = EuropeanFormat.calendar()
        // As in the days: the year only where it is not this one.
        let year = cal.isDate(end, equalTo: Date(), toGranularity: .year) ? "" : " " + String(cal.component(.year, from: end))
        if cal.isDate(start, inSameDayAs: end) { return EuropeanFormat.string(start, .dayLongMonth) + year }
        if !cal.isDate(start, equalTo: end, toGranularity: .year) { return EuropeanFormat.string(start, .dayMonthYear) + " – " + EuropeanFormat.string(end, .dayMonthYear) }
        if cal.isDate(start, equalTo: end, toGranularity: .month) { return EuropeanFormat.string(start, .day) + " – " + EuropeanFormat.string(end, .dayLongMonth) + year }
        return EuropeanFormat.string(start, .dayMonth) + " – " + EuropeanFormat.string(end, .dayMonth) + year
    }

    /// A trip under way opens at today, once: later the place is the person's.
    private func openAtToday(_ proxy: ScrollViewProxy) async {
        guard let itinerary, openedAt != itinerary.trip.id else { return }
        openedAt = itinerary.trip.id
        let today = Self.today()
        guard wanted == nil, model.tripFocus == nil, itinerary.isUnderway(today), itinerary.days(today: today).first?.day != today else { return }
        try? await Task.sleep(for: .milliseconds(50))
        proxy.scrollTo(today, anchor: .top)
        // The move was the app's, not a finger's: the bars are there to begin with.
        try? await Task.sleep(for: .milliseconds(200))
        state(.timeline).settle()
    }

    /// The trip left open last time, unless it is over and another one is under way or ahead.
    private func remembered() -> String? {
        guard let id = UserDefaults.standard.string(forKey: key), let t = available.first(where: { $0.id == id }) else {
            return UserDefaults.standard.string(forKey: key)
        }
        let today = Self.today()
        guard let end = t["end"]?.string ?? t["start"]?.string, end.prefix(10) < today, let next = Itinerary.current(available, today: today),
              let until = next["end"]?.string ?? next["start"]?.string, until.prefix(10) >= today else { return id }
        return nil
    }

    private func edit(_ action: ViewAction, _ item: Item?) { form = TripActionSelection(action: action, item: item) }

    private func archive(_ action: ViewAction, _ on: Bool) {
        guard !working, let trip else { return }
        working = true; error = nil
        Task {
            defer { working = false }
            do {
                if let fresh = try await model.client.perform(action, trip.id, ["archived": .bool(on)]) {
                    model.changed[AppViewsModel.key(entity.kind, fresh.id)] = fresh
                }
                attempt += 1; reload()
            } catch { self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription }
        }
    }

    private func recordCard(_ record: Item) -> some View {
        TripBookingCard(model: model, record: record, recordKind: recordKind,
                        recordIDs: itinerary?.records.map(\.id) ?? [],
                        documentKind: model.all.entity(recordKind)?.fields.first { $0.key == "documents" }?.of,
                        expanded: Binding(get: { expanded.contains(record.id) }, set: { on in
                            if on { expanded.insert(record.id) } else { expanded.remove(record.id) }
                        }), boardingPass: boardingPass(record), open: open)
        .id("\(itinerary?.trip.id ?? "")/\(record.id)")
        .overlay(alignment: .topLeading) { dot(TripCategory(record).tone) }
    }

    private func dot(_ tone: Color) -> some View {
        Circle().fill(tone).frame(width: 10, height: 10).overlay(Circle().stroke(Theme.bg, lineWidth: 3))
            .offset(x: -23, y: 17).accessibilityHidden(true)
    }

    /// A pass is named by the file it is, and the booking names its files.
    private func boardingPass(_ record: Item) -> (() -> Void)? {
        guard let trip = itinerary?.trip, record["type"]?.string == "transport",
              let (pass, ids) = TripPass.deck(trip: trip, entity: entity, views: model.all, app: model.app),
              let id = FamilyTree.ids(record["documents"], app: model.app, kind: "document").first(where: ids.contains) else { return nil }
        return {
            let deck = model.boardingPasses(pass, trip: trip.id, ids: ids)
            push(NativePage { TripPassCarousel(model: model, deck: deck, start: id).appTheme(model.all.theme) })
        }
    }

    /// One warning in the day it is about, with its answers. What it says is told from the bookings
    /// where they are known; the app's own words stand for the rest.
    private func gapRow(_ g: Item) -> some View {
        let ignored = g["ignored"]?.bool == true
        let tint = Self.tint(g["severity"]?.string)
        let between = FamilyTree.ids(g["records"], app: model.app, kind: recordKind).compactMap { id in itinerary?.records.first { $0.id == id } }
        let connect = g["code"]?.string == "location_discontinuity" && between.count == 2
        let from = between.first.map { $0["to"]?.string ?? $0["place"]?.string ?? TripBookingCard.headline($0) } ?? ""
        let to = between.last.map { $0["from"]?.string ?? $0["place"]?.string ?? TripBookingCard.headline($0) } ?? ""
        let answers = gapEntity?.itemActions(for: g).filter { $0.id != "ignore" && !$0.form.isEmpty } ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(connect ? translated("How do you get to \(to)?") : Self.nights(g) ?? ViewFormat.worded(g["message"]?.string ?? "")).fontWeight(.semibold)
                    if connect { Text(from + " → " + to).font(.subheadline).foregroundStyle(Theme.muted) }
                    else if let r = g["remedy"]?.string, !r.isEmpty { Text(r).font(.subheadline).foregroundStyle(Theme.muted) }
                }
            }
            HStack(spacing: 8) {
                if let answer = answers.first, !ignored {
                    gapButton(answer.label.text(in: model.lang)) { edit(answer, g) }.accessibilityIdentifier("hm.trip.answer." + g.id)
                } else if let r = between.last, !ignored {
                    gapButton(translated("Details")) { details(r) }.accessibilityIdentifier("hm.trip.answer." + g.id)
                }
                if let a = ignoreAction {
                    gapButton(ignored ? translated("Unignore") : translated("Ignore")) { Task { await ignore(g, a, !ignored) } }
                        .accessibilityIdentifier("hm.trip.ignore." + g.id)
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
        .opacity(ignored ? 0.6 : 1)
        .overlay(alignment: .topLeading) { dot(tint) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("hm.trip.gap." + g.id)
    }

    /// Nights without a place to sleep, dated as the days beside it are.
    private static func nights(_ g: Item) -> String? {
        guard g["code"]?.string == "unaccounted_nights", let from = g["starts"]?.string.flatMap(ItemDate.init),
              let to = g["ends"]?.string.flatMap(ItemDate.init) else { return nil }
        return from == to ? translated("No accommodation for the night of \(ViewFormat.long(from))")
            : translated("No accommodation for the nights from \(ViewFormat.long(from)) to \(ViewFormat.long(to))")
    }

    private func gapButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(.semibold).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 44)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: data

    private var recordKind: String {
        entity.fields.first { $0.key == "itinerary" }?.of ?? "record"
    }

    private var gapEntity: ViewEntity? {
        entity.fields.first(where: { $0.key == "gaps" })?.of.flatMap { model.all.entity($0) }
    }

    private var ignoreAction: ViewAction? { gapEntity?.actions.first { $0.id == "ignore" } }

    private func name(_ t: Item) -> String {
        entity.field(.title).flatMap { t[$0.key]?.string } ?? t.id
    }

    private func pick(_ id: String?, keep: Bool = true) {
        let previous = trip?.id
        chosen = id
        if keep, !fixed { UserDefaults.standard.set(id, forKey: key) }
        // The tabs include the selected trip. Picking it must not clear data without changing
        // the task identity, which would otherwise leave an endless spinner.
        if trip?.id != previous {
            itinerary = nil
            expanded.removeAll()
            error = nil; day = nil; passed = []; openedAt = nil; camera = .automatic
        }
    }

    /// Turns to what a widget opened. The person's own pick stays remembered for the next visit.
    private func focus() async {
        // The screen drawn before the list is in is replaced with it, and what it chose is lost.
        guard !fixed, !trips.isEmpty, let target = model.tripFocus else { return }
        do throws(HMError) {
            var id = target.id
            if target.kind != entity.kind {
                guard let record = model.all.entity(target.kind) else { return }
                let item = try await model.client.item(record, target.id)
                guard !Task.isCancelled, model.tripFocus == target else { return }
                guard let trip = item["trip"]?.string.flatMap(ItemURI.init), trip.app == model.app, trip.kind == entity.kind else {
                    model.tripFocus = nil
                    open(ItemRoute(kind: target.kind, id: target.id, title: item.contentTitle(in: record)))
                    return
                }
                id = trip.id
            }
            if !available.contains(where: { $0.id == id }) {
                let item = try await model.client.item(entity, id)
                if !available.contains(where: { $0.id == id }) { created.append(item) }
            }
            guard !Task.isCancelled, model.tripFocus == target else { return }
            pick(id, keep: false)
            host?.section.wrappedValue = TripSection.timeline.rawValue
            kind = .all; query = ""
            wanted = target.kind == entity.kind ? nil : target.id
        } catch .unauthenticated {
            model.expired()
        } catch {
            guard !Task.isCancelled, model.tripFocus == target else { return }
            self.error = SignInView.message(error)
        }
        model.tripFocus = nil
    }

    private func unfold(_ proxy: ScrollViewProxy) async {
        guard let id = wanted, let itinerary, itinerary.trip.id == trip?.id else { return }
        if let day = itinerary.days.first(where: { $0.entries.contains { $0.id == "r/" + id } }) {
            expanded.insert(id)
            // The day first: a booking in a day not drawn yet has no place to scroll to.
            proxy.scrollTo(day.id, anchor: .top)
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation { proxy.scrollTo("\(itinerary.trip.id)/\(id)", anchor: .center) }
        }
        wanted = nil
    }

    /// A confirmed create changes identity, including retained selection and
    /// transient rows. Resolve through the durable public Location ledger.
    private func resolveCreatedTrips() async {
        guard !fixed, let reader = model.client.carried else { return }
        let captured = created
        let previous = chosen ?? UserDefaults.standard.string(forKey: key)
        var current: [Item] = []
        for item in captured {
            if let fresh = try? await model.client.item(entity, item.id) { current.append(fresh) }
        }
        let resolved = if let previous { try? await reader.outbox.resolved(previous) } else { nil as ItemURI? }
        guard !Task.isCancelled, previous == (chosen ?? UserDefaults.standard.string(forKey: key)) else { return }
        if let previous, let resolved, resolved.id != previous {
            if let fresh = try? await model.client.item(entity, resolved.id), !current.contains(where: { $0.id == fresh.id }) {
                current.append(fresh)
            }
            chosen = resolved.id
            UserDefaults.standard.set(resolved.id, forKey: key)
        }
        let capturedIDs = Set(captured.map(\.id))
        created = current + created.filter { !capturedIDs.contains($0.id) }
    }

    private func load() async {
        guard let t = trip else { itinerary = nil; return }
        if loadedTrip != t.id { itinerary = nil; expanded.removeAll() }
        loadedTrip = t.id
        error = nil
        let client = model.client
        let all = model.all
        do {
            // The list item may carry only what its layouts draw: the refs are on the detail.
            let detail = try await client.item(entity, t.id)
            let fresh = try await Itinerary.load(trip: detail, entity: entity, app: model.app) { kind, id throws(HMError) in
                guard let e = all.entity(kind) else { throw HMError.http(404, kind) }
                return try await client.item(e, id)
            }
            guard !Task.isCancelled, trip?.id == t.id else { return }
            // The first look at a trip under way has the journey to take unfolded.
            if itinerary == nil, let next = fresh.nextDeparture(now: Self.now()) { expanded.insert(next.id) }
            itinerary = fresh
            if let (pass, ids) = TripPass.deck(trip: detail, entity: entity, views: all, app: model.app), !ids.isEmpty {
                Task { await model.boardingPasses(pass, trip: detail.id, ids: ids).prepare() }
            }
            await contents.load(t.id, model: model)
        } catch {
            guard !Task.isCancelled, trip?.id == t.id else { return }
            self.error = SignInView.message(error)
        }
    }

    private func ignore(_ g: Item, _ a: ViewAction, _ on: Bool) async {
        guard let tripID = itinerary?.trip.id else { return }
        do {
            if let fresh = try await model.client.perform(a, g.id, ["ignored": .bool(on)]),
               let it = itinerary, it.trip.id == tripID, trip?.id == tripID {
                itinerary = Itinerary(trip: it.trip, records: it.records,
                                      gaps: it.gaps.map { $0.id == fresh.id ? fresh : $0 })
            }
        } catch {
            guard trip?.id == tripID else { return }
            self.error = SignInView.message(error)
        }
    }

    // MARK: look

    static func today() -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// The phone's clock as bookings write theirs, with no zone.
    static func now() -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.string(from: Date())
    }

    /// `Fri 14 August`, the year only where it is not this one.
    static func dayTitle(_ day: String?) -> String {
        guard let day else { return translated("Wishes, no day") }
        guard let d = date(day) else { return day }
        let short = EuropeanFormat.string(d, .weekday) + " " + EuropeanFormat.string(d, .dayLongMonth)
        return today().prefix(4) == day.prefix(4) ? short : short + " " + day.prefix(4)
    }

    static func length(_ r: Item) -> String? {
        if let d = r["duration"]?.string, !d.isEmpty { return d }
        if let n = r["nights"]?.int, n > 0 { return translated("\(n) nights") }
        return nil
    }

    static func tint(_ severity: String?) -> Color {
        switch severity {
        case "error": Theme.danger
        case "warn": .orange
        default: Theme.muted
        }
    }
}
