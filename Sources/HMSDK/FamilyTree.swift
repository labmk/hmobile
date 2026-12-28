import CoreGraphics
import Foundation

// `custom:hmtree.canvas` (hmobile#7, M3): hmtree's family tree, drawn natively. hmtree's web
// canvas lays out the whole family; the contract serves one person per request (refs are only on
// the detail), so the client draws the neighbourhood of one focus person instead: grandparents,
// parents, siblings, partners, children and grandchildren. The geometry follows the web canvas
// (hmtree `web/src/layout.ts`): the couple is the unit of layout, so spouses touch and siblings
// are merely near; a remarried person sits between both partners; a join dot below each couple
// and an orthogonal connector from it to each child. Plan: docs/architecture.md.

/// One person of the tree: the detail item and its relations, as ids of the same kind.
public struct FamilyPerson: Sendable, Equatable {
    public let item: Item
    public let parents: [String]
    public let partners: [String]
    public let children: [String]
    public var id: String { item.id }
}

public struct FamilyTree: Sendable, Equatable {
    /// The module name after `custom:` in the app's layouts.
    public static let module = "hmtree.canvas"
    static let relations = ["parents", "partners", "children"]

    /// The entity carries what the canvas reads: `parents`, `partners` and `children`, refs of
    /// its own kind. hmtree's `person` does; any other entity naming the module without them
    /// falls back to its next layout.
    public static func fits(_ e: ViewEntity) -> Bool {
        relations.allSatisfy { k in
            e.fields.contains { $0.key == k && $0.type == .ref && $0.of == e.kind }
        }
    }

    public let focus: String
    public let people: [String: FamilyPerson]

    public init(focus: String, people: [String: FamilyPerson]) {
        self.focus = focus
        self.people = people
    }

    /// `hm://<app>/<kind>/<id>` refs of this app and kind, as ids; anything else is dropped.
    public static func ids(_ v: JSONValue?, app: String, kind: String) -> [String] {
        guard case .array(let a)? = v else { return [] }
        let prefix = "hm://\(app)/\(kind)/"
        var seen = Set<String>()
        return a.compactMap(\.string).compactMap { s in
            guard s.hasPrefix(prefix) else { return nil }
            let id = String(s.dropFirst(prefix.count))
            return !id.isEmpty && !id.contains("/") && seen.insert(id).inserted ? id : nil
        }
    }

    public static func person(_ item: Item, app: String, kind: String) -> FamilyPerson {
        FamilyPerson(item: item, parents: ids(item["parents"], app: app, kind: kind),
                     partners: ids(item["partners"], app: app, kind: kind),
                     children: ids(item["children"], app: app, kind: kind))
    }

    /// The neighbourhood of `focus`, read in three waves of concurrent detail requests (at most
    /// `parallel` in flight, `limit` people in all). A relative that fails (404: outside the
    /// reader's trees) is left out; the focus failing, or the session expiring, throws.
    public static func load(focus: String, app: String, kind: String, limit: Int = 60, parallel: Int = 6,
                            fetch: @escaping @Sendable (String) async throws(HMError) -> Item)
        async throws(HMError) -> FamilyTree
    {
        let me = person(try await fetch(focus), app: app, kind: kind)
        var people = [focus: me]
        func wave(_ ids: [String]) async throws(HMError) {
            var want: [String] = []
            for id in ids where people[id] == nil && !want.contains(id) { want.append(id) }
            want = Array(want.prefix(max(0, limit - people.count)))
            for (id, it) in try await batch(want, parallel: parallel, fetch: fetch) {
                people[id] = person(it, app: app, kind: kind)
            }
        }
        // Partners, parents, children; then grandparents, siblings, children's partners, grandchildren.
        try await wave(me.partners + me.parents + me.children)
        let parents = me.parents.compactMap { people[$0] }
        let children = me.children.compactMap { people[$0] }
        try await wave(parents.flatMap(\.parents) + parents.flatMap(\.children)
                       + children.flatMap(\.partners) + children.flatMap(\.children))
        return FamilyTree(focus: focus, people: people)
    }

