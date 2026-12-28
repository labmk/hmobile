import Foundation
import Testing
@testable import HMSDK

/// The share extension's handoff (docs/architecture.md) against mock-hmc: the extension's side
/// is a `ShareInbox` with its own transport, the app's a queue on the same directory.
@Suite(.serialized) struct ShareAgainstMockHMC {
    typealias Q = UploadQueueAgainstMockHMC

    static func file(_ tag: String) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("hm-share-\(tag)-\(UUID().uuidString).txt")
        try Data("shared \(tag) \(UUID().uuidString)".utf8).write(to: u)
        return u
    }

    static func lockFile() -> FileLock {
        FileLock(FileManager.default.temporaryDirectory.appendingPathComponent("hm-lock-\(UUID().uuidString)"))
    }

    /// The app and the extension refresh at the same moment on one stored token. Under the lock
    /// the second uses the token the first stored; without it, one of them replays a spent token
    /// and HMC revokes the session.
    @Test func refreshUnderLockKeepsTheSession() async throws {
        let m = try await MockHMC.start()
        let store = MemoryCredentialStore()
        let lock = Self.lockFile()
        let app = HMCClient(origin: m.origin, store: store, refreshLock: lock)
        let ext = HMCClient(origin: m.origin, store: store, refreshLock: lock)
        try await app.login(user: "alice", passphrase: "alice-pass")
        for _ in 0..<5 {
            async let a = app.refresh()
            async let b = ext.refresh()
            _ = try await (a, b)
        }
        #expect(store.refreshToken() != nil)
        #expect(try await app.me().sub == "alice")
        #expect(try await ext.me().sub == "alice")
    }

    /// The extension lives to see the answer: it records it, and the app's queue imports the
    /// entry and plays the answer into the ledger, receipts included.
    @Test func answerRecordedByTheExtension() async throws {
        let m = try await MockHMC.start()
        let c = try await Q.client(m)
        let d = Q.dir()
        let inbox = ShareInbox(directory: d)
        let ext = URLSessionTransport(identifier: nil)
        let e = try await inbox.send(file: try Self.file("alive"), filename: "alive.txt", mime: "text/plain",
                                     client: c, transport: ext)
        for await ev in ext.events {
            inbox.record(ev)
            if case .finished = ev { break }
        }
        #expect(inbox.pending("answers").count == 1)

        let q = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        await q.start()
        let got = await q.snapshot.entries
        #expect(got.count == 1 && got[0].id == e.id && got[0].state == .sent && !got[0].receipts.isEmpty)
        #expect(inbox.pending("inbox").isEmpty && inbox.pending("answers").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("files/\(e.id)").path))
    }

    /// The extension is gone before the answer: iOS wakes the app for the extension's session,
    /// and the queue hears it there.
    @Test func answerHeardByTheApp() async throws {
        let m = try await MockHMC.start()
        let c = try await Q.client(m)
        let d = Q.dir()
        let ext = URLSessionTransport(identifier: nil)
        let q = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        await q.start()
        await q.listen(ext)
        // Written after the app's import: the answer itself brings the entry in.
        let e = try await ShareInbox(directory: d).send(file: try Self.file("gone"), filename: "gone.txt",
                                                        mime: "text/plain", client: c, transport: ext)
        try await Q.until(q) { $0.entries.first?.state == .sent }
        #expect(await q.snapshot.entries.map(\.id) == [e.id])
    }

    /// A share entry no task carries stays uploading through the grace (the extension's session
    /// may hold it), then goes again on the app's session.
    @Test func lostShareEntryWaitsOutTheGrace() async throws {
        let m = try await MockHMC.start()
        let c = try await Q.client(m)
        let d = Q.dir()
        // A transport that takes the task and never runs it: the extension killed mid-way.
        final class Dropped: UploadTransport, @unchecked Sendable {
            let events = AsyncStream<UploadEvent> { _ in }
            func start(_: URLRequest, body _: URL, key _: String) {}
            func inFlight() async -> Set<String> { [] }
        }
        let fresh = try await ShareInbox(directory: d).send(file: try Self.file("fresh"), filename: "fresh.txt",
                                                            mime: "text/plain", client: c, transport: Dropped())
        let old = try await ShareInbox(directory: d).send(file: try Self.file("old"), filename: "old.txt",
                                                          mime: "text/plain", client: c, transport: Dropped())
        // Age the second one past the grace.
        let f = d.appendingPathComponent("inbox/\(old.id).json")
        var aged = try JSONDecoder().decode(UploadQueue.Entry.self, from: Data(contentsOf: f))
        aged = UploadQueue.Entry(id: aged.id, source: nil, filename: aged.filename, mime: aged.mime, sha256: aged.sha256,
                                 added: Date().addingTimeInterval(-ShareInbox.grace - 60), state: .uploading,
                                 task: aged.task, attempts: 0, receipts: [], app: nil, detail: "")
        try JSONEncoder().encode(aged).write(to: f)

        let q = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        await q.start()
        try await Q.until(q) { s in s.entries.first { $0.id == old.id }?.state == .sent }
        let s = await q.snapshot.entries
        #expect(s.first { $0.id == fresh.id }?.state == .uploading)
    }

    /// What a kill leaves outside the ledger goes once past the grace; a fresh one may be the
    /// extension's mid-share, and a staged copy an entry names stays.
    @Test func killLeftoversSweptAfterTheGrace() async throws {
        let m = try await MockHMC.start()
        let c = try await Q.client(m)
        let d = Q.dir()
        // Enqueued, never started: the ledger names it, nothing has sent it.
        let q = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        let kept = try #require(try await q.enqueue(file: try Self.file("kept"), filename: "kept.txt", mime: "text/plain"))
        let fm = FileManager.default
        let aged = Date().addingTimeInterval(-ShareInbox.grace - 60)
        func put(_ path: String, old: Bool) throws -> URL {
            let u = d.appendingPathComponent(path)
            try Data("left".utf8).write(to: u)
            if old { try fm.setAttributes([.modificationDate: aged], ofItemAtPath: u.path) }
            return u
        }
        let orphan = try put("files/\(UUID().uuidString)", old: true)
        let body = try put("bodies/\(UUID().uuidString).multipart", old: true)
        let temp = try put("ledger.json.sb-0000-test", old: true)
        let fresh = try put("files/\(UUID().uuidString)", old: false)
        try fm.setAttributes([.modificationDate: aged], ofItemAtPath: d.appendingPathComponent("files/\(kept.id)").path)

        // The relaunch: sent only if the sweep left its aged copy, which the ledger names.
        let q2 = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        await q2.start()
        try await Q.until(q2) { s in s.entries.first { $0.id == kept.id }?.state == .sent }
        #expect(!fm.fileExists(atPath: orphan.path))
        #expect(!fm.fileExists(atPath: body.path))
        #expect(!fm.fileExists(atPath: temp.path))
        #expect(fm.fileExists(atPath: fresh.path))
    }
}

