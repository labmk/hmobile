import Foundation
import Testing
@testable import HMSDK

@Suite(.serialized) struct CarriedAttachmentTests {
    struct Fixture {
        let mock: MockHMC, root: URL, app: AppClient, sync: AppContract.Sync, views: ViewsDocument, store: CarriedStore
        let action: ViewAction, field: Setting
        func cold() throws -> CarriedOutbox { try CarriedOutbox(store: CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))) }
    }
    private func setup() async throws -> Fixture {
        let mock = try await MockHMC.start(testControl: true)
        let (_, app, sync) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root(), store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        let contract = try await app.get(".well-known/hm-app.json"), parsed = try AppContract.parse(contract, fetchedFrom: app.base)
        let raw = try await app.get(#require(parsed.views)), views = try JSONDecoder().decode(ViewsDocument.self, from: raw)
        _ = try await store.synchronize(using: app, declaration: sync, metadata: CarriedMetadata(contract: contract, views: raw))
        let action = try #require(views.entity("note")?.actions.first { $0.id == "attach" }), field = try #require(action.form.first)
        return Fixture(mock: mock, root: root, app: app, sync: sync, views: views, store: store, action: action, field: field)
    }
    private func pick(_ f: Fixture, into outbox: CarriedOutbox) async throws -> CarriedAttachment {
        let source = f.root.appendingPathComponent("provider.txt")
        try Data("Invented provider bytes\n".utf8).write(to: source)
        let file = try await outbox.pickFile(source, filename: "Invented.txt", mime: "text/plain", setting: f.field)
        try FileManager.default.removeItem(at: source)
        return file
    }
    private func enqueue(_ f: Fixture, _ outbox: CarriedOutbox, _ file: CarriedAttachment) async throws -> CarriedOperation {
        try await outbox.enqueue(kind: "note", action: f.action, target: "1", baseRev: nil, form: ["files": .array([file.selection])])
    }
    @Test func providerBytesAreDurableAndPublicDrainAttachesExactlyOnce() async throws {
        let f = try await setup(); defer { try? FileManager.default.removeItem(at: f.root) }
        let outbox = try CarriedOutbox(store: f.store), file = try await pick(f, into: outbox)
        let operation = try await enqueue(f, outbox, file)
        try await outbox.releasePickedFile(file.id) // Form teardown after Save must keep operation-owned bytes.
        #expect(try await outbox.attachment(file.id) == Data("Invented provider bytes\n".utf8))
        let cold = try f.cold(); try await cold.drain(using: f.app)
        #expect(try await cold.operations().first?.state == .sent)
        let stage = try await f.app.stage(f.sync, id: file.id)
        #expect(stage.sha256 == file.sha256 && stage.attached == "hm://demo/note/1")
        try await cold.drain(using: f.app)
        let item = try await f.app.item(#require(f.views.entity("note")), "1")
        let files = FileResource.values(item["files"]); #expect(files.count == 1)
        #expect(try await f.app.file(#require(files.first)) == Data("Invented provider bytes\n".utf8))
        #expect(try await cold.operations().first?.id == operation.id)
    }
    private actor Losses {
        var stage = true, action = true
        func loseStage() -> Bool { defer { stage = false }; return stage }
        func loseAction() -> Bool { defer { action = false }; return action }
    }
    @Test func lostStageAndActionAnswersResumeSameFileAndOperationAcrossRestarts() async throws {
        let f = try await setup(); defer { try? FileManager.default.removeItem(at: f.root) }
        let outbox = try CarriedOutbox(store: f.store), file = try await pick(f, into: outbox)
        let operation = try await enqueue(f, outbox, file), losses = Losses(), now = Date()
        for attempt in 0..<3 {
            let cold = try f.cold()
            try await cold.drain(now: now.addingTimeInterval(Double(attempt) * 100), prepare: { op throws(HMError) in
                for selected in op.files ?? [] {
                    let path = f.store.directory.appendingPathComponent("attachments/" + selected.id)
                    let result = try await f.app.stageFile(f.sync, id: selected.id, file: path, filename: selected.name, mime: selected.mime)
                    #expect(result.stage.sha256 == file.sha256)
                    if await losses.loseStage() { throw .transport("Invented lost accepted stage reply") }
                }
            }) { action, op, target, rev, form throws(HMError) in
                let result = try await f.app.syncWrite(action, app: "demo", kind: "note", id: target, opID: op.id, baseRev: rev, form: form)
                if await losses.loseAction() { throw .transport("Invented lost accepted attach reply") }
                return result
            }
            let held = try #require(try await cold.operations().first)
            #expect(held.id == operation.id && held.files == [file])
            if attempt == 0 { #expect(held.state == .retry && !held.uncertain) }
            if attempt == 1 {
                #expect(held.state == .retry && held.uncertain)
                await #expect(throws: CarriedError.self) { try await cold.discard(operation.id) }
            }
            if attempt == 2 { #expect(held.state == .sent && !held.uncertain) }
        }
        let item = try await f.app.item(#require(f.views.entity("note")), "1")
        #expect(FileResource.values(item["files"]).count == 1)
        #expect(try await f.app.stage(f.sync, id: file.id).attached == "hm://demo/note/1")
    }
    @Test func stageOnlyFailureCanBeDiscardedOfflineAndCleanupCreatesNoContent() async throws {
        let f = try await setup(); defer { try? FileManager.default.removeItem(at: f.root) }
        let outbox = try CarriedOutbox(store: f.store), file = try await pick(f, into: outbox)
        let operation = try await enqueue(f, outbox, file)
        _ = try await f.app.stageFile(f.sync, id: file.id, file: f.store.directory.appendingPathComponent("attachments/" + file.id), filename: file.name, mime: file.mime)
        try await outbox.drain(now: Date(), prepare: { _ throws(HMError) in throw .transport("Invented upload reply lost") }) { _, _, _, _, _ throws(HMError) in
            Issue.record("No action may be attempted after a staging failure"); throw .transport("unexpected")
        }
        try await outbox.discard(operation.id)
        let cold = try f.cold(); try await cold.drain(using: f.app)
        do { _ = try await f.app.stage(f.sync, id: file.id); Issue.record("Discarded stage still exists") }
        catch HMError.http(404, _) { }
        #expect(!FileManager.default.fileExists(atPath: f.store.directory.appendingPathComponent("attachments/" + file.id).path))
        #expect(FileResource.values(try await f.app.item(#require(f.views.entity("note")), "1")["files"]).isEmpty)
    }
    @Test func corruptedOwnedBytesNeverReachAnActionAndSignoutLocksFiles() async throws {
        let f = try await setup(); defer { try? FileManager.default.removeItem(at: f.root) }
        let outbox = try CarriedOutbox(store: f.store), file = try await pick(f, into: outbox)
        _ = try await enqueue(f, outbox, file)
        try Data("changed".utf8).write(to: f.store.directory.appendingPathComponent("attachments/" + file.id))
        let cold = try f.cold(); try await cold.drain(using: f.app)
        #expect(try await cold.operations().first?.state == .failed)
        #expect(FileResource.values(try await f.app.item(#require(f.views.entity("note")), "1")["files"]).isEmpty)
        await cold.lock()
        await #expect(throws: CarriedError.self) { try await cold.attachment(file.id) }
    }
    @Test func offlineChoiceUsesDeclaredKindAndResolvesThroughLocation() async throws {
        let f = try await setup(); defer { try? FileManager.default.removeItem(at: f.root) }
        let reader = try CarriedReader(store: f.store, canSend: { false }), client = f.app.carrying(reader)
        let photo = try #require(f.views.entity("photo")), filter = try #require(photo.choices.first { $0.key == "album" })
        #expect(filter.of == "album")
        let made = try await client.createChoice(filter, ["title": .string("Invented carried album")])
        #expect(made.id.hasPrefix("local:"))
        #expect(try await client.choices(filter).contains(made))
        let cold = try f.cold(); try await cold.drain(using: f.app)
        let uri = try #require(try await cold.resolved(made.id)); #expect(uri.kind == "album")
        #expect(try await f.app.choices(filter).contains { $0.id == uri.id && $0.title == made.title })
        _ = try await f.store.synchronize(using: f.app, declaration: f.sync)
        #expect(try await client.choices(filter).contains { $0.id == uri.id && $0.title == made.title })
    }
}
