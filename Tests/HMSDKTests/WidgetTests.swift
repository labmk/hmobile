import Foundation
import Testing
@testable import HMSDK

struct WidgetTests {
    @Test func feedAndLinksKeepExactInstallAndSurface() async throws {
        let mock = try await MockHMC.start(testControl: true)
        let (client, _, _) = try await CarriedStoreTests.login(mock)
        let feed = try await client.widgets(surface: .home)
        let link = try #require(WidgetLink(surface: .home, app: "demo", card: "demo.today", row: 0))
        #expect(WidgetLink(url: link.url) == link)
        #expect(feed.card(for: link)?.template == .list)
        let other = try #require(WidgetLink(surface: .home, app: "demo2", card: link.card))
        #expect(feed.card(for: other) == nil)
        #expect(try await client.widgets(surface: .lock).card(for: link) == nil)
        #expect(WidgetLink(url: URL(string: link.url.absoluteString + "&app=demo2")!) == nil)
    }

    @Test func exactItemMustResolveUnderItsOwningMount() async throws {
        let mock = try await MockHMC.start()
        let (client, _, _) = try await CarriedStoreTests.login(mock)
        let home = try await client.home()
        let owner = try #require(home.apps.first { $0.app == "demo" })
        let uri = try #require(ItemURI("hm://demo/note/1"))
        let item = try await client.widgetItem(uri, in: owner)
        #expect(item.uri == uri.raw && item.url == "/demo/notes/1")
        let sameProduct = AppEntry(app: "demo-alt", version: owner.version, basePath: "/demo-alt", product: "demo")
        let otherMount = AppEntry(app: owner.app, version: owner.version, basePath: "/demo-alt", product: "demo")
        let missing = try #require(ItemURI("hm://demo/note/widget-missing"))
        for (target, app) in [(uri, sameProduct), (uri, otherMount), (missing, owner)] {
            await #expect(throws: HMError.self) { try await client.widgetItem(target, in: app) }
        }
        let signedOut = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
        await #expect(throws: HMError.self) { try await signedOut.widgets(surface: .lock) }
        await #expect(throws: HMError.self) { try await signedOut.wallpaper(width: 1920, height: 1080) }
    }

