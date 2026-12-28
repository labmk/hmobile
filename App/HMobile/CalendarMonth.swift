import HMSDK
import SwiftUI

/// The same Monday-first grid drives Month's details and the lightweight Year tiles.
struct CalendarMonth: View {
    let date: Date
    let calendar: Calendar
    var agenda: Agenda? = nil
    var name: (Agenda.Event) -> String = { $0.id }
    var open: (Agenda.Event) -> Void = { _ in }
    var selected: Date? = nil
    var create: ((Date) -> Void)? = nil
    let select: (Date) -> Void
    private static let lanes = 2

    private struct Entry {
        let event: Agenda.Event
        let span: ClosedRange<Date>
    }
    private struct Band: Identifiable {
        let entry: Entry
        let columns: Range<Int>
        var id: String { entry.event.id }
    }

    static func dates(in interval: DateInterval, calendar: Calendar) -> [Date] {
        var days: [Date] = []
        var day = interval.start
        while day < interval.end {
            days.append(day)
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return days
    }

    var body: some View {
        let interval = calendar.dateInterval(of: .month, for: date)!
        let monthDays = Self.dates(in: interval, calendar: calendar)
        let monday = calendar.dateInterval(of: .weekOfYear, for: interval.start)!.start
        let leading = calendar.dateComponents([.day], from: monday, to: interval.start).day ?? 0
        let cells = Array<Date?>(repeating: nil, count: leading) + monthDays.map(Optional.some)
        let trailing = (7 - cells.count % 7) % 7
        let slots = cells + Array<Date?>(repeating: nil, count: trailing)
        let entries = (agenda?.events ?? [])
            .map { Entry(event: $0, span: $0.days(in: calendar)) }
            .sorted { priority($0) < priority($1) }
        return VStack(spacing: agenda == nil ? 4 : 0) {
            HStack(spacing: 0) {
                ForEach(0..<7) { col in
                    Text(EuropeanFormat.string(calendar.date(byAdding: .day, value: col, to: monday)!, .weekday))
                        .font(.caption2.weight(.semibold)).textCase(.uppercase).foregroundStyle(Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(maxWidth: .infinity).padding(.bottom, 6)
                        .accessibilityIdentifier("hm.calendar.month-weekday")
                }
            }
            ForEach(0..<(slots.count / 7), id: \.self) { week in
                weekRow(Array(slots[(week * 7)..<(week * 7 + 7)]), entries: entries)
            }
        }
    }

    private func weekRow(_ dates: [Date?], entries: [Entry]) -> some View {
        let (rows, counts, hidden) = arrangement(dates, entries: entries)
        return VStack(spacing: 0) {
            if agenda != nil { Divider() }
            HStack(spacing: 0) {
                ForEach(dates.indices, id: \.self) { col in
                    if let day = dates[col] {
                        dayButton(day, count: counts[col], hidden: hidden[col])
                    } else {
                        // A height of its own: without one a week with blank days takes all the space left.
                        Color.clear.frame(maxWidth: .infinity).frame(height: 44).accessibilityHidden(true)
                    }
                }
            }
            ForEach(rows.indices, id: \.self) { row in
                GeometryReader { bounds in
                    let width = bounds.size.width / 7
                    ForEach(rows[row]) { band in
                        let length = width * CGFloat(band.columns.count)
                        bandButton(band)
                            .frame(width: length, height: 44)
                            .position(x: width * CGFloat(band.columns.lowerBound) + length / 2, y: 22)
                    }
                }
                .frame(height: 44)
            }
        }
    }

    /// Multi-day bands use the same lane across a week, including when a span enters from a
    /// preceding week or month. Reserve lanes for spans before fitting single-day events.
    private func arrangement(_ dates: [Date?], entries: [Entry]) -> ([[Band]], [Int], [Int]) {
        var rows = [[Band]](repeating: [], count: Self.lanes)
        var counts = Array(repeating: 0, count: dates.count)
        var hidden = counts
        for entry in entries {
            let touched = dates.indices.filter { col in dates[col].map(entry.span.contains) ?? false }
            guard let first = touched.first, let last = touched.last else { continue }
            let band = Band(entry: entry, columns: first..<(last + 1))
            for col in band.columns { counts[col] += 1 }
            if let row = rows.firstIndex(where: { $0.allSatisfy { !$0.columns.overlaps(band.columns) } }) {
                rows[row].append(band)
            } else {
                for col in band.columns { hidden[col] += 1 }
            }
        }
        return (rows.filter { !$0.isEmpty }, counts, hidden)
    }

    private func dayButton(_ day: Date, count: Int, hidden: Int) -> some View {
        let today = calendar.isDateInToday(day)
        let picked = selected == day
        let button = Button { select(day) } label: {
            VStack(spacing: 0) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.callout.weight(today || picked ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(today || picked ? Theme.accentText : .primary)
                    .lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .padding(.horizontal, 4).frame(minWidth: 30, minHeight: 30)
                    .background { if picked { Capsule().fill(Theme.accentQuiet) } }
                    .background { if today { Capsule().strokeBorder(Theme.accentText) } }
                if hidden > 0 {
                    Text("+\(hidden)").font(.caption2).foregroundStyle(Theme.muted)
                        .lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(EuropeanFormat.string(day, .weekdayShortDate) + (today ? ", " + translated("today") : ""))
        .accessibilityValue(agenda == nil ? "" : translated("\(count) events"))
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier(agenda == nil ? "hm.calendar.year-day" : "hm.calendar.month-day")
        .id(day)
        return button
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in create?(day) },
                                 including: create == nil ? .subviews : .all)
            .accessibilityActions {
                if let create {
                    Button("New event") { create(day) }
                }
            }
    }

    private func priority(_ entry: Entry) -> (Int, Int, Date, String) {
        (entry.span.lowerBound == entry.span.upperBound ? 1 : 0, entry.event.allDay ? 0 : 1,
         entry.event.start, entry.event.id)
    }

    private func bandButton(_ band: Band) -> some View {
        let event = band.entry.event
        let span = band.entry.span
        let isSpan = span.lowerBound != span.upperBound
        let title = name(event)
        let time = Self.eventTime(event, calendar: calendar)
        return Button { open(event) } label: {
            VStack(alignment: .leading, spacing: 0) {
                if !event.allDay, !isSpan {
                    Text(EuropeanFormat.string(event.start, .time)).foregroundStyle(Theme.muted)
                }
                Text(title).fontWeight(.medium)
            }
            .font(.caption2).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .lineLimit(1).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 4).padding(.vertical, 3)
            .background((isSpan || event.allDay ? Theme.accentQuiet : Theme.hover), in: RoundedRectangle(cornerRadius: 4))
            .padding(.horizontal, 1).padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title + ", " + time)
        .accessibilityIdentifier("hm.calendar.month-event." + event.id)
    }

    static func eventTime(_ event: Agenda.Event, calendar: Calendar) -> String {
        let span = event.days(in: calendar)
        if span.lowerBound != span.upperBound {
            return "\(EuropeanFormat.string(span.lowerBound, .dayMonth)) – \(EuropeanFormat.string(span.upperBound, .dayMonthYear))"
        }
        if event.allDay { return translated("All day") }
        return "\(EuropeanFormat.string(event.start, .time)) – \(EuropeanFormat.string(event.end, .time))"
    }
}
