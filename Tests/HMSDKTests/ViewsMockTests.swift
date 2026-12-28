import Foundation
import Testing
@testable import HMSDK

/// Views (spec §13, contract 1.14) against the pinned `mock-hmc`'s `/demo`: note (list +
/// `custom:demo.board`, edit by its owner alice), photo (gallery, 5 items), trip (timeline,
/// `page: none`), place (map). Bob sees the shared note but may not edit it.
@Suite(.serialized) struct ViewsAgainstMockHMC {
    static func start(_ user: String = "alice") async throws -> (MockHMC, AppClient) {
        let (m, c) = try await PersonAgainstMockHMC.start(user)
        return (m, AppClient(base: m.origin.appendingPathComponent("demo/"), auth: c))
    }

    static func views(_ app: AppClient) async throws -> ViewsDocument {
        let rel = try #require(try await app.contract().views)
        return try await app.views(at: rel)
    }

    @Test func documentDeclaresViewsAndEachEntityPicksItsLayout() async throws {
        let mock = try await Self.start(); let app = mock.1
        let doc = try await app.contract()
        #expect(doc.views == "api/v1/views")
        let v = try await Self.views(app)
        #expect(v.entities.map(\.kind) == ["note", "photo", "trip", "place", "album", "collection"])
        #expect(v.entities.allSatisfy { $0.isDrawable })
        // The board module is not built: the note falls back to its list.
        #expect(v.entity("note")?.layouts == [.list, .custom("demo.board")])
        #expect(v.entity("note")?.layout() == .list)
        #expect(v.entity("note")?.layout(modules: ["demo.board"]) == .list)
        #expect(v.entity("photo")?.layout() == .gallery)
        #expect(v.entity("trip")?.layout() == .timeline)
        #expect(v.entity("place")?.layout() == .map)
        #expect(v.entity("note")?.title.text(in: "ru") == "Заметки")
        #expect(v.entity("photo")?.title.text(in: "ru") == "Photos")
        let edit = try #require(v.entity("note")?.actions.first)
        #expect(edit.id == "edit" && edit.method == "PATCH" && edit.form.map(\.key) == ["label", "shared"])
        #expect(edit.form.allSatisfy { $0.isWritable } && edit.form[1].type == .bool)
    }

    @Test func cursorPagesResumeFromNext() async throws {
        let mock = try await Self.start(); let app = mock.1
        let photo = try #require(try await Self.views(app).entity("photo"))
        var ids: [String] = []
        var after: String?
        var pages = 0
        repeat {
            let p = try await app.items(photo, after: after, limit: 2)
            ids += p.items.map(\.id)
            after = p.next
            pages += 1
        } while after != nil && pages < 10
        #expect(ids == ["p5", "p4", "p3", "p2", "p1"] && pages == 3)
        await expectHTTP(400) { try await app.send("GET", photo.list.path, query: ["after": "nonsense"]) }
    }

    @Test func oldestPagesKeepDirectionAndRefuseNewestCursor() async throws {
        let mock = try await Self.start(); let app = mock.1
        let photo = try #require(try await Self.views(app).entity("photo"))
        let newest = try await app.items(photo, limit: 2)
        let oldest = try await app.items(photo, limit: 2, order: .oldest)
        #expect(oldest.items.map(\.id) == ["p1", "p2"])
        let second = try await app.items(photo, after: oldest.next, limit: 2, order: .oldest)
        #expect(second.items.map(\.id) == ["p3", "p4"])
        await expectHTTP(400) { try await app.items(photo, after: newest.next, order: .oldest) }
        let until = try await app.items(photo, until: "2026-03", order: .oldest)
        #expect(until.items.map(\.id) == ["p3", "p2", "p1"])
        let album = try await app.items(photo, filters: ["album": "a1"], order: .oldest)
        #expect(album.items.map(\.id) == ["p1", "p2"])
    }

