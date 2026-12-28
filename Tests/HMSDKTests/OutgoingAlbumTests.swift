import Foundation
import Testing
@testable import HMSDK

struct OutgoingAlbumTests {
    @Test func cleanupAndInboundChangesAreNotSentAndNewMembersCanWaitForAReceipt() throws {
        let board = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"revision":1,"app":"hmfoto","preset":"equal","sync":true,
         "rows":{"new_items":{"value":"off","allowed":["off"]},"deleted_items":{"value":"off","allowed":["off"]},
                 "new_albums":{"value":"both","allowed":["off","both"],"since":"2026-12-01T10:00:00Z"},
                 "album_contents":{"value":"both","allowed":["off","both"],"since":"2026-12-01T10:00:00Z"},
                 "deleted_albums":{"value":"both","allowed":["off","both"],"since":"2026-12-01T10:00:00Z"}},
         "cleanup":{"after_days":null,"keep_favourites":true}}
        """.utf8))
        let declaration = try JSONDecoder().decode(PhotoSyncDeclaration.self, from: Data("""
        {"path":"api/hm/photo-sync","rows":{"new_albums":["to_hmfoto"],"album_contents":["to_hmfoto"],"deleted_albums":["to_hmfoto"]}}
        """.utf8))
        let policy = try AlbumDirectionPolicy(board: board, declaration: declaration, direction: .toHMFoto)
        var state = OutgoingAlbums(policy: policy, scope: "scope")
        let owned = ["local": "hm://hmfoto/collection/one", "inbound": "hm://hmfoto/collection/two"]
        let old = LocalAlbumContents(title: "Old", assets: ["freed", "kept"])
        let kept = "hm://hmfoto/photograph/kept"
        let freed = "hm://hmfoto/photograph/freed"
        let pending = "hm://hmfoto/photograph/pending"
        state.collect(.init(token: Data([1]), baseline: true, current: ["local": old, "inbound": old]),
                      owned: owned, known: Set(owned.keys), receipts: [:], available: [], excluded: [])
        state.incoming.insert("inbound")
        state.collect(.init(token: Data([2]), baseline: false, inserted: ["diagnostics"],
                            current: ["local": .init(title: "Old", assets: ["kept", "pending"]),
                                      "inbound": .init(title: "Remote rename", assets: ["kept"]),
                                      "diagnostics": .init(title: "Failed uploads", assets: ["kept"])]),
                      owned: owned, known: Set(owned.keys), receipts: ["kept": kept, "freed": freed],
                      available: [], excluded: ["diagnostics"])
        #expect(state.operations.isEmpty)
        #expect(state.waitingForDelivery == ["local": ["pending"]])
        state.collect(.init(token: Data([3]), baseline: false, current: [:]),
                      owned: owned, known: Set(owned.keys), receipts: ["pending": pending], available: [], excluded: [])
        #expect(state.operations.map(\.kind) == ["add"])
        #expect(state.operations.first?.items == [pending])
        #expect(state.waitingForDelivery.isEmpty)
    }
}