    /// Everyone reachable from the people loaded, through parents, partners and children: the
    /// whole family, as hmtree's web canvas draws it ("the tree is not
    /// full, just a fraction"). The views serve one person per request, so this reads the
    /// family a generation of relatives at a time; `limit` stops a reader of a very large
    /// deployment from reading it all. Relatives that fail (404) are left out, as in `load`.
    public func whole(app: String, kind: String, limit: Int = 1500, parallel: Int = 8,
                      fetch: @escaping @Sendable (String) async throws(HMError) -> Item)
        async throws(HMError) -> FamilyTree
    {
        var people = self.people
        var tried = Set(people.keys)
        while people.count < limit {
            var want = Set<String>()
            for p in people.values {
                for id in p.parents + p.partners + p.children where !tried.contains(id) { want.insert(id) }
            }
            if want.isEmpty { break }
            let next = Array(want.sorted().prefix(limit - people.count))
            tried.formUnion(next)
            for (id, it) in try await Self.batch(next, parallel: parallel, fetch: fetch) {
                people[id] = Self.person(it, app: app, kind: kind)
            }
        }
        return FamilyTree(focus: focus, people: people)
    }

    /// `ids` read at most `parallel` at a time; the ones that answered. An expired session throws.
    static func batch(_ ids: [String], parallel: Int,
                      fetch: @escaping @Sendable (String) async throws(HMError) -> Item)
        async throws(HMError) -> [(String, Item)]
    {
        try await gather(ids, parallel: parallel, fetch: fetch).found
    }

    /// As `batch`, with why each of the others did not answer.
    static func gather(_ ids: [String], parallel: Int,
                       fetch: @escaping @Sendable (String) async throws(HMError) -> Item)
        async throws(HMError) -> (found: [(String, Item)], failed: [String: HMError])
    {
        var out: [(String, Item)] = []
        var failed: [String: HMError] = [:]
        var i = 0
        while i < ids.count {
            let slice = ids[i..<min(i + parallel, ids.count)]
            i += parallel
            let got = await withTaskGroup(of: (String, Result<Item, HMError>).self) { g in
                for id in slice {
                    // No typed throws inside the child task: `do throws(HMError)` around an
                    // async typed-throws closure in a task group aborts with "pure virtual
                    // function called" under -O (Release on mkphone, 2026-10-24).
                    g.addTask { (id, await Self.attempt(fetch, id)) }
                }
                var all: [(String, Result<Item, HMError>)] = []
                for await r in g { all.append(r) }
                return all
            }
            for (id, r) in got {
                switch r {
                case .success(let it): out.append((id, it))
                case .failure(.unauthenticated(let why)): throw .unauthenticated(why)
                case .failure(let why): failed[id] = why
                }
            }
        }
        return (out, failed)
    }

    /// One fetch as a Result, outside the child task's closure (see the task group in `load`).
    static func attempt(_ fetch: @Sendable (String) async throws(HMError) -> Item, _ id: String) async -> Result<Item, HMError> {
        do { return .success(try await fetch(id)) } catch { return .failure(error) }
    }
}

// MARK: layout

/// Where everything goes, in points, origin top-left. Cards are rects; `bonds` are straight
/// strokes (a marriage between adjacent cards, and the stem down to its join dot); `links` run
/// from a join dot (or a lone parent's card) to a child's top, and the drawer routes them as
/// rounded orthogonal steps, as the web canvas does.
public struct FamilyLayout: Sendable, Equatable {
    public struct Card: Sendable, Equatable, Identifiable {
        public let id: String
        public let frame: CGRect
        /// -2 grandparents … 0 the focus' row … +2 grandchildren.
        public let generation: Int
    }
    public struct Segment: Sendable, Equatable {
        public let from: CGPoint
        public let to: CGPoint
        /// Where a connector runs across: its family's own lane between the two rows, so the
        /// children of different couples do not hang off one shared line (hmobile#107). Nil for a
        /// bond, and for a connector that goes straight down.
        public var bend: CGFloat? = nil
    }

    public var cards: [Card] = []
    public var bonds: [Segment] = []
    public var dots: [CGPoint] = []
    public var links: [Segment] = []
    public var size: CGSize = .zero

    init() {}

    public func card(_ id: String) -> Card? { cards.first { $0.id == id } }

