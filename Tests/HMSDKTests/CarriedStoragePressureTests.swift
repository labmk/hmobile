import Darwin
import Foundation
import Testing
@testable import HMSDK

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HMC_CARRIED_TEST_VOLUME"] != nil))
struct CarriedStoragePressureTests {
    @Test func realENOSPCPreservesSnapshotAndDurableDraftAndRecoversAfterSpaceReturns() async throws {
        let volume = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HMC_CARRIED_TEST_VOLUME"]))
        let fs = try FileManager.default.attributesOfFileSystem(forPath: volume.path)
        let size = try #require(fs[.systemSize] as? NSNumber).intValue
        // Refuse to fill an ordinary host volume, even if invoked incorrectly.
        try #require(size > 0 && size <= 32 * 1024 * 1024 && volume.lastPathComponent == "invented-volume")
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await CarriedStoreTests.login(mock)
        let root = volume.appendingPathComponent("carried")
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        let before = try await store.synchronize(using: app, declaration: sync)
        let views = try await app.views(at: "api/v1/views")
        let action = try #require(views.entity("note")?.actions.first { $0.id == "edit" })
        let attach = try #require(views.entity("note")?.actions.first { $0.id == "attach" }?.form.first)
        let outbox = try CarriedOutbox(store: store)
        let draft = try await outbox.enqueue(kind: "note", action: action, target: "1", baseRev: before.items["hm://demo/note/1"]?.rev, form: ["label": .string("Invented durable draft")], now: Date(timeIntervalSince1970: 1000))
        let ledger = try await outbox.operations()
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("invented-enospc-" + UUID().uuidString)
        try Data(repeating: 65, count: 64 * 1024).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let filler = volume.appendingPathComponent("invented-filler")
        let fd = Darwin.open(filler.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        try #require(fd >= 0)
        let chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var block = chunk.count
        var total = 0, refusal: Int32 = 0
        while total <= size {
            let count = chunk.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, block) }
            if count < 0 {
                refusal = errno
                if refusal == ENOSPC && block > 1 { block = max(1, block / 2); continue }
                break
            }
            total += count
        }
        _ = Darwin.close(fd)
        defer { try? FileManager.default.removeItem(at: filler) }
        try #require(refusal == ENOSPC)
        print("Invented bounded-volume ENOSPC confirmed")
        await #expect(throws: CarriedError.self) { _ = try await store.synchronize(using: app, declaration: sync) }
        #expect(await store.progress().state == .failed)
        #expect(try await store.current() == before)
        await #expect(throws: CarriedError.self) {
            _ = try await outbox.enqueue(kind: "note", action: action, target: "1", baseRev: draft.baseRev, form: ["label": .string("Must not be acknowledged")])
        }
        await #expect(throws: CarriedError.self) { _ = try await outbox.pickFile(source, filename: "invented.txt", mime: "text/plain", setting: attach) }
        #expect(try await outbox.operations() == ledger)
        let cold = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        #expect(try await cold.current() == before)
        let pending = try CarriedOutbox(store: cold)
        #expect(try await pending.operations() == ledger)
        for resource in before.items.values.flatMap({ $0.resources ?? [] }).filter({ !$0.optional }) {
            #expect(try await cold.resource(resource.path)?.count == resource.bytes)
        }
        try FileManager.default.removeItem(at: filler)
        _ = try await cold.synchronize(using: app, declaration: sync)
        let picked = try await pending.pickFile(source, filename: "invented.txt", mime: "text/plain", setting: attach)
        #expect(try await pending.attachment(picked.id) == Data(repeating: 65, count: 64 * 1024))
        try await pending.releasePickedFile(picked.id)
        try await pending.drain(using: app)
        #expect(try await pending.operations().first?.state == .sent)
        #expect(try await app.item(#require(views.entity("note")), "1")["label"] == .string("Invented durable draft"))
    }
}
