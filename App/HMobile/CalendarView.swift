import HMSDK
import SwiftUI

/// The HMBI occurrence calendar. Recurrences are expanded by the server.
struct CalendarView: View {
    let model: AppViewsModel
    let entity: ViewEntity
    var reload = 0
    let open: (ItemRoute) -> Void
    var slot: ((Date) -> Void)?
    let host: FloatingHost
    /// What Tools can make, and how: the screen that owns the forms runs it.
    var makers: [ViewAction] = []
    var make: (ViewAction) -> Void = { _ in }
    @Environment(Session.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appAccent) private var accent
    @Environment(\.onAccent) private var onAccent

    /// The app's New action for an event at a held time.
    static func maker(_ doc: ViewsDocument) -> ViewAction? {
        let all = doc.entities.flatMap(\.entityActions).filter { a in a.form.contains { $0.type == .datetime } }
        return all.first { a in a.form.contains { $0.key == "start" } } ?? all.first
    }

    /// What Tools offers to make: an event and a task, written in a form.
    static func makers(_ doc: ViewsDocument) -> [ViewAction] {
        doc.entities.flatMap(\.entityActions).filter { a in !a.form.isEmpty && !a.form.contains { $0.fileAccepts != nil } }
    }

    static func eventReference(_ item: Item, entity: ViewEntity, model: AppViewsModel) -> (ViewEntity, String)? {
        guard model.product == "hmbi", entity.kind == "occurrence",
              let field = entity.fields.first(where: { $0.type == .ref && $0.of == "event" }),
              let raw = item[field.key]?.string, let uri = ItemURI(raw),
              uri.app == model.app, uri.kind == field.of, let target = model.all.entity(uri.kind) else { return nil }
        return (target, uri.id)
    }

    static func eventEdit(_ event: ViewEntity, item: Item) -> ViewAction? {
        event.itemActions(for: item).first { $0.id == "edit" && $0.method == "PATCH" && $0.prepare == nil }
    }

    private enum Mode: String, CaseIterable {
        case day = "Day", three = "3 days", work = "Work week", week = "Week", month = "Month", year = "Year"

        /// How many days of the strip are on screen; nil for the views that are not the strip.
        var days: Int? {
            switch self {
            case .day: 1
            case .three: 3
            case .work: 5
            case .week: 7
            case .month, .year: nil
            }
        }
        static func showing(_ days: Int) -> Mode { allCases.first { $0.days == days } ?? .week }
        var label: LocalizedStringKey { LocalizedStringKey(rawValue) }
    }

    @State private var mode: Mode
    @State private var yearJump = 0
    /// Counts the moves the strip is asked for; its own swipes and pinches do not count.
    @State private var jump = 0
    @State private var bars = FloatingState()
    @State private var find = ""
    @State private var covered = EdgeInsets()
    @State private var cache = CalendarCache()
    @State private var foreground: (key: ReadKey, agenda: Agenda)?
    @State private var drawn = Drawn()
    @State private var read: ReadKey?
    @State private var error: String?
    @State private var loading = false
    @State private var slide: Slide?
    @State private var slideOffset: CGFloat = 0
    @State private var retry = 0
    @State private var moving: (id: String, start: Date)?
    @State private var moveError: String?
    private let place: CalendarPlace
    private let preferenceKey: String

    init(model: AppViewsModel, entity: ViewEntity, reload: Int = 0, host: FloatingHost, open: @escaping (ItemRoute) -> Void,
         slot: ((Date) -> Void)? = nil, makers: [ViewAction] = [], make: @escaping (ViewAction) -> Void = { _ in }) {
        self.model = model
        self.entity = entity
        self.reload = reload
        self.host = host
        self.open = open
        self.slot = slot
        self.makers = makers
        self.make = make
        place = host.place ?? CalendarPlace()
        let key = "calendar.\(model.app).\(entity.kind)"
        let initial = (place.view ?? UserDefaults.standard.string(forKey: key)).flatMap(Mode.init(rawValue:)) ?? .three
        preferenceKey = key
        _mode = State(initialValue: initial)
        _cache = State(initialValue: place.kept as? CalendarCache ?? CalendarCache())
        if initial == .week || initial == .work, host.place?.placed != true { place.anchor = Self.monday(place.anchor) }
        place.placed = true
    }

