import HMSDK
import SwiftUI

/// HMBI on the phone (hmobile#479, hmkit design/maui.md): Calendar, Tasks and Review under the
/// same bars as HMFoto and HMeme. Review is the web's own page, so there is one of it.
struct TimeHome: View {
    @Environment(Session.self) private var session
    let model: AppViewsModel
    let calendar: ViewEntity
    let account: () -> AnyView
    let tools: () -> AnyView
    let search: String?
    @State private var section = Self.calendarTab
    @State private var place = CalendarPlace()
    @State private var searching = false
    @State private var reviewBars = FloatingState()
    private static let calendarTab = "calendar", reviewTab = "review"

    private var tasks: ViewEntity? { model.entities.first { $0.kind == "task" && $0.drawable().contains(.list) } }

    var body: some View {
        let host = FloatingHost(title: "HMBI", sections: [
            .init(id: Self.calendarTab, title: calendar.title.text(in: model.lang), symbol: "calendar"),
        ] + (tasks.map { [.init(id: $0.kind, title: $0.title.text(in: model.lang), symbol: "checklist")] } ?? []) + [
            .init(id: Self.reviewTab, title: translated("Review"), symbol: "tray"),
        ], section: $section, account: account, tools: tools, searching: $searching, place: place, searchPath: search)
        Group {
            if section == Self.reviewTab {
                WebAppView(title: "HMBI", url: model.client.base.appendingPathComponent("review"), reuseWebView: false)
                    .background(Theme.bg.ignoresSafeArea())
                    .modifier(FloatingBars(host: host, state: reviewBars, subtitle: translated("Review"), overPictures: false, ruled: true,
                                           searchElsewhere: search == nil ? nil : { searching = true; section = Self.calendarTab }) {})
                    // What was accepted there belongs into the days already read.
                    .onDisappear { model.calendarMutation += 1 }
            } else if let tasks, section == tasks.kind {
                EntityView(model: model, entity: tasks, preferredLayout: .list, floating: host, section: tasks.title.text(in: model.lang))
            } else {
                EntityView(model: model, entity: calendar, floating: host)
            }
        }
        .id(section)
    }
}

/// The open tasks in the order somebody asks for them, the finished ones last.
struct TaskGroup: Identifiable {
    let id: String, title: LocalizedStringKey, items: [Item]

    static func done(_ it: Item) -> Bool { it["completed"]?.bool == true }
    static func due(_ it: Item) -> Date? { it["due"]?.string.flatMap(ItemDate.init)?.instant }

    static func of(_ all: [Item], finished: Bool, now: Date = Date()) -> [TaskGroup] {
        let cal = CalendarView.cal, open = all.filter { !done($0) }
        let dated = open.compactMap { it in due(it).map { (it, $0) } }.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }
        func on(_ test: (Date) -> Bool) -> [Item] { dated.filter { test($0.1) }.map(\.0) }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        return [
            TaskGroup(id: "overdue", title: "Overdue", items: on { late($0, now) }),
            TaskGroup(id: "today", title: "Today", items: on { !late($0, now) && $0 < tomorrow }),
            TaskGroup(id: "later", title: "Later", items: on { $0 >= tomorrow }),
            TaskGroup(id: "none", title: "No date", items: open.filter { due($0) == nil }),
            TaskGroup(id: "done", title: "Finished", items: finished ? all.filter(done) : []),
        ].filter { !$0.items.isEmpty }
    }
    /// Due at midnight means that day, so it is late only when the day has gone.
    private static func late(_ due: Date, _ now: Date) -> Bool {
        let day = CalendarView.cal.startOfDay(for: due)
        return due == day ? day < CalendarView.cal.startOfDay(for: now) : due < now
    }
    static func words(_ due: Date) -> String {
        let day = EuropeanFormat.string(due, .weekdayShortDate)
        return due == CalendarView.cal.startOfDay(for: due) ? day : day + ", " + EuropeanFormat.string(due, .time)
    }
}