    // The web canvas' numbers (hmtree layout.ts): a 64 pt card, 184 wide with a photograph and
    // 120 without (no empty frame); spouses 8 apart; the generation gap tied to the card
    // (max(96, 64 × 1.6)); the join dot 34 below the couple.
    public static let cardH: CGFloat = 64
    public static let cardW: CGFloat = 184
    public static let cardWNoPhoto: CGFloat = 120
    public static let spouseGap: CGFloat = 8
    public static let siblingGap: CGFloat = 24
    /// Between neighbours that share no parent, so one family reads apart from the next (hmobile#107).
    public static let familyGap: CGFloat = 56
    /// Connector lanes between two rows: the first one this far below the join dot, the next ones
    /// this far apart, the last at least `laneEnd` above the children; a row that needs more lanes
    /// than fit is moved down.
    public static let laneStart: CGFloat = 10
    public static let laneGap: CGFloat = 8
    public static let laneEnd: CGFloat = 14
    public static let layerGap: CGFloat = 102
    public static let unionDrop: CGFloat = 34
    public static let margin: CGFloat = 40

    /// `hasPhoto` decides a card's width; `born` (a §13 date, which sorts as text) orders
    /// siblings and children, oldest first.
    public init(_ tree: FamilyTree, hasPhoto: @escaping (FamilyPerson) -> Bool = { _ in false },
                born: @escaping (FamilyPerson) -> String? = { _ in nil }) {
        var b = Builder(tree: tree, hasPhoto: hasPhoto, born: born)
        self = b.run()
    }

    /// Everyone in `tree`, in generations, as hmtree's web canvas lays out the whole family
    /// (`FamilyTree.whole`); the neighbourhood layout above is what shows while it loads.
    public init(whole tree: FamilyTree, hasPhoto: @escaping (FamilyPerson) -> Bool = { _ in false },
                born: @escaping (FamilyPerson) -> String? = { _ in nil }) {
        var b = Builder(tree: tree, hasPhoto: hasPhoto, born: born)
        self = b.runWhole()
    }

    /// A couple, or a person alone: `members` left to right with the person whose unit it is
    /// (`hub`) in the middle; `kids` are units one generation down.
    struct Unit {
        var hub: String
        var members: [String]
        var kids: [Unit] = []
    }

    struct Builder {
        let tree: FamilyTree
        let hasPhoto: (FamilyPerson) -> Bool
        let born: (FamilyPerson) -> String?
        var out = FamilyLayout()
        var claimed = Set<String>()
        var frames: [String: CGRect] = [:]

        func p(_ id: String) -> FamilyPerson? { tree.people[id] }
        func width(_ id: String) -> CGFloat { p(id).map { hasPhoto($0) ? cardW : cardWNoPhoto } ?? cardWNoPhoto }
        func y(_ gen: Int) -> CGFloat { CGFloat(gen) * (cardH + layerGap) }

        /// Oldest first; undated after, then by id, so the order is stable.
        func ordered(_ ids: [String]) -> [String] {
            ids.sorted { a, b in
                switch (p(a).flatMap(born), p(b).flatMap(born)) {
                case let (x?, y?) where x != y: x < y
                case (_?, nil): true
                case (nil, _?): false
                default: a < b
                }
            }
        }

        /// The person with the partners not yet drawn elsewhere: one beside, two either side
        /// (the remarried person in the middle, hmtree layout.ts), more alternating.
        mutating func unit(_ id: String, partners: Bool, depth: Int) -> Unit {
            claimed.insert(id)
            var left: [String] = [], right: [String] = []
            if partners, let me = p(id) {
                for (i, q) in me.partners.filter({ p($0) != nil && !claimed.contains($0) }).enumerated() {
                    claimed.insert(q)
                    if i % 2 == 0 { right.append(q) } else { left.insert(q, at: 0) }
                }
            }
            var u = Unit(hub: id, members: left + [id] + right)
            guard depth > 0, let me = p(id) else { return u }
            let kids = ordered(me.children.filter { p($0) != nil && !claimed.contains($0) })
            // Grouped by the other parent, left partner's children first, so connectors do not cross.
            let members = u.members
            let rank = kids.map { k -> Int in
                let other = tree.people[k]?.parents.first { $0 != id }
                return other.flatMap { members.firstIndex(of: $0) } ?? members.firstIndex(of: id)!
            }
            let sorted = kids.indices.sorted { a, b in
                rank[a] != rank[b] ? rank[a] < rank[b] : a < b
            }.map { kids[$0] }
            for k in sorted { claimed.insert(k) }
            u.kids = sorted.map { unit($0, partners: depth > 1, depth: depth - 1) }
            return u
        }

