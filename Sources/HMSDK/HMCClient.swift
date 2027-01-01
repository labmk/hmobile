import Foundation

/// Supplies the bearer token for an app's authenticated routes. HMC's session is one (managed
/// mode, M-4); a standalone app's device token is another (direct mode). M-1: the two modes
/// differ only in base URL and this.
public protocol AccessTokenProvider: Sendable {
    /// A token believed valid now.
    func accessToken() async throws(HMError) -> String
    /// `stale` got a 401: return a fresh token, or throw `.unauthenticated`. Called at most once
    /// per request (spec §5).
    func renew(after stale: String) async throws(HMError) -> String
}

/// A device token that cannot be renewed: a 401 means pair again.
public struct StaticToken: AccessTokenProvider {
    public let token: String
    public init(_ token: String) { self.token = token }
    public func accessToken() async throws(HMError) -> String { token }
    public func renew(after stale: String) async throws(HMError) -> String {
        throw .unauthenticated("device token refused")
    }
}

public struct SignIn: Sendable, Equatable {
    public let user: String
    public let expiresIn: Int
}

public struct AccessGrant: Sendable, Equatable {
    public let token: String
    public let expires: Date
}

public struct Me: Sendable, Equatable, Decodable {
    public let sub: String
    public let exp: Int
}

/// One row of `GET /_hmc/api/apps`: an app the person may see.
public struct AppEntry: Sendable, Equatable, Codable {
    public let app: String
    public let name: String?
    public let version: String
    public let basePath: String
    public let icon: String?
    /// Null for an app HMC mounts that is not an HM app (Grafana on homesrv, measured 2026-10-14):
    /// one such row must not make the whole list undecodable.
    public let health: String?
    public let badge: Bool?
    public let opensFirst: Bool?
    public let scan: DocumentScan?
    public let product: String?
    public init(app: String, name: String? = nil, version: String, basePath: String,
                icon: String? = nil, health: String? = nil, badge: Bool? = nil, opensFirst: Bool? = nil, scan: DocumentScan? = nil, product: String? = nil) {
        self.app = app; self.name = name; self.version = version; self.basePath = basePath
        self.icon = icon; self.health = health; self.badge = badge; self.opensFirst = opensFirst
        self.scan = scan; self.product = product
    }
    enum CodingKeys: String, CodingKey { case app, name, version, icon, health, badge, scan, product, opensFirst = "default", basePath = "base_path" }
}

