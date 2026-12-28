import Foundation
import Testing
@testable import HMSDK

struct ReadRecoveryTests {
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var hits = 0
        var dates: [Date] = []
        func next() -> Int { lock.withLock { hits += 1; dates.append(Date()); return hits } }
        var times: [Date] { lock.withLock { dates } }
    }
    func setup(_ recovery: ReadRecovery? = nil, answer: @escaping @Sendable (URLRequest) -> (Int, String)) -> (HTTP, URL, Stub.Log) {
        let host = "read-\(UUID().uuidString).test"
        let log = Stub.register(host, answer)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [Stub.self]
        return (HTTP(session: URLSession(configuration: config), recovery: recovery), URL(string: "https://\(host)/")!, log)
    }
    func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<100 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
        Issue.record("Read recovery condition did not converge")
    }
    @Test func transientGatewaysRecoverWithCappedSpacingAndClearTheirOwnStatus() async throws {
        let recovery = ReadRecovery(delays: [0.04]), count = Counter()
        let (http, url, log) = setup(recovery) { _ in
            let n = count.next(); return (n <= 3 ? [502,503,504][n-1] : 200, "{}")
        }
        let work = Task { try await http.send(URLRequest(url: url)) }
        try await until { await recovery.recoveringCount == 1 }
        #expect(try await work.value.0 == 200)
        #expect(await recovery.recoveringCount == 0)
        #expect(log.requests.count == 4)
        #expect(zip(count.times, count.times.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 0.025 })
    }
    @Test func inactivityHoldsRetainedRetriesAndForegroundResumesThem() async throws {
        let recovery = ReadRecovery(delays: [0.15]), count = Counter()
        let (http, url, log) = setup(recovery) { _ in (count.next() == 1 ? 503 : 200, "{}") }
        let work = Task { try await http.send(URLRequest(url: url)) }
        try await until { await recovery.recoveringCount == 1 }
        await recovery.setActive(false)
        try await Task.sleep(for: .milliseconds(250))
        #expect(log.requests.count == 1)
        await recovery.setActive(true)
        #expect(try await work.value.0 == 200)
        #expect(log.requests.count == 2)
    }
    @Test func newBackgroundReadsFailFastWithoutBorrowingForegroundRetryTime() async throws {
        let recovery = ReadRecovery(active: false)
        let (http, url, log) = setup(recovery) { _ in (503, "{}") }
        #expect(try await http.send(URLRequest(url: url)).0 == 503)
        #expect(log.requests.count == 1)
        #expect(await recovery.recoveringCount == 0)
        await recovery.invalidate()
        do { _ = try await http.send(URLRequest(url: url)); Issue.record("An inactive retired client must still refuse work") } catch HMError.transport {}
        #expect(log.requests.count == 1)
    }
    @Test func cancellationAndRetiredGenerationCannotSendAnotherAttempt() async throws {
        for invalidate in [false, true] {
            let recovery = ReadRecovery(delays: [0.15])
            let (http, url, log) = setup(recovery) { _ in (503, "{}") }
            let work = Task { try await http.send(URLRequest(url: url)) }
            try await until { await recovery.recoveringCount == 1 }
            if invalidate { await recovery.invalidate() } else { work.cancel() }
            do { _ = try await work.value; Issue.record("Retired read must fail") } catch HMError.transport {}
            #expect(log.requests.count == 1)
            #expect(await recovery.recoveringCount == 0)
        }
    }
    @Test func unrelatedSuccessCannotHideAnOngoingRecovery() async throws {
        let recovery = ReadRecovery(delays: [0.1])
        let (http, url, _) = setup(recovery) { r in (r.url!.path == "/wait" ? 503 : 200, "{}") }
        let work = Task { try await http.send(URLRequest(url: url.appendingPathComponent("wait"))) }
        try await until { await recovery.recoveringCount == 1 }
        #expect(try await http.send(URLRequest(url: url)).0 == 200)
        #expect(await recovery.recoveringCount == 1)
        work.cancel(); _ = try? await work.value
        #expect(await recovery.recoveringCount == 0)
    }
    @Test func retryWaitsRemainInsideTheCompleteBodyDeadline() async throws {
        let recovery = ReadRecovery(delays: [3])
        let (http, url, log) = setup(recovery) { _ in (503, "{}") }
        var request = URLRequest(url: url); request.timeoutInterval = 0.8
        let start = ContinuousClock.now
        do { _ = try await http.send(request); Issue.record("The overall deadline must expire") } catch HMError.transport {}
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(log.requests.count == 1)
        #expect(await recovery.recoveringCount == 0)
    }
    @Test func retiredInFlightAnswerCannotBePublished() async throws {
        let recovery = ReadRecovery(), count = Counter()
        let (http, url, log) = setup(recovery) { _ in
            _ = count.next(); Thread.sleep(forTimeInterval: 0.15); return (200, "{}")
        }
        let work = Task { try await http.send(URLRequest(url: url)) }
        try await until { !count.times.isEmpty }
        await recovery.invalidate()
        do { _ = try await work.value; Issue.record("Late retired answer must be rejected") } catch HMError.transport {}
        #expect(log.requests.count == 1)
    }
    @Test func transportInterruptionRetriesButCancellationAndTLSDoNot() async throws {
        for kind in ["network", "cancelled", "tls"] {
            let count = Counter(), host = "fault-\(UUID().uuidString).test"
            RecoveryFaultWire.register(host) { _ in
                let n = count.next()
                if kind == "network" { return n <= 2 ? URLError(.networkConnectionLost) : nil }
                return URLError(kind == "tls" ? .serverCertificateUntrusted : .cancelled)
            }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [RecoveryFaultWire.self]
            let recovery = ReadRecovery(delays: [0.03])
            let http = HTTP(session: URLSession(configuration: config), recovery: recovery)
            let request = URLRequest(url: URL(string: "https://\(host)/")!)
            if kind == "network" {
                #expect(try await http.send(request).0 == 200)
                #expect(count.times.count == 3)
            } else {
                do { _ = try await http.send(request); Issue.record("Non-transient transport must fail") } catch HMError.transport {}
                #expect(count.times.count == 1)
            }
            #expect(await recovery.recoveringCount == 0)
        }
    }
    actor ObservedAuth: AccessTokenProvider {
        var accesses = 0
        func accessToken() async throws(HMError) -> String { accesses += 1; return "invented" }
        func renew(after stale: String) async throws(HMError) -> String { accesses += 1; return "renewed" }
    }
    @Test func retiredReadDoesNotObtainAnotherAccountsCredentials() async throws {
        let recovery = ReadRecovery(), auth = ObservedAuth()
        let (http, url, log) = setup(recovery) { _ in (200, "{}") }
        await recovery.invalidate()
        do { _ = try await HTTP.authorized(URLRequest(url: url), auth: auth, http: http); Issue.record("Retired authorization must fail") } catch HMError.transport {}
        do { _ = try await HTTP.authorizedWithStatus(URLRequest(url: url), auth: auth, http: http); Issue.record("Retired status authorization must fail") } catch HMError.transport {}
        #expect(await auth.accesses == 0)
        #expect(log.requests.isEmpty)
    }
    @Test func durableBackgroundClientRetainsIndependentDeadlinePolicy() async throws {
        let recovery = ReadRecovery(active: false)
        let (http, url, log) = setup(recovery) { _ in (200, "{}") }
        let app = AppClient(base: url, auth: nil, session: http.session, readRecovery: recovery)
        #expect(try await app.withoutReadRecovery().get("background") == Data("{}".utf8))
        #expect(log.requests.count == 1)
        #expect(app.http.recovery === recovery)
        #expect(!app.withoutReadRecovery().http.foregroundRetries)
        await recovery.invalidate()
        do { _ = try await app.withoutReadRecovery().get("retired"); Issue.record("Background policy must retain generation safety") } catch HMError.transport {}
        #expect(log.requests.count == 1)
        let hmc = HMCClient(origin: url, store: MemoryCredentialStore(), readRecovery: recovery)
        let entry = try JSONDecoder().decode(AppEntry.self, from: Data(#"{"app":"demo","version":"0.00.1","base_path":"/demo"}"#.utf8))
        #expect(hmc.app(entry).http.recovery === recovery)
    }
    @Test func optInNeverReplaysWritesRefusalsOrBusinessPartialAnswers() async throws {
        for method in ["POST", "PATCH", "PUT", "DELETE"] {
            let (http, url, log) = setup(ReadRecovery(delays: [0.01])) { _ in (502, "{}") }
            var request = URLRequest(url: url); request.httpMethod = method
            let answer = try await HTTP.authorizedWithStatus(request, auth: StaticToken("invented"), http: http)
            #expect(answer.0 == 502 && log.requests.count == 1)
        }
        for policy in [nil, ReadRecovery(delays: [0.01])] {
            for status in (policy == nil ? [503] : [400, 403, 404, 429, 500, 501]) {
                let (http, url, log) = setup(policy) { _ in (status, "{}") }
                #expect(try await http.send(URLRequest(url: url)).0 == status)
                #expect(log.requests.count == 1)
            }
        }
    }
}

private final class RecoveryFaultWire: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: @Sendable (URLRequest) -> URLError?] = [:]
    static func register(_ host: String, _ answer: @escaping @Sendable (URLRequest) -> URLError?) {
        lock.withLock { routes[host] = answer }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let host = request.url?.host, let answer = Self.lock.withLock({ Self.routes[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        if let error = answer(request) { client?.urlProtocol(self, didFailWithError: error); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
