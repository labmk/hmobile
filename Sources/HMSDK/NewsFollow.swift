import Foundation

/// HMNews's Follow section (hmnews `docs/architecture.md`, "Follow on the phone"): threads and rules with the feeds
/// they name, a form tried before it is kept, and the forms a topic opens.
public struct NewsFollow: Sendable, Equatable, Decodable {
    public struct Feed: Sendable, Equatable, Decodable, Identifiable {
        public let id: String, title: String
        /// Only an administrator is told.
        public let trouble: Bool?
    }
    public let admin: Bool
    public let days: [Int]
    public let feeds: [Feed]
    public let threads: [NewsThread]
    public let rules: [NewsRule]
}

/// Words as the forms hold them: one string, comma separated.
public enum NewsWords {
    public static func split(_ s: String) -> [String] {
        var seen: Set<String> = []
        return s.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
    /// With what is being typed, whatever its letters' case: a word that is there already is not there twice.
    public static func adding(_ typed: String, to words: [String]) -> [String] {
        words + split(typed).filter { w in !words.contains { $0.lowercased() == w.lowercased() } }
    }
    public static func join(_ words: [String]) -> String { words.joined(separator: ", ") }
}

public struct NewsThread: Sendable, Equatable, Decodable, Identifiable {
    /// Empty while it is new.
    public private(set) var id = ""
    public var name = "", any: [String] = [], none: [String] = []
    public var days = 7
    public var household = false
    public var feedIDs: [String] = []
    /// The feeds by name, for a copy that does not know their numbers.
    public private(set) var feeds = ""
    /// False for a copy read without a connection too: a change needs the server's own answer.
    public private(set) var editable = false

    public init() {}
    private enum Key: String, CodingKey { case id, name, words_any, words_none, days, household, feeds, feed_ids, editable }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decode(String.self, forKey: .name)
        any = NewsWords.split(try c.decodeIfPresent(String.self, forKey: .words_any) ?? "")
        none = NewsWords.split(try c.decodeIfPresent(String.self, forKey: .words_none) ?? "")
        days = try c.decodeIfPresent(Int.self, forKey: .days) ?? 7
        household = try c.decodeIfPresent(Bool.self, forKey: .household) ?? false
        feeds = try c.decodeIfPresent(String.self, forKey: .feeds) ?? ""
        feedIDs = try c.decodeIfPresent([String].self, forKey: .feed_ids) ?? []
        editable = try c.decodeIfPresent(Bool.self, forKey: .editable) ?? false
    }

    /// What decides the matches: a try sends this, and a new one is due when it changes.
    public var look: [String: JSONValue] {
        ["words_any": .string(NewsWords.join(any)), "words_none": .string(NewsWords.join(none)),
         "days": .number(Double(days)), "feed_ids": .array(feedIDs.map { .string($0) })]
    }
    public var body: [String: JSONValue] {
        look.merging(["name": .string(name.trimmingCharacters(in: .whitespaces)), "household": .bool(household)]) { a, _ in a }
    }
    public var readOnly: Self { var c = self; c.editable = false; return c }
    public var valid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
}

public struct NewsRule: Sendable, Equatable, Decodable, Identifiable {
    public private(set) var id = ""
    public var name = "", any: [String] = [], all: [String] = [], none: [String] = [], about = ""
    public var heat = 0.0
    public var feed = false, alert = false, mute = false
    public var household = false
    public var feedIDs: [String] = []
    public private(set) var feeds = ""
    public private(set) var editable = false

    public init() { alert = true }
    private enum Key: String, CodingKey {
        case id, name, words_any, words_all, words_none, about, min_heat, do_feed, do_alert, do_mute, household, feeds, feed_ids, editable
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        func text(_ k: Key) throws -> String { try c.decodeIfPresent(String.self, forKey: k) ?? "" }
        func flag(_ k: Key) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: k) ?? false }
        id = try text(.id); name = try text(.name); about = try text(.about); feeds = try text(.feeds)
        any = NewsWords.split(try text(.words_any)); all = NewsWords.split(try text(.words_all)); none = NewsWords.split(try text(.words_none))
        heat = Double(try text(.min_heat)) ?? 0
        feed = try flag(.do_feed); alert = try flag(.do_alert); mute = try flag(.do_mute)
        household = try flag(.household); editable = try flag(.editable)
        feedIDs = try c.decodeIfPresent([String].self, forKey: .feed_ids) ?? []
    }

    public var look: [String: JSONValue] {
        ["words_any": .string(NewsWords.join(any)), "words_all": .string(NewsWords.join(all)), "words_none": .string(NewsWords.join(none)),
         "about": .string(about.trimmingCharacters(in: .whitespacesAndNewlines)), "min_heat": .string(Self.number(heat)),
         "feed_ids": .array(feedIDs.map { .string($0) })]
    }
    public var body: [String: JSONValue] {
        look.merging(["name": .string(name.trimmingCharacters(in: .whitespaces)), "do_feed": .bool(feed), "do_alert": .bool(alert),
                      "do_mute": .bool(mute), "household": .bool(household)]) { a, _ in a }
    }
    public var readOnly: Self { var c = self; c.editable = false; return c }
    public var valid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && (feed || alert || mute) }
    /// "0" and "2.5", as the server writes it.
    public static func number(_ n: Double) -> String { n == n.rounded() ? String(Int(n)) : String(n) }
}

/// What a form would match now.
public struct NewsTry: Sendable, Equatable, Decodable {
    public struct Match: Sendable, Equatable, Decodable { public let title: String; public let word: String? }
    public let count: Int
    public let matches: [Match]
    public let left: Int?
    public let left_out: [Match]?
    /// The rule's sentence cannot be judged now, so no match says nothing.
    public let waiting: Bool?
}

public struct NewsForms: Sendable, Equatable, Decodable { public let thread: NewsThread, rule: NewsRule }

extension AppClient {
    /// 404 from an HMNews that has no such section for apps yet.
    public func newsFollow() async throws(HMError) -> NewsFollow {
        try HTTP.decode(NewsFollow.self, try await send("GET", "api/hm/follow").1)
    }
    public func newsForms(topic: String) async throws(HMError) -> NewsForms {
        try HTTP.decode(NewsForms.self, try await send("GET", Self.path("api/hm/follow/from/{id}", topic)).1)
    }
    /// `kind` is `thread` or `rule`, here and below.
    public func tryNews(_ kind: String, _ look: [String: JSONValue]) async throws(HMError) -> NewsTry {
        try HTTP.decode(NewsTry.self, try await send("POST", "api/hm/follow/try/" + kind, body: look).1)
    }
    /// Without the carried copy's outbox: the form's matches were the server's, and so is the answer. `key` names this
    /// one save, so a repeat after a lost answer does not make a second thread.
    public func saveNews(_ kind: String, id: String, _ body: [String: JSONValue], key: String) async throws(HMError) {
        _ = try await send(id.isEmpty ? "POST" : "PATCH", id.isEmpty ? "api/hm/items/" + kind : Self.path("api/hm/items/\(kind)/{id}", id),
                           body: body, headers: ["Idempotency-Key": key])
    }
    public func removeNews(_ kind: String, id: String) async throws(HMError) {
        do throws(HMError) { _ = try await send("DELETE", Self.path("api/hm/items/\(kind)/{id}", id)) }
        catch .http(404, _) {}   // gone already, which is what was asked
        catch .http(410, _) {}
    }
}