@Suite(.serialized) struct DirectedShareRecovery {
    typealias Q = UploadQueueAgainstMockHMC

    /// The same chosen app/hint/into survives cross-process collection and a cold restart.
    /// Auto must never replace it while uploads are paused or an attempt is retried.
    @Test func explicitDestinationSurvivesPauseAndRelaunch() async throws {
        let m = try await MockHMC.start(), c = try await Q.client(m), d = Q.dir()
        defer { try? FileManager.default.removeItem(at: d) }
        let first = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        try await first.setUserPaused(true)
        let selected = [IngestTarget(app: "demo", hint: "note")]
        let entry = try await ShareInbox(directory: d).send(file: try ShareAgainstMockHMC.file("directed"),
            filename: "directed.txt", mime: "text/plain", client: c,
            transport: URLSessionTransport(identifier: nil), targets: .apps(selected))
        #expect(entry.state == .queued && entry.directedTargets == selected)
        await first.start()
        #expect(await first.snapshot.entries.first?.directedTargets == selected)
        await first.shutdown()
        let cold = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        await cold.start()
        #expect(await cold.snapshot.paused)
        #expect(await cold.snapshot.entries.first?.directedTargets == selected)
        try await cold.setUserPaused(false)
        try await Q.until(cold) { $0.entries.first?.state == .sent }
        let receipts = try await c.receipts()
        #expect(receipts.contains { $0.app == "demo" && $0.hint == "note" && $0.filename == "directed.txt" })
        #expect(await cold.snapshot.entries.first?.directedTargets == selected)
        await cold.shutdown()
    }

