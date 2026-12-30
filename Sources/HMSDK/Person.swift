import Foundation

// HMC's person API: account, attention, people, settings.
//
// Built from spec §4 "The person API" (contract 1.12, pinned) and §6 (the `hm-settings/1` shape);
// PersonMockTests runs every call against mock-hmc. A client reads the fields named and ignores
// any other. A 404 on a 1.12 route means "not on this HMC yet" (HMC answers `contract "1.11"`
// until every 1.12 part has landed), and a non-admin gets 404 on an admin route: both surface as
// `HMError.http(404, _)` and the screen falls back to HMC's web page.

/// Any JSON value. A setting's value, default or choice is any JSON, and the same form later
/// renders an app's `admin.config`, whose values nobody here has declared.
public enum JSONValue: Sendable, Equatable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var string: String? { if case .string(let s) = self { return s } else { return nil } }
    public var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }
    public subscript(_ key: String) -> JSONValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }
    /// A whole number only: `2048` is 2048, `2048.5` is not an int.
    public var int: Int? {
        if case .number(let n) = self, n == n.rounded(), abs(n) < 9e15 { return Int(n) } else { return nil }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral v: String) { self = .string(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
}

/// What a write answers when HMC saved its own record but an app refused the change pushed to it
/// (502, spec §4): the fresh state, and the apps' refusal to show beside it. `refused` is nil for a
/// plain 200. Not an `HMError`: the screen needs the fresh read either way.
public struct Partial<T: Sendable>: Sendable {
    public let value: T
    public let refused: String?
    public init(value: T, refused: String? = nil) { self.value = value; self.refused = refused }
}
extension Partial: Equatable where T: Equatable {}

// MARK: account

public struct Account: Sendable, Equatable, Decodable {
    public let handle: String
    public let display: String
    /// `""` when unset.
    public let email: String
    public let isAdmin: Bool
    /// The household language, `""` while unset (5.35.0); absent from an older HMC.
    public let language: String?
    /// How app icons are drawn for this person (2.34): `sketchy`, `brushy`, or a word a newer HMC
    /// added. Absent from an older HMC, which has no choice to offer.
    public var style: String? = nil
    enum CodingKeys: String, CodingKey { case handle, display, email, language, style, isAdmin = "is_admin" }
}

// MARK: attention

public enum AttentionLevel: Sendable, Equatable, Decodable {
    case red, yellow, green
    /// A value a newer HMC added; shown as text.
    case other(String)

    public init(from d: Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        switch s {
        case "red": self = .red
        case "yellow": self = .yellow
        case "green": self = .green
        default: self = .other(s)
        }
    }
}

public enum AttentionSeverity: Sendable, Equatable, Decodable {
    case red, yellow
    case other(String)

    public init(from d: Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        switch s {
        case "red": self = .red
        case "yellow": self = .yellow
        default: self = .other(s)
        }
    }
}

/// `level` is the worst unacknowledged item's.
public struct AttentionSummary: Sendable, Equatable, Decodable {
    public let level: AttentionLevel
    public let red: Int
    public let yellow: Int
    public let acked: Int
}

public struct AttentionItem: Sendable, Equatable, Decodable {
    public struct Ack: Sendable, Equatable, Decodable {
        public let by: String
        /// ISO 8601 UTC.
        public let at: String
        public let reason: String?
    }
    /// The server declares the update destination; HMC itself is not a managed-app operation.
    public struct Update: Sendable, Equatable, Decodable {
        public enum Action: Sendable, Equatable, Decodable {
            case update, refresh, hmc, other(String)
            public init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer().decode(String.self)
                self = switch value { case "update": .update; case "refresh": .refresh; case "hmc": .hmc; default: .other(value) }
            }
            public var managedOperation: String? {
                switch self { case .update: "update"; case .refresh: "refresh"; default: nil }
            }
        }
        public let app: String
        public let tag: String
        public let running: String?
        public let busy: Bool
        public let action: Action
        public let declaredAction: String?
        private enum CodingKeys: String, CodingKey { case app, tag, running, busy, action }
        public init(app: String, tag: String, busy: Bool, action: Action? = nil, running: String? = nil) {
            self.app = app; self.tag = tag; self.busy = busy; self.running = running
            self.action = action ?? (app == "hmc" ? .hmc : .update)
            declaredAction = action.map { value in
                switch value { case .update: "update"; case .refresh: "refresh"; case .hmc: "hmc"; case .other(let word): word }
            }
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            app = try c.decode(String.self, forKey: .app)
            tag = try c.decode(String.self, forKey: .tag)
            running = try c.decodeIfPresent(String.self, forKey: .running)
            busy = try c.decode(Bool.self, forKey: .busy)
            // Older HMC and the pinned legacy mock omit this field.
            declaredAction = try c.decodeIfPresent(String.self, forKey: .action)
            action = try c.decodeIfPresent(Action.self, forKey: .action) ?? (app == "hmc" ? .hmc : .update)
        }
    }
    public let key: String
    public let severity: AttentionSeverity
    public let text: String
    /// The HMC page that deals with it, to open in a web view.
    public let href: String
    public let ack: Ack?
    public let update: Update?
    public let subject: String?
    public let status: String?
    public let reason: String?
    public let facts: [Fact]?
    public struct Fact: Sendable, Equatable, Decodable {
        public let label: String
        public let value: String
    }

    /// A declared page may receive the native access cookie only on the exact HMC origin.
    public func destination(in origin: URL) -> URL? { HMCClient.page(href, in: origin) }
}

