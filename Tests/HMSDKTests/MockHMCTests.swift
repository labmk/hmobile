import Foundation
import Testing
@testable import HMSDK

/// Runs hmkit's `tools/mock-hmc` (the reference behaviour of spec §4) on a free local port.
///
/// The kit comes from `HMKIT_DIR`, which `scripts/test` sets to an extract of the pinned hmkit
/// commit (contract/<version>/PIN). Unset, it falls back to a sibling `../hmkit` checkout. Missing is a
/// failure, never a skip: a suite that silently skips its server tests reports a pass it never ran.
final class MockHMC: @unchecked Sendable {
    let origin: URL
    private let proc = Process()

    init(testControl: Bool = false, fresh: Bool = false) throws {
        let kit = ProcessInfo.processInfo.environment["HMKIT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? Repo.root.deletingLastPathComponent().appendingPathComponent("hmkit")
        let script = kit.appendingPathComponent("tools/mock-hmc")
        guard FileManager.default.fileExists(atPath: script.path) else {
            throw Missing(what: "mock-hmc not found at \(script.path). Clone https://github.com/labmk/hmkit.git beside HMobile and run scripts/test, or set HMKIT to that checkout when running scripts/test.")
        }
        let port = try Self.freePort()
        origin = URL(string: "http://127.0.0.1:\(port)")!
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", script.path, "--port", "\(port)"] + (testControl ? ["--test-control"] : []) + (fresh ? ["--fresh"] : [])
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    struct Missing: Error, CustomStringConvertible { let what: String; var description: String { what } }

    /// Waits for `/_hmc/healthz`, up to five seconds.
    func ready() async throws {
        for _ in 0..<100 {
            if let (_, r) = try? await URLSession.shared.data(from: origin.appendingPathComponent("_hmc/healthz")),
               (r as? HTTPURLResponse)?.statusCode == 200 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Missing(what: "mock-hmc did not answer on \(origin)")
    }

    /// Not `waitUntilExit()`: it waits on a run loop, and under Swift Testing's concurrent
    /// runner it never returned (the whole suite hung here). Bounded poll instead.
    deinit {
        proc.terminate()
        for _ in 0..<100 where proc.isRunning { usleep(20_000) }
    }

    private static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        a.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        guard ok else { throw Missing(what: "no free port") }
        return Int(UInt16(bigEndian: a.sin_port))
    }

    static func start(testControl: Bool = false, fresh: Bool = false) async throws -> MockHMC {
        let m = try MockHMC(testControl: testControl, fresh: fresh)
        try await m.ready()
        return m
    }
}

/// Counts requests per path, to prove the §5 retry rule by what went over the wire.
final class Wire: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var log: [String] = []
    static let lock = NSLock()
    static func count(_ path: String) -> Int { lock.withLock { log.filter { $0 == path }.count } }

    override class func canInit(with r: URLRequest) -> Bool { r.value(forHTTPHeaderField: "X-Wire") == nil }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        Wire.lock.withLock { Wire.log.append(request.url!.path) }
        var r = request
        r.setValue("1", forHTTPHeaderField: "X-Wire")
        if r.httpBody == nil, let s = request.httpBodyStream {
            s.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
            s.close(); r.httpBody = d
        }
        Wire.upstream.dataTask(with: r) { d, resp, err in
            if let err { self.client?.urlProtocol(self, didFailWithError: err); return }
            self.client?.urlProtocol(self, didReceive: resp!, cacheStoragePolicy: .notAllowed)
            if let d { self.client?.urlProtocol(self, didLoad: d) }
            self.client?.urlProtocolDidFinishLoading(self)
        }.resume()
    }
    override func stopLoading() {}

    /// Forwards without a cookie jar: URLSession.shared would keep `hm_refresh` from the login
    /// and send it with every refresh, which the mock prefers to the body.
    static let upstream = HTTP.nativeSession()

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Wire.self]
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }
}

@Suite(.serialized) struct AgainstMockHMC {
    @Test func healthAndKeys() async throws {
        let m = try await MockHMC.start()
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        #expect(await c.healthy())
        let keys = try await c.keys().ed25519()
        #expect(Set(keys.keys) == ["mock-1"])
    }

    @Test func wrongPassphraseIs401() async throws {
        let m = try await MockHMC.start()
        let store = MemoryCredentialStore()
        let c = HMCClient(origin: m.origin, store: store)
        await #expect(throws: HMError.unauthenticated("invalid credentials")) { try await c.login(user: "alice", passphrase: "nope") }
        await #expect(throws: HMError.unauthenticated("invalid credentials")) { try await c.login(user: "", passphrase: "") }
        #expect(store.refreshToken() == nil)
    }

