import Foundation
import Testing
@testable import HMSDK

/// HMC's routing client API against canned answers in the shapes proposed as contract 1.9
/// (labmk/hmkit#196). Stubs, not mock-hmc: the pinned mock does not serve these routes yet.
/// When 1.9 is pinned, the same calls run against mock-hmc in MockHMCTests and these stay as
/// the decoding checks (docs/architecture.md).
@Suite("Routing (stubbed)")
struct RoutingTests {
    /// A client whose every request is answered by `answer`, keyed by a host unique to the test so
    /// concurrent tests never see each other's stubs.
    func client(_ answer: @escaping @Sendable (URLRequest) -> (Int, String)) async -> (HMCClient, Stub.Log) {
        let host = "t\(UUID().uuidString.prefix(8).lowercased()).test"
        let log = Stub.register(host, answer)
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Stub.self]
        let client = HMCClient(origin: URL(string: "https://\(host)")!, store: MemoryCredentialStore(),
                               session: URLSession(configuration: c))
        await client._setAccessToken("tok")
        return (client, log)
    }

    static let receipt = #"{"id":7,"parent":null,"at":1760300000,"sha256":"ab","filename":"p.jpg","app":"hmfoto","hint":null,"uri":"hm://hmfoto/photograph/115","label":"p.jpg","via":"upload","result":"delivered","detail":"","attempts":1,"spool":null}"#
    static let copy = #"{"id":8,"parent":7,"at":1760300001,"sha256":"ab","filename":"p.jpg","app":"hmfoto","hint":null,"uri":"hm://hmfoto/photo/4","label":"p","via":"auto","result":"delivered","detail":""}"#

    func photo() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("hm-test-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]).write(to: u)
        return u
    }

    /// The row homesrv's HMC sends for Grafana (2026-10-14): not an HM app, so no health and no
    /// icon. It once made `apps()` throw for the whole list.
    @Test func appsWithANonHMApp() async throws {
        let (c, _) = await client { _ in (200, #"{"apps":[{"app":"grafana","name":"Grafana","version":"","base_path":"/grafana","icon":null,"health":null},{"app":"hmfoto","name":"HMfoto","version":"6.08.3","base_path":"/hmfoto","icon":"icon.svg","health":"api/health"}]}"#) }
        let apps = try await c.apps()
        #expect(apps.map(\.app) == ["grafana", "hmfoto"] && apps[0].health == nil && apps[1].health == "api/health")
    }

    @Test func spoolWithoutTargets() async throws {
        let (c, log) = await client { _ in (201, #"{"spool":"s1","sha256":"ab","preselected":[{"app":"hmfoto","hint":null}],"targets":[{"app":"hmfoto","label":"HMfoto","hints":[]}]}"#) }
        let s = try await c.ingest(file: try photo(), filename: "p.jpg", mime: "image/jpeg")
        #expect(s == Spooled(spool: "s1", sha256: "ab", preselected: [IngestTarget(app: "hmfoto")], automatic: nil,
                             targets: [IngestOption(app: "hmfoto", label: "HMfoto", hints: [])]))
        let r = try #require(log.requests.first)
        #expect(r.httpMethod == "POST" && r.url?.path == "/_hmc/api/ingest")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(r.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=hm-") == true)
    }

    @Test func autoIngestReturnsReceiptsWithCopies() async throws {
        let (c, _) = await client { _ in (200, #"{"receipts":[\#(Self.receipt),\#(Self.copy)]}"#) }
        let rs = try await c.ingest(file: try photo(), filename: "p.jpg", mime: "image/jpeg", targets: .auto)
        #expect(rs.map(\.id) == [7, 8])
        #expect(rs[0].result == .delivered && !rs[0].isAutomaticCopy)
        #expect(rs[1].parent == 7 && rs[1].isAutomaticCopy)
    }

    @Test func multipartCarriesTargetsThenFile() throws {
        let src = try photo()
        let b = try Multipart.file(src, filename: "a\"b\r\n\n.jpg", mime: "image/jpeg", targets: .auto)
        defer { try? FileManager.default.removeItem(at: b.url) }
        let body = try Data(contentsOf: b.url)
        let boundary = String(b.contentType.split(separator: "=").last!)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.hasPrefix("--\(boundary)\r\nContent-Disposition: form-data; name=\"targets\"\r\n\r\nauto\r\n"))
        #expect(text.contains("name=\"file\"; filename=\"a_b___.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"))
        #expect(body.range(of: try Data(contentsOf: src)) != nil)
        #expect(text.hasSuffix("\r\n--\(boundary)--\r\n"))
    }

    @Test func explicitTargetsAreJSON() {
        #expect(IngestTargets.apps([IngestTarget(app: "hmbi", hint: "invoice"), IngestTarget(app: "hmfoto")]).field
                == #"[{"app":"hmbi","hint":"invoice"},{"app":"hmfoto"}]"#)
    }

    @Test func sendAndDiscardUseTheSpool() async throws {
        let (c, log) = await client { r in r.httpMethod == "DELETE" ? (204, "") : (200, #"{"receipts":[\#(Self.receipt)]}"#) }
        _ = try await c.send(spool: "s1", targets: .auto)
        try await c.discard(spool: "../apps")
        #expect(log.requests.map { "\($0.httpMethod!) \($0.url!.path)" } == ["POST /_hmc/api/ingest/s1/send", "DELETE /_hmc/api/ingest/-"])
    }

    @Test func receiptsUndoAndUnknownResult() async throws {
        let (c, log) = await client { r in
            r.url!.path.hasSuffix("/undo") ? (200, #"{"result":"undone"}"#)
                : (200, #"{"receipts":[\#(Self.receipt.replacingOccurrences(of: "\"delivered\"", with: "\"queued-elsewhere\""))]}"#)
        }
        let rs = try await c.receipts(app: "hmfoto")
        #expect(rs.first?.result == .other("queued-elsewhere") && rs.first?.result.isFinal == false)
        #expect(try await c.undo(receipt: 7) == "undone")
        #expect(log.requests.map { $0.url!.path + ($0.url!.query.map { "?" + $0 } ?? "") }
                == ["/_hmc/api/receipts?app=hmfoto", "/_hmc/api/receipts/7/undo"])
    }

    @Test func undoRefusedByTheApp() async throws {
        let (c, _) = await client { _ in (403, #"{"error":"hmbi does not let you remove it"}"#) }
        await #expect(throws: HMError.forbidden("hmbi does not let you remove it")) { try await c.undo(receipt: 9) }
    }

    @Test func searchFlagsLateApps() async throws {
        let (c, log) = await client { _ in (200, #"{"q":"a b","apps":[{"app":"hmtrip","label":"HMTrip","status":"ok","rows":[{"from":{"app":"hmtrip","uri":"hm://hmtrip/trip/3","label":"Rome"},"snippet":"a b"}],"partial":false},{"app":"hmbi","label":"hmbi","status":"late","rows":[],"partial":true}]}"#) }
        let a = try await c.search("a b")
        #expect(a.apps.map(\.answered) == [true, false])
        #expect(a.apps[0].rows[0].from.uri == "hm://hmtrip/trip/3" && a.apps[0].rows[0].score == nil)
        #expect(log.requests.first?.url?.query == "q=a%20b")
    }

    @Test func resolveIsAbsolute() async throws {
        let (c, _) = await client { _ in (200, #"{"uri":"hm://hmtrip/trip/3","label":"Rome","url":"https://hmc.example/hmtrip/#trip/3","kind":"trip","app":"hmtrip"}"#) }
        #expect(try await c.resolve(uri: "hm://hmtrip/trip/3").url == "https://hmc.example/hmtrip/#trip/3")
    }

    @Test func backgroundRequestCarriesTokenAndBodyFile() async throws {
        let (c, _) = await client { _ in (500, "") }
        let (req, body) = try await c.backgroundIngest(file: try photo(), filename: "p.jpg", mime: "image/jpeg")
        defer { try? FileManager.default.removeItem(at: body) }
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok" && req.httpBody == nil)
        #expect(FileManager.default.fileExists(atPath: body.path))
        #expect(try HMCClient.ingestAnswer(status: 200, body: Data(#"{"receipts":[\#(Self.receipt)]}"#.utf8)).count == 1)
        #expect(throws: HMError.unauthenticated("expired")) {
            try HMCClient.ingestAnswer(status: 401, body: Data(#"{"error":"expired"}"#.utf8))
        }
    }
}

/// URLProtocol stub: answers per host, records each request.
final class Stub: URLProtocol, @unchecked Sendable {
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var reqs: [URLRequest] = []
        var requests: [URLRequest] { lock.withLock { reqs } }
        func add(_ r: URLRequest) { lock.withLock { reqs.append(r) } }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: (Log, @Sendable (URLRequest) -> (Int, String))] = [:]

    static func register(_ host: String, _ f: @escaping @Sendable (URLRequest) -> (Int, String)) -> Log {
        let log = Log()
        lock.withLock { routes[host] = (log, f) }
        return log
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let host = request.url?.host, let (log, f) = Self.lock.withLock({ Self.routes[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
        }
        log.add(request)
        let (st, body) = f(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: st, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