    @Test func fiveTemplateFixturesAndPrivacySafeLink() throws {
        let fixtures: [(WidgetFeed.Card.Template, String)] = [
            (.stat, #"{"value":"5","unit":"notes"}"#),
            (.list, #"{"rows":[{"text":"Invented event","uri":"hm://demo-alt/note/1"}]}"#),
            (.image, #"{"image":"api/v1/photo/1","caption":"Invented photo"}"#),
            (.progress, #"{"value":410,"max":600,"label":"Budget"}"#),
            (.status, #"{"level":"warn","text":"One app down","items":[{"text":"Demo","level":"bad"}]}"#),
        ]
        for (template, sample) in fixtures {
            let card = try JSONDecoder().decode(WidgetFeed.Card.self, from: Data("""
            {"id":"same-card","app":"demo-alt","title":{"en":"Invented"},"template":"\(template.rawValue)",
             "data":\(sample),"sensitivity":"personal","refresh":900,"uri":"hm://demo-alt/note/1"}
            """.utf8))
            #expect(card.template == template && !card.masked && !card.data.isEmpty)
            let row = template == .list ? 0 : nil
            #expect(card.target(row: row)?.raw == "hm://demo-alt/note/1")
            let link = try #require(WidgetLink(surface: .home, app: card.app, card: card.id, row: row,
                                              scope: UUID(), itemProof: String(repeating: "a", count: 64)))
            #expect(WidgetLink(url: link.url) == link)
            #expect(!link.url.absoluteString.contains("note"))
        }
        #expect(WidgetLink(surface: .home, app: "demo", card: "same-card", itemProof: "hm://demo/note/1") == nil)
    }

    @Test func lockOmitsPrivateValuesAndCrossAppTargets() throws {
        let decoder = JSONDecoder()
        decoder.userInfo[CodingUserInfoKey(rawValue: "widgetSurface")!] = WidgetSurface.lock
        let card = try decoder.decode(WidgetFeed.Card.self, from: Data(#"""
        {"id":"balance","app":"demo","title":{"en":"Balance"},"template":"stat",
         "data":{"value":"42.00"},"sensitivity":"private","refresh":900,"uri":"hm://demo/note/1"}
        """#.utf8))
        #expect(card.masked && card.data.isEmpty && card.target() == nil)
        let row = try JSONDecoder().decode(WidgetFeed.Card.self, from: Data(#"""
        {"id":"agenda","app":"demo","title":{"en":"Agenda"},"template":"list",
         "data":{"rows":[{"text":"Invented event","uri":"hm://demo2/note/1"}]},"sensitivity":"personal","refresh":900}
        """#.utf8))
        #expect(row.target(row: 0) == nil)
    }
    @Test func roleFeedsAdvanceWithoutChangingServerRowIdentity() throws {
        let read = try Date.ISO8601FormatStyle().parse("2026-12-22T23:40:00Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let feed = try JSONDecoder().decode(WidgetFeed.self, from: Data(#"""
        {"surface":"home","apps":[],"cards":[
          {"id":"unrelated","app":"demo","title":{"en":"Not offered"},"template":"stat",
           "role":"future","sensitivity":"personal","refresh":900,"data":{"value":"1"}},
          {"id":"calendar","app":"demo","title":{"en":"Calendar"},"template":"list",
           "role":"agenda","sensitivity":"personal","refresh":900,"data":{"rows":[
             {"text":"Visit","sub":"23:46 · Park","at":"2026-12-22T23:46:00.000Z","uri":"hm://demo/event/1"},
             {"text":"Walk","at":"2026-12-23T09:00:00Z","uri":"hm://demo/event/2"}]}},
          {"id":"trip","app":"demo-alt","title":{"en":"Trip"},"template":"stat",
           "role":"trip","sensitivity":"personal","refresh":900,"data":{"value":"1"},
           "starts":"2026-12-23T09:00:00+00:00","uri":"hm://demo-alt/trip/1","places":[
             {"name":"Park","kind":"see","lat":52.5,"lon":13.4,"uri":"hm://demo-alt/record/2"}]},
          {"id":"legs","app":"demo-alt","title":{"en":"Legs"},"template":"list",
           "role":"trip","sensitivity":"personal","refresh":900,"uri":"hm://demo-alt/trip/1","data":{"rows":[
             {"text":"Station","sub":"23:50 · Central","at":"2026-12-22T23:50:00Z","uri":"hm://demo-alt/record/2"}]}}
        ]}
        """#.utf8))
        let plan = WidgetSchedule(feed: feed, readAt: read, calendar: calendar)
        #expect(feed.cards[0].role == nil)
        #expect(plan.today(at: read).map(\.row.text) == ["Visit", "Station"])
        #expect(plan.today(at: read.addingTimeInterval(400)).map(\.row.text) == ["Station"])
        #expect(plan.nextEventDay(after: read) == plan.trip?.starts)
        #expect(plan.daysUntilTrip(at: read) == 1)
        #expect(plan.daysUntilTrip(at: read.addingTimeInterval(1_200)) == 0)
        #expect(plan.changes(before: read.addingTimeInterval(900)).count == 3)
        let leg = try #require(plan.nextLeg(at: read))
        #expect(leg.card.target(row: leg.row.index)?.raw == plan.trip?.places.first?.uri)
    }

    @Test func privateTripNeverDecodesValuesOrCoordinatesForLock() throws {
        let decoder = JSONDecoder()
        decoder.userInfo[CodingUserInfoKey(rawValue: "widgetSurface")!] = WidgetSurface.lock
        let trip = try decoder.decode(WidgetFeed.Card.self, from: Data(#"""
        {"id":"trip","app":"demo","title":{"en":"Trip"},"template":"stat","role":"trip",
         "refresh":900,"sensitivity":"private","data":{"value":"2"},"uri":"hm://demo/trip/1",
         "starts":"2026-12-23T09:00:00Z","places":[{"name":"Private","kind":"stay","lat":1,"lon":2}]}
        """#.utf8))
        #expect(trip.masked && trip.role == .trip && trip.places.isEmpty && trip.starts == nil && trip.target() == nil)
    }

    @Test func albumLinkOnlyAcceptsAHomeSourceWithoutARow() throws {
        let source = try #require(WidgetLink(surface: .home, app: "second-install", card: "album-4", scope: UUID(), album: true))
        #expect(WidgetLink(url: source.url) == source)
        #expect(WidgetLink(surface: .lock, app: source.app, card: source.card, album: true) == nil)
        #expect(WidgetLink(surface: .home, app: source.app, card: source.card, row: 1, album: true) == nil)
    }

}
