import Foundation

// `custom:hmtrip.itinerary` (hmobile#82, M3): a trip drawn as hmtrip's trip page, days in order,
// each booking a row, the trip's gaps inline. Everything comes from declared entities (§13): the
// trip's detail names its `itinerary` (records, in the page's order, undated wishes last) and its
// `gaps`; each is read by its own detail. Plan: docs/architecture.md.

public struct Itinerary: Sendable, Equatable {
    /// The module name after `custom:` in the app's layouts.
    public static let module = "hmtrip.itinerary"

    /// The entity names its records as a `many` ref `itinerary` (and optionally its gaps as
    /// `gaps`). hmtrip's `trip` does; anything else naming the module falls back.
    public static func fits(_ e: ViewEntity) -> Bool {
        e.fields.contains { $0.key == "itinerary" && $0.type == .ref && $0.many == true && $0.of != nil }
    }

    /// One row of a day: a booking, or a gap the trip has at that day.
    public enum Entry: Sendable, Equatable, Identifiable {
        case record(Item)
        case gap(Item)
        public var id: String {
            switch self {
            case .record(let it): "r/" + it.id
            case .gap(let it): "g/" + it.id
            }
        }
        public var item: Item {
            switch self {
            case .record(let it), .gap(let it): it
            }
        }
    }

    /// A day of the trip (`YYYY-MM-DD`), or `nil` for the undated records, which come last.
    public struct Day: Sendable, Equatable, Identifiable {
        public let day: String?
        public let entries: [Entry]
        public var id: String { day ?? "undated" }
    }

    public let trip: Item
    public let records: [Item]
    public let gaps: [Item]

    public init(trip: Item, records: [Item], gaps: [Item]) {
        (self.trip, self.records, self.gaps) = (trip, records, gaps)
    }

    /// Days in date order. Records keep the trip's order inside a day. A gap stands before the
    /// booking it is about (the last it names), one about no booking ends the day it starts; a day
    /// with a gap alone is a day of its own. Undated records (wishes) are the last day.
    public var days: [Day] { days(today: nil) }

    /// With `today` (`YYYY-MM-DD`) inside the trip, that day is there even with nothing on it.
    public func days(today: String?) -> [Day] {
        var before: [String: [Entry]] = [:], after: [String: [Entry]] = [:]
        let ids = Set(records.map(\.id))
        for g in gaps {
            if let id = Self.lastID(g["records"]), ids.contains(id) { before[id, default: []].append(.gap(g)) }
            else if let d = Self.dayKey(g["starts"]) { after[d, default: []].append(.gap(g)) }
        }
        var byDay: [String: [Entry]] = [:]
        var undated: [Entry] = []
        for r in records {
            let entries = (before[r.id] ?? []) + [.record(r)]
            if let d = Self.dayKey(r["day"]) { byDay[d, default: []] += entries } else { undated += entries }
        }
        for (d, entries) in after { byDay[d, default: []] += entries }
        if let today, isUnderway(today), byDay[today] == nil { byDay[today] = [] }
        var out = byDay.keys.sorted().map { Day(day: $0, entries: byDay[$0]!) }
        if !undated.isEmpty { out.append(Day(day: nil, entries: undated)) }
        return out
    }

    private static func lastID(_ refs: JSONValue?) -> String? {
        guard case .array(let all)? = refs else { return nil }
        return all.last?.string.flatMap(ItemURI.init)?.id
    }

    public func isUnderway(_ today: String) -> Bool { Self.underway(trip, today) }

    static func underway(_ t: Item, _ today: String) -> Bool {
        guard let start = dayKey(t["start"]) else { return false }
        return start <= today && (dayKey(t["end"]) ?? start) >= today
    }

    /// The journey to have ready during the trip: the one under way or the first still to leave.
    /// `now` is the phone's clock, `YYYY-MM-DDTHH:mm`, as bookings hold their own local time.
    public func nextDeparture(now: String) -> Item? {
        guard isUnderway(String(now.prefix(10))) else { return nil }
        func at(_ r: Item, _ key: String) -> String? { r[key]?.string.map { String($0.prefix(16)) } }
        return records.first { r in
            guard r["type"]?.string == "transport", let start = at(r, "starts") else { return false }
            return start >= now || at(r, "ends").map { $0 >= now } == true
        }
    }

    /// The trips as a person reaches for them: the one under way or coming next first, then the
    /// later ones, those with no dates yet, and the past, latest first. Archived ones are left out.
    public static func order(_ trips: [Item], today: String) -> [Item] {
        func rank(_ t: Item) -> (Int, String) {
            guard let start = dayKey(t["start"]) else { return (1, "") }
            return (dayKey(t["end"]) ?? start) >= today ? (0, start) : (2, dayKey(t["end"]) ?? start)
        }
        return trips.filter { $0["archived"]?.bool != true }.enumerated().sorted { a, b in
            let (x, y) = (rank(a.element), rank(b.element))
            if x.0 != y.0 { return x.0 < y.0 }
            if x.1 != y.1 { return x.0 == 2 ? x.1 > y.1 : x.1 < y.1 }
            return a.offset < b.offset
        }.map(\.element)
    }

    static func dayKey(_ v: JSONValue?) -> String? {
        guard let s = v?.string, s.count >= 10, ItemDate(String(s.prefix(10))) != nil else { return nil }
        return String(s.prefix(10))
    }

    /// The trip on the go, as hmtrip's web opens on it: the one under way today, else the next
    /// to start, else the one that ended last. `today` is `YYYY-MM-DD`; archived trips only
    /// when nothing else is left.
    public static func current(_ trips: [Item], today: String) -> Item? {
        let live = trips.filter { $0["archived"]?.bool != true }
        let pool = live.isEmpty ? trips : live
        func start(_ t: Item) -> String? { dayKey(t["start"]) }
        func end(_ t: Item) -> String? { dayKey(t["end"]) ?? start(t) }
        if let now = pool.first(where: { t in start(t).map { $0 <= today } == true && end(t).map { $0 >= today } == true }) {
            return now
        }
        let next = pool.filter { start($0).map { $0 > today } == true }.min { start($0)! < start($1)! }
        if let next { return next }
        return pool.filter { end($0) != nil }.max { end($0)! < end($1)! } ?? pool.first
    }

    /// The trip's records and gaps, read by detail at most `parallel` at a time. A record that
    /// fails is left out; an expired session throws.
    public static func load(trip: Item, entity e: ViewEntity, app: String, parallel: Int = 6,
                            fetch: @escaping @Sendable (String, String) async throws(HMError) -> Item)
        async throws(HMError) -> Itinerary
    {
        func refs(_ key: String) -> (String, [String])? {
            guard let f = e.fields.first(where: { $0.key == key && $0.type == .ref }), let of = f.of else { return nil }
            return (of, FamilyTree.ids(trip[key], app: app, kind: of))
        }
        var records: [Item] = []
        var gaps: [Item] = []
        if let (kind, ids) = refs("itinerary") {
            let got = Dictionary(try await FamilyTree.batch(ids, parallel: parallel) { id throws(HMError) in
                try await fetch(kind, id)
            }, uniquingKeysWith: { a, _ in a })
            records = ids.compactMap { got[$0] }
        }
        if let (kind, ids) = refs("gaps") {
            let got = Dictionary(try await FamilyTree.batch(ids, parallel: parallel) { id throws(HMError) in
                try await fetch(kind, id)
            }, uniquingKeysWith: { a, _ in a })
            gaps = ids.compactMap { got[$0] }
        }
        return Itinerary(trip: trip, records: records, gaps: gaps)
    }
}
