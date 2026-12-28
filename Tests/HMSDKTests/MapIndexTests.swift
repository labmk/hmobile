import Foundation
import Testing
@testable import HMSDK

/// The map index (contract 1.61, hmobile#270) against the pinned mock-hmc: the demo place
/// declares `map.path`; one answer with every placed item and an ETag, 304 to that tag.
@Suite(.serialized) struct MapIndexAgainstMockHMC {
    @Test func indexAnswersEveryPlacedItemThenNotModified() async throws {
        let (m, app) = try await ViewsAgainstMockHMC.start()
        let v = try await ViewsAgainstMockHMC.views(app)
        let place = try #require(v.entity("place"))
        #expect(place.map?.path != nil)
        // An entity without a declared index pages its list, as in 1.60.
        #expect(try await app.mapIndex(try #require(v.entity("note")), etag: nil) == nil)

        guard case .fresh(let index)? = try await app.mapIndex(place, etag: nil) else { Issue.record("no index"); return }
        let tag = try #require(index.etag)
        // The same items the list holds with a geo value, under the entity's own keys.
        var listed: [Item] = []
        var after: String?
        repeat {
            let p = try await app.items(place, after: after)
            listed += p.items; after = p.next
        } while after != nil
        let geo = try #require(place.field(.geo)).key
        let placed = Set(listed.filter { Geo($0[geo]) != nil }.map(\.id))
        let drawn = index.items(for: place)
        #expect(Set(drawn.map(\.id)) == placed && !placed.isEmpty)
        #expect(drawn.allSatisfy { Geo($0[geo]) != nil })

        #expect(try await app.mapIndex(place, etag: tag) == .unchanged)
        #expect(try await app.mapIndex(place, etag: "\"other\"") != .unchanged)
        withExtendedLifetime(m) {}
    }

    @Test func aMapWithoutTheLayoutOrGeoDeclaresNoIndex() throws {
        let json = """
        {"kind":"photo","title":{"en":"P"},"list":{"path":"p"},"detail":{"path":"p/{id}"},
         "fields":[{"key":"at","type":"geo","role":"geo"}],"layouts":["gallery"],"map":{"path":"m"}}
        """
        let e = try JSONDecoder().decode(ViewEntity.self, from: Data(json.utf8))
        #expect(e.map == nil)
    }
}

/// The index as hmedia answers it, in upload order: drawn newest first, undated last, so a
/// pin's face is its newest photo and a place's sheet reads by date.
@Test func mapIndexDrawsNewestFirst() throws {
    let json = """
    {"kind":"photo","title":{"en":"P"},"list":{"path":"p"},"detail":{"path":"p/{id}"},
     "fields":[{"key":"at","type":"geo","role":"geo"},{"key":"taken","type":"date","role":"date"}],"layouts":["map"],"map":{"path":"m"}}
    """
    let e = try JSONDecoder().decode(ViewEntity.self, from: Data(json.utf8))
    let g: JSONValue = .object(["lat": .number(1), "lon": .number(2)])
    func entry(_ id: String, _ date: String?) -> MapIndex.Entry { .init(id: id, geo: g, date: date, thumb: nil) }
    let index = MapIndex(items: [entry("a", "2019-05-01"), entry("b", nil), entry("c", "2024-01-02"), entry("d", "2021-07-30T10:00:00Z"), entry("e", nil)], etag: nil)
    let drawn = index.items(for: e)
    #expect(drawn.map(\.id) == ["c", "d", "a", "b", "e"])
    #expect(drawn[0]["taken"]?.string == "2024-01-02")
}