/// `GET /_hmc/api/apps` as HMC answers it. Only `apps` is the contract's; HMC also sends the
/// links shown to the person, who they are and the upload limit for this connection, which its web
/// launcher and `<hm-bar>` use. Each is optional here, so a server that sends only `apps` (the
/// mock) still decodes.
public struct Home: Sendable, Equatable, Codable {
    public struct Link: Sendable, Equatable, Codable {
        public let id: String?
        public let name: String
        public let url: String
        public let icon: String?
        enum CodingKeys: String, CodingKey { case id, name, url, icon }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(String.self, forKey: .id)) ?? (try? c.decode(Int.self, forKey: .id)).map(String.init)
            name = try c.decode(String.self, forKey: .name)
            url = try c.decode(String.self, forKey: .url)
            icon = try c.decodeIfPresent(String.self, forKey: .icon)
        }
    }
    public struct Person: Sendable, Equatable, Codable {
        public let handle: String
        public let display: String
        public let isAdmin: Bool
        enum CodingKeys: String, CodingKey { case handle, display, isAdmin = "is_admin" }
    }
    /// The largest file HMC takes from this client as it is connected now: through Cloudflare the
    /// edge's 100 MB cap counts too (HMC#259), and a bigger body dies there without an answer.
    public struct UploadLimit: Sendable, Equatable, Codable {
        public let maxBytes: Int
        public let hmcMaxBytes: Int?
        public let viaEdge: Bool?
        /// HMC takes uploads in parts (1.59); absent from an older HMC, which is false.
        public let parts: Bool?
        /// The household's size above which a file goes in parts on every path (1.60).
        public let partsAbove: Int?
        enum CodingKeys: String, CodingKey { case maxBytes = "max_bytes", hmcMaxBytes = "hmc_max_bytes", viaEdge = "via_edge", parts, partsAbove = "parts_above" }
        public init(maxBytes: Int, hmcMaxBytes: Int? = nil, viaEdge: Bool? = nil, parts: Bool? = nil, partsAbove: Int? = nil) {
            self.maxBytes = maxBytes; self.hmcMaxBytes = hmcMaxBytes; self.viaEdge = viaEdge; self.parts = parts; self.partsAbove = partsAbove
        }
        /// The size above which a file goes in parts, nil when HMC takes none. A 1.59 HMC names
        /// no `parts_above`: it splits past `max_bytes`. The client never decides on `via_edge`.
        public var splitAbove: Int? { parts == true ? (partsAbove ?? maxBytes) : nil }
    }
    public let apps: [AppEntry]
    public let links: [Link]
    public let me: Person?
    public let upload: UploadLimit?
    public let contract: String?
    /// HMC's own version, `x.yy.z` (contract 1.57). Nil from an older HMC: the account Info then
    /// shows no HMC line, never "unknown" as a fault.
    public let hmc: String?
    public let preferences: HomePreferences?

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        apps = try c.decode([AppEntry].self, forKey: .apps)
        links = (try? c.decodeIfPresent([Link].self, forKey: .links)) ?? []
        me = try? c.decodeIfPresent(Person.self, forKey: .me)
        upload = try? c.decodeIfPresent(UploadLimit.self, forKey: .upload)
        contract = try? c.decodeIfPresent(String.self, forKey: .contract)
        hmc = (try? c.decodeIfPresent(String.self, forKey: .hmc)).flatMap { $0.isEmpty ? nil : $0 }
        preferences = try c.decodeIfPresent(HomePreferences.self, forKey: .preferences)
    }
    enum CodingKeys: String, CodingKey { case apps, links, me, upload, contract, hmc, preferences = "home" }
}