    @Test func notSignedInIsUnauthenticated() async throws {
        let m = try await MockHMC.start()
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        await #expect(throws: HMError.unauthenticated("not signed in")) { try await c.me() }
    }

    /// Sign in, then the token HMC issued verifies locally against HMC's own JWKS with
    /// `aud` = HMC's origin (§3), and me/apps answer.
    @Test func signInMeApps() async throws {
        let m = try await MockHMC.start()
        let store = MemoryCredentialStore()
        let c = HMCClient(origin: m.origin, store: store)
        let s = try await c.login(user: "alice", passphrase: "alice-pass")
        #expect(s == SignIn(user: "alice", expiresIn: 900))
        #expect(store.refreshToken() != nil)

        let me = try await c.me()
        #expect(me.sub == "alice")
        let v = AccessTokenVerifier(jwks: try await c.keys(), audience: m.origin.absoluteString)
        let claims = try v.verify(try await c.accessToken())
        #expect(claims.sub == "alice" && claims.exp == me.exp && claims.exp - claims.iat == 900)

        let apps = try await c.apps()
        #expect(apps == [AppEntry(app: "demo", name: "HMdemo", version: "0.0.1", basePath: "/demo", icon: "icon.svg", health: "healthz", badge: true, opensFirst: false, product: "demo")])
    }

    /// Refresh rotates: the old refresh token is dead after one use (§4).
    @Test func refreshRotates() async throws {
        let m = try await MockHMC.start()
        let store = MemoryCredentialStore()
        let c = HMCClient(origin: m.origin, store: store)
        try await c.login(user: "bob", passphrase: "bob-pass")
        let first = store.refreshToken()!
        try await c.refresh()
        let second = store.refreshToken()!
        #expect(first != second)
        #expect(try await c.me().sub == "bob")

        let replay = HMCClient(origin: m.origin, store: MemoryCredentialStore(first))
        await #expect(throws: HMError.unauthenticated("invalid refresh token")) { try await replay.refresh() }
        #expect(!(await replay.isSignedIn))
    }

    /// A 401 is renewed through refresh once and the request retried once (§5).
    @Test func a401RenewsOnceAndRetries() async throws {
        let m = try await MockHMC.start()
        let store = MemoryCredentialStore()
        let c = HMCClient(origin: m.origin, store: store, session: Wire.session())
        try await c.login(user: "alice", passphrase: "alice-pass")
        await c._setAccessToken("refused.by.hmc")
        let (me0, ref0) = (Wire.count("/_hmc/api/me"), Wire.count("/_hmc/api/refresh"))

        #expect(try await c.me().sub == "alice")
        #expect(Wire.count("/_hmc/api/me") - me0 == 2)
        #expect(Wire.count("/_hmc/api/refresh") - ref0 == 1)
    }

    /// When refresh is refused too, the client stops: one refresh, no loop, signed out.
    @Test func a401WithDeadRefreshSignsOut() async throws {
        let m = try await MockHMC.start()
        let store = MemoryCredentialStore()
        let c = HMCClient(origin: m.origin, store: store, session: Wire.session())
        try await c.login(user: "alice", passphrase: "alice-pass")
        await c._setAccessToken("refused.by.hmc")
        store.setRefreshToken("revoked")
        let (me0, ref0) = (Wire.count("/_hmc/api/me"), Wire.count("/_hmc/api/refresh"))

        await #expect(throws: HMError.unauthenticated("invalid refresh token")) { try await c.me() }
        #expect(Wire.count("/_hmc/api/me") - me0 == 1)
        #expect(Wire.count("/_hmc/api/refresh") - ref0 == 1)
        #expect(store.refreshToken() == nil)
    }