    private var anchor: Date {
        get { place.anchor }
        nonmutating set { place.anchor = newValue }
    }
    private var yearDay: Date? {
        get { place.yearDay }
        nonmutating set { place.yearDay = newValue }
    }

    static var cal: Calendar { EuropeanFormat.calendar() }

    var body: some View {
        let key = readKey
        VStack(spacing: 0) {
            if mode != .year { readError }
            calendarBody
        }
        .accessibilityHidden(host.searchPath != nil && !find.trimmingCharacters(in: .whitespaces).isEmpty)
        .background(Theme.raised)
        .ignoresSafeArea(.container, edges: .bottom)
        .background { Color.clear.onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { covered = $0 } }
        .overlay {
            if mode != .year, read == key, loading, result(for: key) == nil { WorkProgress().allowsHitTesting(false) }
        }
        .overlay {
            if let path = host.searchPath, !find.trimmingCharacters(in: .whitespaces).isEmpty {
                MountedSearchResults(model: model, path: path, query: find)
            }
        }
        .modifier(FloatingBars(host: host, state: bars, subtitle: title, overPictures: false, ruled: true,
                               query: host.searchPath == nil ? nil : $find, noun: translated("calendar"),
                               act: todayShown ? nil : AnyView(todayButton), corner: AnyView(tools),
                               hasOptions: true, optionsValue: translated(String.LocalizationValue(mode.rawValue))) { options })
        .task(id: key) { await load(key, mode: mode, anchor: anchor) }
        .onChange(of: mode, initial: true) { place.view = mode.rawValue }
        .onChange(of: cache.version) { place.kept = cache.settled(key.revision) }
        .onChange(of: session.carried?.networkAvailable) { old, new in
            if old == false, new == true { retry += 1 }
        }
        .alert("Couldn’t move event", isPresented: Binding(get: { moveError != nil }, set: { if !$0 { moveError = nil } })) {
            Button("OK") { moveError = nil }
        } message: { Text(moveError ?? "") }
    }

    @ViewBuilder private var calendarBody: some View {
        switch mode {
        case .year: year.highPriorityGesture(widen)
        case .month: slidingCalendar.highPriorityGesture(widen)
        default:
            let shown = drawn.events(cache: cache, foreground: foreground?.agenda, moving: moving)
            CalendarFeed(events: shown.events, version: shown.version, first: anchor, days: mode.days ?? 7, jump: jump,
                         covered: covered.bottom, place: place, accent: accent, onAccent: onAccent,
                         seen: { anchor = $0 }, rested: rested,
                         month: { anchor = $0; pick(.month) },
                         scrolled: { bars.moved($0, date: nil) }, open: openEvent, slot: slot, canMove: canMove, move: move)
        }
    }

    /// In Month and Year a pinch goes one view on; the strip does the rest itself. It outranks the
    /// dates' own hold, which would otherwise open a form under two slow fingers.
    private var widen: some Gesture {
        MagnifyGesture().onEnded { value in
            if value.magnification >= 1.2 { pick(mode == .year ? .month : .week) }
            else if value.magnification <= 1 / 1.2, mode == .month { pick(.year) }
        }
    }