/// HMC's client API, `/_hmc/api/` (spec §4), for a native client: bearer tokens and a
/// body-carried refresh token. Cookies are never sent or stored here; the web view (M1) gets
/// its own.
public actor HMCClient: AccessTokenProvider {
    public nonisolated let origin: URL
    public nonisolated let activity: ClientActivity
    public nonisolated let readRecovery: ReadRecovery?
    private let store: CredentialStore
    let http: HTTP
    private let now: @Sendable () -> Date
    private let didReadHome: (@Sendable (HMCClient, Home) async -> Void)?
    /// Held around every refresh when another process (the share extension) holds the same
    /// refresh token: tokens rotate and a reused one revokes the family (spec §4).
    private let refreshLock: FileLock?
    private let performRefreshActivity: RefreshActivity.Perform

    private var access: (token: String, expires: Date)?
    private var renewing: Task<String, Error>?

    /// Renew this long before `expires_in` runs out rather than send a token about to die.
    static let margin: TimeInterval = 30

    public init(origin: URL, store: CredentialStore, session: URLSession? = nil, refreshLock: FileLock? = nil, readRecovery: ReadRecovery? = nil,
                didReadHome: (@Sendable (HMCClient, Home) async -> Void)? = nil,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.init(origin: origin, store: store, session: session, refreshLock: refreshLock, readRecovery: readRecovery,
                  didReadHome: didReadHome, now: now, performRefreshActivity: RefreshActivity.perform)
    }

    init(origin: URL, store: CredentialStore, session: URLSession? = nil, refreshLock: FileLock? = nil, readRecovery: ReadRecovery? = nil,
         didReadHome: (@Sendable (HMCClient, Home) async -> Void)? = nil,
         now: @escaping @Sendable () -> Date = Date.init, performRefreshActivity: @escaping RefreshActivity.Perform) {
        self.origin = origin
        self.store = store
        let activity = ClientActivity()
        self.activity = activity
        self.readRecovery = readRecovery
        self.refreshLock = refreshLock
        self.performRefreshActivity = performRefreshActivity
        self.http = HTTP(session: session ?? HTTP.nativeSession(), recovery: readRecovery, activity: activity)
        self.now = now
        self.didReadHome = didReadHome
    }

    func api(_ path: String) -> URL { origin.appendingPathComponent("_hmc/api/" + path) }

    // MARK: session

    @discardableResult
    public func login(user: String, passphrase: String) async throws(HMError) -> SignIn {
        let (st, body) = try await http.send(.post(api("login"), json: ["user": user, "passphrase": passphrase]))
        return try adopt(st, body)
    }

    /// Exchanges the stored refresh token for a new pair. Rotating: the old one is dead after this.
    @discardableResult
    /// Under `refreshLock` the token is read only once the lock is held, so a second process
    /// waiting on it uses the token the first one just stored, never the one it spent.
    public func refresh() async throws(HMError) -> SignIn {
        guard let refreshLock else { return try await refreshHeld(activity: nil) }
        let activity = RefreshActivity(file: refreshLock)
        let result = await activity.run(using: performRefreshActivity) {
            do throws(HMError) {
                try await activity.acquire()
                return .success(try await self.refreshHeld(activity: activity))
            } catch { return .failure(error) }
        }
        return try result.get()
    }

    private func refreshHeld(activity: RefreshActivity?) async throws(HMError) -> SignIn {
        let ref = if let activity {
            try activity.whileHeld { () throws(HMError) in try readRefresh() }
        } else { try readRefresh() }
        guard let ref else { throw .unauthenticated("not signed in") }
        guard !Task.isCancelled else { throw .transport("session refresh cancelled") }
        let (st, body) = try await http.send(.post(api("refresh"), json: ["refresh_token": ref]))
        if let activity {
            return try activity.whileHeld { () throws(HMError) in try finishRefresh(st, body) }
        }
        return try finishRefresh(st, body)
    }

    private func finishRefresh(_ st: Int, _ body: Data) throws(HMError) -> SignIn {
        if st == 401 { access = nil; try writeRefresh(nil) }
        return try adopt(st, body)
    }

    /// Revokes the refresh token on HMC and forgets both tokens locally, whatever HMC answers.
    public func logout() async throws(HMError) {
        let ref = try readRefresh()
        access = nil
        try writeRefresh(nil)
        guard let ref else { return }
        let (st, body) = try await http.send(.post(api("logout"), json: ["refresh_token": ref]))
        guard st == 204 || st == 200 else { throw HTTP.error(st, body) }
    }

    public var isSignedIn: Bool { (try? readRefresh()) != nil }

    // MARK: calls

    public func me() async throws(HMError) -> Me {
        try HTTP.decode(Me.self, try await authorized(URLRequest(url: api("me"))))
    }

    public func apps() async throws(HMError) -> [AppEntry] {
        try await home().apps
    }

    /// The whole `GET /_hmc/api/apps` answer: the contract's `apps`, and what HMC adds for its own
    /// launcher (links, who is signed in, the upload limit on this connection).
    public func home() async throws(HMError) -> Home {
        let home = try HTTP.decode(Home.self, try await authorized(URLRequest(url: api("apps"))))
        if let reported = home.contract {
            guard let version = ContractVersion(reported), version.major == HMContract.pinned.major else {
                throw .contract(["HMC speaks contract \(reported), this app speaks \(HMContract.pinned)."])
            }
        }
        if !Task.isCancelled { await didReadHome?(self, home) }
        return home
    }

    public func keys() async throws(HMError) -> JWKS {
        let (st, body) = try await http.send(URLRequest(url: api("keys")))
        guard st == 200 else { throw HTTP.error(st, body) }
        return try HTTP.decode(JWKS.self, body)
    }

    public func healthy() async -> Bool {
        let r = try? await http.send(URLRequest(url: origin.appendingPathComponent("_hmc/healthz")))
        return r?.0 == 200
    }

    /// A client for a mounted app, carrying this session's token (M-2, M-4).
    public nonisolated func app(_ entry: AppEntry) -> AppClient {
        AppClient(base: HMSDK.resolve(String(entry.basePath.dropFirst()) + "/", against: origin), auth: self, readRecovery: readRecovery, activity: activity)
    }

    private func authorized(_ req: URLRequest) async throws(HMError) -> Data {
        try await HTTP.authorized(req, auth: self, http: http)
    }

    // MARK: AccessTokenProvider

    public func accessToken() async throws(HMError) -> String {
        if let a = access, a.expires.timeIntervalSince(now()) > Self.margin { return a.token }
        return try await renew(after: access?.token ?? "")
    }

    /// A live access token with its expiry, for a web view's `hm_access` cookie (M-4): the cookie
    /// must die when the token does, and be re-set before then.
    public func accessGrant() async throws(HMError) -> AccessGrant {
        let token = try await accessToken()
        return AccessGrant(token: token, expires: access?.expires ?? now().addingTimeInterval(Self.margin))
    }

    public func renew(after stale: String) async throws(HMError) -> String {
        // Another request already renewed past the token that failed: use its result.
        if let a = access, a.token != stale, a.expires.timeIntervalSince(now()) > Self.margin { return a.token }
        if let t = renewing {
            do { return try await t.value } catch { throw error as? HMError ?? .transport("\(error)") }
        }
        let t = Task { () async throws -> String in
            try await self.refresh()
            guard let a = self.access else { throw HMError.unauthenticated("refresh gave no token") }
            return a.token
        }
        renewing = t
        defer { renewing = nil }
        do { return try await t.value } catch { throw error as? HMError ?? .transport("\(error)") }
    }

    // MARK: internals

    private struct TokenResponse: Decodable {
        let access_token: String
        let token_type: String
        let expires_in: Int
        let refresh_token: String
        let user: String
    }

    /// Internal, not private: the person API's passphrase change answers with the `login` body and
    /// must be adopted exactly as a sign-in is (Person.swift).
    func adopt(_ st: Int, _ body: Data) throws(HMError) -> SignIn {
        guard st == 200 else { throw HTTP.error(st, body) }
        let r = try HTTP.decode(TokenResponse.self, body)
        guard r.token_type == "Bearer" else { throw .decoding("token_type \(r.token_type)") }
        try writeRefresh(r.refresh_token)
        access = (r.access_token, now().addingTimeInterval(TimeInterval(r.expires_in)))
        return SignIn(user: r.user, expiresIn: r.expires_in)
    }

    private func readRefresh() throws(HMError) -> String? {
        do { return try store.refreshToken() } catch { throw .transport("credential store: \(error)") }
    }
    private func writeRefresh(_ t: String?) throws(HMError) {
        do { try store.setRefreshToken(t) } catch { throw .transport("credential store: \(error)") }
    }

    #if DEBUG
    /// Tests only: replace the in-memory access token (e.g. with one the server will refuse).
    func _setAccessToken(_ token: String, expiresIn: TimeInterval = 900) {
        access = (token, now().addingTimeInterval(expiresIn))
    }
    #endif
}

