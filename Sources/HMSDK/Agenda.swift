import Foundation

// `custom:hmbi.calendar` (hmobile#84, M3): hmbi's web opens on a calendar (Month, Week, Work
// week, Today). Its `occurrence` entity is every event's dates with recurrences expanded on the
// server, listed newest first with a month histogram (§13), so a window of days is read by
// restarting the list at the window's last month (`until`) and paging back past its first day.

public struct Agenda: Sendable, Equatable {
    /// The module name after `custom:` in the app's layouts.
    public static let module = "hmbi.calendar"

    /// The entity dates its items with a `datetime` (role `date`) and restarts at a month
    /// (`histogram`). hmbi's `occurrence` does; anything else naming the module falls back.
    public static func fits(_ e: ViewEntity) -> Bool {
        e.field(.date)?.type == .datetime && (e.list.hasHistogram || e.list.range != nil)
    }

    /// One occurrence placed in time. An all-day one covers its days whatever its clock says.
    public struct Event: Sendable, Equatable, Identifiable {
        public let item: Item
        public let start: Date
        public let end: Date
        public let allDay: Bool
        public var id: String { item.id }

        /// The dates covered on the calendar. All-day dates belong to the event's zone.
        public func days(in cal: Calendar) -> ClosedRange<Date> {
            func localDay(_ date: ItemDate?) -> Date? {
                guard let date else { return nil }
                return cal.date(from: DateComponents(year: date.year, month: date.month, day: date.day))
            }
            let first = allDay ? localDay(localStart) ?? cal.startOfDay(for: start) : cal.startOfDay(for: start)
            // HMBI's midnight end, including an imported iCalendar DTEND, is exclusive.
            let last: Date
            if allDay {
                if let localEnd, let day = localDay(localEnd) {
                    last = endIsMidnight ? cal.date(byAdding: .day, value: -1, to: day) ?? day : day
                } else {
                    last = first
                }
            } else {
                let endDay = cal.startOfDay(for: end)
                last = end == endDay ? cal.date(byAdding: .day, value: -1, to: endDay) ?? endDay : endDay
            }
            return first...max(first, last)
        }

        /// The timed event at another start, as long as it was.
        public func moved(to start: Date) -> Event {
            Event(item: item, start: start, end: start.addingTimeInterval(end.timeIntervalSince(self.start)), allDay: allDay,
                  localStart: localStart, localEnd: localEnd, endIsMidnight: endIsMidnight)
        }

        let localStart: ItemDate
        let localEnd: ItemDate?
        let endIsMidnight: Bool
    }

    public let events: [Event]

    public init(events: [Event]) { self.events = events.sorted { ($0.start, $0.id) < ($1.start, $1.id) } }

    /// `item` as an event: its `date` role is the start, `end` (when a datetime after the start)
    /// the end, else the start plus an hour; `all_day` true makes it all-day.
    public static func event(_ it: Item, _ e: ViewEntity) -> Event? {
        guard let k = e.field(.date)?.key, let localStart = it[k]?.string.flatMap(ItemDate.init),
              let start = localStart.instant else { return nil }
        let wireEnd = it[e.list.range?.end ?? "end"]?.string
        let localEnd = wireEnd.flatMap(ItemDate.init).flatMap { date in
            date.instant.map { $0 > start } == true ? date : nil
        }
        let clock = wireEnd?.dropFirst(11).prefix { $0 != "Z" && $0 != "+" && $0 != "-" }
        let midnight = clock.map { $0.hasPrefix("00:00:00") && $0.allSatisfy { "0:.".contains($0) } } ?? false
        return Event(item: it, start: start, end: localEnd?.instant ?? start.addingTimeInterval(3600),
                     allDay: it["all_day"]?.bool == true, localStart: localStart, localEnd: localEnd, endIsMidnight: midnight)
    }

    /// The events touching `day` (midnight to midnight in `cal`), all-day ones first.
    public func on(_ day: Date, _ cal: Calendar) -> [Event] {
        let a = cal.startOfDay(for: day)
        guard let b = cal.date(byAdding: .day, value: 1, to: a) else { return [] }
        return events.filter { event in
            if event.allDay { return event.days(in: cal).contains(a) }
            return event.start < b && event.end > a
        }
        .sorted { ($0.allDay ? 0 : 1, $0.start) < ($1.allDay ? 0 : 1, $1.start) }
    }

    public static func day(_ date: Date, in calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public init(items: [Item], entity: ViewEntity, window: DateInterval, calendar: Calendar) {
        let events = items.compactMap { Self.event($0, entity) }
        self.init(events: events.filter { Self.touches($0, window, calendar) })
    }

    /// Keep spanning events when projecting an already parsed range into a smaller window.
    public func restricted(to window: DateInterval, calendar: Calendar) -> Agenda {
        Agenda(events: events.filter { Self.touches($0, window, calendar) })
    }

    private static func touches(_ event: Event, _ window: DateInterval, _ calendar: Calendar) -> Bool {
        let days = event.days(in: calendar)
        return days.lowerBound < window.end && days.upperBound >= window.start
    }

    static func month(_ d: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// The list is ordered by start. When `lookbackDays` is set, include spans starting in that
    /// many preceding days that reach this window. The route has no overlap filter.
    public static func load(_ e: ViewEntity, from: Date, to: Date, cal: Calendar, pages: Int = 20,
                            lookbackDays: Int = 0,
                            page: @Sendable (_ until: String, _ after: String?) async throws(HMError) -> ItemPage)
        async throws(HMError) -> Agenda
    {
        let until = month(to.addingTimeInterval(-1), cal)
        let floor = cal.date(byAdding: .day, value: -lookbackDays, to: from) ?? from
        // The wire order is absolute, and all-day dates use the event's own zone.
        let stop = lookbackDays > 0 ? floor.addingTimeInterval(-26 * 3600) : floor
        var out: [Event] = []
        var after: String?
        for _ in 0..<pages {
            let p = try await page(until, after)
            var older = false
            for it in p.items {
                guard let ev = event(it, e) else { continue }
                if ev.start < stop { older = true; continue }
                if lookbackDays > 0 {
                    let span = ev.days(in: cal)
                    if span.lowerBound < to && span.upperBound >= from { out.append(ev) }
                } else if ev.start < to {
                    out.append(ev)
                }
            }
            guard !older, let n = p.next else { break }
            after = n
        }
        return Agenda(events: out)
    }
}
