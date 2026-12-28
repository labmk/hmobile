import Foundation
import JavaScriptCore
import CoreGraphics

/// The hmtree module uses the same ELK build and computeLayout source as its web canvas.
/// Provenance and licenses live with the resources. All input stays inside this local context;
/// the engine has no network, filesystem, worker or host-object access.
public enum WebFamilyLayout {
    /// The first text-size step in hmtree web/src/App.tsx (SCALES), applied by its Tree view.
    public static let defaultScale = 1.14
    public static func graph(_ data: Data) throws(HMError) -> Graph { try HTTP.decode(Graph.self, data) }
    /// The graph without these people, for a drawing that leaves them out; nil where it is not a graph.
    public static func leaving(out gone: Set<String>, of data: Data) -> Data? {
        guard var graph = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let people = graph["people"] as? [[String: Any]] else { return nil }
        graph["people"] = people.filter { p in !gone.contains((p["id"] as? NSNumber)?.stringValue ?? "") }
        return try? JSONSerialization.data(withJSONObject: graph)
    }
    /// The generic entity details keep native cards and editing independent of the web API's
    /// presentation fields. The graph controls membership, union order and marriage state.
    /// A person the graph still names and the server no longer has (404), or this phone just
    /// deleted (`removed`), is left out: the graph can be older than the deletion.
    public static func people(_ data: Data, focus: String, app: String, kind: String, removed: Set<String> = [],
                              fetch: @escaping @Sendable (String) async throws(HMError) -> Item)
        async throws(HMError) -> FamilyTree {
        let graph = try HTTP.decode(Graph.self, data)
        let ids = graph.people.map { String($0.id) }.filter { !removed.contains($0) }
        var people: [String: FamilyPerson] = [:]
        let read = try await FamilyTree.gather(ids, parallel: 6, fetch: fetch)
        for (id, item) in read.found { people[id] = FamilyTree.person(item, app: app, kind: kind) }
        for why in read.failed.values {
            if case .http(404, _) = why { continue }
            throw why
        }
        return FamilyTree(focus: focus, people: people)
    }

    public struct Graph: Decodable, Sendable {
        public struct Person: Decodable, Sendable { public let id: Int }
        public struct Union: Decodable, Sendable {
            public let id: Int
            public let children: [Int]
        }
        public let people: [Person]
        public let unions: [Union]
    }

    private struct Positioned: Decodable {
        struct Box: Decodable { let x, y, w, h: CGFloat }
        struct Join: Decodable { let x, y, stem: CGFloat }
        struct Bond: Decodable { let a, b: Int }
        let people: [String: Box]
        let unions: [String: Join]
        let bonds: [Bond]
        let width, height: CGFloat
    }

    /// Call from a background task: ELK lays out the graph synchronously inside its own context.
    /// A context is never shared across threads or graph requests.
    public static func layout(_ data: Data, scale: Double = defaultScale) throws(HMError) -> FamilyLayout {
        let graph = try HTTP.decode(Graph.self, data)
        guard !graph.people.isEmpty else { return FamilyLayout() }
        guard let input = String(data: data, encoding: .utf8), let context = JSContext() else {
            throw .decoding("Cannot initialize the tree layout engine")
        }
        context.evaluateScript("""
        var global = globalThis;
        var __tasks = [], __nextTimer = 0;
        function setTimeout(fn) { var id = ++__nextTimer; __tasks.push({id, fn}); return id; }
        function clearTimeout(id) { __tasks = __tasks.filter(t => t.id !== id); }
        var console = { log() {}, warn() {}, error() {} };
        var module = {exports: {}}, exports = module.exports;
        """)
        try evaluate("elk.bundled", in: context)
        context.evaluateScript("""
        var __ELK = module.exports;
        function require(name) {
            if (name !== 'elkjs/lib/elk.bundled.js') throw new Error('Unknown layout dependency');
            return __ELK;
        }
        module = {exports: {}}; exports = module.exports;
        """)
        try evaluate("layout", in: context)
        context.setObject(input, forKeyedSubscript: "__input" as NSString)
        context.setObject(scale, forKeyedSubscript: "__scale" as NSString)
        context.evaluateScript("""
        var __result = null, __failure = null;
        exports.computeLayout(JSON.parse(__input), __scale).then(
            r => { __result = JSON.stringify(r); },
            e => { __failure = String(e); }
        );
        """)
        // ELK's bundled non-worker dispatcher schedules its promise answers through setTimeout.
        // Drain those callbacks locally; no browser event loop or external worker is needed.
        for _ in 0..<10_000 {
            if context.exception != nil { throw .decoding("Tree layout JavaScript failed") }
            if let result = context.objectForKeyedSubscript("__result"), !result.isNull, !result.isUndefined,
               let json = result.toString()?.data(using: .utf8) {
                return try drawing(HTTP.decode(Positioned.self, json), graph: graph)
            }
            if let failure = context.objectForKeyedSubscript("__failure"), !failure.isNull {
                throw .decoding("Tree layout failed")
            }
            guard context.evaluateScript("__tasks.length")?.toInt32() ?? 0 > 0 else {
                throw .decoding("Tree layout did not complete")
            }
            context.evaluateScript("__tasks.shift().fn()")
        }
        throw .decoding("Tree layout exceeded its callback limit")
    }

    private static func evaluate(_ name: String, in context: JSContext) throws(HMError) {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js", subdirectory: "FamilyWebLayout"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            throw .decoding("Missing tree layout resource")
        }
        context.evaluateScript(source, withSourceURL: url)
        if context.exception != nil { throw .decoding("Cannot lay out this tree.") }
    }

    private static func drawing(_ pos: Positioned, graph: Graph) -> FamilyLayout {
        var out = FamilyLayout()
        let margin = FamilyLayout.margin
        let rows = Array(Set(pos.people.values.map(\.y))).sorted()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x + margin, y: y + margin) }
        for person in graph.people {
            let id = String(person.id)
            guard let box = pos.people[id] else { continue }
            out.cards.append(.init(id: id, frame: CGRect(x: box.x + margin, y: box.y + margin, width: box.w, height: box.h),
                                   generation: rows.firstIndex(of: box.y) ?? 0))
        }
        for bond in pos.bonds {
            guard let a = pos.people[String(bond.a)], let b = pos.people[String(bond.b)] else { continue }
            out.bonds.append(.init(from: point(a.x + a.w, a.y + a.h / 2), to: point(b.x, b.y + b.h / 2)))
        }
        // App.tsx draws a union node only when it has children. Its box is 12 by 12;
        // the bottom handle is where RoundedEdge starts, and its stem stays vertical.
        for union in graph.unions where !union.children.isEmpty {
            guard let join = pos.unions[String(union.id)] else { continue }
            let dot = point(join.x + 6, join.y + 6)
            out.dots.append(dot)
            out.bonds.append(.init(from: point(join.x + 6, join.y - join.stem), to: dot))
            for child in union.children {
                guard let box = pos.people[String(child)] else { continue }
                out.links.append(.init(from: point(join.x + 6, join.y + 12), to: point(box.x + box.w / 2, box.y)))
            }
        }
        out.size = CGSize(width: pos.width + 2 * margin, height: pos.height + 2 * margin)
        return out
    }
}