    @Test func pageNoneComesAtOnceAndDatesAndGeoParse() async throws {
        let mock = try await Self.start(); let app = mock.1
        let v = try await Self.views(app)
        let trips = try await app.items(try #require(v.entity("trip")))
        #expect(trips.next == nil && trips.items.count == 2)
        let dates = trips.items.compactMap { $0["start"]?.string.flatMap(ItemDate.init) }
        #expect(dates.map(\.precision) == [.month, .day])
        #expect(dates[1] < dates[0])
        let places = try await app.items(try #require(v.entity("place")))
        #expect(places.items.compactMap { Geo($0["at"]) }.map(\.lat) == [48.2, 47.8])
    }

    @Test func searchFiltersOnlyWhereDeclared() async throws {
        let mock = try await Self.start(); let app = mock.1
        let note = try #require(try await Self.views(app).entity("note"))
        #expect(try await app.items(note, q: "apples").items.map(\.id) == ["1"])
        #expect(try await app.items(note, q: "zzz-none").items.isEmpty)
        // Trips declare no search: q is not sent, so every trip comes back.
        let trip = try #require(try await Self.views(app).entity("trip"))
        #expect(try await app.items(trip, q: "zzz-none").items.count == 2)
    }

    @Test func detailAndUnknownId() async throws {
        let mock = try await Self.start(); let app = mock.1
        let v = try await Self.views(app)
        let trip = try await app.item(try #require(v.entity("trip")), "t1")
        #expect(trip["name"] == "Spring trip")
        #expect(trip["places"] == .array(["hm://demo/place/c1", "hm://demo/place/s1"]))
        await expectHTTP(404) { try await app.item(try #require(v.entity("place")), "nope") }
        // An image field is fetched relative to the base with the same token.
        let photo = try await app.item(try #require(v.entity("photo")), "p1")
        #expect(try await app.data(try #require(photo["image"]?.string)).count > 0)
    }

    @Test func editAsOwnerAnswersTheFreshItem() async throws {
        let mock = try await Self.start(); let app = mock.1
        let note = try #require(try await Self.views(app).entity("note"))
        let edit = try #require(note.actions.first)
        let label = "Note " + UUID().uuidString.prefix(6)
        let fresh = try #require(try await app.perform(edit, "1", ["label": .string(label)]))
        #expect(fresh.id == "1" && fresh["label"] == .string(label))
        #expect(try await app.item(note, "1")["label"] == .string(label))
        _ = try await app.perform(edit, "1", ["label": "First note"])
        await expectHTTP(400) { try await app.perform(edit, "1", ["label": ""]) }
    }

    /// 1.14: photos declare random and histogram, and a detail-only `video` field.
    @Test func randomHistogramAndUntil() async throws {
        let mock = try await Self.start(); let app = mock.1
        let photo = try #require(try await Self.views(app).entity("photo"))
        #expect(photo.list.randomizes && photo.list.hasHistogram)
        #expect(photo.fields.first { $0.key == "clip" }?.type == .video)
        let drawn = try await app.random(photo, limit: 3)
        #expect(drawn.count == 3 && Set(drawn.map(\.id)).isSubset(of: ["p1", "p2", "p3", "p4", "p5"]))
        let months = try await app.histogram(photo)
        #expect(months == (1...5).reversed().map { MonthBucket(key: "2026-0\($0)", count: 1) })
        #expect(months.first?.year == "2026")
        let from = try await app.items(photo, until: "2026-03")
        #expect(from.items.map(\.id) == ["p3", "p2", "p1"])
        await expectHTTP(400) { try await app.send("GET", photo.list.path, query: ["until": "March"]) }
        // An entity without histogram never sends `until`.
        let trip = try #require(try await Self.views(app).entity("trip"))
        #expect(try await app.items(trip, until: "2000-01").items.count == 2)
    }

    @Test func editAsAnotherPersonIsForbidden() async throws {
        let mock = try await Self.start("bob"); let app = mock.1
        let note = try #require(try await Self.views(app).entity("note"))
        let edit = try #require(note.actions.first)
        await #expect(throws: HMError.forbidden("only its owner edits it")) {
            try await app.perform(edit, "1", ["shared": false])
        }
    }
}

/// What the mock cannot show: an unknown word, a broken entity, a DELETE's 204, `{id}` escaping.
@Suite struct ViewsDecoding {
    static func doc(_ entities: String) throws -> ViewsDocument {
        try JSONDecoder().decode(ViewsDocument.self, from: Data(#"{"schema":"hm-views/1","entities":[\#(entities)]}"#.utf8))
    }
    static let ok = #"{"kind":"a","title":{"en":"A"},"list":{"path":"x"},"detail":{"path":"x/{id}"},"fields":[{"key":"n","type":"text","role":"title"}],"layouts":["map","list"]}"#

    /// 1.14: a field of an unknown type is dropped and the entity draws; an unknown role, or a
    /// title of an unknown type, still leaves it undrawable.
    @Test func unknownTypeDroppedUnknownRoleUndrawable() throws {
        let t = try Self.doc(Self.ok + "," + Self.ok.replacingOccurrences(of: #""kind":"a""#, with: #""kind":"b""#)
            .replacingOccurrences(of: #""fields":["#, with: #""fields":[{"key":"v","type":"hologram"},"#)
            + "," + Self.ok.replacingOccurrences(of: #""kind":"a""#, with: #""kind":"c""#)
            .replacingOccurrences(of: #""role":"title""#, with: #""role":"hero""#)
            + "," + Self.ok.replacingOccurrences(of: #""kind":"a""#, with: #""kind":"d""#)
            .replacingOccurrences(of: #""type":"text","role":"title""#, with: #""type":"hologram","role":"title""#))
        #expect(t.entities.map(\.kind) == ["a", "b", "c", "d"])
        #expect(t.entity("a")?.layout() == .list)   // map needs geo
        #expect(t.entity("b")?.layout() == .list && t.entity("b")?.fields.map(\.key) == ["n"])
        #expect(t.entity("c")?.isDrawable == false)
        #expect(t.entity("d")?.isDrawable == false)
    }

    /// hmfoto's shape on the real HMC (2026-10-23): `list` first, then gallery, timeline, map.
    /// Every one is drawable, so all four are offered; a custom module the client lacks is not.
    @Test func everyDrawableLayoutIsOfferedInTheAppsOrder() throws {
        let foto = #"{"kind":"p","title":{"en":"P"},"list":{"path":"x"},"detail":{"path":"x/{id}"},"fields":[{"key":"n","type":"text","role":"title"},{"key":"t","type":"image","role":"thumb"},{"key":"d","type":"date","role":"date"},{"key":"g","type":"geo","role":"geo"}],"layouts":["custom:p.canvas","list","gallery","timeline","map"]}"#
        let t = try Self.doc(foto + "," + Self.ok)
        #expect(t.entity("p")?.drawable() == [.list, .gallery, .timeline, .map])
        #expect(t.entity("p")?.layout() == .list)
        #expect(t.entity("p")?.drawable(modules: ["p.canvas"]).first == .custom("p.canvas"))
        #expect(t.entity("a")?.drawable() == [.list])
    }

    @Test func onlyTheNamedInstallResolvesItsLayoutToTheProduct() throws {
        let occurrence = #"{"kind":"occurrence","title":{"en":"Calendar"},"list":{"path":"api/hm/occurrences","histogram":true},"detail":{"path":"api/hm/occurrences/{id}"},"fields":[{"key":"title","type":"text","role":"title"},{"key":"start","type":"datetime","role":"date"}],"layouts":["custom:hmbi2.calendar","list"]}"#
        let document = try Self.doc(occurrence)
        let install = AppEntry(app: "hmbi2", version: "", basePath: "/hmbi2", product: "hmbi")
        let entity = try #require(document.resolvingCustomLayouts(for: install).entity("occurrence"))
        #expect(entity.drawable() == [.custom(Agenda.module), .list])
        #expect(entity.list.path == "api/hm/occurrences")
        #expect(document.entity("occurrence")?.layouts.first == .custom("hmbi2.calendar"))

        let otherInstall = AppEntry(app: "hmbi3", version: "", basePath: "/hmbi3", product: "hmbi")
        let noProduct = AppEntry(app: "hmbi2", version: "", basePath: "/hmbi2")
        for entry in [otherInstall, noProduct] {
            #expect(document.resolvingCustomLayouts(for: entry).entity("occurrence")?.drawable() == [.list])
        }
    }

    @Test func brokenEntityIsDroppedTheRestStay() throws {
        let t = try Self.doc(#"{"kind":"x","title":{"ru":"нет en"}},"# + Self.ok)
        #expect(t.entities.map(\.kind) == ["a"])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ViewsDocument.self, from: Data(#"{"schema":"hm-views/2","entities":[]}"#.utf8))
        }
    }

    /// 1.16: `help` and `theme` of the app as a whole; a bad one is dropped, the views stay.
    @Test func helpAndTheme() async throws {
        let mock = try await ViewsAgainstMockHMC.start(); let v = try await ViewsAgainstMockHMC.views(mock.1)
        #expect(v.helpParagraphs(in: "en") == ["A demo app.", "Notes, photos, trips and places."])
        #expect(v.helpParagraphs(in: "ru") == ["Демо.", "Заметки и фото."])
        #expect(v.helpParagraphs(in: "de") == ["A demo app.", "Notes, photos, trips and places."])
        #expect(v.theme == ViewsDocument.Theme(scheme: .light, accent: 0x3366cc))

        let plain = try Self.doc(Self.ok)
        #expect(plain.help == nil && plain.theme == nil && plain.helpParagraphs(in: "en").isEmpty)
        let odd = try JSONDecoder().decode(ViewsDocument.self, from: Data(
            ##"{"schema":"hm-views/1","entities":[\##(Self.ok)],"help":{"ru":"нет en"},"theme":{"scheme":"tron","accent":"#12345g"}}"##.utf8))
        #expect(odd.entities.map(\.kind) == ["a"])
        #expect(odd.help == nil && odd.theme == ViewsDocument.Theme())
        let dark = try JSONDecoder().decode(ViewsDocument.self, from: Data(
            #"{"schema":"hm-views/1","entities":[],"theme":{"scheme":"dark"}}"#.utf8))
        #expect(dark.theme == ViewsDocument.Theme(scheme: .dark))
    }

    /// 1.16: `list.picture` is one page of likenesses, no cursor; `ask` answers text and refs,
    /// and an empty question is the app's 400.
    @Test func pictureSearchAndAsk() async throws {
        let mock = try await ViewsAgainstMockHMC.start(); let app = mock.1
        let v = try await ViewsAgainstMockHMC.views(app)
        let photo = try #require(v.entity("photo"))
        #expect(photo.list.byPicture)
        #expect(v.entity("note")?.list.byPicture == false)
        let words = try await app.items(photo, q: "zebra")
        #expect(words.items.isEmpty)
        let likes = try await app.picture(photo, q: "zebra")
        #expect(!likes.isEmpty && likes.count <= 2)

        let a = try #require(v.ask)
        let answer = try await app.ask(a, "what is here?", lang: "en")
        #expect(answer.answer.contains("apples"))
        #expect(answer.refs == ["hm://demo/note/1", "hm://demo/photo/p1"])
        await #expect(throws: HMError.self) { try await app.ask(a, " ", lang: "en") }

        let odd = try JSONDecoder().decode(ViewsDocument.Answer.self, from: Data(#"{"answer":"x","refs":[1,"hm://a/b/c"]}"#.utf8))
        #expect(odd.refs == ["hm://a/b/c"])
        #expect(try Self.doc(Self.ok).ask == nil)
    }

    /// Proposed 1.15 (hmkit#241): `gallery` says square or whole and the column counts; a bad
    /// hint drops the hint, not the entity.
    @Test func galleryHint() throws {
        let sq = String(Self.ok.dropLast()) + #","gallery":{"tile":"square","columns":[2,1,3]}}"#
        let g = try #require(try Self.doc(sq).entities.first?.gallery)
        #expect(g.crops && g.counts == [2, 1, 3])
        let odd = String(Self.ok.dropLast()) + #","gallery":{"columns":[0,9]}}"#
        let w = try #require(try Self.doc(odd).entities.first?.gallery)
        #expect(!w.crops && w.counts == [1, 2])
        let bad = String(Self.ok.dropLast()) + #","gallery":"wide"}"#
        let e = try #require(try Self.doc(bad).entities.first)
        #expect(e.gallery == nil)
        #expect(try Self.doc(Self.ok).entities.first?.gallery == nil)
    }

    @Test func galleryResolvesFiveColumnsWithTwoAsTheDefault() throws {
        let sq = String(Self.ok.dropLast()) + #","gallery":{"tile":"square","columns":[2,1,3,4,5]}}"#
        let g = try #require(try Self.doc(sq).entities.first?.gallery)
        #expect(g.crops)
        #expect(g.counts == [2, 1, 3, 4, 5])
        #expect(g.range == 1...5)
        #expect(g.start == 2)
    }

    /// A field filter is offered for a bool, an enum with choices or a ref (including many),
    /// never an unsupported array or a missing key; query values remain item ids.
    @Test func filtersOfferedAndSentAsDeclared() throws {
        let e = try #require(try Self.doc(#"{"kind":"p","title":{"en":"P"},"list":{"path":"x","filters":[{"key":"fav","label":{"en":"Favourites"}},{"key":"kind"},{"key":"place","label":"plain"},{"key":"tags"},{"key":"n"},{"key":"gone"}]},"detail":{"path":"x/{id}"},"fields":[{"key":"n","type":"text","role":"title"},{"key":"fav","type":"bool"},{"key":"kind","type":"enum","choices":["live","video"]},{"key":"place","type":"ref","of":"place"},{"key":"tags","type":"ref","of":"tag","many":true}],"layouts":["list"]}"#).entities.first)
        #expect(e.filters.map(\.filter.key) == ["fav", "kind", "place", "tags"])
        #expect(e.filters[0].filter.label?.text(in: "en") == "Favourites" && e.filters[2].filter.label == nil)
        #expect(AppClient.filterQuery(e, ["fav": "true", "kind": "", "n": "x", "place": "c1"]) == ["fav": "true", "place": "c1"])
        #expect(try Self.doc(Self.ok).entities.first?.filters.isEmpty == true)
    }

    /// 1.15 choice filters and 1.16 field filters on the demo photos: albums are tabs (`GET
    /// path`), a choice narrows as `?album=<id>`, and the album filter's create answers the new
    /// choice; `favorite` is a chip; the many action's form takes a `date` input.
    @Test func choiceAndFieldFiltersAgainstTheMock() async throws {
        let mock = try await ViewsAgainstMockHMC.start(); let app = mock.1
        let photo = try #require(try await ViewsAgainstMockHMC.views(app).entity("photo"))
        #expect(photo.choices.map(\.key) == ["album"] && photo.filters.map(\.filter.key) == ["favorite", "place"])
        let album = photo.choices[0]
        #expect(album.create?.label.text(in: "en") == "New album" && album.create?.form.map(\.key) == ["title"])
        let before = try await app.choices(album)
        #expect(before.prefix(2).map(\.title) == ["Winter", "Spring"])
        let winter = try await app.items(photo, filters: ["album": before[0].id]).items
        let all = try await app.items(photo).items
        #expect(!winter.isEmpty && winter.count < all.count)
        let fav = try await app.items(photo, filters: ["favorite": "true"]).items
        #expect(fav.allSatisfy { $0["favorite"] == .bool(true) } && fav.count < all.count)
        let made = try await app.createChoice(album, ["title": "Summer"])
        let after = try await app.choices(album)
        #expect(made.title == "Summer" && after.last == made)
        await expectHTTP(400) { _ = try await app.createChoice(album, ["title": ""]) }
        #expect(photo.manyActions.first?.form.first?.type == .date)
    }

    @Test func dates() {
        #expect(ItemDate("1931")?.precision == .year)
        #expect(ItemDate("1931-07")?.precision == .month)
        #expect(ItemDate("1931-07-04")?.precision == .day)
        #expect(ItemDate("2026-10-23T10:00:00+02:00")?.precision == .time)
        #expect(ItemDate("2026-13") == nil && ItemDate("26") == nil && ItemDate("2026-1-2") == nil)
        #expect(ItemDate("1931")! < ItemDate("1931-01")! && ItemDate("1931-12-31")! < ItemDate("1932")!)
    }

    @Test func idIsOneEscapedSegment() {
        #expect(AppClient.path("api/v1/x/{id}", "a/b c") == "api/v1/x/a%2Fb%20c")
        #expect(AppClient.path("api/v1/x/{id}/more", "p1") == "api/v1/x/p1/more")
    }

    @Test func deleteAnswers204AsNil() async throws {
        let host = "views.stub"
        let log = Stub.register(host) { r in r.httpMethod == "DELETE" ? (204, "") : (200, #"{"id":"p1","n":"x"}"#) }
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Stub.self]
        let app = AppClient(base: URL(string: "https://\(host)/app/")!, auth: StaticToken("t"),
                            session: URLSession(configuration: c))
        let del = try JSONDecoder().decode(ViewAction.self, from: Data(
            #"{"id":"delete","label":{"en":"Delete"},"method":"DELETE","path":"api/x/{id}"}"#.utf8))
        #expect(try await app.perform(del, "p1") == nil)
        let r = try #require(log.requests.last)
        #expect(r.url?.absoluteString == "https://\(host)/app/api/x/p1" && r.httpBody == nil)
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    /// Proposed 1.15 (hmkit#244): an action with no `{id}` acts on the entity and its 201 is the
    /// new item; `many: true` acts on the picks, sent as `ids`, and answers `{items}` or 204.
    /// Neither is an item's action, so the detail never offers them.
    @Test func entityAndManyActions() async throws {
        let e = try #require(try Self.doc(#"{"kind":"trip","title":{"en":"T"},"list":{"path":"api/trips"},"detail":{"path":"api/trips/{id}"},"fields":[{"key":"name","type":"text","role":"title"}],"layouts":["list"],"actions":[{"id":"start","label":{"en":"Start a trip"},"method":"POST","path":"api/trips","form":[{"key":"name","type":"text","label":"Name"}]},{"id":"date","label":{"en":"Change date"},"method":"POST","path":"api/trips/date","many":true,"form":[{"key":"start","type":"text","label":"Start"}]},{"id":"edit","label":{"en":"Edit"},"method":"PATCH","path":"api/trips/{id}"}]}"#).entities.first)
        #expect(e.entityActions.map(\.id) == ["start"] && e.manyActions.map(\.id) == ["date"] && e.itemActions.map(\.id) == ["edit"])

        let host = "views.actions"
        final class Seen: @unchecked Sendable { var body: [String: JSONValue] = [:] }
        let seen = Seen()
        let log = Stub.register(host) { r in
            if let st = r.httpBodyStream {
                st.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
                while st.hasBytesAvailable { let n = st.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
                st.close()
                if let o = try? JSONDecoder().decode([String: JSONValue].self, from: d) { seen.body = o }
            }
            if r.url?.path.hasSuffix("/date") == true {
                return (200, #"{"items":[{"id":"t1","name":"A"},{"id":"t2","name":"B"}]}"#)
            }
            return (201, #"{"id":"t9","name":"Lisbon"}"#)
        }
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Stub.self]
        let app = AppClient(base: URL(string: "https://\(host)/app/")!, auth: StaticToken("t"),
                            session: URLSession(configuration: c))
        let made = try #require(try await app.create(e.entityActions[0], ["name": "Lisbon"]))
        #expect(made.id == "t9" && log.requests.last?.httpMethod == "POST")
        #expect(log.requests.last?.url?.absoluteString == "https://\(host)/app/api/trips")
        #expect(seen.body == ["name": "Lisbon"])
        let fresh = try await app.performMany(e.manyActions[0], ["t1", "t2"], ["start": "2026-11-01"])
        #expect(fresh.map(\.id) == ["t1", "t2"])
        #expect(seen.body == ["start": "2026-11-01", "ids": .array(["t1", "t2"])])
    }
}
