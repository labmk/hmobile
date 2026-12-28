import CryptoKit
import Foundation
import Testing
@testable import HMSDK

/// The queue sending a file over `parts_above` in parts (hmobile#266) against the pinned mock-hmc,
/// over a foreground URLSession: start, a background task per part, `complete` as an upload task.
@Suite(.serialized) struct UploadPartsQueueTests {
    /// Passes tasks to a foreground session, records each key, and can swallow some (a task iOS
    /// lost, or one still running when the app was killed).
    final class Recording: UploadTransport, @unchecked Sendable {
        let inner = URLSessionTransport(identifier: nil)
        let lock = NSLock()
        var keys: [String] = []
        var methods: [String] = []
        var swallow: (String) -> Bool = { _ in false }
        var events: AsyncStream<UploadEvent> { inner.events }
        func start(_ request: URLRequest, body: URL, key: String) {
            let drop = lock.withLock { keys.append(key); methods.append(request.httpMethod ?? ""); return swallow(key) }
            if !drop { inner.start(request, body: body, key: key) }
        }
        func inFlight() async -> Set<String> { await inner.inFlight() }
        func parts(_ n: Int) -> Int { lock.withLock { keys.filter { $0.contains(".part-\(n)-") }.count } }
        var completes: Int { lock.withLock { keys.filter { $0.contains("done-") }.count } }
    }