    private var options: some View {
        Picker("View", selection: Binding(get: { mode }, set: { pick($0) })) {
            ForEach(Mode.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.inline).labelsHidden()
    }

    private var tools: some View {
        Menu {
            Section {
                ForEach(makers, id: \.path) { a in Button(a.label.text(in: model.lang), systemImage: "plus") { make(a) } }
            }
            host.tools()
        } label: { FloatingIcon(label: "Tools", symbol: "wrench.and.screwdriver", size: 50) }
            .menuOrder(.fixed).tint(.primary)
            .accessibilityIdentifier("hm.calendar.tools")
    }

    private var todayButton: some View {
        Button { today() } label: { FloatingText(text: translated("Today")) }
            .accessibilityIdentifier("hm.calendar.today")
    }

    private func rested(_ day: Date, _ days: Int) {
        anchor = day
        guard mode.days != nil, mode.days != days else { return }
        mode = .showing(days)
        UserDefaults.standard.set(mode.rawValue, forKey: preferenceKey)
    }

    private var selectedDay: Date { Self.cal.startOfDay(for: anchor) }

    private struct Revision: Equatable {
        let reload: Int
        let retry: Int
        let mutation: Int
        let carried: Int
    }

    private struct ReadKey: Equatable {
        let window: DateInterval?
        let revision: Revision
    }

    private var readKey: ReadKey {
        ReadKey(window: window, revision: Revision(reload: reload, retry: retry, mutation: model.calendarMutation,
            carried: model.client.carried == nil ? 0 : session.carried?.appRevisions[model.app] ?? 0))
    }

    private struct CalendarCache {
        struct Page {
            let window: DateInterval
            let agenda: Agenda
            let fetched: Date
            let revision: Revision
        }

        /// Pages of an older revision stay until their new reading is there: the strip keeps showing
        /// them instead of going empty for a moment.
        var pages: [Page] = []
        var version = 0

        /// For the next calendar on this screen, whose own counts begin at nothing: what is of this
        /// revision stays good, anything older is shown until it is read again.
        func settled(_ revision: Revision) -> CalendarCache {
            var out = self
            out.pages = pages.map { page in
                Page(window: page.window, agenda: page.agenda, fetched: page.fetched,
                     revision: Revision(reload: page.revision == revision ? 0 : -1, retry: 0, mutation: revision.mutation, carried: revision.carried))
            }
            return out
        }

        func page(for window: DateInterval, revision: Revision) -> Page? {
            pages.last { $0.revision == revision && $0.window.start <= window.start && window.end <= $0.window.end }
        }

        mutating func add(_ results: [(DateInterval, Agenda)], revision: Revision) {
            let now = Date()
            let windows = Set(results.map { $0.0 })
            pages.removeAll { windows.contains($0.window) }
            pages += results.map { Page(window: $0.0, agenda: $0.1, fetched: now, revision: revision) }
            // Leave room for three 13-page working sets without growing during long browsing.
            pages = Array(pages.suffix(48))
            version += 1
        }
    }

    /// Everything read, each event once: worked out when a reading arrives, not while the days run.
    private final class Drawn {
        private var cached = -1, held: Agenda?, moved: String?, version = 0
        private var events: [Agenda.Event] = []

        func events(cache: CalendarCache, foreground: Agenda?, moving: (id: String, start: Date)?) -> (events: [Agenda.Event], version: Int) {
            let mark = moving.map { $0.id + "@\($0.start.timeIntervalSince1970)" }
            if cached == cache.version, moved == mark, held == foreground { return (events, version) }
            (cached, held, moved) = (cache.version, foreground, mark)
            var seen: Set<String> = [], all: [Agenda.Event] = []
            for agenda in [foreground].compactMap({ $0 }) + cache.pages.reversed().map(\.agenda) {
                for e in agenda.events where seen.insert(e.id).inserted {
                    // A moved event stands where it was put while the server takes it.
                    all.append(e.id == moving?.id ? e.moved(to: moving!.start) : e)
                }
            }
            events = all
            version += 1
            return (events, version)
        }
    }

    private func result(for key: ReadKey) -> Agenda? {
        guard let window = key.window else { return nil }
        if foreground?.key == key { return foreground?.agenda }
        if let page = cache.page(for: window, revision: key.revision) {
            return page.window == window ? page.agenda : page.agenda.restricted(to: window, calendar: Self.cal)
        }
        let pages = Self.months(in: window).map { cache.page(for: $0, revision: key.revision) }
        guard !pages.contains(where: { $0 == nil }) else { return nil }
        var seen: Set<String> = []
        return Agenda(events: pages.flatMap { $0!.agenda.events }.filter { seen.insert($0.id).inserted })
    }

    private var agenda: Agenda { result(for: readKey) ?? Agenda(events: []) }

    @ViewBuilder private var readError: some View {
        if read == readKey, let error {
            VStack {
                Text(error).font(.footnote).foregroundStyle(Theme.danger)
                Button("Retry") { retry += 1 }.frame(minHeight: 44)
            }
            .padding(.horizontal, 16)
        }
    }

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func pick(_ next: Mode) {
        guard next != mode else { return }
        resetSlide()
        // Another width keeps the days: today when it is on screen, else the first one shown.
        let from = mode.days != nil && todayShown ? Self.cal.startOfDay(for: Date()) : yearDay ?? anchor
        if mode == .year { yearDay = nil }
        mode = next
        if next.days != nil { anchor = start(of: from, in: next); jump += 1 }
        UserDefaults.standard.set(next.rawValue, forKey: preferenceKey)
    }

    private static func monday(_ day: Date) -> Date { cal.dateInterval(of: .weekOfYear, for: day)?.start ?? day }
    private func start(of day: Date, in mode: Mode) -> Date {
        mode == .week || mode == .work ? Self.monday(day) : Self.cal.startOfDay(for: day)
    }

    private var todayShown: Bool {
        let c = Self.cal, now = Date()
        switch mode {
        case .year: return c.isDate(anchor, equalTo: now, toGranularity: .year)
        case .month: return c.isDate(anchor, equalTo: now, toGranularity: .month)
        default:
            let first = c.startOfDay(for: anchor)
            return first <= now && now < c.date(byAdding: .day, value: mode.days ?? 1, to: first)!
        }
    }

    private func today() {
        resetSlide()
        anchor = start(of: Date(), in: mode)
        if mode.days != nil { jump += 1 }
        if mode == .year { selectYearDay(Self.cal.startOfDay(for: Date())) }
    }

    private func step(_ n: Int) {
        resetSlide()
        anchor = shifted(anchor, by: n, in: mode)
        if mode == .year {
            yearDay = nil
            yearJump += 1
        }
    }

    private func shifted(_ date: Date, by n: Int, in mode: Mode) -> Date {
        let c = Self.cal
        switch mode {
        case .month: return c.date(byAdding: .month, value: n, to: date) ?? date
        case .day, .three, .work, .week: return c.date(byAdding: .day, value: n * (mode.days ?? 1), to: date) ?? date
        case .year:
            let first = c.dateInterval(of: .year, for: date)?.start ?? date
            return c.date(byAdding: .year, value: n, to: first) ?? first
        }
    }

    /// "Thursday 24 December", "25 – 27 December", "21 – 27 December · Week 52", as on the web.
    private var title: String {
        switch mode {
        case .year: return String(Self.cal.component(.year, from: anchor))
        case .month: return EuropeanFormat.string(anchor, .month)
        case .day: return EuropeanFormat.string(anchor, .weekdayDate)
        case .three, .work, .week:
            let c = Self.cal, days = mode.days ?? 7
            guard let last = c.date(byAdding: .day, value: days - 1, to: anchor) else { return "" }
            let together = c.isDate(anchor, equalTo: last, toGranularity: .month)
            let span = together ? "\(c.component(.day, from: anchor)) – \(EuropeanFormat.string(last, .dayLongMonth))"
                : "\(EuropeanFormat.string(anchor, .dayMonth)) – \(EuropeanFormat.string(last, .dayMonth))"
            guard days >= 5, Self.monday(anchor) == c.startOfDay(for: anchor) else { return span }
            return span + " · " + translated("Week \(Calendar(identifier: .iso8601).component(.weekOfYear, from: anchor))")
        }
    }

    // MARK: Occurrence reads

    /// Browsing the Year grid needs no reads. Its selected-day panel uses the same range as Day.
    private var window: DateInterval? { window(at: anchor, in: mode) }

    private func window(at date: Date, in mode: Mode) -> DateInterval? {
        let c = Self.cal
        let day = c.startOfDay(for: date)
        switch mode {
        case .year: return yearDay.flatMap { c.dateInterval(of: .day, for: $0) }
        case .month: return c.dateInterval(of: .month, for: day)
        case .day, .three, .work, .week:
            // The strip is read by whole months, so most swipes ask for nothing.
            guard let last = c.date(byAdding: .day, value: (mode.days ?? 1) - 1, to: day),
                  let from = c.dateInterval(of: .month, for: day), let to = c.dateInterval(of: .month, for: last) else { return nil }
            return DateInterval(start: from.start, end: to.end)
        }
    }

    /// The months a window of whole months is kept as; any other window is kept as it is.
    private static func months(in window: DateInterval) -> [DateInterval] {
        guard let first = cal.dateInterval(of: .month, for: window.start), first.start == window.start, first.end <= window.end else { return [window] }
        var out: [DateInterval] = [], at = window.start
        while at < window.end, let month = cal.dateInterval(of: .month, for: at) { out.append(month); at = month.end }
        return out.last?.end == window.end ? out : [window]
    }

    private func load(_ key: ReadKey, mode: Mode, anchor: Date) async {
        guard !Task.isCancelled else { return }
        read = key
        error = nil
        loading = false
        guard let request = key.window else { return }
        if cached(request, revision: key.revision, fresh: true) {
            await prefetch(around: anchor, in: mode, key: key)
            return
        }

        loading = true
        let client = model.client
        let e = entity
        let cal = Self.cal
        do {
            let result: Agenda
            if e.list.range != nil {
                let local = try await client.carried?.calendarAgenda(e, window: request, calendar: cal)
                guard !Task.isCancelled, read == key else { return }
                if let local {
                    if session.carried?.networkAvailable == false || local.pending {
                        foreground = (key, local.agenda)
                        loading = false
                        return
                    }
                    if !cached(request, revision: key.revision, fresh: false) { foreground = (key, local.agenda) }
                }
                do throws(HMError) {
                    let query = local == nil ? client : client.withoutReadRecovery()
                    result = try await Self.readRange(request, using: query, entity: e, calendar: cal)
                } catch where local != nil && Self.temporaryRangeFailure(error) {
                    if !Task.isCancelled, read == key { loading = false }
                    return
                }
            } else {
                // Older apps only have a start-ordered list. Bound the fallback scan.
                result = try await Agenda.load(e, from: request.start, to: request.end, cal: cal,
                                               lookbackDays: 62) { until, after throws(HMError) in
                    try await client.items(e, after: after, until: until, limit: 100)
                }
            }
            guard !Task.isCancelled, read == key else { return }
            cache.add(Self.months(in: request).map { ($0, result.restricted(to: $0, calendar: cal)) }, revision: key.revision)
            foreground = nil
            moving = nil
            loading = false
        } catch {
            guard !Task.isCancelled, read == key else { return }
            loading = false
            if case .unauthenticated = error { cache = CalendarCache(); foreground = nil; model.expired(); return }
            if case .forbidden = error { cache = CalendarCache(); foreground = nil }
            if case .http(404, _) = error { cache = CalendarCache(); foreground = nil }
            if case .transport = error {
                self.error = translated("Couldn’t load calendar events.")
            } else {
                self.error = SignInView.message(error)
            }
            return
        }
        await prefetch(around: anchor, in: mode, key: key)
    }

    private func cached(_ request: DateInterval, revision: Revision, fresh: Bool) -> Bool {
        Self.months(in: request).allSatisfy { month in
            guard let page = cache.page(for: month, revision: revision) else { return false }
            return !fresh || Date().timeIntervalSince(page.fetched) < 300
        }
    }

    private static nonisolated func readRange(_ window: DateInterval, using client: AppClient, entity: ViewEntity,
                                             calendar: Calendar) async throws(HMError) -> Agenda {
        let rows = try await client.itemsOverlapping(entity, from: Agenda.day(window.start, in: calendar),
            to: Agenda.day(window.end.addingTimeInterval(-1), in: calendar))
        return Agenda(items: rows, entity: entity, window: window, calendar: calendar)
    }

    private func prefetch(around date: Date, in mode: Mode, key: ReadKey) async {
        guard mode != .year, let dayLimit = entity.list.range?.days,
              session.carried?.networkAvailable != false else { return }
        // Render the visible window before starting speculative requests. A swipe cancels this
        // task so a cache miss can go straight to its foreground read.
        try? await Task.sleep(for: .milliseconds(200))
        let cal = Self.cal
        let query = model.client.withoutReadRecovery()
        // The two adjacent pages first, then up to three periods per request, six each way.
        for offsets in [[-1, 1], [2, 3, 4], [-4, -3, -2], [5, 6], [-6, -5]] {
            let missing = offsets.compactMap { cal.dateInterval(of: .month, for: shifted(date, by: $0, in: .month)) }
                .filter { !cached($0, revision: key.revision, fresh: true) }
            var batch: [DateInterval] = []
            for period in missing {
                if let first = batch.first,
                   (cal.dateComponents([.day], from: first.start, to: period.end).day ?? .max) > dayLimit {
                    guard await warm(batch, using: query, key: key) else { return }
                    batch.removeAll()
                }
                batch.append(period)
            }
            guard await warm(batch, using: query, key: key) else { return }
        }
    }

    private func warm(_ periods: [DateInterval], using query: AppClient, key: ReadKey) async -> Bool {
        guard !Task.isCancelled, read == key, session.carried?.networkAvailable != false else { return false }
        guard let first = periods.first, let last = periods.last else { return true }
        let cal = Self.cal
        let batch = DateInterval(start: first.start, end: last.end)
        do {
            let agenda = try await Self.readRange(batch, using: query, entity: entity, calendar: cal)
            guard !Task.isCancelled, read == key else { return false }
            cache.add(periods.map { ($0, agenda.restricted(to: $0, calendar: cal)) }, revision: key.revision)
            return true
        } catch {
            // Speculative failure stays quiet. A visit can still use the foreground retry path.
            return false
        }
    }

    private static func temporaryRangeFailure(_ error: HMError) -> Bool {
        switch error {
        case .transport, .http(408, _), .http(429, _), .http(500...599, _): true
        default: false
        }
    }

    private func openEvent(_ event: Agenda.Event) {
        open(ItemRoute(kind: entity.kind, id: event.id, title: name(event), ids: drawn.events(cache: cache, foreground: foreground?.agenda, moving: moving).events.sorted { ($0.start, $0.id) < ($1.start, $1.id) }.map(\.id)))
    }

    private func canMove(_ event: Agenda.Event) -> Bool {
        guard moving == nil, !event.allDay, event.item["repeats"]?.bool == false,
              let (target, _) = Self.eventReference(event.item, entity: entity, model: model),
              let edit = Self.eventEdit(target, item: event.item) else { return false }
        let dates = Set(edit.form.filter { $0.type == .datetime }.map(\.key))
        return dates.contains("start") && dates.contains("end")
    }

    private func move(_ event: Agenda.Event, to start: Date) {
        guard canMove(event), let (target, id) = Self.eventReference(event.item, entity: entity, model: model),
              let edit = Self.eventEdit(target, item: event.item), start != event.start else { return }
        let end = start.addingTimeInterval(event.end.timeIntervalSince(event.start))
        let values: [String: JSONValue] = ["start": .string(SettingsForm<EmptyView, EmptyView>.stamp(start, time: true)),
                                           "end": .string(SettingsForm<EmptyView, EmptyView>.stamp(end, time: true))]
        moving = (event.id, start)
        Task {
            do throws(HMError) {
                if let item = try await model.client.perform(edit, id, values) {
                    model.changed[AppViewsModel.key(target.kind, id)] = item
                }
                model.calendarMutation += 1
            } catch .unauthenticated {
                moving = nil
                model.expired()
            } catch {
                moving = nil
                moveError = SignInView.message(error)
            }
        }
    }

    private func name(_ event: Agenda.Event) -> String {
        event.item.contentTitle(in: entity)
    }

    // MARK: Month and Year

    private var createOnDate: ((Date) -> Void)? {
        slot.map { create in
            { day in
                anchor = day
                if yearDay != nil { yearDay = day }
                let start = Self.cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
                create(start)
            }
        }
    }

    private struct Slide {
        let from: Date
        let to: Date
        let direction: Int
        var settling = false
    }

    private struct CalendarPage: Identifiable {
        let date: Date
        let window: DateInterval
        let placement: Int
        var id: Date { window.start }
    }

    private var slidingCalendar: some View {
        GeometryReader { bounds in
            let pages = slide.map {
                [calendarPage($0.from), calendarPage($0.to, placement: $0.direction)]
            } ?? [calendarPage(anchor)]
            ZStack {
                ForEach(pages.compactMap { $0 }) { page in
                    let current = page.window == window
                    month(at: page.date, window: page.window, active: current)
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .offset(x: CGFloat(page.placement) * bounds.size.width + slideOffset)
                    .accessibilityHidden(!current)
                    .allowsHitTesting(current && slide?.settling != true)
                }
            }
            .clipped()
        }
    }

    private func calendarPage(_ date: Date, placement: Int = 0) -> CalendarPage? {
        window(at: date, in: mode).map { CalendarPage(date: date, window: $0, placement: placement) }
    }

    private var paging: CalendarScrollGestures.Paging? {
        guard mode == .month, !reduceMotion else { return nil }
        return .init(changed: trackSwipe, finished: finishSwipe)
    }

    private func trackSwipe(_ translation: CGFloat, _ width: CGFloat) {
        guard slide?.settling != true else { return }
        let direction = translation < 0 ? 1 : -1
        if slide?.direction != direction {
            slide = Slide(from: anchor, to: shifted(anchor, by: direction, in: mode),
                          direction: direction)
        }
        slideOffset = max(-width, min(width, translation))
    }

    private func finishSwipe(_ direction: Int?, _ width: CGFloat) {
        guard var current = slide, !current.settling else { return }
        let advances = direction == current.direction
        current.settling = true
        slide = current
        if advances { anchor = current.to }
        withAnimation(.easeOut(duration: 0.22), completionCriteria: .logicallyComplete) {
            slideOffset = advances ? -CGFloat(current.direction) * width : 0
        } completion: {
            if slide?.settling == true { resetSlide() }
        }
    }

    private func resetSlide() {
        slide = nil
        slideOffset = 0
    }

    private func month(at date: Date, window: DateInterval, active: Bool) -> some View {
        let selected = Self.cal.startOfDay(for: date)
        let key = ReadKey(window: window, revision: readKey.revision)
        let result = result(for: key)
        return GeometryReader { bounds in
            ScrollViewReader { scroll in
                ScrollView {
                    CalendarMonth(date: date, calendar: Self.cal, agenda: result ?? Agenda(events: []), name: name,
                                  open: openEvent, selected: selected, create: createOnDate) { date in
                        openDay(date)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    // A short month still accepts swipes in the space below its dates.
                    .frame(minHeight: bounds.size.height, alignment: .top)
                    .contentShape(Rectangle())
                    .background { CalendarScrollGestures(step: step, paging: paging) }
                }
                .contentMargins(.bottom, covered.bottom, for: .scrollContent)
                .modifier(TuckOnScroll(state: active ? bars : nil))
                .accessibilityIdentifier(active ? "hm.calendar.month" : "hm.calendar.month.preview")
                .accessibilityHidden(!active)
                .onChange(of: selected, initial: true) { _, day in
                    scroll.scrollTo(day, anchor: .center)
                }
                .onChange(of: result != nil) { _, loaded in
                    // Event bands can move the selected row when the month first loads.
                    if loaded { scroll.scrollTo(selected, anchor: .center) }
                }
            }
        }
    }

    private var year: some View {
        let c = Self.cal
        let first = c.dateInterval(of: .year, for: anchor)?.start ?? anchor
        let months = (0..<12).compactMap { c.date(byAdding: .month, value: $0, to: first) }
        return GeometryReader { bounds in
            VStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 24) {
                            ForEach(months, id: \.self) { month in
                                VStack(spacing: 10) {
                                    Text(EuropeanFormat.string(month, .month))
                                        .font(.headline)
                                        .lineLimit(1).minimumScaleFactor(0.75)
                                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                                        .accessibilityAddTraits(.isHeader)
                                        .accessibilityIdentifier("hm.calendar.year-month")
                                    CalendarMonth(date: month, calendar: c, selected: selectedDay,
                                                  create: createOnDate, select: selectYearDay)
                                }
                                .id(c.component(.month, from: month))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .background { CalendarScrollGestures(step: step) }
                    }
                    .contentMargins(.bottom, yearDay == nil ? covered.bottom : 0, for: .scrollContent)
                    .modifier(TuckOnScroll(state: yearDay == nil ? bars : nil))
                    .accessibilityIdentifier("hm.calendar.year")
                    .onChange(of: yearJump, initial: true) { _, _ in
                        scroll.scrollTo(c.component(.month, from: anchor), anchor: .top)
                    }
                    .onChange(of: reload) { _, _ in
                        scroll.scrollTo(c.component(.month, from: anchor), anchor: .top)
                    }
                }
                if let yearDay {
                    yearSchedule(yearDay)
                        .padding(.bottom, covered.bottom)
                        .frame(height: bounds.size.height / 3 + covered.bottom)
                        .background(Theme.raised)
                }
            }
        }
    }