        func cardsWidth(_ u: Unit) -> CGFloat {
            u.members.map(width).reduce(0, +) + spouseGap * CGFloat(u.members.count - 1)
        }
        func span(_ units: [Unit]) -> CGFloat {
            units.map(block).reduce(0, +) + siblingGap * CGFloat(max(0, units.count - 1))
        }
        func block(_ u: Unit) -> CGFloat { max(cardsWidth(u), span(u.kids)) }

        mutating func card(_ id: String, x: CGFloat, gen: Int) {
            let r = CGRect(x: x, y: y(gen), width: width(id), height: cardH)
            frames[id] = r
            out.cards.append(Card(id: id, frame: r, generation: gen))
        }

        /// The members side by side from `x`, with a bond and a join dot between each pair.
        mutating func members(_ ids: [String], x: CGFloat, gen: Int) {
            var cx = x
            for (i, id) in ids.enumerated() {
                card(id, x: cx, gen: gen)
                cx += width(id) + spouseGap
                if i > 0, let a = frames[ids[i - 1]], let b = frames[id] {
                    let mid = (a.maxX + b.minX) / 2, bondY = a.midY
                    out.bonds.append(Segment(from: CGPoint(x: a.maxX, y: bondY), to: CGPoint(x: b.minX, y: bondY)))
                    out.bonds.append(Segment(from: CGPoint(x: mid, y: bondY), to: dot(a, b)))
                    out.dots.append(dot(a, b))
                }
            }
        }

        func dot(_ a: CGRect, _ b: CGRect) -> CGPoint {
            CGPoint(x: (a.maxX + b.minX) / 2, y: a.maxY + unionDrop)
        }

        /// Where a child's connector starts: the join dot of its two parents when they are
        /// adjacent cards, else the bottom of whichever parent is drawn.
        func source(of child: String) -> CGPoint? {
            let ps = p(child)?.parents.compactMap { id in frames[id].map { (id, $0) } } ?? []
            let rects = ps.map(\.1).sorted { $0.minX < $1.minX }
            if rects.count >= 2 {
                for i in 1..<rects.count where rects[i].minX - rects[i - 1].maxX <= spouseGap + 0.5
                    && abs(rects[i].minY - rects[i - 1].minY) < 0.5 {
                    return dot(rects[i - 1], rects[i])
                }
            }
            return rects.first.map { CGPoint(x: $0.midX, y: $0.maxY) }
        }

        mutating func link(to child: String) {
            guard let from = source(of: child), let r = frames[child] else { return }
            out.links.append(Segment(from: from, to: CGPoint(x: r.midX, y: r.minY)))
        }

        /// A unit and everything below it inside `[x, x + block)`, centred.
        mutating func place(_ u: Unit, x: CGFloat, gen: Int) {
            let w = block(u)
            members(u.members, x: x + (w - cardsWidth(u)) / 2, gen: gen)
            var kx = x + (w - span(u.kids)) / 2
            for k in u.kids {
                place(k, x: kx, gen: gen + 1)
                link(to: k.hub)
                kx += block(k) + siblingGap
            }
        }

