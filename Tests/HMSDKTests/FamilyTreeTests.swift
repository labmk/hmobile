import Foundation
import Testing
@testable import HMSDK

/// `custom:hmtree.canvas` (docs/architecture.md): hmtree's live `person` field shape
/// (2026-10-23) and an invented family. Grandparents g1+g2 (father's side) and g3+g4; parents
/// f1+m1 with s1, x (the focus) and s2; h1 is f1's child with someone the reader cannot see.
/// x married w1 and w2: c1, c3 with w1, c2 with w2; c1 and c1p have gc1. "gone" is a partner
/// ref that answers 404.
@Suite struct FamilyTreeTests {
    static let entityJSON = """
    {"kind": "person", "title": {"en": "People"}, "icon": "people",
     "list": {"path": "api/hm/people", "page": "cursor", "search": true},
     "detail": {"path": "api/hm/people/{id}"},
     "fields": [
      {"key": "name", "type": "text", "role": "title"},
      {"key": "life", "type": "text", "role": "subtitle"},
      {"key": "photo", "type": "image", "role": "thumb"},
      {"key": "born", "type": "date", "role": "date"},
      {"key": "at", "type": "geo", "role": "geo"},
      {"key": "sex", "type": "enum", "choices": ["M", "F", "U"]},
      {"key": "parents", "type": "ref", "of": "person", "many": true},
      {"key": "partners", "type": "ref", "of": "person", "many": true},
      {"key": "children", "type": "ref", "of": "person", "many": true}],
     "layouts": ["custom:hmtree.canvas", "list", "gallery", "timeline", "map"]}
    """

    static func entity(_ json: String = entityJSON) throws -> ViewEntity {
        try JSONDecoder().decode(ViewEntity.self, from: Data(json.utf8))
    }

    /// id: (born, parents, partners, children)
    static let family: [String: (String?, [String], [String], [String])] = [
        "g1": ("1920", [], ["g2"], ["f1"]), "g2": ("1922", [], ["g1"], ["f1"]),
        "g3": ("1925", [], ["g4"], ["m1"]), "g4": (nil, [], ["g3"], ["m1"]),
        "f1": ("1950", ["g1", "g2"], ["m1"], ["s1", "x", "s2", "h1"]),
        "m1": ("1952", ["g3", "g4"], ["f1"], ["s1", "x", "s2"]),
        "s1": ("1980", ["f1", "m1"], [], []), "s2": ("1990", ["f1", "m1"], [], []),
        "h1": ("1995", ["f1", "o1"], [], []),
        "x": ("1985", ["f1", "m1"], ["w1", "w2", "gone"], ["c1", "c2", "c3"]),
        "w1": ("1986", [], ["x"], ["c1", "c3"]), "w2": ("1987", [], ["x"], ["c2"]),
        "c1": ("2010", ["x", "w1"], ["c1p"], ["gc1"]), "c3": ("2012", ["x", "w1"], [], []),
        "c2": ("2015", ["w2", "x"], [], []),
        "c1p": ("2009", [], ["c1"], ["gc1"]), "gc1": ("2035", ["c1", "c1p"], [], []),
    ]

    static func item(_ id: String) -> Item? {
        guard let (born, parents, partners, children) = family[id] else { return nil }
        let refs = { (ids: [String]) in JSONValue.array(ids.map { .string("hm://hmtree/person/\($0)") }) }
        return Item(id: id, values: ["name": .string(id.uppercased()), "born": born.map(JSONValue.string) ?? .null,
                                     "parents": refs(parents), "partners": refs(partners), "children": refs(children)])
    }

    static func load(_ focus: String = "x") async throws -> FamilyTree {
        try await FamilyTree.load(focus: focus, app: "hmtree", kind: "person") { id throws(HMError) in
            guard let it = item(id) else { throw HMError.http(404, "no such person") }
            return it
        }
    }