/// An hm app at `base` (`https://hmc.../hmtrip/` managed, `http://ip:port/` standalone).
public struct AppClient: Sendable {
    public var carried: CarriedReader?

    public func carrying(_ reader: CarriedReader) -> AppClient {
        var copy = self; copy.carried = reader; return copy
    }
    /// Durable sync owns its own retry/deadline policy and can receive OS background time.
    public func withoutReadRecovery() -> AppClient {
        var copy = self; copy.http.foregroundRetries = false; return copy
    }
    /// A copy on its own URLSession, so no request reuses a pooled connection. A connection
    /// that died while the phone slept hangs the next request until its bound (hmobile#252).
    /// Same configuration (so a test's protocol stubs still apply). Call `finish()` when done:
    /// a session lives until invalidated.
    public func withFreshConnection() -> AppClient {
        var copy = self; copy.http.session = URLSession(configuration: http.session.configuration); return copy
    }
    public func finish() { http.session.finishTasksAndInvalidate() }
    public let base: URL
    public let auth: AccessTokenProvider?
    var http: HTTP

    public init(base: URL, auth: AccessTokenProvider?, session: URLSession? = nil, readRecovery: ReadRecovery? = nil, activity: ClientActivity? = nil) {
        self.base = base.absoluteString.hasSuffix("/") ? base : base.appendingPathComponent("")
        self.auth = auth
        self.http = HTTP(session: session ?? HTTP.nativeSession(), recovery: readRecovery, activity: activity)
    }

