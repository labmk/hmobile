import Foundation
import Testing
@testable import HMSDK

/// The person API (spec §4, contract 1.12) against the pinned `mock-hmc`: alice is an admin, bob is
/// not. Every test starts its own mock, whose state lives in its process, so no test depends on
/// another's writes or on order; creates use a fresh handle all the same.
@Suite(.serialized) struct PersonAgainstMockHMC {
    /// The caller keeps the whole pair for the test's length: the mock stops when its last reference goes.
    static func start(_ user: String = "alice") async throws -> (MockHMC, HMCClient) {
        let m = try await MockHMC.start()
        return (m, try await RoutingAgainstMockHMC.signedIn(m, user))
    }

    static func handle() -> String { "t" + UUID().uuidString.prefix(8).lowercased() }

    // MARK: account

    @Test func accountRead() async throws {
        let aliceMock = try await Self.start()
        let alice = aliceMock.1
        #expect(try await alice.account() == Account(handle: "alice", display: "Alice", email: "", isAdmin: true, language: "en", style: "sketchy"))
        let bobMock = try await Self.start("bob")
        let bob = bobMock.1
        let b = try await bob.account()
        #expect(b.handle == "bob" && !b.isAdmin)
    }

    @Test func emailSetAndClear() async throws {
        let mock = try await Self.start()
        let c = mock.1
        #expect(try await c.setEmail("alice@example.org").email == "alice@example.org")
        #expect(try await c.account().email == "alice@example.org")
        #expect(try await c.setEmail("").email == "")
        #expect(try await c.account().email == "")
        await #expect(throws: HMError.http(400, "not an email address")) { try await c.setEmail("nope") }
    }

    /// The change ends every session: the answer is the login body, adopted, so this client keeps
    /// working and can refresh; the old passphrase no longer logs in and another device is signed out.
    @Test func passphraseChangeAdoptsTheNewTokens() async throws {
        let m = try await MockHMC.start()
        let c = try await RoutingAgainstMockHMC.signedIn(m)
        let other = try await RoutingAgainstMockHMC.signedIn(m)

        await #expect(throws: HMError.http(400, "the current passphrase is wrong")) {
            try await c.changePassphrase(current: "not-it", new: "a-new-passphrase")
        }
        await #expect(throws: HMError.http(400, "passphrase: at least 12 characters")) {
            try await c.changePassphrase(current: "alice-pass", new: "short")
        }
        let s = try await c.changePassphrase(current: "alice-pass", new: "a-new-passphrase")
        #expect(s.user == "alice" && s.expiresIn > 0)

        #expect(try await c.account().handle == "alice")
        // The refresh token the store holds now is the new one: a rotation succeeds.
        #expect(try await c.refresh().user == "alice")
        #expect(try await c.me().sub == "alice")

        await #expect(throws: HMError.self) { try await other.refresh() }
        let old = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        await #expect(throws: HMError.unauthenticated("invalid credentials")) {
            try await old.login(user: "alice", passphrase: "alice-pass")
        }
        let fresh = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        #expect(try await fresh.login(user: "alice", passphrase: "a-new-passphrase").user == "alice")
    }

    // MARK: attention

    @Test func attentionReadAndAcknowledge() async throws {
        let mock = try await Self.start()
        let c = mock.1
        let a = try await c.attention()
        #expect(a.summary == AttentionSummary(level: .red, red: 1, yellow: 1, acked: 0))
        #expect(a.items.map(\.severity) == [.red, .yellow] && a.items.allSatisfy { $0.ack == nil })
        let yellow = try #require(a.items.first { $0.severity == .yellow })
        #expect(yellow.update == AttentionItem.Update(app: "demo", tag: "v0002", busy: false, action: .update, running: "v0001"))
        #expect(yellow.href.hasPrefix("/_hmc/"))
        let red = try #require(a.items.first { $0.severity == .red })
        #expect(red.update == nil)

        let after = try await c.acknowledge(key: yellow.key)
        #expect(after.summary == AttentionSummary(level: .red, red: 1, yellow: 0, acked: 1))
        #expect(after.items.last?.ack?.by == "alice" && after.items.last?.key == yellow.key)
        await #expect(throws: HMError.http(400, "That item is no longer open.")) { try await c.acknowledge(key: yellow.key) }

        await #expect(throws: HMError.http(400, "A red item needs a reason to be acknowledged.")) {
            try await c.acknowledge(key: red.key)
        }
        let done = try await c.acknowledge(key: red.key, reason: "known, fixing tonight")
        #expect(done.summary == AttentionSummary(level: .green, red: 0, yellow: 0, acked: 2))
        #expect(done.items.first { $0.key == red.key }?.ack?.reason == "known, fixing tonight")
    }

    // MARK: not an admin

    /// A non-admin is not told the route exists: 404, never 403.
    @Test func bobGets404OnAdminRoutes() async throws {
        let bobMock = try await Self.start("bob")
        let bob = bobMock.1
        let nf = HMError.http(404, "not found")
        await #expect(throws: nf) { try await bob.attention() }
        await #expect(throws: nf) { try await bob.acknowledge(key: "health:demo", reason: "x") }
        await #expect(throws: nf) { try await bob.settingsConfig() }
        // ...and he is still himself, and still not an admin.
        #expect(try await bob.account().isAdmin == false)
    }

    // MARK: settings

    @Test func settingsConfigNeverCarriesASecret() async throws {
        let mock = try await Self.start()
        let c = mock.1
        let cfg = try await c.settingsConfig()
        #expect(cfg.values.values.allSatisfy { $0.owner == "hmc" })
        let key = try #require(cfg.values["openai_key"])
        #expect(key.value == nil && key.set == false && key.fp == nil)
        let tz = try #require(cfg.values["timezone"])
        #expect(tz.value == "UTC" && tz.set == nil && tz.source == "default")
    }

}