/// Unacknowledged items first, then by severity (HMC orders them).
public struct Attention: Sendable, Equatable, Decodable {
    public let summary: AttentionSummary
    public let items: [AttentionItem]
}

// MARK: people

// MARK: settings (spec §6, hm-settings/1)

public enum SettingType: Sendable, Equatable, Decodable {
    case string, int, bool, `enum`, url, secret, purpose
    /// Action forms only (1.16): `YYYY-MM-DD`, and RFC 3339 with the device's offset.
    case date, datetime
    case other(String)

    public init(from d: Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        switch s {
        case "string": self = .string
        case "int": self = .int
        case "bool": self = .bool
        case "enum": self = .enum
        case "url": self = .url
        case "secret": self = .secret
        case "purpose": self = .purpose
        case "date": self = .date
        case "datetime": self = .datetime
        default: self = .other(s)
        }
    }
}

public struct Setting: Sendable, Equatable, Decodable {
    public let key: String
    /// `deploy` (read-only, shown for context) or `instance` (writable).
    public let layer: String
    public let type: SettingType
    /// For `enum` and `purpose`.
    public let choices: [String]?
    /// Never for a secret. (`default` is a Swift keyword.)
    public let defaultValue: JSONValue?
    /// The reference kind the setting accepts: `llm`, `hm/timezone`, ...
    public let ref: String?
    public private(set) var label: String
    public private(set) var help: String?
    /// Fold id.
    public let group: String?
    public var choiceLabels: [String: String]? = nil
    public var dependsOn: String? = nil
    public var choicesURL: String? = nil
    public var action: SettingAction? = nil
    /// Action item input's declared entity kind. It is not an administrative ref.
    public var itemKind: String? = nil
    public var fileAccepts: [String]? = nil
    public var fileMaxBytes: Int? = nil
    public var fileMany: Bool? = nil
    public var contentLineLimit: Int? = nil
    // These maps come from ViewAction.Input only, not from an hm-settings document.
    public internal(set) var inputLabels: Localized? = nil
    public internal(set) var inputHelps: Localized? = nil
    public internal(set) var inputChoiceTexts: [String: Localized]? = nil

    public func label(in language: String) -> String { inputLabels?.text(in: language) ?? label }
    public func help(in language: String) -> String? { inputHelps?.text(in: language) ?? help }
    public func choiceLabel(_ value: String, in language: String) -> String {
        inputChoiceTexts?[value]?.text(in: language) ?? choiceLabels?[value] ?? value
    }

    /// A display copy for the shared native controls. Keys and choice values stay as declared.
    public func localizedInput(in language: String) -> Self {
        var field = self
        field.label = label(in: language)
        field.help = help(in: language)
        return field
    }

    enum CodingKeys: String, CodingKey {
        case key, layer, type, choices, ref, label, help, group, action
        case choiceLabels = "choices_labels", dependsOn = "depends_on", choicesURL = "choices_url"
        case defaultValue = "default", itemKind = "of", fileAccepts = "accepts", fileMaxBytes = "max_bytes", fileMany = "many"
    }

    public var isWritable: Bool { layer == "instance" && type != .other("location") }
}

public struct SettingsSchema: Sendable, Equatable, Decodable {
    public let schema: String
    public let settings: [Setting]
    public func filtering(_ predicate: (Setting) -> Bool) -> Self {
        Self(schema: schema, settings: settings.filter(predicate))
    }
}

public struct SettingValue: Sendable, Equatable, Decodable {
    /// Absent for a secret: nothing here ever carries one back out (§6).
    public let value: JSONValue?
    /// A secret only: whether one is held.
    public let set: Bool?
    /// A secret only: the first 12 hex of SHA-256 over the value, to tell which version is held.
    public let fp: String?
    /// `app` or `hmc`.
    public let owner: String?
    public let ref: String?
    /// HMC's own settings only: `page`, `env` or `default`.
    public let source: String?
}

public struct SettingsConfig: Sendable, Equatable, Decodable {
    public let values: [String: SettingValue]
    /// Household ids/titles only. The referenced values are never returned here.
    public let refs: [String: [Choice]]?
    public struct Held: Sendable, Equatable, Decodable {
        public let ref: String
        public let status: String
        public let detail: String?
    }
    public let held: [String: Held]?
    public init(values: [String: SettingValue],
                refs: [String: [Choice]]? = nil, held: [String: Held]? = nil) {
        self.values = values; self.refs = refs; self.held = held
    }
}