        mutating func run() -> FamilyLayout {
            guard let me = p(tree.focus) else { return out }
            // The parents and the grandparents above them are claimed first, so a cousin
            // marriage or a parent who is also a partner is drawn once, where it is an ancestor.
            let parents = me.parents.filter { p($0) != nil && $0 != tree.focus }
            claimed.insert(tree.focus)
            parents.forEach { claimed.insert($0) }
            let grand: [[String]] = parents.map { id in
                (p(id)?.parents ?? []).filter { p($0) != nil && !claimed.contains($0) }
            }
            grand.joined().forEach { claimed.insert($0) }
            claimed.remove(tree.focus)

            // Row 0: the focus' unit among the siblings, oldest first.
            let focusUnit = unit(tree.focus, partners: true, depth: 2)
            let siblings = parents.flatMap { p($0)?.children ?? [] }
                .filter { p($0) != nil && !claimed.contains($0) }
            var row = [focusUnit]
            for s in siblings where !claimed.contains(s) {
                row.append(unit(s, partners: false, depth: 0))
            }
            let order = ordered(row.map(\.hub))
            row.sort { order.firstIndex(of: $0.hub)! < order.firstIndex(of: $1.hub)! }
            var x: CGFloat = 0
            for u in row {
                place(u, x: x, gen: 0)
                x += block(u) + siblingGap
            }
            let rowMid = (x - siblingGap) / 2

            // Parents centred over their children; each parent's parents above them, the two
            // couples side by side, centred over the parents.
            guard !parents.isEmpty else { return finish() }
            let pw = parents.map(width).reduce(0, +) + spouseGap * CGFloat(parents.count - 1)
            members(parents, x: rowMid - pw / 2, gen: -1)
            for u in row where parents.contains(where: { p(u.hub)?.parents.contains($0) ?? false }) {
                link(to: u.hub)
            }
            let couples = grand.filter { !$0.isEmpty }
            if !couples.isEmpty {
                let widths = couples.map { c in c.map(width).reduce(0, +) + spouseGap * CGFloat(c.count - 1) }
                let total = widths.reduce(0, +) + siblingGap * CGFloat(couples.count - 1)
                // One couple sits over its own child; two share the space over both parents.
                var gx: CGFloat
                if couples.count == 1, let i = grand.firstIndex(where: { !$0.isEmpty }), let r = frames[parents[i]] {
                    gx = r.midX - total / 2
                } else {
                    gx = rowMid - total / 2
                }
                for (c, w) in zip(couples, widths) {
                    members(c, x: gx, gen: -2)
                    gx += w + siblingGap
                }
                for id in parents { link(to: id) }
            }
            return finish()
        }

        /// Join dots without a child drawn under them dropped, connectors given lanes, then
        /// shifted so everything sits inside a margin from the origin.
        mutating func finish() -> FamilyLayout {
            guard !out.cards.isEmpty else { return out }
            out.prune()
            out.route()
            let all = out.cards.map(\.frame).reduce(out.cards[0].frame) { $0.union($1) }
            let dx = margin - all.minX, dy = margin - all.minY
            func m(_ pt: CGPoint) -> CGPoint { CGPoint(x: pt.x + dx, y: pt.y + dy) }
            out.cards = out.cards.map { Card(id: $0.id, frame: $0.frame.offsetBy(dx: dx, dy: dy), generation: $0.generation) }
            out.bonds = out.bonds.map { Segment(from: m($0.from), to: m($0.to)) }
            out.links = out.links.map { Segment(from: m($0.from), to: m($0.to), bend: $0.bend.map { $0 + dy }) }
            out.dots = out.dots.map(m)
            out.size = CGSize(width: all.width + 2 * margin, height: all.height + 2 * margin)
            return out
        }
    }
}

// MARK: the whole family

