import Foundation
import Testing
@testable import HMSDK

/// `custom:hmtrip.itinerary` (docs/architecture.md): hmtrip's live `trip` field shape
/// (2026-10-24) and an invented trip. r1, r2 on 10 May, r3 on 12 May, w1 a wish (undated); gap
/// g1 starts 11 May (a day without records), g2 on 12 May; "gone" answers 404.
@Suite struct ItineraryTests {
    static let entityJSON = """
    {"kind": "trip", "title": {"en": "Trips"}, "icon": "trip",
     "list": {"path": "api/hm/trips", "page": "none", "search": true},
     "detail": {"path": "api/hm/trips/{id}"},
     "fields": [
      {"key": "name", "type": "text", "role": "title"},
      {"key": "when", "type": "text", "role": "subtitle"},
      {"key": "start", "type": "date", "role": "date"},
      {"key": "end", "type": "date"},
      {"key": "archived", "type": "bool"},
      {"key": "itinerary", "type": "ref", "of": "record", "many": true},
      {"key": "gaps", "type": "ref", "of": "gap", "many": true}],
     "layouts": ["custom:hmtrip.itinerary", "list", "timeline"]}
    """

    static func entity() throws -> ViewEntity { try JSONDecoder().decode(ViewEntity.self, from: Data(entityJSON.utf8)) }

    static func refs(_ kind: String, _ ids: [String]) -> JSONValue {
        .array(ids.map { .string("hm://hmtrip/\(kind)/\($0)") })
    }

    static let trip = Item(id: "t1", values: ["name": .string("Lisbon"), "start": .string("2026-05-10"),
                                              "itinerary": refs("record", ["r1", "r2", "r3", "gone", "w1"]),
                                              "gaps": refs("gap", ["g1", "g2"])])

    static let found: [String: Item] = [
        "record/r1": Item(id: "r1", values: ["title": .string("Flight"), "day": .string("2026-05-10")]),
        "record/r2": Item(id: "r2", values: ["title": .string("Hotel"), "day": .string("2026-05-10")]),
        "record/r3": Item(id: "r3", values: ["title": .string("Tram 28"), "day": .string("2026-05-12")]),
        "record/w1": Item(id: "w1", values: ["title": .string("Pastéis"), "day": .null]),
        "gap/g1": Item(id: "g1", values: ["message": .string("No bed"), "starts": .string("2026-05-11")]),
        "gap/g2": Item(id: "g2", values: ["message": .string("No ticket"), "starts": .string("2026-05-12")]),
    ]

    static func load() async throws -> Itinerary {
        try await Itinerary.load(trip: trip, entity: try entity(), app: "hmtrip") { kind, id throws(HMError) in
            guard let it = found[kind + "/" + id] else { throw HMError.http(404, "gone") }
            return it
        }
    }

    @Test func hmtripsTripOpensOnTheItinerary() throws {
        let e = try Self.entity()
        #expect(Itinerary.fits(e))
        #expect(e.layout() == .custom(Itinerary.module))
        #expect(e.drawable(modules: []) == [.list, .timeline])
    }

    @Test func daysInOrderGapsEndTheirDayWishesLast() async throws {
        let it = try await Self.load()
        #expect(it.records.map(\.id) == ["r1", "r2", "r3", "w1"])
        let days = it.days
        #expect(days.map(\.day) == ["2026-05-10", "2026-05-11", "2026-05-12", nil])
        #expect(days.map { $0.entries.map(\.id) } == [["r/r1", "r/r2"], ["g/g1"], ["r/r3", "g/g2"], ["r/w1"]])
    }

    @Test func expiredSessionThrows() async throws {
        await #expect(throws: HMError.self) {
            _ = try await Itinerary.load(trip: Self.trip, entity: try Self.entity(), app: "hmtrip") { _, _ throws(HMError) in
                throw HMError.unauthenticated("expired")
            }
        }
    }

    @Test func currentTripIsUnderwayElseNextElseLast() {
        func t(_ id: String, _ s: String?, _ e: String?, archived: Bool = false) -> Item {
            Item(id: id, values: ["start": s.map(JSONValue.string) ?? .null, "end": e.map(JSONValue.string) ?? .null,
                                  "archived": .bool(archived)])
        }
        let past = t("past", "2026-01-01", "2026-01-05"), now = t("now", "2026-05-01", "2026-05-20")
        let soon = t("soon", "2026-07-01", "2026-07-03"), later = t("later", "2026-09-01", nil)
        #expect(Itinerary.current([past, soon, now, later], today: "2026-05-10")?.id == "now")
        #expect(Itinerary.current([past, later, soon], today: "2026-05-10")?.id == "soon")
        #expect(Itinerary.current([past, t("older", "2025-01-01", "2025-01-02")], today: "2026-05-10")?.id == "past")
        #expect(Itinerary.current([t("gone", "2026-05-01", "2026-05-20", archived: true), past], today: "2026-05-10")?.id == "past")
        #expect(Itinerary.current([], today: "2026-05-10") == nil)
    }

    @Test func aWarningStandsBeforeTheBookingItIsAbout() {
        func r(_ id: String, _ day: String) -> Item { Item(id: id, values: ["day": .string(day)]) }
        let gap = Item(id: "g", values: ["starts": .string("2026-05-10"), "records": Self.refs("record", ["a", "b"])])
        let it = Itinerary(trip: Self.trip, records: [r("a", "2026-05-10"), r("b", "2026-05-12")], gaps: [gap])
        #expect(it.days.map { $0.entries.map(\.id) } == [["r/a"], ["g/g", "r/b"]])
    }

    @Test func todayIsADayOfATripUnderWay() {
        let trip = Item(id: "t", values: ["start": .string("2026-05-10"), "end": .string("2026-05-14")])
        func ride(_ id: String, _ at: String, _ end: String?) -> Item {
            Item(id: id, values: ["type": .string("transport"), "day": .string(String(at.prefix(10))), "starts": .string(at),
                                  "ends": end.map(JSONValue.string) ?? .null])
        }
        let it = Itinerary(trip: trip, records: [ride("out", "2026-05-10T09:00:00", "2026-05-10T11:00:00"),
                                                 ride("back", "2026-05-14T18:00:00", nil)], gaps: [])
        #expect(it.days(today: "2026-05-12").map(\.day) == ["2026-05-10", "2026-05-12", "2026-05-14"])
        #expect(it.days(today: "2026-05-20").count == 2)
        #expect(it.nextDeparture(now: "2026-05-10T10:00")?.id == "out")
        #expect(it.nextDeparture(now: "2026-05-12T10:00")?.id == "back")
        #expect(it.nextDeparture(now: "2026-05-01T10:00") == nil)
    }

    @Test func theNextTripStandsFirst() {
        func t(_ id: String, _ s: String?, archived: Bool = false) -> Item {
            Item(id: id, values: ["start": s.map(JSONValue.string) ?? .null, "end": s.map(JSONValue.string) ?? .null, "archived": .bool(archived)])
        }
        let all = [t("old", "2026-01-01"), t("none", nil), t("later", "2026-09-01"), t("next", "2026-06-01"),
                   t("last", "2026-04-01"), t("away", "2026-06-02", archived: true)]
        #expect(Itinerary.order(all, today: "2026-05-10").map(\.id) == ["next", "later", "none", "last", "old"])
    }
}
