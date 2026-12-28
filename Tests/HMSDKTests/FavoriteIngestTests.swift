import Foundation
import Testing
@testable import HMSDK

@Suite(.serialized) struct FavoriteIngestTests {
    private func metadata(automatic: String = #"[{"app":"pictures","hint":null},{"app":"archive","hint":"keep"},{"app":"documents","hint":null}]"#) throws -> Spooled {
        try JSONDecoder().decode(Spooled.self, from: Data("""
        {"spool":"fixture-spool","sha256":"ab","preselected":[],"automatic":\(automatic),
         "targets":[{"app":"pictures","label":"Pictures","hints":["favorite"]},
                    {"app":"archive","label":"Archive","hints":["favorite","keep"]},
                    {"app":"documents","label":"Documents","hints":[]}]}
        """.utf8))
    }

    @Test func onlyDeclaredSelectedTargetsGainHint() throws {
        #expect(try metadata().automaticTargets(adding: "favorite") == .apps([
            IngestTarget(app: "pictures", hint: "favorite"), IngestTarget(app: "archive", hint: "keep"),
            IngestTarget(app: "documents")]))
        #expect(try metadata(automatic: "[]").automaticTargets(adding: "favorite") == .apps([]))
        let old = try JSONDecoder().decode(Spooled.self, from: Data(#"{"spool":"old","sha256":"ab","preselected":[],"targets":[{"app":"pictures","label":"Pictures","hints":["favorite"]}]}"#.utf8))
        #expect(old.automatic == nil && old.automaticTargets(adding: "favorite") == .auto)
    }

    final class Held: UploadTransport, @unchecked Sendable {
        struct Request { let request: URLRequest; let body: Data; let key: String }
        let events: AsyncStream<UploadEvent>
        private let continuation: AsyncStream<UploadEvent>.Continuation
        private let lock = NSLock()
        private var requests: [Request] = []
        private var live: Set<String> = []
        init() { (events, continuation) = AsyncStream.makeStream() }
        var all: [Request] { lock.withLock { requests } }
        func start(_ request: URLRequest, body: URL, key: String) {
            let bytes = (try? Data(contentsOf: body)) ?? Data()
            lock.withLock { requests.append(Request(request: request, body: bytes, key: key)); live.insert(key) }
        }
        func inFlight() async -> Set<String> { lock.withLock { live } }
        func finish(_ key: String, status: Int, body: Data) {
            _ = lock.withLock { live.remove(key) }
            continuation.yield(.finished(key: key, status: status, body: body, error: nil))
        }
    }

    private func client() async -> HMCClient {
        let (c, _) = await RoutingTests().client { _ in (500, "") }
        return c
    }
    private func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw MockHMC.Missing(what: "queue transition timed out")
    }
    private func receipts(_ result: String = "delivered") -> Data {
        Data(#"{"receipts":[\#(RoutingTests.receipt.replacingOccurrences(of: "delivered", with: result))]}"#.utf8)
    }
    private func canonical(_ data: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: .sortedKeys)
    }

    @Test func stagedSendRetryAndRestartKeepRoutingAndProvenance() async throws {
        let d = UploadQueueAgainstMockHMC.dir(), c = await client(), first = Held()
        defer { try? FileManager.default.removeItem(at: d) }
        let q = try UploadQueue(directory: d, client: c, transport: first)
        await q.setIndexed(true)
        let e = try #require(try await q.enqueue(file: RoutingTests().photo(), filename: "invented.jpg", mime: "image/jpeg",
            source: "photos:overlap", remote: "ios-cloud:synthetic", hint: "favorite"))
        // Another selected ordinary album sees the same source without erasing its provenance.
        #expect(try await q.enqueue(file: RoutingTests().photo(), filename: "same.jpg", mime: "image/jpeg", source: "photos:overlap") == nil)
        await q.start()
        try await until { first.all.count == 1 }
        let stage = try #require(first.all.first)
        let multipart = String(decoding: stage.body, as: UTF8.self)
        #expect(!multipart.contains("name=\"targets\""))
        #expect(multipart.contains("ios-cloud:synthetic"))
        first.finish(stage.key, status: 201, body: try JSONEncoder().encode(metadata()))
        try await until { first.all.count == 2 }
        let send = first.all[1]
        #expect(send.request.url?.path == "/_hmc/api/ingest/fixture-spool/send")
        #expect(send.request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let targets = try #require(try JSONSerialization.jsonObject(with: send.body) as? [String: [[String: String]]])
        #expect(targets["targets"] == [["app":"pictures","hint":"favorite"], ["app":"archive","hint":"keep"], ["app":"documents"]])
        await q.shutdown()
        let second = Held(), restored = try UploadQueue(directory: d, client: c, transport: Held())
        #expect(await restored.snapshot.entries.first?.spool == (try metadata()))
        let relaunched = try UploadQueue(directory: d, client: c, transport: second)
        await relaunched.start()
        try await until { second.all.count == 1 }
        #expect(try canonical(second.all[0].body) == canonical(send.body))
        second.finish(second.all[0].key, status: 503, body: Data())
        try await until { second.all.count == 2 }
        #expect(try canonical(second.all[1].body) == canonical(send.body))
        second.finish(second.all[1].key, status: 200, body: receipts("duplicate"))
        try await until { await relaunched.snapshot.entries.first?.state == .duplicate }
        #expect(await relaunched.snapshot.entries.first?.id == e.id)
        #expect(await relaunched.hint(for: "photos:overlap") == "favorite")
        #expect(first.all.allSatisfy { $0.request.httpMethod == "POST" } && second.all.allSatisfy { $0.request.url!.path.hasSuffix("/send") })
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.appendingPathComponent("files").path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.appendingPathComponent("bodies").path).isEmpty)
        await relaunched.shutdown()
    }

    @Test func expiredSpoolRestagesWithoutDroppingHint() async throws {
        let d = UploadQueueAgainstMockHMC.dir(), t = Held(), q = try UploadQueue(directory: d, client: await client(), transport: t)
        defer { try? FileManager.default.removeItem(at: d) }
        try await q.enqueue(file: RoutingTests().photo(), filename: "invented.jpg", mime: "image/jpeg", hint: "favorite")
        await q.start()
        try await until { t.all.count == 1 }
        t.finish(t.all[0].key, status: 201, body: try JSONEncoder().encode(metadata()))
        try await until { t.all.count == 2 }
        t.finish(t.all[1].key, status: 404, body: Data())
        try await until { t.all.count == 3 }
        #expect(t.all[2].request.url?.path == "/_hmc/api/ingest")
        t.finish(t.all[2].key, status: 201, body: try JSONEncoder().encode(metadata()))
        try await until { t.all.count == 4 }
        #expect(try canonical(t.all[3].body) == canonical(t.all[1].body))
        t.finish(t.all[3].key, status: 200, body: receipts())
        try await until { await q.snapshot.entries.first?.state == .sent }
        #expect(t.all.allSatisfy { $0.request.httpMethod == "POST" })
        await q.shutdown()
    }

    @Test func indexClaimAndAlreadyKnownPathsKeepProvenanceWithoutUploading() async throws {
        let d = UploadQueueAgainstMockHMC.dir(), c = await client(), t = Held()
        defer { try? FileManager.default.removeItem(at: d) }
        let q = try UploadQueue(directory: d, client: c, transport: t)
        await q.adopt(["photos:claimed"])
        try await q.remember(hint: "favorite", sources: ["photos:claimed"])
        #expect(try await q.enqueue(file: RoutingTests().photo(), filename: "held.jpg", mime: "image/jpeg", source: "photos:claimed") == nil)
        await q.start()
        #expect(t.all.isEmpty)
        await q.shutdown()
        let restored = try UploadQueue(directory: d, client: c, transport: Held())
        #expect(await restored.knows(source: "photos:claimed"))
        #expect(await restored.hint(for: "photos:claimed") == "favorite")
        #expect(await restored.hint(for: "photos:ordinary") == nil)
    }

    @Test func ordinaryImportsRetainSinglePhaseAutoAndOldLedgerDecodes() async throws {
        let d = UploadQueueAgainstMockHMC.dir(), c = await client(), t = Held()
        defer { try? FileManager.default.removeItem(at: d) }
        let q = try UploadQueue(directory: d, client: c, transport: t)
        try await q.enqueue(file: RoutingTests().photo(), filename: "ordinary.jpg", mime: "image/jpeg", source: "ordinary")
        await q.start()
        try await until { t.all.count == 1 }
        #expect(String(decoding: t.all[0].body, as: UTF8.self).contains("name=\"targets\"\r\n\r\nauto"))
        t.finish(t.all[0].key, status: 200, body: receipts())
        try await until { await q.snapshot.entries.first?.state == .sent }
        await q.shutdown()
        var rows = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: d.appendingPathComponent("ledger.json"))) as? [[String: Any]])
        rows[0].removeValue(forKey: "ingestHint"); rows[0].removeValue(forKey: "spool")
        try JSONSerialization.data(withJSONObject: rows).write(to: d.appendingPathComponent("ledger.json"))
        let old = try UploadQueue(directory: d, client: c, transport: Held())
        let entry = await old.snapshot.entries.first
        #expect(entry?.ingestHint == nil && entry?.spool == nil)
        // A kill after provenance was written but before the ledger update must recover it.
        try JSONEncoder().encode(["ordinary": "favorite"]).write(to: d.appendingPathComponent("provenance.json"))
        let recovered = try UploadQueue(directory: d, client: c, transport: Held())
        #expect(await recovered.snapshot.entries.first?.ingestHint == "favorite")
    }

    @Test func hintedDeliveriesAndDuplicatesUseThePublicMockFlow() async throws {
        let m = try await MockHMC.start(testControl: true), c = try await UploadQueueAgainstMockHMC.client(m)
        let d = UploadQueueAgainstMockHMC.dir(), q = try UploadQueue(directory: d, client: c,
            transport: URLSessionTransport(identifier: nil), keep: 0)
        defer { try? FileManager.default.removeItem(at: d) }
        let file = try RoutingAgainstMockHMC.file("invented hinted duplicate \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        await q.setIndexed(true)
        // The mock advertises note rather than favorite: the same mechanism must use declarations.
        try await q.enqueue(file: file, filename: "synthetic.txt", mime: "text/plain", source: "local:a", remote: "remote:a", hint: "note")
        await q.start()
        try await until { await q.snapshot.entries.isEmpty }
        try await q.enqueue(file: file, filename: "synthetic.txt", mime: "text/plain", source: "local:b", remote: "remote:b", hint: "note")
        await q.pump()
        try await until { ((try? await c.receipts()) ?? []).filter { $0.filename == "synthetic.txt" }.count == 2 }
        let receipts = try await c.receipts().filter { $0.filename == "synthetic.txt" }
        #expect(receipts.map(\.result) == [.duplicate, .delivered])
        #expect(receipts.allSatisfy { $0.hint == "note" })
        try await until { await q.snapshot.entries.isEmpty }
        await q.shutdown()
        let restored = try UploadQueue(directory: d, client: c, transport: Held())
        #expect(await restored.hint(for: "local:a") == "note")
        #expect(await restored.knows(source: "local:a"))
    }
}