    /// `<base>/.well-known/hm-app.json`, unauthenticated, validated against the pinned schema.
    public func contract() async throws(HMError) -> AppContract {
        if let metadata = try await carried?.metadata() { return try AppContract.parseCarried(metadata.contract, fetchedFrom: base) }
        let (st, body) = try await http.send(URLRequest(url: resolve(".well-known/hm-app.json", against: base)))
        guard st == 200 else { throw HTTP.error(st, body) }
        return try AppContract.parse(body, fetchedFrom: base)
    }

    /// GET a contract-relative route with the bearer token; one renewal on 401.
    public func get(_ rel: String) async throws(HMError) -> Data {
        if let bytes = try await carried?.resource(rel) { return bytes }
        let expected = try await carried?.classedResource(rel)
        let req = URLRequest(url: resolve(rel, against: base))
        guard let auth else {
            let (st, body) = try await http.send(req)
            guard (200..<300).contains(st) else { throw HTTP.error(st, body) }
            return body
        }
        let body = try await HTTP.authorized(req, auth: auth, http: http)
        if let expected { try await carried?.rememberResource(body, path: rel, expected: expected) }
        return body
    }
}

struct HTTP: Sendable {
    var session: URLSession
    var recovery: ReadRecovery? = nil
    var foregroundRetries = true
    var activity: ClientActivity? = nil

