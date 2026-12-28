import AppIntents
import HMSDK
import ImageIO
import SwiftUI
import WidgetKit

let homeFamilies: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
let allFamilies = homeFamilies + [.accessoryInline, .accessoryCircular, .accessoryRectangular]

func surface(for family: WidgetFamily) -> WidgetSurface {
    homeFamilies.contains(family) ? .home : .lock
}

enum WidgetKind {
    case today, trip, photo, news

    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .trip: "Trip"
        case .photo: "Photo"
        case .news: "News"
        }
    }

    var symbol: String {
        switch self {
        case .today: "calendar"
        case .trip: "suitcase"
        case .photo: "photo"
        case .news: "newspaper"
        }
    }

    var empty: LocalizedStringKey {
        switch self {
        case .today: "Nothing today"
        case .trip: "No trip planned"
        case .photo: "No photo available"
        case .news: "No headlines"
        }
    }
}

struct WidgetLine: Identifiable {
    let id: Int
    let text: String
    let subtitle: String?
    let url: URL?
}

struct HMWidgetEntry: TimelineEntry {
    var date: Date = .now
    var kind: WidgetKind
    var rows: [WidgetLine] = []
    var link: URL?
    var image: UIImage?
    var imageLabel: String?
    var tripMap: TripMap?
    var days: Int?
    var note: String?
    var status: LocalizedStringKey?
    var stale = false
    var masked = false
    /// The loading outline: the lines drawn as grey bars.
    var preview = false
    /// The widget gallery's example: invented content, drawn in full.
    var sample = false
    /// How much this moment matters among the widget's own entries: iOS may turn a Smart Stack to it.
    var relevance: TimelineEntryRelevance?

    static func placeholder(_ kind: WidgetKind) -> Self {
        var entry = sample(kind)
        entry.sample = false; entry.preview = true
        return entry
    }

    /// What the widget gallery shows, there and in its suggestions: an outline there reads as a
    /// widget that failed to load. Invented, so the gallery needs no sign-in, no network and
    /// shows nothing private.
    static func sample(_ kind: WidgetKind) -> Self {
        var entry = Self(kind: kind, sample: true)
        func lines(_ rows: [(String, String?)]) -> [WidgetLine] {
            rows.enumerated().map { WidgetLine(id: $0, text: $1.0, subtitle: $1.1, url: nil) }
        }
        switch kind {
        case .today:
            entry.rows = lines([("Meet for lunch", "12:30 · Market Square"), ("Piano lesson", "16:00 · Music school"),
                                ("Dinner with friends", "19:30 · Old Town")])
        case .trip: entry.days = 3; entry.note = "Lisbon"
        case .news:
            entry.rows = lines([("The city opens its new library", nil), ("Night trains return in spring", nil),
                                ("A warm weekend ahead", nil)])
        case .photo: break
        }
        return entry
    }

    /// Something coming up today or a trip leg counts most, a trip within a week less, the rest not.
    var weighed: Self {
        var entry = self
        let score: Float = status != nil || masked || stale ? 0
            : !rows.isEmpty ? 10 : days.map { $0 <= 7 ? 5 : 1 } ?? 0
        entry.relevance = TimelineEntryRelevance(score: score)
        return entry
    }
}

struct WidgetRead {
    let account: WidgetAccount
    let client: HMCClient
    let feed: WidgetFeed
    let readAt: Date

    static func load(_ surface: WidgetSurface) async throws -> Self? {
        guard let account = WidgetAccount.current else { return nil }
        let client = try await account.verifiedClient()
        let feed = try await client.widgets(surface: surface)
        guard WidgetAccount.current == account else { return nil }
        return Self(account: account, client: client, feed: feed, readAt: .now)
    }

    func link(_ card: WidgetFeed.Card, row: Int? = nil, item: Bool = true) -> URL? {
        let homeRow = feed.surface == .home ? row : nil
        let target = item && feed.surface == .home ? card.target(row: homeRow) : nil
        guard let link = WidgetLink(surface: feed.surface, app: card.app, card: card.id, row: homeRow,
                                    scope: account.id) else { return nil }
        guard let target else { return link.url }
        // Without a receipt the proof still finds the item in the live feed.
        let proof = account.remember(target, for: link)
            ?? account.proof(target, surface: feed.surface, card: card.id, row: homeRow)
        return WidgetLink(surface: feed.surface, app: card.app, card: card.id, row: homeRow,
                          scope: account.id, itemProof: proof)?.url
    }