extension FamilyLayout.Builder {
    /// The whole family in layers, the way hmtree's web canvas has ELK lay it out (layered, the
    /// couple as the unit): generations from the focus (a parent one up, a child one down, a
    /// partner level; then a child is pushed below every parent and partners onto one row), the
    /// couples of each generation as units with the most-married person in the middle, units
    /// ordered by sweeps that sort each row by where its parents (going down) or children
    /// (going up) are, and placed by passes that pull each unit under its parents' join dot or
    /// over its children, the overlaps resolved by isotonic regression (the closest placement
    /// that keeps the row's order and gaps). ELK itself is JavaScript; this is enough of it for
    /// a family of a few hundred.
    mutating func runWhole() -> FamilyLayout {
        guard p(tree.focus) != nil else { return out }
        let ids = tree.people.keys.sorted()
        let gen = generations(ids)

        // Couples: the most-married first, so a person with two partners is the middle of one unit.
        var unitOf: [String: Int] = [:]
        var members: [[String]] = []
        let busiest = ids.sorted { a, b in
            let (x, y) = (p(a)?.partners.count ?? 0, p(b)?.partners.count ?? 0)
            return x != y ? x > y : a < b
        }
        for id in busiest where unitOf[id] == nil {
            var left: [String] = [], right: [String] = []
            let partners = (p(id)?.partners ?? []).filter { p($0) != nil && unitOf[$0] == nil && $0 != id && gen[$0] == gen[id] }
            for (i, q) in ordered(partners).enumerated() {
                if i % 2 == 0 { right.append(q) } else { left.insert(q, at: 0) }
            }
            let m = left + [id] + right
            for x in m { unitOf[x] = members.count }
            members.append(m)
        }
        let row = members.map { gen[$0[0]] ?? 0 }
        let rows = Array(Set(row)).sorted()
        var layers = rows.map { g in members.indices.filter { row[$0] == g } }

        // Order: the top row oldest first, then sweeps by the parents' and the children's places.
        if !layers.isEmpty {
            let oldest = ordered(layers[0].map { members[$0][0] })
            layers[0].sort { oldest.firstIndex(of: members[$0][0])! < oldest.firstIndex(of: members[$1][0])! }
        }
        func parents(_ u: Int) -> [Int] {
            members[u].flatMap { p($0)?.parents ?? [] }.compactMap { unitOf[$0] }.filter { row[$0] < row[u] }
        }
        func children(_ u: Int) -> [Int] {
            members[u].flatMap { p($0)?.children ?? [] }.compactMap { unitOf[$0] }.filter { row[$0] > row[u] }
        }
        var pos = [Double](repeating: 0, count: members.count)
        func index() { for l in layers { for (i, u) in l.enumerated() { pos[u] = Double(i) } } }
        func sortBy(_ l: Int, _ near: (Int) -> [Int]) {
            let key = layers[l].map { u -> Double in
                let n = near(u)
                return n.isEmpty ? pos[u] : n.map { pos[$0] }.reduce(0, +) / Double(n.count)
            }
            let order = layers[l].indices.sorted { key[$0] != key[$1] ? key[$0] < key[$1] : pos[layers[l][$0]] < pos[layers[l][$1]] }
            layers[l] = order.map { layers[l][$0] }
            for (i, u) in layers[l].enumerated() { pos[u] = Double(i) }
        }
        index()
        for _ in 0..<6 {
            for l in layers.indices.dropFirst() { sortBy(l, parents) }
            for l in layers.indices.reversed().dropFirst() { sortBy(l, children) }
        }
        for l in layers.indices.dropFirst() { sortBy(l, parents) }

        // A couple whose two sides both have parents drawn: each side towards its own parents.
        for u in members.indices where members[u].count == 2 {
            let side = members[u].map { m -> Double? in
                let ps = (p(m)?.parents ?? []).compactMap { unitOf[$0] }
                return ps.isEmpty ? nil : ps.map { pos[$0] }.reduce(0, +) / Double(ps.count)
            }
            if let a = side[0], let b = side[1], a > b { members[u].reverse() }
        }

        // Places: packed, then pulled under parents and over children a few times.
        let width = members.map { m in m.map(self.width).reduce(0, +) + FamilyLayout.spouseGap * CGFloat(m.count - 1) }
        var x = [CGFloat](repeating: 0, count: members.count)
        /// The gap before each unit of a row: siblings close, unrelated families apart.
        func gaps(_ l: [Int]) -> [CGFloat] {
            l.indices.map { i in
                guard i > 0 else { return 0 }
                return Set(parents(l[i - 1])).isDisjoint(with: parents(l[i])) ? FamilyLayout.familyGap : FamilyLayout.siblingGap
            }
        }
        for l in layers {
            var at: CGFloat = 0
            for (u, g) in zip(l, gaps(l)) { at += g; x[u] = at; at += width[u] }
        }
        /// Where member `m` of unit `u` starts, from the unit's left edge.
        func offset(_ u: Int, _ m: String) -> CGFloat {
            var at: CGFloat = 0
            for q in members[u] { if q == m { return at }; at += self.width(q) + FamilyLayout.spouseGap }
            return 0
        }
        func centre(_ id: String) -> CGFloat? {
            guard let u = unitOf[id] else { return nil }
            return x[u] + offset(u, id) + self.width(id) / 2
        }
        /// A child's connector start: its parents' join dot when they are side by side in one
        /// unit, else the middle of the parents drawn.
        func source(_ child: String) -> CGFloat? {
            let ps = (p(child)?.parents ?? []).filter { unitOf[$0] != nil }
            if ps.count >= 2, let u = unitOf[ps[0]], unitOf[ps[1]] == u,
               let i = members[u].firstIndex(of: ps[0]), let j = members[u].firstIndex(of: ps[1]), abs(i - j) == 1 {
                let a = members[u][min(i, j)]
                return x[u] + offset(u, a) + self.width(a) + FamilyLayout.spouseGap / 2
            }
            let cs = ps.compactMap(centre)
            return cs.isEmpty ? nil : cs.reduce(0, +) / CGFloat(cs.count)
        }
        func settle(_ l: Int, _ want: (Int) -> CGFloat?) {
            let us = layers[l]
            let wanted = us.map(want)
            let target = us.indices.map { wanted[$0] ?? x[us[$0]] }
            let weight = wanted.map { $0 == nil ? 0.2 : 1.0 }
            let placed = Self.isotonic(target, widths: us.map { width[$0] }, gaps: gaps(us), weights: weight)
            for (i, u) in us.enumerated() { x[u] = placed[i] }
        }
        func underParents(_ u: Int) -> CGFloat? {
            let lefts = members[u].compactMap { m in source(m).map { $0 - offset(u, m) - self.width(m) / 2 } }
            return lefts.isEmpty ? nil : lefts.reduce(0, +) / CGFloat(lefts.count)
        }
        func overChildren(_ u: Int) -> CGFloat? {
            let kids = members[u].flatMap { p($0)?.children ?? [] }.filter { unitOf[$0].map { row[$0] > row[u] } ?? false }
            let lefts = Set(kids).sorted().compactMap { c -> CGFloat? in
                guard let s = source(c), let cc = centre(c) else { return nil }
                return x[u] + (cc - s)
            }
            return lefts.isEmpty ? nil : lefts.reduce(0, +) / CGFloat(lefts.count)
        }
        for _ in 0..<8 {
            for l in layers.indices.dropFirst() { settle(l, underParents) }
            for l in layers.indices.reversed().dropFirst() { settle(l, overChildren) }
        }
        for l in layers.indices.dropFirst() { settle(l, underParents) }

        let top = gen[tree.focus] ?? 0
        for u in members.indices { self.members(members[u], x: x[u], gen: row[u] - top) }
        for id in ids where !(p(id)?.parents ?? []).filter({ frames[$0] != nil }).isEmpty { link(to: id) }
        return finish()
    }