    /// No cookie jar: a native client carries its tokens itself, and a shared jar would hand
    /// `hm_refresh` to whatever else uses the session.
    static func nativeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }

    func send(_ req: URLRequest, bodyFile: URL? = nil,
              progress: (@Sendable (TransferProgress) -> Void)? = nil,
              delegate: URLSessionTaskDelegate? = nil, capture: ResponseCapture? = nil) async throws(HMError) -> (Int, Data) {
        let id = UUID()
        // A file body or progress callback denotes a transfer, not a foreground read.
        let scope = (req.httpMethod == nil || req.httpMethod == "GET") && bodyFile == nil && progress == nil ? recovery : nil
        // A new OS/background read keeps its existing fail-fast policy. Only a read
        // begun in the foreground retains a recovery wait through inactivity.
        let active = await scope?.foreground == true
        let policy = foregroundRetries && active ? scope : nil
        do {
            let observer = progress.map(UploadObserver.init)
            let answer = try await bounded(req) {
                var attempt = 0
                while true {
                    try await scope?.check()
                    try await policy?.wait(attempt: attempt)
                    do {
                        let (d, r): (Data, URLResponse)
                        if let bodyFile { (d, r) = try await session.upload(for: req, fromFile: bodyFile, delegate: observer) }
                        else { (d, r) = try await session.data(for: req, delegate: delegate) }
                        try await scope?.check()
                        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
                        capture?.set(r as? HTTPURLResponse)
                        if let policy, bodyFile == nil, progress == nil, [502, 503, 504].contains(status) {
                            try await policy.failed(id); attempt += 1; continue
                        }
                        return (status, d, attempt)
                    } catch {
                        guard let policy, bodyFile == nil, progress == nil, ReadRecovery.transient(error) else { throw error }
                        try await policy.failed(id); attempt += 1
                    }
                }
            }
            await policy?.finished(id)
            if answer.2 > 0 { await activity?.record(.recoveredRead) }
            return (answer.0, answer.1)
        } catch {
            await policy?.finished(id)
            throw .transport(error.localizedDescription)
        }
    }

    /// URLRequest's timeout measures inactivity, so a server dripping bytes can
    /// retain a walk's lock forever. Bound the complete body, and cancel URLSession
    /// before returning; a later walk can then retry its durable identities.
    /// `total` lengthens the bound for a body of known size (a carried resource): a flat
    /// 60 s cut every large file on LTE or VPN before it could finish (hmobile#237).
    func bounded<T: Sendable>(_ request: URLRequest, total: TimeInterval? = nil, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let seconds = min(max(request.timeoutInterval, total ?? 0), session.configuration.timeoutIntervalForResource)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(max(0.001, seconds)))
                // A bare URLError(.timedOut) reads "NSURLErrorDomain error -1001" on the phone,
                // naming neither the request nor the bound (hmobile#237).
                let path = request.url.map { $0.path } ?? "request"
                throw URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "\(path) not complete in \(Int(seconds.rounded())) s"])
            }
            defer { group.cancelAll() }
            guard let answer = try await group.next() else { throw URLError(.cancelled) }
            return answer
        }
    }

    func recordWrite(_ request: URLRequest, status: Int) async {
        guard (200..<300).contains(status), let method = request.httpMethod, !["GET", "HEAD"].contains(method) else { return }
        await activity?.record(.write)
    }

    /// Retired read callers must not obtain or rotate credentials before transport.
    func checkReadGeneration(_ request: URLRequest) async throws(HMError) {
        guard request.httpMethod == nil || request.httpMethod == "GET" else { return }
        do { try await recovery?.check() }
        catch { throw .transport(error.localizedDescription) }
    }

    /// Bearer request with the spec §5 retry rule: on 401, renew once and retry once.
    static func authorized(_ req: URLRequest, auth: AccessTokenProvider, http: HTTP,
                           bodyFile: URL? = nil,
                           progress: (@Sendable (TransferProgress) -> Void)? = nil,
                           delegate: URLSessionTaskDelegate? = nil, capture: ResponseCapture? = nil) async throws(HMError) -> Data {
        try await http.checkReadGeneration(req)
        var tok = try await auth.accessToken()
        for attempt in 0..<2 {
            var r = req
            r.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
            r.setValue(AppLanguage.code, forHTTPHeaderField: "Accept-Language")
            if let bodyFile, let bytes = try? bodyFile.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                progress?(TransferProgress(sent: 0, total: Int64(bytes)))
            }
            let (st, body) = try await http.send(r, bodyFile: bodyFile, progress: progress, delegate: delegate, capture: capture)
            if (200..<300).contains(st) { await http.recordWrite(req, status: st); return body }
            if st == 401 && attempt == 0 {
                try await http.checkReadGeneration(req)
                tok = try await auth.renew(after: tok); continue
            }
            throw error(st, body)
        }
        throw .unauthenticated("refused after renewal")
    }

    /// Keeps the response body for an explicitly handled status, with one renewal on 401.
    /// The person API defaults to 502 when HMC saved its record but an app refused the change.
    static func authorizedWithStatus(_ req: URLRequest, auth: AccessTokenProvider,
                                     http: HTTP, additionalStatus: Int = 502) async throws(HMError) -> (Int, Data) {
        try await http.checkReadGeneration(req)
        var tok = try await auth.accessToken()
        for attempt in 0..<2 {
            var r = req
            r.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
            r.setValue(AppLanguage.code, forHTTPHeaderField: "Accept-Language")
            let (st, body) = try await http.send(r)
            if (200..<300).contains(st) || st == additionalStatus { await http.recordWrite(req, status: st); return (st, body) }
            if st == 401 && attempt == 0 {
                try await http.checkReadGeneration(req)
                tok = try await auth.renew(after: tok); continue
            }
            throw error(st, body)
        }
        throw .unauthenticated("refused after renewal")
    }

    static func error(_ st: Int, _ body: Data) -> HMError {
        // An app's own routes, outside the contract, say why in FastAPI's `detail`.
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        // `message` is a refusal in the reader's language, beside the code in `error`.
        let msg = (object?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? object?["error"] as? String ?? object?["detail"] as? String ?? "HTTP \(st)"
        switch st {
        case 401: return .unauthenticated(msg)
        case 403: return .forbidden(msg)
        default: return .http(st, msg)
        }
    }

    static func decode<T: Decodable>(_ t: T.Type, _ d: Data) throws(HMError) -> T {
        do { return try JSONDecoder().decode(t, from: d) } catch { throw .decoding("\(T.self): \(error)") }
    }
}

extension URLRequest {
    static func post(_ url: URL, json: [String: String]) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: json)
        return r
    }
}
