import CryptoKit
import Foundation
import Testing
@testable import HMSDK

struct CollectionAlbumTests {
    static let identity = CarriedIdentity(origin: URL(string: "https://invented.invalid/hmc/")!, account: "alice", app: "hmfoto")
    static let data = [Data("invented-red".utf8), Data("invented-blue".utf8)]
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    /// The live hmfoto shape (hmobile#193): members are `hm://hmfoto/photograph/<id>`.
    static let kind = "photograph"
    static func change(_ id: String, title: String = "Invented", members: [Int] = [0,1], rev: Int = 1, kind: String = kind, app: String = "hmfoto", mine: Bool = false) throws -> SyncChange {
        let resources: [[String: Any]] = members.map { n in ["path": "originals/\(n).png", "sha256": hash(data[n]), "bytes": data[n].count, "mime": "image/png", "optional": true] }
        let value: [String: Any] = ["uri": "hm://hmfoto/collection/\(id)", "rev": rev,
            "item": ["id": id, "title": title, "items": members.map { "hm://\(app)/\(kind)/\($0)" }, "count": members.count, "mine": mine], "resources": resources]
        return try JSONDecoder().decode(SyncChange.self, from: JSONSerialization.data(withJSONObject: value))
    }
    static func snapshot(_ changes: [SyncChange], identity: CarriedIdentity = identity, rev: Int = 10, scope: String = "invented",
                         tombstones: [String: Int]? = nil) throws -> CarriedSnapshot {
        let sync = try JSONDecoder().decode(AppContract.Sync.self, from: Data(#"{"url":"api/hm/sync","kinds":["collection"]}"#.utf8))
        return CarriedSnapshot(identity: identity, declaration: sync, metadata: nil, asOf: rev, scope: scope, completedAt: Date(),
                               items: Dictionary(uniqueKeysWithValues: changes.map { ($0.uri,$0) }), ownedAlbumTombstones: tombstones)
    }
    static func root() throws -> URL { try CarriedStoreTests.root() }
    static func download(_ resource: SyncResource, _ file: URL) async throws {
        let bytes = try #require(data.first { hash($0) == resource.sha256 })
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: file)
    }
    actor Library: AlbumPhotoLibrary {
        var permitted = true
        var assets: Set<String> = ["device"]
        var albums: [String: (String,[String])] = ["unrelated": ("Invented",["device"])]
        var creations = 0, writes = 0, imports = 0
        var ambiguous = false, refuse = false
        func setPermission(_ value: Bool) { permitted = value }
        func crashNext() { ambiguous = true }
        func refuseNext() { refuse = true }
        func authorized() -> Bool { permitted }
        func assetExists(_ id: String) -> Bool { assets.contains(id) }
        func albumExists(_ id: String) -> Bool { albums[id] != nil }
        func albumContents(_ id: String) -> LocalAlbumContents? {
            albums[id].map { LocalAlbumContents(title: $0.0, assets: $0.1) }
        }
        func resolve(source: String) -> String? { source == "ios-local:device" && assets.contains("device") ? "device" : nil }
        func create(_ creation: AlbumCreation, reserve: @escaping @Sendable (String) throws -> Void) throws -> String {
            if refuse { refuse = false; throw AlbumMutationError.refused("invented refusal") }
            creations += 1; let id = "created-\(creations)"
            try reserve(id)
            switch creation { case .album(let title): albums[id] = (title,[]); case .asset: assets.insert(id); imports += 1 }
            if ambiguous { ambiguous = false; throw AlbumMutationError.uncertain("invented crash after commit") }
            return id
        }
        func replaceAlbum(_ id: String, title: String, assets: [String]) { albums[id] = (title,assets); writes += 1 }
        func deleteAlbum(_ id: String) { albums[id] = nil; writes += 1 }
        func removeAsset(_ id: String) { assets.remove(id) }
        func contents(_ id: String) -> [String]? { albums[id]?.1 }
        func title(_ id: String) -> String? { albums[id]?.0 }
    }
    static var index: [IndexRow] { [IndexRow(source: "ios-local:device", sha256: hash(data[0]), bytes: data[0].count, result: "live")] }
    @Test func accountBoardPreservesLocalEditsAndRequiresFreshOwnedTombstones() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        let rows = ["new_albums", "album_contents", "deleted_albums"]
        let declaration = try JSONDecoder().decode(PhotoSyncDeclaration.self, from: Data(
            #"{"path":"api/hm/photo-sync","rows":{"new_albums":["to_device"],"album_contents":["to_device"],"deleted_albums":["to_device"]}}"#.utf8))
        func policy(_ active: Set<String>, revision: Int = 1) throws -> AlbumDirectionPolicy {
            let fields: [String: JSONValue] = Dictionary(uniqueKeysWithValues:
                (rows + ["new_items", "deleted_items"]).map { name in
                    (name, .object(["value": active.contains(name) ? "to_device" : "off",
                                    "allowed": .array(["off", "to_device"]),
                                    "since": active.contains(name) ? "2026-12-01T10:00:00Z" : .null]))
                })
            return try AlbumDirectionPolicy(board: .object([
                "revision": .number(Double(revision)), "sync": true, "app": "hmfoto", "preset": "custom",
                "rows": .object(fields), "cleanup": .object(["after_days": .null, "keep_favourites": true])
            ]), declaration: declaration)
        }
        let owner = try Self.change("1", mine: true)
        let shared = try Self.change("2", title: "Shared", members: [1])
        let initial = try Self.snapshot([owner,shared])
        try await store.apply(initial, memberKind: Self.kind, index: Self.index, library: library,
                              policy: policy(["new_albums"]), download: Self.download)
        let id = try #require(await store.status().albums[owner.uri])
        #expect(await library.contents(id) == [])
        #expect(await library.imports == 0)
        #expect(await store.status().albums[shared.uri] == nil)

        let incoming = try policy(Set(rows))
        try await store.apply(initial, memberKind: Self.kind, index: Self.index, library: library,
                              policy: incoming, download: Self.download)
        let foreign = try #require(await library.contents(id)?.last)
        #expect(try await store.importedAssetIDs() == [foreign])
        await library.replaceAlbum(id, title: "Local title", assets: [foreign])
        let renamed = try Self.change("1", title: "Remote title", members: [1,0], rev: 11, mine: true)
        try await store.apply(Self.snapshot([renamed], rev: 11), memberKind: Self.kind, index: Self.index,
                              library: library, policy: incoming, download: Self.download)
        #expect(await library.title(id) == "Local title")
        #expect(await library.contents(id) == [foreign])
        // A missing item in a new scope and a tombstone from before the refreshed policy
        // baseline both leave this album alone.
        try await store.apply(Self.snapshot([], rev: 12, scope: "new"), memberKind: Self.kind, index: [],
                              library: library, policy: incoming, download: Self.download)
        try await store.apply(Self.snapshot([], rev: 13, scope: "new", tombstones: [owner.uri: 13]),
                              memberKind: Self.kind, index: [], library: library, policy: policy(Set(rows), revision: 2), download: Self.download)
        #expect(await library.albumExists(id))
        let cold = try CollectionAlbumStore(root: root, identity: Self.identity)
        let approved = try policy(Set(rows), revision: 2)
        let finished = try Self.snapshot([], rev: 14, scope: "new", tombstones: [owner.uri: 14])
        await #expect(throws: CarriedError.unavailable) {
            try await cold.apply(finished, memberKind: Self.kind, index: [], library: library,
                                 policy: approved, download: Self.download, validatePolicy: { throw CarriedError.unavailable })
        }
        #expect(await library.albumExists(id))
        try await cold.apply(finished, memberKind: Self.kind, index: [], library: library, policy: approved, download: Self.download)
        #expect(!(await library.albumExists(id)))
        #expect(await library.assets == ["device", foreign])
    }

    @Test func reuseImportOrderRepublishColdRetryAndTombstonesNeverDeletePhotos() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await store.enable(true)
        let first = try Self.snapshot([Self.change("1"), Self.change("2", members: [1])])
        try await store.apply(first, memberKind: Self.kind, index: Self.index, library: library, download: Self.download)
        let initial = await store.status(), id = try #require(initial.albums["hm://hmfoto/collection/1"])
        let imported = try #require(initial.assets[Self.hash(Self.data[1])])
        #expect(await library.imports == 1)
        #expect(!FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("originals").appendingPathComponent(Self.hash(Self.data[1])).path))
        #expect(await library.contents(id) == ["device", imported])
        #expect(await library.contents("unrelated") == ["device"])
        let cold = try CollectionAlbumStore(root: root, identity: Self.identity)
        #expect(await cold.status().enabled)
        let republish = try Self.snapshot([Self.change("1", title: "Renamed", members: [1,0], rev: 2)])
        try await cold.apply(republish, memberKind: Self.kind, index: Self.index, library: library, download: Self.download)
        try await cold.apply(republish, memberKind: Self.kind, index: [], library: library, download: Self.download)
        #expect(await cold.status().albums["hm://hmfoto/collection/1"] == id)
        #expect(await library.title(id) == "Renamed")
        #expect(await library.contents(id) == [imported,"device"])
        #expect(await library.creations == 3) // one import, two owned albums
        try await cold.apply(Self.snapshot([]), memberKind: Self.kind, index: [], library: library, download: Self.download)
        #expect(await cold.status().albums.isEmpty)
        #expect(await library.assets == ["device",imported])
        #expect(await library.albums.count == 1)
        #expect(await library.title("unrelated") == "Invented")
    }
    @Test func malformedWholeManifestAndDownloadFailureMakeZeroPhotosChanges() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await store.enable(true)
        let good = try Self.change("1"), bad = try Self.change("2", title: " ")
        await #expect(throws: (any Error).self) { try await store.apply(Self.snapshot([good,bad]), memberKind: Self.kind, index: [], library: library, download: Self.download) }
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [String: Any])
        object["resources"] = []
        let misaligned = try JSONDecoder().decode(SyncChange.self, from: JSONSerialization.data(withJSONObject: object))
        await #expect(throws: (any Error).self) { try await store.apply(Self.snapshot([misaligned]), memberKind: Self.kind, index: [], library: library, download: Self.download) }
        await #expect(throws: (any Error).self) { try await store.apply(Self.snapshot([good]), memberKind: Self.kind, index: [], library: library, download: { _,_ in throw CarriedError.unavailable }) }
        #expect(await library.creations == 0)
        #expect(await library.writes == 0)
    }
    @Test func permissionsConsentAccountOriginAndLockNeverWrite() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        let snapshot = try Self.snapshot([Self.change("1")])
        await #expect(throws: (any Error).self) { try await store.apply(snapshot, memberKind: Self.kind, index: [], library: library, download: Self.download) }
        try await store.enable(true); await library.setPermission(false)
        await #expect(throws: (any Error).self) { try await store.apply(snapshot, memberKind: Self.kind, index: [], library: library, download: Self.download) }
        await library.setPermission(true)
        for identity in [CarriedIdentity(origin: URL(string:"https://invented.invalid/other/")!, account:"alice", app:"hmfoto"), CarriedIdentity(origin:URL(string: Self.identity.origin)!, account:"ben",app:"hmfoto")] {
            await #expect(throws: (any Error).self) { try await store.apply(Self.snapshot([Self.change("1")], identity: identity), memberKind: Self.kind, index: [], library: library, download: Self.download) }
            #expect(try await CollectionAlbumStore(root: root, identity: identity).status().enabled == false)
        }
        await store.lock()
        await #expect(throws: (any Error).self) { try await store.apply(snapshot, memberKind: Self.kind, index: [], library: library, download: Self.download) }
        #expect(await library.creations == 0)
        #expect(await library.writes == 0)
    }
    @Test func ambiguousCommitRecoversReservedIdentifierWithoutDuplicate() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await store.enable(true); await library.crashNext()
        let snapshot = try Self.snapshot([Self.change("1", members: [1])])
        await #expect(throws: AlbumMutationError.self) { try await store.apply(snapshot, memberKind: Self.kind, index: [], library: library, download: Self.download) }
        #expect(await library.imports == 1)
        let cold = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await cold.apply(snapshot, memberKind: Self.kind, index: [], library: library, download: Self.download)
        #expect(await library.imports == 1)
        #expect(await library.creations == 2)
        #expect(await cold.status().completedAt != nil)
    }
    @Test func explicitCreationRefusalCanBeRetriedAndMissingAssetIsNotReused() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await store.enable(true); await library.refuseNext()
        let snapshot = try Self.snapshot([Self.change("1", members: [0])])
        await #expect(throws: AlbumMutationError.self) { try await store.apply(snapshot, memberKind: Self.kind, index: Self.index, library: library, download: Self.download) }
        try await store.apply(snapshot, memberKind: Self.kind, index: Self.index, library: library, download: Self.download)
        await library.removeAsset("device")
        try await store.apply(snapshot, memberKind: Self.kind, index: Self.index, library: library, download: Self.download)
        #expect(await library.imports == 1)
        let id = try #require(await store.status().albums["hm://hmfoto/collection/1"])
        #expect(await library.contents(id) != ["device"])
    }
    @Test func disableDuringDownloadStopsWritesAndRetryKeepsVerifiedBytes() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await store.enable(true)
        let snapshot = try Self.snapshot([Self.change("1", members: [1])])
        await #expect(throws: (any Error).self) { try await store.apply(snapshot, memberKind: Self.kind, index: [], library: library, download: { r,f in
            try await Self.download(r,f); try await store.enable(false)
        }) }
        #expect(await library.creations == 0)
        try await store.enable(true)
        try await store.apply(snapshot, memberKind: Self.kind, index: [], library: library, download: { _,_ in Issue.record("Verified original downloaded twice") })
        #expect(await library.imports == 1)
    }
    @Test func duplicateOriginalBytesHaveOneImportAndOneMembership() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await store.enable(true)
        var raw = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.change("1"))) as? [String: Any])
        let resources = try #require(raw["resources"] as? [[String: Any]])
        raw["resources"] = [resources[0],resources[0]]
        let change = try JSONDecoder().decode(SyncChange.self, from: JSONSerialization.data(withJSONObject: raw))
        // A channel name is not a device identifier, despite a matching hash.
        let index = [IndexRow(source:"upload",sha256:Self.hash(Self.data[0]),bytes:Self.data[0].count)]
        try await store.apply(Self.snapshot([change]), memberKind: Self.kind, index:index, library:library, download:Self.download)
        let id = try #require(await store.status().albums[change.uri])
        #expect(await library.imports == 1)
        #expect(await library.contents(id)?.count == 1)
    }
    @Test func misalignedCrossCollectionResourceAndDamagedDownloadRefuseBeforeWrites() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root: root, identity: Self.identity)
        try await store.enable(true)
        let first = try Self.change("1")
        var raw = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.change("2"))) as? [String: Any])
        raw["resources"] = (raw["resources"] as! [[String:Any]]).reversed().map { $0 }
        let bad = try JSONDecoder().decode(SyncChange.self, from: JSONSerialization.data(withJSONObject:raw))
        await #expect(throws: (any Error).self) { try await store.apply(Self.snapshot([first,bad]), memberKind: Self.kind,index:[],library:library,download:Self.download) }
        await #expect(throws: (any Error).self) { try await store.apply(Self.snapshot([first]), memberKind: Self.kind,index:[],library:library,download: { _,file in
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data("damaged".utf8).write(to:file)
        }) }
        #expect(await library.creations == 0)
        #expect(await library.writes == 0)
    }
    @Test func interruptedAlbumCreationAndForeignLedgerCannotCreateDuplicates() async throws {
        let root = try Self.root(); defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(), store = try CollectionAlbumStore(root:root,identity:Self.identity)
        try await store.enable(true); await library.crashNext()
        let snapshot = try Self.snapshot([Self.change("1",members:[0])])
        await #expect(throws: AlbumMutationError.self) { try await store.apply(snapshot,memberKind: Self.kind, index:Self.index,library:library,download:Self.download) }
        let cold = try CollectionAlbumStore(root:root,identity:Self.identity)
        try await cold.apply(snapshot,memberKind: Self.kind, index:Self.index,library:library,download:Self.download)
        #expect(await library.creations == 1)
        let other = CarriedIdentity(origin:URL(string:Self.identity.origin)!,account:"ben",app:"hmfoto")
        let foreignDir = root.appendingPathComponent(other.storageKey)
        try FileManager.default.createDirectory(at:foreignDir,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:store.directory.appendingPathComponent("albums.json"),to:foreignDir.appendingPathComponent("albums.json"))
        #expect(throws:(any Error).self) { try CollectionAlbumStore(root:root,identity:other) }
    }


    /// hmfoto declares its item kind; members of another kind, another app, or a non-picture kind
    /// stop the manifest before any Photos change.
    @Test func membersCarryTheDeclaredKind() throws {
        let live = try Self.snapshot([Self.change("1")])
        #expect(try CollectionAlbum.manifest(live, identity: Self.identity, memberKind: "photograph").first?.members
                == ["hm://hmfoto/photograph/0", "hm://hmfoto/photograph/1"])
        let invented = try Self.snapshot([Self.change("1", kind: "photo")])
        #expect(try CollectionAlbum.manifest(invented, identity: Self.identity, memberKind: "photo").count == 1)
        #expect(throws: CarriedError.self) { try CollectionAlbum.manifest(invented, identity: Self.identity, memberKind: "photograph") }
        #expect(throws: CarriedError.self) { try CollectionAlbum.manifest(live, identity: Self.identity, memberKind: "photo") }
        let foreign = try Self.snapshot([Self.change("1", app: "hmtrip")])
        #expect(throws: CarriedError.self) { try CollectionAlbum.manifest(foreign, identity: Self.identity, memberKind: "photograph") }
        for refused in ["collection", "place", "person", ""] {
            let shaped = try Self.snapshot([Self.change("1", kind: refused.isEmpty ? "photograph" : refused)])
            #expect(throws: CarriedError.self) { try CollectionAlbum.manifest(shaped, identity: Self.identity, memberKind: refused) }
        }
    }
}