    static func layout(_ t: FamilyTree) -> FamilyLayout {
        FamilyLayout(t, born: { $0.item["born"]?.string })
    }

    @Test func hmtreesPersonOpensOnTheCanvas() throws {
        let e = try Self.entity()
        #expect(FamilyTree.fits(e))
        #expect(e.layout() == .custom(FamilyTree.module))
        #expect(e.drawable() == [.custom("hmtree.canvas"), .list, .gallery, .timeline, .map])
        // Without the module (or without the relations), the next layout, as before.
        #expect(e.layout(modules: []) == .list)
        let other = try Self.entity(Self.entityJSON.replacingOccurrences(of: "\"of\": \"person\"", with: "\"of\": \"place\""))
        #expect(!FamilyTree.fits(other) && other.layout() == .list)
    }

    @Test func refsOfThisAppAndKindOnly() {
        let v = JSONValue.array([.string("hm://hmtree/person/7"), .string("hm://hmtree/person/7"),
                                 .string("hm://hmfoto/photo/1"), .string("hm://hmtree/person/"), .number(3)])
        #expect(FamilyTree.ids(v, app: "hmtree", kind: "person") == ["7"])
        #expect(FamilyTree.ids(.null, app: "hmtree", kind: "person").isEmpty)
    }

    @Test func loadsTheNeighbourhoodAndDropsWhatAnswers404() async throws {
        let t = try await Self.load()
        #expect(Set(t.people.keys) == Set(Self.family.keys))
        #expect(t.people["x"]?.partners == ["w1", "w2", "gone"])
        // From a grandparent: their child, grandchildren and great-grandparents' absent.
        let top = try await Self.load("g1")
        #expect(Set(top.people.keys) == ["g1", "g2", "f1", "m1", "s1", "x", "s2", "h1"])
    }

