import Foundation
import Testing
@testable import HMSDK

struct OfflinePolicyTests {
    @Test func classSettingsSurviveColdOpenAndBudgetEviction() async throws {
        let mock = try await MockHMC.start(testControl: true)
        let (_, client, declaration) = try await CarriedStoreTests.login(mock)
        let key = CarriedStoreTests.identity(mock)
        let root = try CarriedStoreTests.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: key)
        let snapshot = try await store.synchronize(using: client, declaration: declaration)
        let resource = try #require(snapshot.items.values.flatMap { $0.resources ?? [] }
            .first { $0.storageClass == "originals" })
        let app = client.carrying(try CarriedReader(store: store))
        #expect(try await store.offlinePreferences()["originals"]?.mode == .cache)
        #expect(try await store.resource(resource.path) == nil)
        let shown = try await app.data(resource.path)
        #expect(shown.count == resource.bytes)
        #expect(try await store.resource(resource.path) == shown)
        let retained = store.directory.appendingPathComponent("classes/originals/" + resource.sha256)
        #expect(FileManager.default.fileExists(atPath: retained.path))

        let zero = OfflineStorageClass.Preference(mode: .carry, days: nil, bytes: 0)
        try await store.setOfflinePreference(zero, for: "originals")
        #expect(try await store.resource(resource.path) == nil)
        #expect(!FileManager.default.fileExists(atPath: retained.path))
        #expect(try await app.data(resource.path) == shown)
        #expect(try await store.resource(resource.path) == nil)
        let cold = try CarriedStore(root: root, identity: key)
        #expect(try await cold.offlinePreferences()["originals"] == zero)
        #expect(try await cold.current()?.items == snapshot.items)

        try await cold.setOfflinePreference(.init(mode: .carry, days: 1, bytes: resource.bytes), for: "originals")
        try await cold.downloadOfflineFiles(using: client)
        #expect(try await cold.resource(resource.path) == nil)
        try await cold.setOfflinePreference(.init(mode: .carry, days: nil, bytes: resource.bytes), for: "originals")
        try await cold.downloadOfflineFiles(using: client)
        #expect(try await cold.resource(resource.path) == shown)

        let otherInstance = CarriedIdentity(origin: mock.origin, account: "alice", app: "demo-second")
        #expect(try await CarriedStore(root: root, identity: otherInstance).current() == nil)
        let otherPerson = CarriedStoreTests.identity(mock, "bob")
        #expect(try await CarriedStore(root: root, identity: otherPerson).current() == nil)
        try await cold.refuse()
        await #expect(throws: CarriedError.unavailable) { try await cold.resource(resource.path) }
        let reopened = try CarriedStore(root: root, identity: key)
        await #expect(throws: CarriedError.unavailable) { try await reopened.current() }
    }

    @Test func windowsUseDeclaredDateAndPruneWithNoTombstone() async throws {
        let mock = try await MockHMC.start(testControl: true)
        let (_, app, original) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        let initial = try await store.synchronize(using: app, declaration: original)
        #expect(initial.items.values.contains { $0.identity.kind == "photo" })

        var raw = try #require(JSONSerialization.jsonObject(with: try await app.get(".well-known/hm-app.json")) as? [String: Any])
        var sync = try #require(raw["sync"] as? [String: Any])
        sync["window"] = ["photo": 1]
        raw["sync"] = sync
        let data = try JSONSerialization.data(withJSONObject: raw)
        let declaration = try #require(try AppContract.parse(data).sync)
        let views = try await app.get("api/v1/views")
        let current = try await store.synchronize(using: app, declaration: declaration,
            metadata: .init(contract: data, views: views))
        #expect(current.items.values.filter { $0.identity.kind == "photo" }.allSatisfy {
            $0.item?["taken"]?.string == nil
        })
        #expect(try await app.items(#require(ViewsDocument.parse(views).entity("photo"))).items.count > 0)

        let entity = try JSONDecoder().decode(ViewEntity.self, from: Data("""
        {"kind":"entry","title":{"en":"Entries"},"layouts":["list"],
        "list":{"path":"entries","window":30},"detail":{"path":"entries/{id}"},
        "fields":[{"key":"posted","type":"datetime","role":"date","label":{"en":"Posted"}}]}
        """.utf8))
        let today = Date()
        let recent = Item(id: "recent", values: ["posted": .string(today.formatted(.iso8601))])
        let old = Item(id: "old", values: ["posted": .string(today.addingTimeInterval(-31 * 86400).formatted(.iso8601))])
        #expect(!entity.stopsAutomaticPaging(after: recent, now: today))
        #expect(entity.stopsAutomaticPaging(after: old, now: today))
    }
}