// MARK: calls

extension HMCClient {
    // Account: any signed-in person, about themselves.

    public func account() async throws(HMError) -> Account {
        try HTTP.decode(Account.self, try await call("GET", "account").1)
    }

    /// `""` clears it.
    public func setEmail(_ email: String) async throws(HMError) -> Account {
        try HTTP.decode(Account.self, try await call("PATCH", "account", ["email": .string(email)]).1)
    }

    /// `GET apps` answers the icons in the new style afterwards, so read it again.
    public func setStyle(_ style: String) async throws(HMError) -> Account {
        try HTTP.decode(Account.self, try await call("PATCH", "account", ["style": .string(style)]).1)
    }

    /// Changing it ends every session, so HMC answers with the `login` body: the new pair is adopted
    /// here exactly as a sign-in is, and this client keeps signing in. Other devices are signed out.
    @discardableResult
    public func changePassphrase(current: String, new: String) async throws(HMError) -> SignIn {
        let (st, body) = try await call("POST", "account/passphrase", ["current": .string(current), "new": .string(new)])
        return try adopt(st, body)
    }

    // Attention: admin.

    public func attention() async throws(HMError) -> Attention {
        try HTTP.decode(Attention.self, try await call("GET", "attention").1)
    }

    /// A red item needs a `reason` (400 without). It is sent only when given.
    /// `dismiss` (1.53) also takes the item out of `items` and every count until it rises in
    /// severity or clears and returns; sent only when true, so an older HMC sees a plain ack.
    public func acknowledge(key: String, reason: String? = nil, dismiss: Bool = false) async throws(HMError) -> Attention {
        var b: [String: JSONValue] = ["key": .string(key)]
        if let reason { b["reason"] = .string(reason) }
        if dismiss { b["dismiss"] = .bool(true) }
        return try HTTP.decode(Attention.self, try await call("POST", "attention/ack", b).1)
    }

    // HMC's own settings: read for the household's language, never written here.

    public func settingsConfig() async throws(HMError) -> SettingsConfig {
        try HTTP.decode(SettingsConfig.self, try await call("GET", "settings/config").1)
    }

    // MARK: internals

    /// One call as the person: JSON when a `body` is given, else `raw` bytes with their content type
    /// (a multipart upload), else none. 502 is returned, not thrown: the body is the fresh read.
    /// `query` is built with URLComponents: `api(path)` appends a path component and would escape `?`.
    /// Shared with Registry, Ops and System, which use `callOK` unless they read 502 as an answer.
    func call(_ method: String, _ path: String, _ body: [String: JSONValue]? = nil,
              query: [String: String]? = nil,
              raw: (data: Data, contentType: String)? = nil) async throws(HMError) -> (Int, Data) {
        var r = personRequest(method, path, query: query)
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONEncoder().encode(body)
        } else if let raw {
            r.setValue(raw.contentType, forHTTPHeaderField: "Content-Type")
            r.httpBody = raw.data
        }
        return try await HTTP.authorizedWithStatus(r, auth: self, http: http)
    }

    func personRequest(_ method: String, _ path: String, query: [String: String]? = nil) -> URLRequest {
        var url = api(path)
        if let query, var u = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // Encoded by hand: URLQueryItem leaves `+` and `&` in a value alone, which a server reads as space or a split.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            u.percentEncodedQuery = query.sorted { $0.key < $1.key }.map {
                ($0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))
            }.joined(separator: "&")
            url = u.url ?? url
        }
        var r = URLRequest(url: url)
        r.httpMethod = method
        return r
    }

    /// `call` for an answer where 502 is a failure (the host agent is down, an app refused a govern):
    /// the body of any 2xx, else the throw `HTTP.authorized` would give.
    func callOK(_ method: String, _ path: String, _ body: [String: JSONValue]? = nil,
                query: [String: String]? = nil,
                raw: (data: Data, contentType: String)? = nil) async throws(HMError) -> Data {
        let (st, data) = try await call(method, path, body, query: query, raw: raw)
        if st == 502 { throw HTTP.error(st, data) }
        return data
    }

    nonisolated static func partial<T: Decodable & Sendable>(_ t: T.Type, _ answer: (Int, Data)) throws(HMError) -> Partial<T> {
        let (st, body) = answer
        if st == 502 {
            let failure = HTTP.error(st, body)
            guard let saved = try? HTTP.decode(T.self, body) else { throw failure }
            return Partial(value: saved, refused: failure.message)
        }
        return Partial(value: try HTTP.decode(T.self, body), refused: nil)
    }
}

extension HMError {
    /// The text HMC gave, for a screen to show.
    var message: String {
        switch self {
        case .unauthenticated(let m), .forbidden(let m), .http(_, let m), .decoding(let m), .transport(let m): return m
        case .contract(let e): return e.joined(separator: "; ")
        }
    }
}
