import Foundation
import Testing
@testable import HMSDK

@Suite struct WebFamilyLayoutTests {
    // Connected cousin families deliberately list the right family's children first by age.
    // A separate unit also exercises ELK's component packing. All people are invented.
    static let fixture = Data("""
    {"people":[{"id":1,"birth_y":1920},{"id":2,"birth_y":1921},
      {"id":10,"birth_y":1950,"photo":1},{"id":11,"birth_y":1951},
      {"id":20,"birth_y":1952},{"id":21,"birth_y":1953},
      {"id":40,"birth_y":1980},{"id":41,"birth_y":1981},
      {"id":30,"birth_y":1982},{"id":31,"birth_y":1983},{"id":99}],
     "unions":[{"id":0,"a_id":1,"b_id":2,"children":[10,20]},
      {"id":1,"a_id":10,"b_id":11,"children":[30,31]},
      {"id":2,"a_id":20,"b_id":21,"children":[40,41]}]}
    """.utf8)

    @Test func matchesTheCanonicalWebOutputAndKeepsFamiliesInOrder() throws {
        let layout = try WebFamilyLayout.layout(Self.fixture, scale: 1)
        // Golden coordinates produced by the pinned web computeLayout + ELK, before the
        // native bridge was written. A uniform outer margin does not change web geometry.
        let expected: [String: (Double, Double, Double)] = [
            "1": (213.33333333333331,178,120), "2": (341.3333333333333,178,120),
            "10": (12,344,184), "11": (204,344,120),
            "20": (375.3333333333333,344,120), "21": (503.3333333333333,344,120),
            "30": (26,510,120), "31": (190,510,120),
            "40": (357.33333333333337,510,120), "41": (521.3333333333334,510,120),
            "99": (12,12,120)
        ]
        #expect(layout.cards.count == expected.count)
        for card in layout.cards {
            let gold = try #require(expected[card.id])
            #expect(abs(card.frame.minX - FamilyLayout.margin - gold.0) < 0.001)
            #expect(abs(card.frame.minY - FamilyLayout.margin - gold.1) < 0.001)
            #expect(card.frame.width == gold.2 && card.frame.height == 64)
        }
        let rect = { (id: String) in layout.card(id)!.frame }
        #expect(rect("10").minY == rect("20").minY)
        #expect(rect("10").maxX < rect("20").minX)
        #expect(rect("31").maxX < rect("40").minX)
        #expect(rect("11").minX - rect("10").maxX == 8)
        #expect(rect("31").minX - rect("30").maxX == 44)
        #expect(rect("30").minY - rect("10").maxY == 102)
        #expect(layout.bonds.contains { $0.from.x == $0.to.x && $0.from.y == rect("10").midY })
        for (i, a) in layout.cards.enumerated() {
            for b in layout.cards.dropFirst(i + 1) { #expect(!a.frame.intersects(b.frame)) }
        }
        // Each family's horizontal connector interval is disjoint from the other family's.
        let children = layout.links.filter { $0.to.y == rect("30").minY }
        let families = Dictionary(grouping: children, by: \.from.x).values.sorted { $0[0].from.x < $1[0].from.x }
        #expect(families.count == 2)
        if families.count == 2 {
            let span = { (links: [FamilyLayout.Segment]) in links.flatMap { [$0.from.x, $0.to.x] } }
            #expect(span(families[0]).max()! < span(families[1]).min()!)
        }
    }

    @Test func emptyGraphAndMalformedGraph() throws {
        #expect(try WebFamilyLayout.layout(Data("{\"people\":[],\"unions\":[]}".utf8)).cards.isEmpty)
        #expect(throws: HMError.self) { try WebFamilyLayout.layout(Data("{}".utf8)) }
    }

    @Test func aChildlessMarriageHasNoDanglingDot() throws {
        let data = Data("{\"people\":[{\"id\":1},{\"id\":2}],\"unions\":[{\"id\":1,\"a_id\":1,\"b_id\":2,\"children\":[]}] }".utf8)
        let layout = try WebFamilyLayout.layout(data)
        #expect(layout.cards.count == 2 && layout.bonds.count == 1)
        #expect(layout.dots.isEmpty && layout.links.isEmpty)
    }

    @Test func membershipComesFromTheSelectedGraphIncludingDisconnectedPeople() async throws {
        let tree = try await WebFamilyLayout.people(Self.fixture, focus: "10", app: "hmtree", kind: "person") { id throws(HMError) in
            Item(id: id, values: ["name": .string("Invented person")])
        }
        #expect(tree.people.count == 11)
        #expect(tree.people["99"] != nil)
        #expect(tree.people["999"] == nil)
    }

    @Test func aPersonDeletedAfterTheGraphWasReadIsLeftOut() async throws {
        let gone: @Sendable (String) async throws(HMError) -> Item = { id throws(HMError) in
            if id == "30" { throw .http(404, "no such person") }
            return Item(id: id, values: [:])
        }
        let read = try await WebFamilyLayout.people(Self.fixture, focus: "10", app: "hmtree", kind: "person", fetch: gone)
        #expect(read.people.count == 10 && read.people["30"] == nil)
        // Deleted here and still waiting to be sent: not asked for at all.
        let here = try await WebFamilyLayout.people(Self.fixture, focus: "10", app: "hmtree", kind: "person", removed: ["30", "10"], fetch: gone)
        #expect(here.people.count == 9)
        let less = try #require(WebFamilyLayout.leaving(out: ["30"], of: Self.fixture))
        #expect(try WebFamilyLayout.layout(less).card("30") == nil)
    }

    @Test func aPersonWhoCannotBeReadIsAnError() async throws {
        await #expect(throws: HMError.transport("offline")) {
            try await WebFamilyLayout.people(Self.fixture, focus: "10", app: "hmtree", kind: "person") { id throws(HMError) in
                if id == "30" { throw .transport("offline") }
                return Item(id: id, values: [:])
            }
        }
    }

    @Test func defaultMatchesTheWebAppsFirstTextSizeStep() throws {
        let layout = try WebFamilyLayout.layout(Self.fixture)
        let parent = try #require(layout.card("10"))
        let spouse = try #require(layout.card("11"))
        let child = try #require(layout.card("30"))
        #expect(parent.frame.width == 210 && parent.frame.height == 73)
        #expect(spouse.frame.width == 137 && spouse.frame.height == 73)
        #expect(child.frame.minY - parent.frame.maxY == 117)
        #expect(spouse.frame.minX - parent.frame.maxX == 8)
    }
}