    @Test func refusedDirectedShareRetriesTheChosenDestination() async throws {
        let m = try await MockHMC.start(), c = try await Q.client(m), d = Q.dir()
        defer { try? FileManager.default.removeItem(at: d) }
        final class Held: UploadTransport, @unchecked Sendable {
            let events = AsyncStream<UploadEvent> { _ in }
            func start(_: URLRequest, body _: URL, key _: String) {}
            func inFlight() async -> Set<String> { [] }
        }
        let inbox = ShareInbox(directory: d)
        let chosen = [IngestTarget(app: "demo", hint: "note")]
        let entry = try await inbox.send(file: try ShareAgainstMockHMC.file("retry"),
            filename: "directed-retry.txt", mime: "text/plain", client: c, transport: Held(), targets: .apps(chosen))
        inbox.record(.finished(key: try #require(entry.task), status: 400, body: Data(), error: nil))
        let queue = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        await queue.start()
        #expect(await queue.snapshot.entries.first?.state == .failed)
        await queue.retry(entry.id)
        try await Q.until(queue) { $0.entries.first?.state == .sent }
        let receipts = try await c.receipts()
        #expect(receipts.contains { $0.filename == "directed-retry.txt" && $0.app == "demo" && $0.hint == "note" })
        #expect(await queue.snapshot.entries.first?.directedTargets == chosen)
        await queue.shutdown()
    }

    @Test func directedRequestAndLegacyDecodeAreIndependent() async throws {
        let m = try await MockHMC.start(), c = try await Q.client(m), d = Q.dir()
        defer { try? FileManager.default.removeItem(at: d) }
        final class Capture: UploadTransport, @unchecked Sendable {
            let events = AsyncStream<UploadEvent> { _ in }
            private let lock = NSLock()
            private var bodies: [Data] = []
            func start(_: URLRequest, body: URL, key _: String) {
                let data = try! Data(contentsOf: body)
                lock.withLock { bodies.append(data) }
            }
            func inFlight() async -> Set<String> { [] }
            var captured: [Data] { lock.withLock { bodies } }
        }
        let transport = Capture()
        let targets = [IngestTarget(app: "demo", hint: "note", into: "hm://demo/trip/invented")]
        let e = try await ShareInbox(directory: d).send(file: try ShareAgainstMockHMC.file("body"),
            filename: "body.txt", mime: "text/plain", client: c, transport: transport, targets: .apps(targets))
        let body = String(decoding: try #require(transport.captured.first), as: UTF8.self)
        let field = try #require(body.components(separatedBy: "\r\n\r\n").dropFirst().first?.components(separatedBy: "\r\n").first)
        let routes = try JSONDecoder().decode([IngestTarget].self, from: Data(field.utf8))
        #expect(routes == targets)
        #expect(body.contains("\"app\":\"demo\"") && !body.contains("\r\nauto\r\n"))
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as! [String: Any]
        legacy.removeValue(forKey: "directedTargets")
        let decoded = try JSONDecoder().decode(UploadQueue.Entry.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.directedTargets == nil)
        #expect(e.directedTargets == targets)
    }
}