    /// Concurrent 401s share one refresh: two would rotate each other's token dead.
    @Test func concurrent401sShareOneRefresh() async throws {
        let m = try await MockHMC.start()
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore(), session: Wire.session())
        try await c.login(user: "alice", passphrase: "alice-pass")
        await c._setAccessToken("refused.by.hmc")
        let ref0 = Wire.count("/_hmc/api/refresh")
        async let a = c.me()
        async let b = c.apps()
        async let d = c.me()
        let (x, y, z) = try await (a, b, d)
        #expect(x.sub == "alice" && z.sub == "alice" && y.count == 1)
        #expect(Wire.count("/_hmc/api/refresh") - ref0 == 1)
    }

    /// An access token about to expire is renewed before use, not sent to die.
    @Test func expiringTokenRenewedBeforeUse() async throws {
        let m = try await MockHMC.start()
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore(), session: Wire.session())
        try await c.login(user: "alice", passphrase: "alice-pass")
        await c._setAccessToken("about.to.die", expiresIn: 5)
        let (me0, ref0) = (Wire.count("/_hmc/api/me"), Wire.count("/_hmc/api/refresh"))
        #expect(try await c.me().sub == "alice")
        #expect(Wire.count("/_hmc/api/me") - me0 == 1)
        #expect(Wire.count("/_hmc/api/refresh") - ref0 == 1)
    }

    /// The web view's cookie grant: a token HMC accepts, expiring when HMC says, renewed when stale.
    @Test func accessGrantCarriesExpiry() async throws {
        let m = try await MockHMC.start()
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore(), session: Wire.session())
        let s = try await c.login(user: "alice", passphrase: "alice-pass")
        let g = try await c.accessGrant()
        #expect(abs(g.expires.timeIntervalSinceNow - TimeInterval(s.expiresIn)) < 5)
        await c._setAccessToken("about.to.die", expiresIn: 5)
        let g2 = try await c.accessGrant()
        #expect(g2.token != "about.to.die")
        #expect(g2.expires.timeIntervalSinceNow > 60)
    }

    @Test func logoutRevokes() async throws {
        let m = try await MockHMC.start()
        let store = MemoryCredentialStore()
        let c = HMCClient(origin: m.origin, store: store)
        try await c.login(user: "alice", passphrase: "alice-pass")
        let ref = store.refreshToken()!
        try await c.logout()
        #expect(store.refreshToken() == nil)
        await #expect(throws: HMError.unauthenticated("not signed in")) { try await c.me() }
        let replay = HMCClient(origin: m.origin, store: MemoryCredentialStore(ref))
        await #expect(throws: HMError.unauthenticated("invalid refresh token")) { try await replay.refresh() }
    }

    /// A mounted app through HMC: its contract validates against the pinned schema with
    /// base_path matching the mount, and its routes take HMC's token (M-2, M-4).
    @Test func mountedAppThroughHMC() async throws {
        let m = try await MockHMC.start()
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        try await c.login(user: "alice", passphrase: "alice-pass")
        let app = c.app(try await c.apps()[0])
        #expect(app.base.absoluteString == m.origin.absoluteString + "/demo/")

        let contract = try await app.contract()
        #expect(contract.app == "demo" && contract.basePath == "/demo" && contract.isManaged)

        struct Who: Decodable { let sub: String }
        #expect(try JSONDecoder().decode(Who.self, from: try await app.get("api/v1/whoami")).sub == "alice")
        let search = try JSONSerialization.jsonObject(with: try await app.get(contract.search! + "?q=apples")) as! [String: Any]
        let row = (search["rows"] as! [[String: Any]])[0]["from"] as! [String: String]
        #expect(row["uri"] == "hm://demo/note/1")
    }

    /// Without a token the app refuses (mount rule 6), and a device token it does not accept
    /// is a 401 with no renewal to try.
    @Test func appWithoutValidTokenRefuses() async throws {
        let m = try await MockHMC.start()
        let base = m.origin.appendingPathComponent("demo/")
        await #expect(throws: HMError.unauthenticated("unauthenticated")) {
            try await AppClient(base: base, auth: nil).get("api/v1/whoami")
        }
        await #expect(throws: HMError.unauthenticated("device token refused")) {
            try await AppClient(base: base, auth: StaticToken("nope")).get("api/v1/whoami")
        }
        // The contract itself is unauthenticated.
        #expect(try await AppClient(base: base, auth: nil).contract().app == "demo")
    }

    /// A token minted with the mock's published test key is accepted by the mock app: the
    /// direct-mode path, same SDK, only base URL and token differ (M-1).
    @Test func directModeWithDeviceToken() async throws {
        let m = try await MockHMC.start()
        let now = Int(Date().timeIntervalSince1970)
        let tok = signed(["iss": "hmc", "aud": m.origin.absoluteString, "sub": "bob", "iat": now, "exp": now + 600, "jti": "t"])
        let app = AppClient(base: m.origin.appendingPathComponent("demo"), auth: StaticToken(tok))
        struct Who: Decodable { let sub: String }
        #expect(try JSONDecoder().decode(Who.self, from: try await app.get("api/v1/whoami")).sub == "bob")
    }
}