    /// Generations from the focus, then settled: a child below every parent, partners level.
    func generations(_ ids: [String]) -> [String: Int] {
        var gen: [String: Int] = [tree.focus: 0]
        var queue = [tree.focus], head = 0
        while head < queue.count {
            let id = queue[head]
            head += 1
            guard let me = p(id), let g = gen[id] else { continue }
            for (rel, d) in [(me.parents, -1), (me.partners, 0), (me.children, 1)] {
                for q in rel where p(q) != nil && gen[q] == nil {
                    gen[q] = g + d
                    queue.append(q)
                }
            }
        }
        for id in ids where gen[id] == nil { gen[id] = 0 }
        // Bounded: a cycle in the data (someone their own ancestor) must not hang the canvas.
        for _ in 0..<64 {
            var moved = false
            for id in ids {
                guard let me = p(id), let g = gen[id] else { continue }
                for c in me.children where p(c) != nil && gen[c]! <= g {
                    gen[c] = g + 1
                    moved = true
                }
                for q in me.partners where p(q) != nil && gen[q]! != gen[id]! {
                    let m = max(gen[q]!, gen[id]!)
                    (gen[q], gen[id]) = (m, m)
                    moved = true
                }
            }
            if !moved { break }
        }
        return gen
    }

    /// Lefts as close to `target` as a row allows: in order, at least `gaps[i]` before unit `i`.
    /// With the offsets of a packed row taken out, that is a non-decreasing fit, which
    /// pool-adjacent-violators solves exactly (weighted least squares).
    static func isotonic(_ target: [CGFloat], widths: [CGFloat], gaps: [CGFloat], weights: [Double]) -> [CGFloat] {
        var offsets: [CGFloat] = [], at: CGFloat = 0
        for (w, g) in zip(widths, gaps) { at += g; offsets.append(at); at += w }
        var blocks: [(sum: Double, weight: Double, count: Int)] = []
        for i in target.indices {
            let w = max(weights[i], 1e-6)
            blocks.append((Double(target[i] - offsets[i]) * w, w, 1))
            while blocks.count > 1, blocks[blocks.count - 1].sum / blocks[blocks.count - 1].weight
                < blocks[blocks.count - 2].sum / blocks[blocks.count - 2].weight {
                let b = blocks.removeLast()
                blocks[blocks.count - 1].sum += b.sum
                blocks[blocks.count - 1].weight += b.weight
                blocks[blocks.count - 1].count += b.count
            }
        }
        var out: [CGFloat] = []
        for b in blocks {
            for _ in 0..<b.count { out.append(CGFloat(b.sum / b.weight) + offsets[out.count]) }
        }
        return out
    }
}

