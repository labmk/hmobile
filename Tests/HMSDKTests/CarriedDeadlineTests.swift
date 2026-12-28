import Foundation
import Testing
@testable import HMSDK

@Suite(.serialized) struct CarriedDeadlineTests {
    final class Fixture {
        let root: URL, origin: URL, app: AppClient, process: Process
        init() async throws {
            root = try CarriedStoreTests.root()
            try Self.config(root, hang: "", revision: 1)
            process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["python3", Repo.root.appendingPathComponent("Tests/Fixtures/carried-deadline.py").path, root.path]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run()
            let port = root.appendingPathComponent("port")
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: port.path) { try await Task.sleep(for: .milliseconds(20)) }
            origin = URL(string: "http://127.0.0.1:" + (try String(contentsOf: port, encoding: .utf8)))!
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 0.4
            app = AppClient(base: origin, auth: nil, session: URLSession(configuration: config))
        }
        deinit { process.terminate(); try? FileManager.default.removeItem(at: root) }
        static func config(_ root: URL, hang: String, revision: Int, etag: String = "\"1118\"") throws {
            try JSONSerialization.data(withJSONObject: ["hang": hang, "revision": revision, "etag": etag]).write(to: root.appendingPathComponent("config.json"), options: .atomic)
        }
        func configure(_ phase: String, revision: Int = 1) throws { try Self.config(root, hang: phase, revision: revision) }
        func events() throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: root.appendingPathComponent("events.json"))) }
        var identity: CarriedIdentity { CarriedIdentity(origin: origin, account: "invented", app: "demo") }
    }
    private var declaration: AppContract.Sync {
        get throws { try JSONDecoder().decode(AppContract.Sync.self, from: Data(#"{"url":"api/sync","kinds":["person"],"stage":"api/stage"}"#.utf8)) }
    }

    @Test func arrivingBytesCannotExtendTheCompleteBodyDeadline() async throws {
        let f = try await Fixture()
        try f.configure("sync")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 10
        let app = AppClient(base: f.origin, auth: nil, session: URLSession(configuration: config))
        var request = URLRequest(url: f.origin.appendingPathComponent("api/sync"))
        request.timeoutInterval = 0.4
        let start = ContinuousClock.now
        do { _ = try await app.syncResponse(request); Issue.record("Dripping body must meet a total deadline") }
        catch HMError.transport {} catch { throw error }
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(try f.events()["held"] == .array([.string("sync")]))
    }

    @Test func hangingSyncAndResourceBodiesReleaseWalkAndPreserveUsableSnapshot() async throws {
        let f = try await Fixture(), sync = try declaration
        let store = try CarriedStore(root: f.root, identity: f.identity)
        let before = try await store.synchronize(using: f.app, declaration: sync)
        for phase in ["sync", "file"] {
            try f.configure(phase, revision: phase == "file" ? 2 : 1)
            let start = ContinuousClock.now
            do { _ = try await store.synchronize(using: f.app, declaration: sync); Issue.record("Held body must time out") }
            catch { #expect(ContinuousClock.now - start < .seconds(3)) }
            #expect(await store.progress().state == .offline)
            #expect(try await store.current() == before)
            #expect(try await store.resource("files/1.txt") == Data("Invented resource 1".utf8))
        }
        try f.configure("", revision: 2)
        let fresh = try await store.synchronize(using: f.app, declaration: sync)
        #expect(fresh.asOf == 2 && fresh != before)
        #expect(await store.progress().state == .ready)
        #expect(try await store.resource("files/2.txt") == Data("Invented resource 2".utf8))
        #expect(try f.events()["held"] == .array([.string("sync"), .string("file")]))
    }

    @Test func acceptedStageWithHangingAnswerRetriesSameUUIDAndBytes() async throws {
        let f = try await Fixture(), sync = try declaration
        let file = f.root.appendingPathComponent("picked.txt"), id = UUID().uuidString
        try Data("Invented stage bytes".utf8).write(to: file)
        try f.configure("stage")
        do { _ = try await f.app.stageFile(sync, id: id, file: file, filename: "picked.txt", mime: "text/plain"); Issue.record("Held stage must time out") }
        catch HMError.transport {} catch { throw error }
        try f.configure("")
        let answer = try await f.app.stageFile(sync, id: id, file: file, filename: "picked.txt", mime: "text/plain")
        #expect(answer.stage.id == id && answer.stage.bytes == 20)
        #expect(try f.events()["stages"] == .number(1))
        #expect(try f.events()["stageReplays"] == .number(1))
    }

    @Test func acceptedActionWithHangingAnswerRemainsUncertainAndReconcilesAfterRestart() async throws {
        let f = try await Fixture(), sync = try declaration
        let store = try CarriedStore(root: f.root, identity: f.identity)
        _ = try await store.synchronize(using: f.app, declaration: sync)
        let action = try JSONDecoder().decode(ViewAction.self, from: Data(#"{"id":"edit","label":{"en":"Edit"},"method":"PATCH","path":"items/person/{id}","form":[{"key":"name","type":"string","label":"Name"}]}"#.utf8))
        let outbox = try CarriedOutbox(store: store), now = Date()
        let queued = try await outbox.enqueue(kind: "person", action: action, target: "1", baseRev: 1, form: ["name": .string("Invented changed")])
        try f.configure("action")
        try await outbox.drain(using: f.app, now: now)
        let held = try #require(try await outbox.operations().first)
        #expect(held.state == .retry && held.uncertain && held.id == queued.id)
        await #expect(throws: CarriedError.self) { try await outbox.discard(queued.id) }
        try f.configure("")
        let cold = try CarriedOutbox(store: CarriedStore(root: f.root, identity: f.identity))
        try await cold.drain(using: f.app, now: now.addingTimeInterval(100))
        #expect(try await cold.operations().first?.state == .sent)
        #expect(try f.events()["writes"] == .number(1))
        #expect(try f.events()["replays"] == .number(1))
    }

    /// hmobile#443: the exact answer HMTrip gave for Add lodging, over a real URLSession. The weak
    /// tag is what Cloudflare makes of it when it compresses the answer.
    @Test(arguments: ["\"1118\"", "W/\"1118\""]) func itemActionThatCreatesAChildIsSentOnce(etag: String) async throws {
        let f = try await Fixture(), sync = try declaration
        try Fixture.config(f.root, hang: "", revision: 1, etag: etag)
        let store = try CarriedStore(root: f.root, identity: f.identity)
        _ = try await store.synchronize(using: f.app, declaration: sync)
        let action = try JSONDecoder().decode(ViewAction.self, from: Data(#"{"id":"add-lodging","label":{"en":"Add lodging"},"method":"POST","path":"items/person/{id}/records/lodging","on":"item","form":[{"key":"title","type":"string","label":"Title"}]}"#.utf8))
        let outbox = try CarriedOutbox(store: store), now = Date()
        _ = try await outbox.enqueue(kind: "person", action: action, target: "1", form: ["title": .string("Invented inn")])
        try await outbox.drain(using: f.app, now: now)
        let sent = try #require(try await outbox.operations().first)
        #expect(sent.state == .sent, "\(sent.message ?? "")")
        #expect(sent.answer?.uri == "hm://demo/record/46" && sent.answer?.rev == 1118)
        try await outbox.drain(using: f.app, now: now.addingTimeInterval(4000))
        #expect(try f.events()["writes"] == .number(1))
        #expect(try f.events()["replays"] == .number(0))
    }

    @Test func writeRevisionReadsOnlyAQuotedNumber() {
        #expect(AppClient.writeRevision("\"7\"") == 7 && AppClient.writeRevision("W/\"7\"") == 7)
        for bad in ["7", "\"\"", "W/7", "w/\"7\"", "\"7-gzip\"", "\"-7\"", "\"7\", \"7\"", ""] {
            #expect(AppClient.writeRevision(bad) == nil, "\(bad)")
        }
    }

    /// An answer that stays unreadable is resent under the same key; after three the person may remove it.
    @Test func unreadableAnswerCanBeRemovedAfterThreeAttempts() async throws {
        let f = try await Fixture(), sync = try declaration
        try Fixture.config(f.root, hang: "", revision: 1, etag: "\"broken\"")
        let store = try CarriedStore(root: f.root, identity: f.identity)
        _ = try await store.synchronize(using: f.app, declaration: sync)
        let action = try JSONDecoder().decode(ViewAction.self, from: Data(#"{"id":"add-lodging","label":{"en":"Add lodging"},"method":"POST","path":"items/person/{id}/records/lodging","on":"item","form":[]}"#.utf8))
        let outbox = try CarriedOutbox(store: store), now = Date()
        let queued = try await outbox.enqueue(kind: "person", action: action, target: "1", form: [:])
        #expect(try await outbox.nextRetry() == nil)
        for attempt in 1...3 {
            await #expect(throws: CarriedError.self) { if attempt > 1 { try await outbox.discard(queued.id) } else { throw CarriedError.unavailable } }
            try await outbox.drain(using: f.app, now: now.addingTimeInterval(Double(attempt) * 4000))
            let held = try #require(try await outbox.operations().first)
            #expect(held.state == .retry && held.uncertain && held.removable == (attempt == 3))
            #expect(try await outbox.nextRetry() == held.retryAt)
        }
        try await outbox.discard(queued.id)
        #expect(try await outbox.operations().first?.state == .discarded)
        #expect(try await outbox.nextRetry() == nil)
        #expect(try f.events()["writes"] == .number(1))
    }

    /// Attempts made without a connection never add up to a long wait.
    @Test func offlineAttemptsWaitAMinuteAtMost() async throws {
        let f = try await Fixture(), sync = try declaration
        let store = try CarriedStore(root: f.root, identity: f.identity)
        _ = try await store.synchronize(using: f.app, declaration: sync)
        let action = try JSONDecoder().decode(ViewAction.self, from: Data(#"{"id":"delete","label":{"en":"Delete"},"method":"DELETE","path":"items/person/{id}","on":"item","form":[]}"#.utf8))
        let outbox = try CarriedOutbox(store: store)
        let queued = try await outbox.enqueue(kind: "person", action: action, target: "1", baseRev: 1)
        var now = Date()
        for _ in 0..<8 {
            try await outbox.drain(now: now) { _, _, _, _, _ throws(HMError) in throw .transport("The Internet connection appears to be offline.") }
            let due = try #require(try await outbox.nextRetry())
            #expect(due > now && due <= now.addingTimeInterval(60))
            now = due
        }
        #expect(try await outbox.operations().first?.removable == false)
        await #expect(throws: CarriedError.self) { try await outbox.discard(queued.id) }
    }
}