    static func setUp(partBytes: Int) async throws -> (MockHMC, HMCClient) {
        let m = try await MockHMC.start(testControl: true)
        var r = URLRequest(url: m.origin.appendingPathComponent("_mock/control")); r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["part_bytes": partBytes])
        _ = try await URLSession.shared.data(for: r)
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        try await c.login(user: "alice", passphrase: "alice-pass")
        return (m, c)
    }

    static func file(_ bytes: Int) throws -> (URL, String) {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("hm-parts-\(UUID().uuidString).bin")
        var d = Data(UUID().uuidString.utf8)
        while d.count < bytes { d.append(contentsOf: d.prefix(bytes - d.count)) }
        try d.write(to: u)
        return (u, SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined())
    }

    static func until(_ q: UploadQueue, seconds: Double = 20, _ done: @escaping (UploadQueue.Snapshot) -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done(await q.snapshot) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out: \(await q.snapshot.entries.map { "\($0.state) \($0.detail)" })")
    }

    /// Over `parts_above` a file is not held for a larger `max_bytes` (the 1.59 rule): it goes as
    /// three parts and a `complete`, and HMC's receipt carries the whole file's sha256. A file
    /// under it still goes in one request.
    @Test func overPartsAboveGoesInPartsWhateverTheLimit() async throws {
        let (m, c) = try await Self.setUp(partBytes: 1024)
        let t = Recording()
        let q = try UploadQueue(directory: FileManager.default.temporaryDirectory.appendingPathComponent("hm-pq-\(UUID().uuidString)"), client: c, transport: t)
        await q.setLimit(100)
        await q.setParts(above: 1024, hmcMax: 1 << 20)
        let (big, sha) = try Self.file(3000)
        let (small, _) = try Self.file(80)
        let e = try #require(try await q.enqueue(file: big, filename: "video.txt", mime: "text/plain"))
        try await q.enqueue(file: small, filename: "small.txt", mime: "text/plain")
        await q.start()
        try await Self.until(q) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect((0..<3).map(t.parts) == [1, 1, 1])
        #expect(t.completes == 1)
        #expect(t.lock.withLock { t.methods.filter { $0 == "PUT" }.count } == 3)
        #expect(t.lock.withLock { t.keys.filter { !$0.contains(".part-") && !$0.contains("done-") }.count } == 1)
        let r = try await c.receipts().first { $0.filename == "video.txt" }
        #expect(r?.sha256 == sha)
        #expect(await q.snapshot.entries.first { $0.id == e.id }?.parts == nil)
        withExtendedLifetime(m) {}
    }

    /// Without `parts_above` support (parts false) the 1.58 behaviour holds: the file waits.
    @Test func withoutPartsAnOversizeFileWaits() async throws {
        let (m, c) = try await Self.setUp(partBytes: 1024)
        let t = Recording()
        let q = try UploadQueue(directory: FileManager.default.temporaryDirectory.appendingPathComponent("hm-pq-\(UUID().uuidString)"), client: c, transport: t)
        await q.setLimit(1000)
        await q.setParts(above: nil, hmcMax: nil)
        let (big, _) = try Self.file(3000)
        let e = try #require(try await q.enqueue(file: big, filename: "video.txt", mime: "text/plain"))
        await q.start()
        try await Task.sleep(for: .milliseconds(300))
        let held = try #require(await q.snapshot.entries.first { $0.id == e.id })
        #expect(held.state == .queued && held.detail.hasPrefix("Waits for"))
        #expect(t.lock.withLock { t.keys.isEmpty })
        withExtendedLifetime(m) {}
    }

    /// Killed with part 2 in flight: a new queue on the same directory reads `received` from HMC
    /// and sends part 2 and `complete` only. A part whose answer was lost goes again; the others
    /// do not.
    @Test func afterAKillOnlyWhatHMCLacksGoesAgain() async throws {
        let (m, c) = try await Self.setUp(partBytes: 1024)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hm-pq-\(UUID().uuidString)")
        let first = Recording()
        first.swallow = { $0.contains(".part-2-") }
        let q1 = try UploadQueue(directory: dir, client: c, transport: first, retryDelays: [0.05])
        await q1.setParts(above: 1024, hmcMax: nil)
        let (big, sha) = try Self.file(3000)
        try await q1.enqueue(file: big, filename: "clip.txt", mime: "text/plain")
        await q1.start()
        try await Self.until(q1) { _ in first.parts(2) == 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(first.parts(0) == 1 && first.parts(1) == 1 && first.completes == 0)
        #expect(await q1.snapshot.entries.first?.parts?.receivedBytes == 2048)
        await q1.shutdown()

        let second = Recording()
        let q2 = try UploadQueue(directory: dir, client: c, transport: second, retryDelays: [0.05])
        await q2.setParts(above: 1024, hmcMax: nil)
        await q2.start()
        try await Self.until(q2) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect(second.parts(0) == 0 && second.parts(1) == 0 && second.parts(2) == 1 && second.completes == 1)
        #expect(try await c.receipts().first { $0.filename == "clip.txt" }?.sha256 == sha)
        withExtendedLifetime(m) {}
    }

    /// The share extension does not post a file over `parts_above` as one body: it records it
    /// queued, and the app's queue sends it in parts with the chosen targets.
    @Test func aSharedFileOverPartsAboveGoesThroughTheAppQueue() async throws {
        let (m, c) = try await Self.setUp(partBytes: 1024)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hm-pq-\(UUID().uuidString)")
        let ext = Recording(), app = Recording()
        let (big, sha) = try Self.file(2500)
        let shared = try await ShareInbox(directory: dir).send(file: big, filename: "shared.txt", mime: "text/plain", client: c,
                                                               transport: ext, targets: .apps([IngestTarget(app: "demo")]), partsAbove: 1024)
        #expect(shared.state == .queued && shared.task == nil)
        #expect(ext.lock.withLock { ext.keys.isEmpty })
        let q = try UploadQueue(directory: dir, client: c, transport: app)
        await q.setParts(above: 1024, hmcMax: nil)
        await q.start()
        try await Self.until(q) { $0.entries.first?.state == .sent }
        #expect(app.parts(0) == 1 && app.parts(1) == 1 && app.parts(2) == 1 && app.completes == 1)
        let r = try await c.receipts().first { $0.filename == "shared.txt" }
        #expect(r?.sha256 == sha && r?.app == "demo")
        withExtendedLifetime(m) {}
    }
}
