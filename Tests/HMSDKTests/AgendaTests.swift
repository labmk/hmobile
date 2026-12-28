import Foundation
import Testing
@testable import HMSDK

/// `custom:hmbi.calendar`: hmbi's live `occurrence` field shape (2026-10-24) and invented
/// occurrences, newest first in pages of two as the list answers them.
@Suite struct AgendaTests {
    static let entityJSON = """
    {"kind": "occurrence", "title": {"en": "Calendar"}, "icon": "calendar",
     "list": {"path": "api/hm/occurrences", "page": "cursor", "search": true, "histogram": true},
     "detail": {"path": "api/hm/occurrences/{id}"},
     "fields": [
      {"key": "title", "type": "text", "role": "title"},
      {"key": "location", "type": "text", "role": "subtitle"},
      {"key": "start", "type": "datetime", "role": "date"},
      {"key": "end", "type": "datetime"},
      {"key": "all_day", "type": "bool"},
      {"key": "repeats", "type": "bool"},
      {"key": "event", "type": "ref", "of": "event"}],
     "layouts": ["custom:hmbi.calendar", "timeline", "list"]}
    """

    static func entity() throws -> ViewEntity { try JSONDecoder().decode(ViewEntity.self, from: Data(entityJSON.utf8)) }

    static var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 7200)!
        return c
    }

    static func occ(_ id: String, _ start: String, _ end: String? = nil, allDay: Bool = false) -> Item {
        Item(id: id, values: ["title": .string(id), "start": .string(start),
                              "end": end.map(JSONValue.string) ?? .null, "all_day": .bool(allDay)])
    }

    /// Newest first, as the list restarted at November answers.
    static let rows = [
        occ("nov2", "2026-11-02T09:00:00+02:00"),
        occ("oct30", "2026-10-30T13:00:00+02:00", "2026-10-30T14:30:00+02:00"),
        occ("oct26h", "2026-10-26T00:00:00+02:00", "2026-10-27T23:59:00+02:00", allDay: true),
        occ("oct26", "2026-10-26T09:30:00+02:00"),
        occ("oct25", "2026-10-25T20:00:00+02:00"),
        occ("oct20", "2026-10-20T09:30:00+02:00"),
        occ("oct1", "2026-10-01T09:30:00+02:00"),
    ]

    final class Asked: @unchecked Sendable { var pages: [(String, String?)] = [] }

    @Test func hmbisOccurrenceOpensOnTheCalendar() throws {
        let e = try Self.entity()
        #expect(Agenda.fits(e))
        #expect(e.layout() == .custom(Agenda.module))
    }

    @Test func weekReadsBackToItsFirstDayOnly() async throws {
        let e = try Self.entity()
        let from = ItemDate("2026-10-26T00:00:00+02:00")!.instant!, to = ItemDate("2026-11-02T00:00:00+02:00")!.instant!
        let asked = Asked()
        let a = try await Agenda.load(e, from: from, to: to, cal: Self.cal) { until, after throws(HMError) in
            asked.pages.append((until, after))
            let start = after.flatMap { Int($0) } ?? 0
            let end = min(start + 2, Self.rows.count)
            return ItemPage(items: Array(Self.rows[start..<end]), next: end < Self.rows.count ? String(end) : nil)
        }
        #expect(a.events.map(\.id) == ["oct26h", "oct26", "oct30"])
        // Restarted at November (the week holds 1 November), stopped after the page with 25 October.
        #expect(asked.pages.map(\.0) == ["2026-11", "2026-11", "2026-11"])
        #expect(asked.pages.count == 3)
    }

    @Test func dayHoldsAllDayFirstAndSpans() throws {
        let e = try Self.entity()
        let a = Agenda(events: Self.rows.compactMap { Agenda.event($0, e) })
        let d26 = ItemDate("2026-10-26T12:00:00+02:00")!.instant!, d27 = ItemDate("2026-10-27T12:00:00+02:00")!.instant!
        #expect(a.on(d26, Self.cal).map(\.id) == ["oct26h", "oct26"])
        #expect(a.on(d27, Self.cal).map(\.id) == ["oct26h"])
        // Without an end, an hour.
        #expect(a.events.first { $0.id == "oct26" }!.end.timeIntervalSince(a.events.first { $0.id == "oct26" }!.start) == 3600)
    }

    @Test func monthCarriesInHolidayAndLeavesOutItsExclusiveEnd() async throws {
        let e = try Self.entity()
        let rows = [
            Self.occ("nov3", "2026-11-03T08:30:00+02:00"),
            Self.occ("timed", "2026-10-31T23:30:00+02:00", "2026-11-01T01:00:00+02:00"),
            Self.occ("ferien", "2026-10-30T00:00:00+02:00", "2026-11-04T00:00:00+02:00", allDay: true),
            Self.occ("ended", "2026-10-29T00:00:00+02:00", "2026-11-01T00:00:00+02:00", allDay: true),
            Self.occ("old", "2026-07-01T09:00:00+02:00"),
        ]
        let from = ItemDate("2026-11-01T00:00:00+02:00")!.instant!
        let to = ItemDate("2026-12-01T00:00:00+02:00")!.instant!
        let agenda = try await Agenda.load(e, from: from, to: to, cal: Self.cal, lookbackDays: 62) {
            _, after throws(HMError) in
            if after == nil { return ItemPage(items: Array(rows.prefix(2)), next: "next") }
            return ItemPage(items: Array(rows.dropFirst(2)), next: nil)
        }
        #expect(agenda.events.map(\.id) == ["ferien", "timed", "nov3"])
        #expect(agenda.on(from, Self.cal).map(\.id) == ["ferien", "timed"])
        let fourth = ItemDate("2026-11-04T12:00:00+02:00")!.instant!
        #expect(agenda.on(fourth, Self.cal).isEmpty)
    }

    @Test func exactRangeIncludesLongCarryInAndExcludesMidnightBoundary() throws {
        let entity = try Self.entity()
        let rows = [
            Self.occ("long", "2026-07-01T00:00:00+02:00", "2026-11-03T00:00:00+02:00", allDay: true),
            Self.occ("finished", "2026-07-01T00:00:00+02:00", "2026-11-01T00:00:00+02:00", allDay: true),
        ]
        let from = ItemDate("2026-11-01T00:00:00+02:00")!.instant!
        let to = ItemDate("2026-12-01T00:00:00+02:00")!.instant!
        let agenda = Agenda(items: rows, entity: entity, window: DateInterval(start: from, end: to), calendar: Self.cal)
        #expect(agenda.events.map(\.id) == ["long"])
        #expect(Agenda.day(from, in: Self.cal) == "2026-11-01")
        #expect(agenda.on(ItemDate("2026-11-03T12:00:00+02:00")!.instant!, Self.cal).isEmpty)
    }

    @Test func allDayUsesWireDatesAcrossTimeZones() throws {
        let e = try Self.entity()
        let item = Self.occ("school", "2026-11-01T00:00:00+14:00", "2026-11-03T00:00:00+14:00", allDay: true)
        let event = try #require(Agenda.event(item, e))
        let start = ItemDate("2026-11-01T00:00:00+02:00")!.instant!
        let end = ItemDate("2026-11-02T00:00:00+02:00")!.instant!
        #expect(event.days(in: Self.cal) == start...end)
    }

}
