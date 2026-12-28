import Foundation
import Testing
import HMSDK

private let syncReadEnv = ProcessInfo.processInfo.environment

/// Opt-in, read-only delivery acceptance. Never prints account content,
/// sends a business action or enables the ingest tests. Required-resource acceptance
/// uses an owned temporary store and removes it afterwards; only counts are printed.
@Suite(.serialized, .enabled(if: syncReadEnv["HMC_SYNC_READ_PASS"] != nil))
struct LiveSyncReadiness {
    @Test func deployedHMTreeRequiredResourcesSurviveColdReopen() async throws {
        let origin = try #require(URL(string: syncReadEnv["HMC_SYNC_READ_ORIGIN"] ?? "https://hmc.example.com"))
        let client = HMCClient(origin: origin, store: MemoryCredentialStore())
        _ = try await client.login(user: syncReadEnv["HMC_SYNC_READ_USER"] ?? "hmobile-test",
            passphrase: #require(syncReadEnv["HMC_SYNC_READ_PASS"]))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hm-live-carried-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let account = try await client.me().sub
            let entry = try #require(try await client.apps().first { $0.app == "hmtree" }), app = client.app(entry)
            let rawContract = try await app.get(".well-known/hm-app.json")
            let contract = try AppContract.parse(rawContract, fetchedFrom: app.base)
            let sync = try #require(contract.sync), rawViews = try await app.get(#require(contract.views))
            let identity = CarriedIdentity(origin: origin, account: account, app: contract.app)
            let store = try CarriedStore(root: root, identity: identity)
            let copy = try await store.synchronize(using: app, declaration: sync,
                metadata: CarriedMetadata(contract: rawContract, views: rawViews), pageSize: 2)
            let cold = try CarriedStore(root: root, identity: identity)
            let matches = try await cold.current() == copy
            #expect(matches)
            let resources = copy.items.values.flatMap { $0.resources ?? [] }.filter { !$0.optional }
            for resource in resources {
                #expect(try await cold.resource(resource.path)?.count == resource.bytes)
            }
            #expect(await cold.progress().missingResources == 0)
            print("live-tree-carried: items=\(copy.items.count), required resources=\(resources.count), cold reopen verified")
            try await client.logout()
        } catch {
            try? await client.logout(); throw error
        }
    }
    @Test func deployedHMTripSnapshotAndImmediateDeltaUsePublicSDK() async throws {
        let origin = try #require(URL(string: syncReadEnv["HMC_SYNC_READ_ORIGIN"] ?? "https://hmc.example.com"))
        let client = HMCClient(origin: origin, store: MemoryCredentialStore())
        _ = try await client.login(user: syncReadEnv["HMC_SYNC_READ_USER"] ?? "hmobile-test",
                                   passphrase: #require(syncReadEnv["HMC_SYNC_READ_PASS"]))
        do {
            let entry = try #require(try await client.apps().first { $0.app == "hmtrip" })
            let app = client.app(entry), contract = try await app.contract()
            let sync = try #require(contract.sync), views = try await app.views(at: #require(contract.views))
            try #require(Set(sync.kinds).isSubset(of: Set(views.entities.map(\.kind))))
            let snapshot = try await app.syncAll(sync, app: contract.app, limit: 2)
            #expect(snapshot.changes.allSatisfy { !$0.isDeleted })
            let delta = try await app.syncAll(sync, app: contract.app, since: String(snapshot.asOf), limit: 2)
            #expect(delta.asOf >= snapshot.asOf)
            let resources = snapshot.changes.flatMap { $0.resources ?? [] }
            print("live-sync-read: snapshot items=\(snapshot.changes.count), required resources=\(resources.filter { !$0.optional }.count), delta items=\(delta.changes.count)")
            try await client.logout()
        } catch {
            try? await client.logout()
            throw error
        }
    }
}
