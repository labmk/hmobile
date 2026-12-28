import Foundation
import Testing
@testable import HMSDK

@Suite struct ActionFormTests {
    static let person = try! JSONDecoder().decode(ViewEntity.self, from: Data(#"""
    {"kind":"person","title":{"en":"People"},"list":{"path":"p"},"detail":{"path":"p/{id}"},"layouts":["list"],
     "fields":[{"key":"surname","type":"text"},{"key":"address","type":"text"}],
     "actions":[
      {"id":"new","label":{"en":"New"},"method":"POST","path":"p","form":[{"key":"surname","type":"string","label":"Surname"}]},
      {"id":"child","label":{"en":"Child"},"method":"POST","path":"p/{id}/child","form":[{"key":"surname","type":"string","label":"Surname"}]},
      {"id":"edit","label":{"en":"Edit"},"method":"PATCH","path":"p/{id}","form":[{"key":"surname","type":"string","label":"Surname"}]},
      {"id":"confirm","label":{"en":"Confirm"},"method":"POST","path":"p/{id}/c","form":[{"key":"address","type":"string","label":"Address"}]}]}
    """#.utf8))
    static let item = Item(id: "1", values: ["surname": .string("Invented"), "address": .string("Street 1")])

    @Test(arguments: [("child", nil), ("edit", "Invented"), ("confirm", "Street 1")] as [(String, String?)])
    func aFormThatMakesAnotherItemOpensEmpty(_ id: String, _ shown: String?) throws {
        let action = try #require(Self.person.actions.first { $0.id == id })
        let config = action.opening(Self.item, in: Self.person)
        #expect(config.values[action.form[0].key]?.value?.string == shown)
        #expect(action.makesAnother(in: Self.person) == (id == "child"))
    }

    @Test func aBookingWithoutAZoneHasTimesToEdit() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        func times(_ clock: String, _ more: [String: JSONValue] = [:]) -> (String?, String?) {
            let item = Item(id: "1", values: ["day": .string("2026-07-31"), "clock": .string(clock)].merging(more) { _, b in b }).withBookingTimes(in: zone)
            return (item["starts"]?.string, item["ends"]?.string)
        }
        #expect(times("11:45") == ("2026-07-31T11:45:00+02:00", nil))
        #expect(times("23:45 – 01:50+1") == ("2026-07-31T23:45:00+02:00", "2026-08-01T01:50:00+02:00"))
        #expect(times("—") == (nil, nil))
        #expect(times("11:45", ["starts": .string("2026-07-31T11:45:00+01:00")]).0 == "2026-07-31T11:45:00+01:00")
    }
}