/// Exercise HMC error handling and inspect the outgoing person requests.
@Suite struct PersonStubbed {
    func client(_ answer: @escaping @Sendable (URLRequest) -> (Int, String)) async -> (HMCClient, Stub.Log) {
        let host = "t\(UUID().uuidString.prefix(8).lowercased()).test"
        let log = Stub.register(host, answer)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Stub.self]
        let c = HMCClient(origin: URL(string: "https://\(host)")!, store: MemoryCredentialStore(), session: URLSession(configuration: cfg))
        await c._setAccessToken("tok")
        return (c, log)
    }

    static let person = #"{"handle":"bob","display":"Bob","email":"","is_admin":false,"disabled":true,"created":"2026-09-26T09:00:00Z","access":{"demo":"user"},"failed":{"demo":"HTTP 500"},"links":[]}"#

    static func sent(_ r: URLRequest) -> [String: Any] {
        var d = r.httpBody ?? Data()
        if d.isEmpty, let s = r.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
        }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    @Test func styleIsReadSetAndOptional() async throws {
        let body = #"{"handle":"bob","display":"Bob","email":"","is_admin":false,"language":"en","style":"brushy"}"#
        let (c, log) = await client { _ in (200, body) }
        #expect(try await c.setStyle("brushy").style == "brushy")
        let sent = try #require(log.requests.last)
        #expect(sent.httpMethod == "PATCH" && sent.url?.path == "/_hmc/api/account")
        #expect(Self.sent(sent) as? [String: String] == ["style": "brushy"])
        let (old, _) = await client { _ in (200, #"{"handle":"bob","display":"Bob","email":"","is_admin":false}"#) }
        #expect(try await old.account().style == nil)
    }

    /// The optional parts go out only when given: no `reason` key unless there is one.
    @Test func acknowledgeSendsReasonOnlyWhenGiven() async throws {
        let (c, log) = await client { _ in (200, #"{"summary":{"level":"green","red":0,"yellow":0,"acked":1},"items":[]}"#) }
        _ = try await c.acknowledge(key: "k1")
        _ = try await c.acknowledge(key: "k2", reason: "why")
        let sent = log.requests.map(Self.sent)
        #expect(sent[0] as NSDictionary == ["key": "k1"] as NSDictionary)
        #expect(sent[1] as NSDictionary == ["key": "k2", "reason": "why"] as NSDictionary)
    }

    @Test func jsonValueRoundTrips() throws {
        let v: JSONValue = .object(["a": .array([1, "x", true, .null, .number(1.5)]), "b": .object([:])])
        let back = try JSONDecoder().decode(JSONValue.self, from: try JSONEncoder().encode(v))
        #expect(back == v)
        #expect(JSONValue.number(2048).int == 2048 && JSONValue.number(1.5).int == nil && JSONValue.bool(true).int == nil)
        #expect(String(decoding: try JSONEncoder().encode(JSONValue.number(2048)), as: UTF8.self) == "2048")
    }
}
