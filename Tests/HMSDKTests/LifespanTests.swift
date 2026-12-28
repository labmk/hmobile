import Foundation
import Testing
@testable import HMSDK

/// hmtree's Timeline as lifespans (hmobile#80), on invented dates.
@Suite struct LifespanTests {
    let now = 2026.8

    @Test func bothDatesMakeABar() throws {
        let s = try #require(Lifespan.make(born: ItemDate("1894"), died: ItemDate("1936-11"), now: now))
        #expect(s.end == .died)
        #expect(s.from == 1894.5)
        #expect(abs(s.to - (1936 + 10.5 / 12)) < 1e-9)
    }

    @Test func noDeathIsLivingOnlyWhenRecent() throws {
        let alive = try #require(Lifespan.make(born: ItemDate("1985-06-02"), died: nil, now: now))
        #expect(alive.end == .living)
        #expect(alive.to == now)
        let old = try #require(Lifespan.make(born: ItemDate("1871"), died: nil, now: now))
        #expect(old.end == .unknown)
        #expect(old.to == old.from)
    }

    @Test func deathOnlyAndNothing() throws {
        #expect(Lifespan.make(born: nil, died: ItemDate("1942"), now: now)?.end == .deathOnly)
        #expect(Lifespan.make(born: nil, died: nil, now: now) == nil)
    }

    @Test func aDeathBeforeTheBirthIsNotNegative() throws {
        let s = try #require(Lifespan.make(born: ItemDate("1950"), died: ItemDate("1940"), now: now))
        #expect(s.to == s.from)
    }

    @Test func axisIsWholeDecades() {
        let spans = [Lifespan(from: 1894.5, to: 1936.9, end: .died), Lifespan(from: 1985.4, to: now, end: .living)]
        #expect(Lifespan.axis(spans, now: now) == 1890...2030)
        #expect(Lifespan.axis([], now: now) == 2016...2026)
    }

    @Test func ticksKeepRoomForLabels() {
        #expect(Lifespan.ticks(1890...2030, width: 300) == [1900, 1925, 1950, 1975, 2000, 2025])
        #expect(Lifespan.ticks(1890...2030, width: 120) == [1900, 1950, 2000])
        #expect(Lifespan.ticks(1890...2030, width: 60) == [1900, 2000])
        #expect(Lifespan.ticks(1990...2030, width: 300) == [1990, 2000, 2010, 2020, 2030])
    }

    @Test func spanEndIsTheSecondDateField() throws {
        let e = try JSONDecoder().decode(ViewEntity.self, from: Data("""
        {"kind": "person", "title": {"en": "People"}, "icon": "people",
         "list": {"path": "api/hm/people", "page": "cursor"},
         "detail": {"path": "api/hm/people/{id}"},
         "fields": [{"key": "name", "type": "text", "role": "title"},
                    {"key": "born", "type": "date", "role": "date"},
                    {"key": "died", "type": "date"}],
         "layouts": ["timeline"]}
        """.utf8))
        #expect(e.spanEnd?.key == "died")
        let photo = try JSONDecoder().decode(ViewEntity.self, from: Data("""
        {"kind": "item", "title": {"en": "Photos"}, "icon": "photo",
         "list": {"path": "api/hm/items", "page": "cursor"},
         "detail": {"path": "api/hm/items/{id}"},
         "fields": [{"key": "name", "type": "text", "role": "title"},
                    {"key": "taken", "type": "date", "role": "date"},
                    {"key": "added", "type": "datetime"}],
         "layouts": ["timeline"]}
        """.utf8))
        #expect(photo.spanEnd == nil)
    }
}