    private func openDay(_ day: Date) {
        resetSlide()
        anchor = day
        mode = .day
        jump += 1
        UserDefaults.standard.set(mode.rawValue, forKey: preferenceKey)
    }

    private func selectYearDay(_ day: Date) {
        anchor = day
        yearDay = day
        yearJump += 1
    }

    private func yearSchedule(_ day: Date) -> some View {
        let results = agenda.on(day, Self.cal)
        return VStack(spacing: 0) {
            Divider()
            HStack {
                Text(EuropeanFormat.string(day, .weekdayShortDate)).font(.headline)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("hm.calendar.year-selection")
                Spacer()
                Button { yearDay = nil } label: { controlIcon("xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close day schedule")
            }
            .padding(.leading, 14)
            ScrollView {
                yearEvents(results: results)
                    .background { CalendarScrollGestures(step: step) }
            }
            .id(day)
        }
        .background(Theme.raised)
    }

    private func yearEvents(results: [Agenda.Event]) -> some View {
        VStack(spacing: 0) {
            if read == readKey, error != nil { readError }
            else if result(for: readKey) == nil { WorkProgress() }
            else if results.isEmpty {
                Text("No events").font(.subheadline).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            ForEach(results) { event in
                Button { openEvent(event) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name(event)).font(.body)
                        Text(CalendarMonth.eventTime(event, calendar: Self.cal))
                            .font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .accessibilityIdentifier("hm.calendar.year-event." + event.id)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
