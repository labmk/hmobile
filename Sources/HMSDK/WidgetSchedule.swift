import Foundation

/// A snapshot projected at future timeline dates without another server read.
public struct WidgetSchedule: Sendable {
    public struct Line: Sendable {
        public let card: WidgetFeed.Card
        public let row: WidgetFeed.Row
    }

    public let agenda: [WidgetFeed.Card]
    public let trip: WidgetFeed.Card?
    public let legs: WidgetFeed.Card?
    public let readAt: Date
    public let calendar: Calendar

    public init(feed: WidgetFeed, readAt: Date, calendar: Calendar = .current) {
        agenda = feed.cards.filter { $0.role == .agenda && $0.template == .list }
        let selectedTrip = feed.cards.first { $0.role == .trip && $0.template == .stat }
        trip = selectedTrip
        legs = feed.cards.first {
            $0.role == .trip && $0.template == .list && $0.app == selectedTrip?.app &&
            ($0.masked || $0.target() == selectedTrip?.target())
        }
        self.readAt = readAt
        self.calendar = calendar
    }

    private func ordered(_ cards: [WidgetFeed.Card]) -> [Line] {
        cards.flatMap { card in card.rows.map { Line(card: card, row: $0) } }
            .sorted { ($0.row.at ?? .distantFuture) < ($1.row.at ?? .distantFuture) }
    }

    public func today(at date: Date) -> [Line] {
        ordered(agenda + [legs].compactMap { $0 }).filter { line in
            guard let time = line.row.at, calendar.isDate(time, inSameDayAs: date) else { return false }
            // The agenda can include an all-day occurrence that started before the feed read.
            return time >= date || (line.card.role == .agenda && time < readAt &&
                                    time == calendar.startOfDay(for: time))
        }
    }

    public func nextEventDay(after date: Date) -> Date? {
        ordered(agenda).compactMap(\.row.at).first { $0 > date && !calendar.isDate($0, inSameDayAs: date) }
    }

    public func nextLeg(at date: Date) -> Line? {
        ordered([legs].compactMap { $0 }).first { $0.row.at.map { $0 >= date } ?? true }
    }

    public func daysUntilTrip(at date: Date) -> Int? {
        guard let start = trip?.starts, start > date else { return nil }
        return max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                                to: calendar.startOfDay(for: start)).day ?? 0)
    }

    /// WidgetKit schedules entries at least five minutes apart. Use boundaries that
    /// fit within this snapshot's refresh period, then let the system request a new feed.
    public func changes(before refresh: Date) -> [Date] {
        let times = ordered(agenda + [legs].compactMap { $0 }).compactMap(\.row.at)
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: readAt))
        let boundaries = times + [midnight, trip?.starts].compactMap { $0 }
        var entries = [readAt]
        for date in boundaries.sorted() where date >= readAt && date < refresh {
            let update = max(date.addingTimeInterval(1), entries[entries.count - 1].addingTimeInterval(300))
            if update < refresh { entries.append(update) }
        }
        return entries
    }
}
