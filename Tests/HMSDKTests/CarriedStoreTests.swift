import CryptoKit
import Foundation
import Testing
@testable import HMSDK

@Suite(.serialized) struct CarriedStoreTests {
    static func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("carried-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func login(_ mock: MockHMC, _ user: String = "alice") async throws -> (HMCClient, AppClient, AppContract.Sync) {
        let client = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
        _ = try await client.login(user: user, passphrase: user + "-pass")
        let app = AppClient(base: mock.origin.appendingPathComponent("demo/"), auth: client)
        return (client, app, try #require(try await app.contract().sync))
    }
    static func control(_ mock: MockHMC, _ value: [String: Any]) async throws {
        var r = URLRequest(url: mock.origin.appendingPathComponent("_mock/control")); r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: value); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (_, answer) = try await URLSession.shared.data(for: r)
        try #require([200, 204].contains((answer as? HTTPURLResponse)?.statusCode ?? 0))
    }
    static func identity(_ mock: MockHMC, _ user: String = "alice") -> CarriedIdentity {
        CarriedIdentity(origin: mock.origin, account: user, app: "demo")
    }
    @Test func completeCopyAndOriginalsSurviveColdReopenWithoutHTTP() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock))
        let copy = try await store.synchronize(using: app, declaration: sync, pageSize: 2)
        #expect(copy.items.count == 12 && copy.asOf == 12)
        let cold = try CarriedStore(root: root, identity: Self.identity(mock))
        #expect(try await cold.current() == copy)
        #expect(try await cold.items("photo").count == 5)
        for resource in copy.items.values.flatMap({ $0.resources ?? [] }).filter({ !$0.optional }) {
            let bytes = try #require(try await cold.resource(resource.path))
            #expect(bytes.count == resource.bytes)
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == resource.sha256)
        }
        #expect(await cold.progress().missingResources == 0)
    }
    private actor ProgressLog {
        var values: [Int] = []
        func add(_ value: Int) { values.append(value) }
        func first() -> Int? { values.first }
    }
    @Test func interruptedPagingResumesItsLastDurableCursor() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock))
        do {
            _ = try await store.synchronize(using: app, declaration: sync, pageSize: 2) { value in
                if value.stagedItems == 2 && value.state == .syncing {
                    do { try await Self.control(mock, ["fail": ["method": "GET", "path": "/demo/api/v1/sync", "status": 503, "times": 1]]) }
                    catch { Issue.record("Could not inject next-page interruption: \(error)") }
                }
            }
            Issue.record("The second page must fail")
        } catch HMError.http(503, _) {} catch { throw error }
        #expect(await store.progress().stagedItems == 2)
        #expect(try await store.current() == nil)
        let cold = try CarriedStore(root: root, identity: Self.identity(mock)), log = ProgressLog()
        let copy = try await cold.synchronize(using: app, declaration: sync, pageSize: 2) { value in await log.add(value.stagedItems) }
        #expect(await log.first() == 4)
        #expect(copy.items.count == 12)
    }
    @Test func requiredDownloadFailureResumesDurableStageAndNeverPublishesPartialCopy() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock))
        try await Self.control(mock, ["fail": ["method": "GET", "path": "/demo/api/v1/files/kit.pdf", "status": 503, "times": 1]])
        do { _ = try await store.synchronize(using: app, declaration: sync, pageSize: 2); Issue.record("Required file failure must interrupt sync") }
        catch HMError.http(503, _) {} catch { throw error }
        #expect(try await store.current() == nil)
        #expect(await store.progress().state == .offline)
        #expect(await store.progress().stagedItems == 12)
        #expect(await store.progress().missingResources > 0)
        let stageURL = store.directory.appendingPathComponent("stage.json")
        let staged = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: stageURL)) as? [String: Any])
        #expect(staged["metadataComplete"] as? Bool == true)
        let cold = try CarriedStore(root: root, identity: Self.identity(mock))
        #expect(try await cold.current() == nil)
        let copy = try await cold.synchronize(using: app, declaration: sync, pageSize: 2)
        #expect(copy.items.count == 12)
        #expect(await cold.progress().state == .ready)
    }
    @Test func failedNewWalkKeepsPreviousCopyAndCorruptionIsRepairedBeforeCompletion() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock))
        let prior = try await store.synchronize(using: app, declaration: sync)
        try await Self.control(mock, ["fail": ["method": "GET", "path": "/demo/api/v1/sync", "status": 503, "times": 1]])
        do { _ = try await store.synchronize(using: app, declaration: sync); Issue.record("Metadata failure must interrupt sync") }
        catch HMError.http(503, _) {} catch { throw error }
        #expect(try await store.current() == prior)
        let resource = try #require(prior.items.values.flatMap({ $0.resources ?? [] }).first { !$0.optional })
        let object = store.directory.appendingPathComponent("objects/" + resource.sha256)
        try Data("damaged invented bytes".utf8).write(to: object)
        do { _ = try await store.resource(resource.path); Issue.record("Damaged bytes must never be returned") }
        catch CarriedError.integrity(_) {} catch { throw error }
        _ = try await store.synchronize(using: app, declaration: sync)
        #expect(try CarriedDisk.hash(object).0 == resource.sha256)
        #expect(try await store.resource(resource.path)?.count == resource.bytes)
    }
    @Test func accountsAreSeparateAndRefusalRemainsLockedAcrossRestartUntilAuthorizedSnapshot() async throws {
        let mock = try await MockHMC.start(testControl: true)
        let (admin, alice, sync) = try await Self.login(mock), (_, bob, _) = try await Self.login(mock, "bob")
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try CarriedStore(root: root, identity: Self.identity(mock))
        let b = try CarriedStore(root: root, identity: Self.identity(mock, "bob"))
        #expect(a.directory != b.directory)
        let views = try await alice.views(at: #require(try await alice.contract().views))
        let edit = try #require(views.entity("note")?.actions.first { $0.id == "edit" })
        _ = try await alice.perform(edit, "1", ["shared": .bool(false)])
        _ = try await a.synchronize(using: alice, declaration: sync)
        let prior = try await b.synchronize(using: bob, declaration: sync)
        #expect(try await a.item("hm://demo/note/1") != nil)
        #expect(try await b.item("hm://demo/note/1") == nil)
        _ = try await admin.setAccess("bob", levels: ["demo": "off"])
        do { _ = try await b.synchronize(using: bob, declaration: sync); Issue.record("Refusal must stop sync") }
        catch HMError.forbidden(_) {} catch { throw error }
        let cold = try CarriedStore(root: root, identity: Self.identity(mock, "bob"))
        #expect(await cold.progress().state == .refused)
        do { _ = try await cold.current(); Issue.record("Refused copy must stay locked") }
        catch CarriedError.unavailable {} catch { throw error }
        #expect(FileManager.default.fileExists(atPath: cold.directory.appendingPathComponent("snapshot.json").path))
        _ = try await admin.setAccess("bob", levels: ["demo": "admin"])
        let fresh = try await cold.synchronize(using: bob, declaration: sync)
        #expect(fresh.scope != prior.scope)
        #expect(try await cold.item("hm://demo/note/1") == nil)
        let authorized = try await bob.syncAll(sync, app: "demo")
        #expect(Set(fresh.items.keys) == Set(authorized.changes.filter { !$0.isDeleted }.map(\.uri)))
    }
    @Test func expiredCursorRebuildsSnapshotAndLockPreventsAllReads() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock))
        let prior = try await store.synchronize(using: app, declaration: sync)
        let views = try await app.views(at: #require(try await app.contract().views))
        let edit = try #require(views.entity("place")?.actions.first { $0.id == "edit-city" })
        _ = try await app.perform(edit, "c1", ["name": .string("Moved invented city")])
        try await Self.control(mock, ["prune_tombstones": true])
        let copy = try await store.synchronize(using: app, declaration: sync, pageSize: 2)
        #expect(copy.asOf > prior.asOf && copy.items.count == 12)
        #expect(try await store.item("hm://demo/place/c1")?["name"] == .string("Moved invented city"))
        await store.lock()
        do { _ = try await store.current(); Issue.record("Sign-out lock must block reads") }
        catch CarriedError.locked {} catch { throw error }
        do { _ = try await store.synchronize(using: app, declaration: sync); Issue.record("Sign-out lock must block sync") }
        catch CarriedError.locked {} catch { throw error }
    }
    @Test func storageFailureCannotMarkSnapshotCompleteAndRetryRecovers() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock))
        let objects = store.directory.appendingPathComponent("objects")
        try Data("owned synthetic obstruction".utf8).write(to: objects)
        do { _ = try await store.synchronize(using: app, declaration: sync); Issue.record("Blocked owned storage must fail") }
        catch { #expect(await store.progress().state == .failed) }
        #expect(try await store.current() == nil)
        try FileManager.default.removeItem(at: objects)
        let cold = try CarriedStore(root: root, identity: Self.identity(mock))
        #expect(try await cold.synchronize(using: app, declaration: sync).items.count == 12)
    }
    private actor WindowGate {
        var started = false
        var continuation: CheckedContinuation<Void, Never>?
        func pause() async { started = true; await withCheckedContinuation { continuation = $0 } }
        func release() { continuation?.resume(); continuation = nil }
    }
    @Test func metadataRefusalRequiresFreshAuthorizedSnapshotBeforeUnlocking() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock))
        _ = try await store.synchronize(using: app, declaration: sync)
        try await store.refuse()
        let cold = try CarriedStore(root: root, identity: Self.identity(mock)), log = ProgressLog()
        #expect(await cold.progress().readable == false)
        do { _ = try await cold.current(); Issue.record("Metadata refusal locks the copy across restart") }
        catch CarriedError.unavailable {} catch { throw error }
        _ = try await cold.synchronize(using: app, declaration: sync, pageSize: 2) { value in
            if value.stagedItems == 2 { #expect(!value.readable) }
            await log.add(value.stagedItems)
        }
        #expect(await log.first() == 2) // A fresh full walk, not an unchanged empty delta.
        #expect(try await cold.current()?.items.count == 12)
        #expect(await cold.progress().readable)
    }
    @Test func expiredCallerCancelsTheOwnedWalkAndKeepsItsResumableStage() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await Self.login(mock)
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: Self.identity(mock)), gate = WindowGate()
        let work = Task {
            try await store.synchronize(using: app, declaration: sync, pageSize: 2) { progress in
                if progress.stagedItems == 2 && progress.state == .syncing { await gate.pause() }
            }
        }
        for _ in 0..<100 { if await gate.started { break }; try await Task.sleep(for: .milliseconds(50)) }
        try #require(await gate.started)
        work.cancel(); await gate.release()
        do { _ = try await work.value; Issue.record("An expired caller must cancel its owned walk") }
        catch is CancellationError {} catch { throw error }
        #expect(try await store.current() == nil)
        #expect(await store.progress().stagedItems == 2)
        let cold = try CarriedStore(root: root, identity: Self.identity(mock))
        #expect(try await cold.synchronize(using: app, declaration: sync).items.count == 12)
    }
}