    func isStale(_ card: WidgetFeed.Card) -> Bool {
        feed.apps.contains { $0.app == card.app && $0.state == "stale" }
    }
}

struct ScheduleProvider: TimelineProvider {
    let kind: WidgetKind

    func placeholder(in context: Context) -> HMWidgetEntry { .placeholder(kind) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (HMWidgetEntry) -> Void) {
        if context.isPreview { completion(.sample(kind)); return }
        let family = context.family
        let size = context.displaySize
        Task { completion(await read(family: family, size: size).entries[0]) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<HMWidgetEntry>) -> Void) {
        Shared.useLanguage()
        let family = context.family
        let size = context.displaySize
        Task { completion(await read(family: family, size: size)) }
    }

    private func read(family: WidgetFamily, size: CGSize) async -> Timeline<HMWidgetEntry> {
        do {
            guard let read = try await WidgetRead.load(surface(for: family)) else { return fallback("Sign in to HMC") }
            let schedule = WidgetSchedule(feed: read.feed, readAt: read.readAt)
            let relevant = kind == .today ? schedule.agenda + [schedule.legs].compactMap { $0 }
                : [schedule.trip, schedule.legs].compactMap { $0 }
            let refresh = read.readAt.addingTimeInterval(Double(relevant.map(\.refresh).min() ?? 900))
            let map: TripMap?
            #if HM_TRIP_WIDGET
            if family == .systemMedium || family == .systemLarge, let trip = schedule.trip, !trip.places.isEmpty {
                map = await TripMap.make(places: trip.places, size: size, medium: family == .systemMedium)
            } else { map = nil }
            #else
            map = nil
            #endif
            guard WidgetAccount.current == read.account else { return fallback("Sign in to HMC") }
            let entries = schedule.changes(before: refresh).map { date in
                var entry = HMWidgetEntry(date: date, kind: kind)
                let lines = kind == .today ? schedule.today(at: date) : [schedule.nextLeg(at: date)].compactMap { $0 }
                if kind == .today {
                    let owner = schedule.agenda.first ?? lines.first?.card
                    entry.link = owner.flatMap { read.link($0, item: false) }
                    entry.masked = lines.isEmpty && relevant.contains(where: \.masked)
                    entry.stale = relevant.contains(where: read.isStale)
                    entry.note = schedule.nextEventDay(after: date).map { EuropeanFormat.string($0, .weekday) + " " + EuropeanFormat.string($0, .dayMonth) }
                } else if let trip = schedule.trip {
                    entry.link = read.link(trip)
                    entry.masked = trip.masked
                    entry.stale = relevant.contains(where: read.isStale)
                    entry.tripMap = map?.highlighting(lines.first.flatMap { $0.card.target(row: $0.row.index)?.raw })
                    entry.days = schedule.daysUntilTrip(at: date)
                    if entry.days == nil, trip.starts == nil, let value = trip.data["value"]?.string {
                        entry.days = Int(value)
                    }
                    if entry.days != nil || lines.isEmpty { entry.note = trip.data["note"]?.string }
                }
                entry.rows = lines.enumerated().map { index, line in
                    WidgetLine(id: index, text: line.row.text, subtitle: line.row.subtitle, url: read.link(line.card, row: line.row.index))
                }
                if kind == .trip && entry.days != nil { entry.rows = [] }
                return entry.weighed
            }
            return Timeline(entries: entries, policy: .after(refresh))
        } catch { return fallback("Widget unavailable") }
    }

    private func fallback(_ status: LocalizedStringKey) -> Timeline<HMWidgetEntry> {
        Timeline(entries: [HMWidgetEntry(kind: kind, status: status)], policy: .after(.now.addingTimeInterval(900)))
    }
}

#if !HM_TRIP_WIDGET
// App Intents resolves these types by name in the extension process.

