import Foundation
import Testing
@testable import HMSDK

@Suite(.serialized) struct CarriedOutboxTests {
    static func setup() async throws -> (CarriedStore, URL) {
        let mock = try await MockHMC.start(testControl: true)
        let (_, app, sync) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root()
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        _ = try await store.synchronize(using: app, declaration: sync)
        return (store, root)
    }
    static func action(_ method: String, _ path: String, item: Bool = false) throws -> ViewAction {
        let form: [[String: Any]] = item ? [["key":"other", "type":"item", "of":"note", "label":"Other note"]] : []
        return try JSONDecoder().decode(ViewAction.self, from: JSONSerialization.data(withJSONObject:
            ["id":"invented", "label":["en":"Invented action"], "method":method, "path":path, "form":form]))
    }
    static func accepted(_ rev: Int, _ uri: String) -> SyncWrite {
        SyncWrite(status: 201, rev: rev, uri: uri, item: nil, current: nil, tombstone: nil, message: nil)
    }
    private actor Transport {
        struct Call: Sendable { let id: String; let target: String?; let rev: Int?; let form: [String: JSONValue] }
        var calls: [Call] = []
        var created = Set<String>()
        var loseFirst = true
        func send(_ operation: CarriedOperation, _ target: String?, _ rev: Int?, _ form: [String: JSONValue]) throws(HMError) -> SyncWrite {
            calls.append(Call(id: operation.id, target: target, rev: rev, form: form))
            if operation.localID != nil {
                created.insert(operation.id)
                if loseFirst { loseFirst = false; throw .transport("Invented reply lost after commit") }
                return CarriedOutboxTests.accepted(11, "hm://demo/note/%73erver-created")
            }
            return CarriedOutboxTests.accepted(12, "hm://demo/note/" + (target ?? "existing"))
        }
        func summary() -> ([Call], Int) { (calls, created.count) }
        func noLoss() { loseFirst = false }
    }
    @Test func lostAnswerAndColdRestartReuseUUIDThenRewriteLocalTargetAndRevision() async throws {
        let (store, root) = try await Self.setup(); defer { try? FileManager.default.removeItem(at: root) }
        let outbox = try CarriedOutbox(store: store), transport = Transport(), now = Date(timeIntervalSince1970: 1000)
        let create = try await outbox.enqueue(kind: "note", action: Self.action("POST", "api/notes"),
            form: ["text": .string("Invented draft")], createsItem: true, now: now)
        let edit = try await outbox.enqueue(kind: "note", action: Self.action("PATCH", "api/notes/{id}"),
            target: create.localID, form: ["text": .string("Invented second draft")], now: now)
        try await outbox.drain(now: now) { _, op, target, rev, form throws(HMError) in try await transport.send(op, target, rev, form) }
        let pending = try await outbox.operations()
        #expect(pending[0].state == .retry && pending[0].attempts == 1)
        #expect(pending[1].attempts == 0)
        await #expect(throws: CarriedError.self) { try await outbox.discard(create.id) }
        await outbox.lock()
        let cold = try CarriedOutbox(store: store)
        // Automatic retry respects persisted backoff.
        try await cold.drain(now: now) { _, op, target, rev, form throws(HMError) in try await transport.send(op, target, rev, form) }
        #expect(await transport.summary().0.count == 1)
        try await cold.drain(now: now.addingTimeInterval(30)) { _, op, target, rev, form throws(HMError) in try await transport.send(op, target, rev, form) }
        let (calls, created) = await transport.summary()
        #expect(created == 1 && calls.count == 3)
        #expect(calls[0].id == create.id && calls[1].id == create.id && calls[0].form == calls[1].form)
        #expect(calls[2].id == edit.id && calls[2].target == "server-created" && calls[2].rev == 11)
        #expect(try await cold.resolved(try #require(create.localID))?.id == "server-created")
        #expect(try await cold.operations().allSatisfy { $0.state == .sent })
    }
    @Test func onlyDeclaredItemInputsRewriteLocalReferences() async throws {
        let (store, root) = try await Self.setup(); defer { try? FileManager.default.removeItem(at: root) }
        let outbox = try CarriedOutbox(store: store), transport = Transport(); await transport.noLoss()
        let create = try await outbox.enqueue(kind: "note", action: Self.action("POST", "api/notes"), createsItem: true)
        let local = try #require(create.localID)
        _ = try await outbox.enqueue(kind: "note", action: Self.action("PATCH", "api/notes/{id}", item: true),
            target: "existing", baseRev: 1, form: ["other": .string(local), "text": .string(local)])
        try await outbox.drain(now: Date()) { _, op, target, rev, form throws(HMError) in try await transport.send(op, target, rev, form) }
        let calls = await transport.summary().0
        #expect(calls[1].form["other"] == .string("server-created"))
        #expect(calls[1].form["text"] == .string(local))
    }
    @Test func orderedItemInputsResolveLocalIdentityWithoutChangingOrder() async throws {
        let (store, root) = try await Self.setup(); defer { try? FileManager.default.removeItem(at: root) }
        let outbox = try CarriedOutbox(store: store), transport = Transport(); await transport.noLoss()
        let create = try await outbox.enqueue(kind: "note", action: Self.action("POST", "api/notes"), createsItem: true)
        let local = try #require(create.localID)
        let action = try JSONDecoder().decode(ViewAction.self, from: Data(#"{"id":"replace","label":{"en":"Replace"},"method":"PUT","path":"api/notes/{id}","form":[{"key":"members","type":"items","of":"note","label":"Members"}]}"#.utf8))
        _ = try await outbox.enqueue(kind: "note", action: action, target: "existing", baseRev: 1,
            form: ["members": .array(["existing", .string(local)]), "text": .string(local)])
        try await outbox.drain(now: Date()) { _, op, target, rev, form throws(HMError) in try await transport.send(op, target, rev, form) }
        let calls = await transport.summary().0
        #expect(calls.count == 2)
        #expect(calls[1].form["members"] == .array(["existing", "server-created"]))
        #expect(calls[1].form["text"] == .string(local))
    }
    @Test func refusedOperationBlocksOnlyItsTarget() async throws {
        let (store, root) = try await Self.setup(); defer { try? FileManager.default.removeItem(at: root) }
        let outbox = try CarriedOutbox(store: store)
        let action = try Self.action("PATCH", "api/notes/{id}", item: true)
        for id in ["refused", "refused", "another"] {
            try await outbox.enqueue(kind: "note", action: action, target: id,
                                    baseRev: 1, form: ["text": .string("Invented draft")])
        }
        try await outbox.drain(now: Date()) { _, _, target, _, form throws(HMError) in
            if target == "refused" { throw .forbidden("Invented refusal") }
            return SyncWrite(status: 200, rev: 2, uri: "hm://demo/note/another",
                             item: Item(id: "another", values: form), current: nil, tombstone: nil, message: nil)
        }
        let operations = try await outbox.operations()
        #expect(operations.map(\.state) == [.failed, .queued, .sent])
        #expect(operations.first?.message == "Invented refusal")
    }

    @Test func cannotReportSavedBeforeDiskCommitAndSignoutLocksDrafts() async throws {
        let (store, root) = try await Self.setup(); defer { try? FileManager.default.removeItem(at: root) }
        let outbox = try CarriedOutbox(store: store), path = store.directory.appendingPathComponent("outbox.json")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        await #expect(throws: CarriedError.self) {
            try await outbox.enqueue(kind: "note", action: Self.action("POST", "api/notes"), createsItem: true)
        }
        #expect(try await outbox.operations().isEmpty)
        try FileManager.default.removeItem(at: path)
        _ = try await outbox.enqueue(kind: "note", action: Self.action("POST", "api/notes"), createsItem: true)
        await store.lock()
        await #expect(throws: CarriedError.self) { try await outbox.operations() }
    }
    @Test func malformedSuccessKeepsUncertainUUIDAndCannotBeDiscarded() async throws {
        let (store, root) = try await Self.setup(); defer { try? FileManager.default.removeItem(at: root) }
        let outbox = try CarriedOutbox(store: store)
        let op = try await outbox.enqueue(kind: "note", action: Self.action("POST", "api/notes"), createsItem: true)
        try await outbox.drain(now: Date()) { _, _, _, _, _ throws(HMError) in
            throw .decoding("Invented accepted write omitted ETag")
        }
        let held = try #require(try await outbox.operations().first)
        #expect(held.state == .retry && held.uncertain && held.id == op.id)
        await #expect(throws: CarriedError.self) { try await outbox.discard(op.id) }
    }
    @Test func publicDrainReplaysDeclaredActionAndConvergesThroughSync() async throws {
        let mock = try await MockHMC.start(testControl: true)
        let (_, app, sync) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        _ = try await store.synchronize(using: app, declaration: sync)
        let doc = try await app.views(at: #require(try await app.contract().views))
        let note = try #require(doc.entity("note")), create = try #require(note.actions.first { $0.id == "new" })
        let outbox = try CarriedOutbox(store: store)
        let queued = try await outbox.enqueue(kind: "note", action: create,
            form: ["label": .string("Invented durable note")], createsItem: true)
        try await outbox.drain(using: app)
        try await outbox.drain(using: app)
        let sent = try #require(try await outbox.operations().first)
        #expect(sent.state == .sent && sent.attempts == 1)
        #expect(try await outbox.resolved(try #require(queued.localID))?.id == "2")
        _ = try await store.synchronize(using: app, declaration: sync)
        let notes = try await store.items("note")
        #expect(notes.count == 2 && notes.contains { $0["label"] == .string("Invented durable note") })
    }
    @Test func generatedIdentityPreservesEscapedItemIDs() throws {
        let id = "Invented /?% label"
        let uri = try #require(ItemURI.make(app: "demo", kind: "note", id: id))
        #expect(uri.id == id && uri.kind == "note")
        #expect(ItemURI(uri.raw) == uri)
    }
}