    @Test func theFocusFailingOrAnExpiredSessionThrows() async throws {
        await #expect(throws: HMError.http(404, "no such person")) { try await Self.load("nobody") }
        await #expect(throws: HMError.unauthenticated("expired")) {
            try await FamilyTree.load(focus: "x", app: "hmtree", kind: "person") { id throws(HMError) in
                if id == "x" { return Self.item(id)! }
                throw HMError.unauthenticated("expired")
            }
        }
    }

    @Test func layoutKeepsCouplesTogetherAndGenerationsOnRows() async throws {
        let l = Self.layout(try await Self.load())
        let card = { (id: String) in l.card(id)!.frame }
        #expect(l.cards.count == Self.family.count)
        #expect(Set(l.cards.map(\.id)).count == l.cards.count)
        // No two cards overlap; everything inside the size.
        for (i, a) in l.cards.enumerated() {
            #expect(a.frame.minX >= 0 && a.frame.minY >= 0 && a.frame.maxX <= l.size.width && a.frame.maxY <= l.size.height)
            for b in l.cards[(i + 1)...] { #expect(!a.frame.intersects(b.frame), "\(a.id) over \(b.id)") }
        }
        // A row per generation.
        let rows: [Int: Set<String>] = Dictionary(grouping: l.cards, by: \.generation).mapValues { Set($0.map(\.id)) }
        #expect(rows[-2] == ["g1", "g2", "g3", "g4"])
        #expect(rows[-1] == ["f1", "m1"])
        #expect(rows[0] == ["s1", "x", "w1", "w2", "s2", "h1"])
        #expect(rows[1] == ["c1", "c1p", "c2", "c3"])
        #expect(rows[2] == ["gc1"])
        for g in -2...1 {
            let ys = Set(l.cards.filter { $0.generation == g }.map(\.frame.minY))
            #expect(ys.count == 1)
        }
        // The remarried person between both partners, each spouse 8 pt away.
        #expect(card("w2").maxX + FamilyLayout.spouseGap == card("x").minX)
        #expect(card("x").maxX + FamilyLayout.spouseGap == card("w1").minX)
        #expect(card("f1").maxX + FamilyLayout.spouseGap == card("m1").minX)
        // Siblings oldest first; the focus' unit among them.
        #expect(card("s1").maxX < card("w2").minX && card("w1").maxX < card("s2").minX && card("s2").maxX < card("h1").minX)
        // w2's child under w2's side, w1's children under w1's side.
        #expect(card("c2").midX < card("c1").midX && card("c1").midX < card("c3").midX)
        // Each child has one connector, from its parents' join dot when they are a couple.
        #expect(l.links.count == 10)
        let dot = CGPoint(x: (card("x").maxX + card("w1").minX) / 2, y: card("x").maxY + FamilyLayout.unionDrop)
        #expect(l.links.contains { $0.from == dot && $0.to == CGPoint(x: card("c1").midX, y: card("c1").minY) })
        #expect(l.dots.contains(dot))
        // h1's other parent is not drawn: the connector starts at f1's card.
        #expect(l.links.contains { $0.from == CGPoint(x: card("f1").midX, y: card("f1").maxY)
                                   && $0.to == CGPoint(x: card("h1").midX, y: card("h1").minY) })
        // Parents centred over the row they head (within the gap between them).
        let parents = card("f1").union(card("m1"))
        let row = l.cards.filter { $0.generation == 0 }.map(\.frame).reduce(card("x")) { $0.union($1) }
        #expect(abs(parents.midX - row.midX) < 1)
    }

    @Test func theWholeFamilyFromTheYoungest() async throws {
        let near = try await Self.load("gc1")
        #expect(near.people["g1"] == nil)
        let all = try await near.whole(app: "hmtree", kind: "person") { id throws(HMError) in
            guard let it = Self.item(id) else { throw HMError.http(404, "no such person") }
            return it
        }
        // Everyone the fixture has; "gone" and "o1" answer 404 and stay out.
        #expect(Set(all.people.keys) == Set(Self.family.keys))
        #expect(all.focus == "gc1")
    }

    @Test func wholeLayoutKeepsCouplesRowsAndConnectors() async throws {
        let near = try await Self.load("gc1")
        let all = try await near.whole(app: "hmtree", kind: "person") { id throws(HMError) in
            guard let it = Self.item(id) else { throw HMError.http(404, "no such person") }
            return it
        }
        let l = FamilyLayout(whole: all, born: { $0.item["born"]?.string })
        let card = { (id: String) in l.card(id)!.frame }
        #expect(l.cards.count == Self.family.count)
        for (i, a) in l.cards.enumerated() {
            #expect(a.frame.minX >= 0 && a.frame.minY >= 0 && a.frame.maxX <= l.size.width && a.frame.maxY <= l.size.height)
            for b in l.cards[(i + 1)...] { #expect(!a.frame.intersects(b.frame), "\(a.id) over \(b.id)") }
        }
        // Generations relative to the focus, every child below each parent drawn.
        #expect(l.card("gc1")!.generation == 0 && l.card("g1")!.generation == -4)
        for (id, f) in Self.family {
            for parent in f.1 where Self.family[parent] != nil { #expect(card(parent).maxY < card(id).minY, "\(parent) over \(id)") }
        }
        // Couples touch; the remarried person between both partners.
        #expect(card("f1").maxX + FamilyLayout.spouseGap == card("m1").minX || card("m1").maxX + FamilyLayout.spouseGap == card("f1").minX)
        #expect(abs(card("x").minX - card("w2").maxX - FamilyLayout.spouseGap) < 0.5 || abs(card("w2").minX - card("x").maxX - FamilyLayout.spouseGap) < 0.5)
        #expect(abs(card("x").minX - card("w1").maxX - FamilyLayout.spouseGap) < 0.5 || abs(card("w1").minX - card("x").maxX - FamilyLayout.spouseGap) < 0.5)
        // One connector per person with a parent drawn; a child sits under its parents' couple.
        #expect(l.links.count == 10)
        let couple = card("c1").union(card("c1p"))
        #expect(couple.minX <= card("gc1").midX && card("gc1").midX <= couple.maxX)
        // hmobile#107: a dot only where a child hangs; families whose spans overlap run on their own lanes.
        for d in l.dots { #expect(l.links.contains { $0.from == d }) }
        let families = Dictionary(grouping: l.links.filter { $0.bend != nil }) { "\($0.from) \($0.to.y)" }.values
        for a in families { for b in families where a[0].from != b[0].from && a[0].to.y == b[0].to.y {
            let span = { (f: [FamilyLayout.Segment]) in (f.map(\.to.x) + [f[0].from.x]).min()!...(f.map(\.to.x) + [f[0].from.x]).max()! }
            if span(a).overlaps(span(b)) { #expect(a[0].bend != b[0].bend) }
        } }
        for s in l.links { if let y = s.bend { #expect(s.from.y < y && y < s.to.y) } }
    }

    @Test func aCoupleWithoutChildrenHasNoDropAndCrowdedLanesMoveTheRowDown() {
        var l = FamilyLayout()
        let used = CGPoint(x: 50, y: 98), idle = CGPoint(x: 300, y: 98)
        l.dots = [used, idle]
        l.bonds = [.init(from: CGPoint(x: 50, y: 32), to: used), .init(from: CGPoint(x: 300, y: 32), to: idle)]
        // Eight families over the same span: eight lanes, more than the gap holds.
        let top = FamilyLayout.cardH + FamilyLayout.layerGap
        l.cards = [.init(id: "k", frame: CGRect(x: 0, y: top, width: 120, height: 64), generation: 1)]
        l.links = (0..<8).map { i in .init(from: CGPoint(x: 50 + CGFloat(i), y: 98), to: CGPoint(x: 400 + CGFloat(i), y: top)) }
        l.prune()
        #expect(l.dots == [used] && l.bonds.count == 1)
        l.route()
        let bends = l.links.compactMap(\.bend)
        #expect(Set(bends).count == 8)
        #expect(bends.max()! <= l.links[0].to.y - FamilyLayout.laneEnd)
        #expect(l.cards[0].frame.minY == l.links[0].to.y && l.cards[0].frame.minY > top)
    }

    @Test func isotonicKeepsOrderAndGaps() {
        let x = FamilyLayout.Builder.isotonic([100, 90, 300], widths: [50, 50, 50], gaps: [0, 10, 10], weights: [1, 1, 1])
        #expect(x[1] - x[0] >= 60 - 0.001 && x[2] - x[1] >= 60 - 0.001)
        // The first two share the pull (65 and 125 average to 95 ± 30), the third is free.
        #expect(abs(x[0] - 65) < 0.001 && abs(x[2] - 300) < 0.001)
        // A wider gap before a unit that shares no parent with the one before it (hmobile#107).
        let y = FamilyLayout.Builder.isotonic([0, 0], widths: [50, 50], gaps: [0, FamilyLayout.familyGap], weights: [1, 1])
        #expect(abs(y[1] - y[0] - 50 - FamilyLayout.familyGap) < 0.001)
    }

    @Test func aPersonAloneAndPhotosWidenTheirCard() async throws {
        let one = FamilyTree(focus: "a", people: ["a": FamilyTree.person(Item(id: "a", values: [:]), app: "hmtree", kind: "person")])
        let l = FamilyLayout(one, hasPhoto: { _ in true })
        #expect(l.cards.count == 1 && l.links.isEmpty && l.bonds.isEmpty)
        #expect(l.cards[0].frame.width == FamilyLayout.cardW)
        #expect(l.size == CGSize(width: FamilyLayout.cardW + 2 * FamilyLayout.margin,
                                 height: FamilyLayout.cardH + 2 * FamilyLayout.margin))
        #expect(FamilyLayout(one).cards[0].frame.width == FamilyLayout.cardWNoPhoto)
    }
}