// MARK: connectors

extension FamilyLayout {
    /// A join dot is drawn only where a child hangs from it: a couple without children shows
    /// their bond and nothing below it (hmobile#107, "empty child links").
    mutating func prune() {
        let used = Set(links.map { Key($0.from) })
        let unused = Set(dots.map(Key.init)).subtracting(used)
        guard !unused.isEmpty else { return }
        dots.removeAll { unused.contains(Key($0)) }
        bonds.removeAll { unused.contains(Key($0.to)) }
    }

    /// Each family's connectors (one start, its children in one row) run across on a lane of
    /// their own, assigned left to right so families whose spans overlap get different lanes;
    /// rows move down where a gap needs more lanes than `layerGap` holds (hmobile#107).
    mutating func route() {
        struct Family { var links: [Int]; var lo: CGFloat; var hi: CGFloat; var lane = 0 }
        // Grouped by start and the children's row; a connector straight down needs no lane.
        struct Start: Hashable { let from: Key; let row: Double }
        var groups: [Start: Family] = [:]
        var order: [Start] = []
        for (i, s) in links.enumerated() where abs(s.to.x - s.from.x) >= 14 {
            let k = Start(from: Key(s.from), row: Double(s.to.y))
            if groups[k] == nil { groups[k] = Family(links: [], lo: s.from.x, hi: s.from.x); order.append(k) }
            groups[k]!.links.append(i)
            groups[k]!.lo = min(groups[k]!.lo, s.to.x)
            groups[k]!.hi = max(groups[k]!.hi, s.to.x)
        }
        // Per gap (the children's row top): lanes by greedy interval colouring.
        var byRow: [CGFloat: [Start]] = [:]
        for k in order { byRow[links[groups[k]!.links[0]].to.y, default: []].append(k) }
        var lanes: [CGFloat: Int] = [:]
        for (row, ks) in byRow {
            var ends: [CGFloat] = []
            for k in ks.sorted(by: { groups[$0]!.lo < groups[$1]!.lo }) {
                let f = groups[k]!
                let lane = ends.firstIndex { $0 < f.lo - 6 } ?? ends.count
                if lane == ends.count { ends.append(f.hi) } else { ends[lane] = f.hi }
                groups[k]!.lane = lane
            }
            lanes[row] = ends.count
        }
        // The lane's height, counted from the parents' row bottom (the same for a join dot or a
        // card's bottom as the start); it may run past the children's top until the room below.
        for f in groups.values {
            let y = links[f.links[0]].to.y - Self.layerGap + Self.unionDrop + Self.laneStart + CGFloat(f.lane) * Self.laneGap
            for i in f.links { links[i].bend = y }
        }
        // Room: a gap whose lanes do not fit between the dots and the children moves that row and
        // every row below it down; a lane moves with the rows above its gap only.
        let band = Self.layerGap - Self.unionDrop - Self.laneStart - Self.laneEnd
        let extra: [(row: CGFloat, by: CGFloat)] = lanes.compactMap { row, n in
            let need = CGFloat(n - 1) * Self.laneGap - band
            return need > 0 ? (row, need.rounded(.up)) : nil
        }
        guard !extra.isEmpty else { return }
        func shift(_ y: CGFloat, below: CGFloat? = nil) -> CGFloat {
            y + extra.filter { e in below.map { e.row < $0 - 0.5 } ?? (y >= e.row - 0.5) }.map(\.by).reduce(0, +)
        }
        func shift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: shift(p.y)) }
        cards = cards.map { Card(id: $0.id, frame: CGRect(origin: shift($0.frame.origin), size: $0.frame.size), generation: $0.generation) }
        bonds = bonds.map { Segment(from: shift($0.from), to: shift($0.to)) }
        dots = dots.map(shift)
        links = links.map { l in Segment(from: shift(l.from), to: shift(l.to), bend: l.bend.map { shift($0, below: l.to.y) }) }
    }

    /// A point as a hashable key: a connector's start and its join dot come out of the same
    /// arithmetic, so they match exactly.
    struct Key: Hashable {
        let x: Double, y: Double
        init(_ p: CGPoint) { (x, y) = (Double(p.x), Double(p.y)) }
    }
}
