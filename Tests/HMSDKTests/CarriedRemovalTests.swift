import Foundation
import Testing
@testable import HMSDK

/// hmobile#467: one app's copy leaves the device; what only the device has stays.
@Suite(.serialized) struct CarriedRemovalTests {
    private static func action(_ method: String, _ path: String) throws -> ViewAction {
        try JSONDecoder().decode(ViewAction.self, from: Data(#"{"id":"edit","label":{"en":"Edit"},"method":"\#(method)","path":"\#(path)","form":[{"key":"text","type":"string","label":"Text"}]}"#.utf8))
    }

    @Test func removalFreesTheCopyKeepsUnsentChangesAndOtherAppsAndStaysOffAfterRestart() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root(); defer { try? FileManager.default.removeItem(at: root) }
        let identity = CarriedStoreTests.identity(mock)
        let other = CarriedIdentity(origin: mock.origin, account: "bob", app: "demo")
        let store = try CarriedStore(root: root, identity: identity)
        let copy = try await store.synchronize(using: app, declaration: sync)
        let neighbour = try CarriedStore(root: root, identity: other)
        try Data(count: 1000).write(to: neighbour.directory.appendingPathComponent("snapshot.data"))
        let outbox = try CarriedOutbox(store: store)
        let draft = try await outbox.enqueue(kind: "note", action: Self.action("PATCH", "api/v1/notes/{id}"), target: "1", baseRev: 1,
                                             form: ["text": .string("Invented unsent change")])
        #expect(CarriedRemoval.bytes(root: root, identity: identity) > 0)

        try await store.remove()
        #expect(CarriedRemoval.bytes(root: root, identity: identity) == 0)
        #expect(CarriedRemoval.bytes(root: root, identity: other) == 1000)
        #expect(CarriedRemoval.isRemoved(root: root, identity: identity) && !CarriedRemoval.isRemoved(root: root, identity: other))
        #expect(try await store.current() == nil)
        #expect(try await outbox.operations().map(\.id) == [draft.id])
        await #expect(throws: CarriedError.unavailable) { _ = try await store.synchronize(using: app, declaration: sync) }

        let cold = try CarriedStore(root: root, identity: identity), held = try CarriedOutbox(store: cold)
        #expect(await cold.removed)
        #expect(try await cold.declaration() == sync)
        #expect(try await held.operations().map(\.id) == [draft.id])
        try await cold.keep()
        #expect(!CarriedRemoval.isRemoved(root: root, identity: identity))
        #expect(try await cold.synchronize(using: app, declaration: sync).items == copy.items)
        #expect(try await held.operations().map(\.id) == [draft.id])
    }

    @Test func aRunningDownloadStopsAndWritesNothingIntoTheEmptiedStore() async throws {
        let mock = try await MockHMC.start(testControl: true), (_, app, sync) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        let (started, signal) = AsyncStream<Void>.makeStream()
        let filling = Task {
            try await store.synchronize(using: app, declaration: sync, pageSize: 2) { _ in
                signal.yield()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        for await _ in started { break }
        try await store.remove()
        #expect(await store.removed)
        await #expect(throws: (any Error).self) { _ = try await filling.value }
        try await Task.sleep(for: .milliseconds(500))
        #expect(CarriedRemoval.bytes(root: root, identity: store.identity) == 0)
        #expect(try await store.current() == nil)
    }

    @Test func aRemovalCutShortIsFinishedAtTheNextOpenAndADamagedCopyCanBeRemovedUnopened() async throws {
        let root = try CarriedStoreTests.root(); defer { try? FileManager.default.removeItem(at: root) }
        let identity = CarriedIdentity(origin: URL(string: "https://example.invalid")!, account: "alice", app: "demo")
        let folder = try CarriedStore(root: root, identity: identity).directory
        try Data("not a snapshot".utf8).write(to: folder.appendingPathComponent("snapshot.json"))
        #expect(throws: CarriedError.self) { _ = try CarriedStore(root: root, identity: identity) }
        try CarriedRemoval.remove(root: root, identity: identity)
        #expect(CarriedRemoval.bytes(root: root, identity: identity) == 0)
        try Data("left behind".utf8).write(to: folder.appendingPathComponent("snapshot.json"))
        let store = try CarriedStore(root: root, identity: identity)
        #expect(await store.removed)
        #expect(CarriedRemoval.bytes(root: root, identity: identity) == 0)
    }
}