struct NewsSource: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "News feed"
    static let defaultQuery = NewsQuery()
    let id: String
    let displayRepresentation: DisplayRepresentation
}

struct PhotoSource: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Photo source"
    static let defaultQuery = PhotoQuery()
    let id: String
    let displayRepresentation: DisplayRepresentation
}

private struct WidgetOption {
    let link: WidgetLink
    let title: String
    let app: String

    static func current(_ kind: WidgetKind) async throws -> [Self] {
        guard let account = WidgetAccount.current else { return [] }
        let client = try await account.verifiedClient()
        async let albums = kind == .photo ? (try? await client.wallpaperSources()) ?? [] : []
        let feed = try await client.widgets(surface: .home)
        let language = AppLanguage.code
        let role: WidgetFeed.Role = kind == .news ? .news : .photo
        var options: [Self] = feed.cards.compactMap { card in
            guard card.role == role, card.template == (role == .news ? .list : .image),
                  let app = card.app, let link = WidgetLink(surface: .home, app: app, card: card.id, scope: account.id)
            else { return nil }
            let title = role == .news && card.id == "headlines" ? translated("Now") : card.title.text(in: language)
            return Self(link: link, title: title, app: app)
        }
        for source in await albums {
            guard let link = WidgetLink(surface: .home, app: source.app, card: source.id,
                                        scope: account.id, album: true) else { continue }
            options.append(Self(link: link, title: source.title.text(in: language), app: source.app))
        }
        return WidgetAccount.current == account ? options : []
    }

    static func restore(_ ids: [String], kind: WidgetKind) async -> [Self] {
        let options = (try? await current(kind)) ?? []
        return ids.compactMap { id in
            if let option = options.first(where: { $0.link.url.absoluteString == id }) { return option }
            guard let url = URL(string: id), let link = WidgetLink(url: url), link.scope == WidgetAccount.current?.id,
                  let app = link.app else { return nil }
            return Self(link: link, title: link.card, app: app)
        }
    }

    var display: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(app)") }
}

struct NewsQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [NewsSource] {
        await WidgetOption.restore(identifiers, kind: .news).map { NewsSource(id: $0.link.url.absoluteString, displayRepresentation: $0.display) }
    }
    func suggestedEntities() async throws -> [NewsSource] {
        try await WidgetOption.current(.news).map { NewsSource(id: $0.link.url.absoluteString, displayRepresentation: $0.display) }
    }
    func defaultResult() async -> NewsSource? { try? await suggestedEntities().first }
}

struct PhotoQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [PhotoSource] {
        await WidgetOption.restore(identifiers, kind: .photo).map { PhotoSource(id: $0.link.url.absoluteString, displayRepresentation: $0.display) }
    }
    func suggestedEntities() async throws -> [PhotoSource] {
        try await WidgetOption.current(.photo).map { PhotoSource(id: $0.link.url.absoluteString, displayRepresentation: $0.display) }
    }
    func defaultResult() async -> PhotoSource? { try? await suggestedEntities().first }
}

protocol WidgetSourceIntent: WidgetConfigurationIntent {
    static var kind: WidgetKind { get }
    var selection: String? { get }
}

struct NewsConfiguration: WidgetSourceIntent {
    static let title: LocalizedStringResource = "Choose News Feed"
    static let kind = WidgetKind.news
    @Parameter(title: "Feed") var feed: NewsSource?
    var selection: String? { feed?.id }
}

struct PhotoConfiguration: WidgetSourceIntent {
    static let title: LocalizedStringResource = "Choose Photo Source"
    static let kind = WidgetKind.photo
    @Parameter(title: "Source") var source: PhotoSource?
    var selection: String? { source?.id }
}

struct SourceProvider<Intent: WidgetSourceIntent>: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HMWidgetEntry { .placeholder(Intent.kind) }

    func snapshot(for configuration: Intent, in context: Context) async -> HMWidgetEntry {
        Shared.useLanguage()
        if context.isPreview { return .sample(Intent.kind) }
        return await read(configuration, family: context.family).entries[0]
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<HMWidgetEntry> {
        Shared.useLanguage()
        return await read(configuration, family: context.family)
    }

    private func read(_ configuration: Intent, family: WidgetFamily) async -> Timeline<HMWidgetEntry> {
        let kind = Intent.kind
        var entry = HMWidgetEntry(kind: kind)
        var refresh = 900
        do {
            guard let read = try await WidgetRead.load(surface(for: family)) else { return fallback("Sign in to HMC") }
            var selection: WidgetLink?
            if let id = configuration.selection {
                selection = URL(string: id).flatMap(WidgetLink.init(url:))
                guard selection?.scope == read.account.id else { return fallback("Choose a source") }
            }
            if kind == .photo, let selection, selection.album {
                let dimensions = family == .systemMedium ? (720, 340) : (720, 720)
                let picture = try? await read.client.widgetWallpaper(selection, width: dimensions.0, height: dimensions.1)
                entry.image = picture.flatMap { thumbnail($0.data) }
                let proof = entry.image == nil ? nil : picture?.item.flatMap { read.account.remember($0, for: selection) }
                entry.link = WidgetLink(surface: .home, app: selection.app, card: selection.card, scope: selection.scope,
                                        itemProof: proof, album: true)?.url
                refresh = 3600
            } else {
                let role: WidgetFeed.Role = kind == .news ? .news : .photo
                let cards = read.feed.cards.filter { $0.role == role && $0.template == (role == .news ? .list : .image) }
                let card = selection.map { selected in cards.first { $0.app == selected.app && $0.id == selected.card } }
                    ?? (cards.first { kind == .news && $0.id == "headlines" } ?? cards.first)
                if let card {
                    entry.link = read.link(card)
                    entry.masked = card.masked
                    entry.stale = read.isStale(card)
                    refresh = card.refresh
                    if kind == .news {
                        entry.rows = card.rows.map { WidgetLine(id: $0.index, text: $0.text, subtitle: nil,
                                                              url: read.link(card, row: $0.index)) }
                    } else if let path = card.data["image"]?.string, let app = card.app,
                              let owner = try await read.client.home().apps.first(where: { $0.app == app }),
                              let bytes = try? await read.client.widgetImage(path, in: owner) {
                        entry.image = thumbnail(bytes)
                        entry.imageLabel = card.title.text(in: AppLanguage.code)
                    }
                } else if let selection {
                    entry.link = WidgetLink(surface: read.feed.surface, app: selection.app, card: selection.card,
                                            scope: read.account.id)?.url
                }
            }
            guard WidgetAccount.current == read.account else { return fallback("Sign in to HMC") }
        } catch {
            return fallback("Widget unavailable")
        }
        return Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(Double(refresh))))
    }

    private func fallback(_ status: LocalizedStringKey) -> Timeline<HMWidgetEntry> {
        Timeline(entries: [HMWidgetEntry(kind: Intent.kind, status: status)], policy: .after(.now.addingTimeInterval(900)))
    }

    private func thumbnail(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 720,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HMToday", provider: ScheduleProvider(kind: .today)) { HMWidgetView(entry: $0).environment(\.locale, EuropeanFormat.locale()) }
            .configurationDisplayName("Today")
            .description("Coming events and trip legs for today.")
            .supportedFamilies(allFamilies)
    }
}

struct NewsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "HMNews", intent: NewsConfiguration.self, provider: SourceProvider<NewsConfiguration>()) {
            HMWidgetView(entry: $0).environment(\.locale, EuropeanFormat.locale())
        }
        .configurationDisplayName("News")
        .description("Headlines from Now or a thread.")
        .supportedFamilies(allFamilies)
    }
}

struct PhotoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "HMPhoto", intent: PhotoConfiguration.self, provider: SourceProvider<PhotoConfiguration>()) {
            HMWidgetView(entry: $0).environment(\.locale, EuropeanFormat.locale())
        }
        .configurationDisplayName("Photo")
        .description("A full-screen crop from your photos or an album.")
        .supportedFamilies(homeFamilies)
        .contentMarginsDisabled()
        .containerBackgroundRemovable(false)
    }
}

@main
struct HMWidgets: WidgetBundle {
    init() { Shared.useLanguage() }

    var body: some Widget {
        TodayWidget()
        PhotoWidget()
        NewsWidget()
    }
}
#endif
