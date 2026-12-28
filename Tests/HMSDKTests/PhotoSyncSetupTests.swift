import Testing
@testable import HMSDK

struct PhotoSyncSetupTests {
    private func board(sync: Bool, rows: [String: JSONValue] = [:]) -> JSONValue {
        let off: JSONValue = .object(["value": "off", "allowed": .array(["off", "to_hmfoto"]), "since": .null])
        let initial: [String: JSONValue] = [
            "new_items": off, "new_albums": off, "album_contents": off,
            "deleted_items": off, "deleted_albums": off
        ]
        return .object([
            "revision": 0, "sync": .bool(sync), "app": "hmfoto", "preset": "custom",
            "rows": .object(initial.merging(rows) { _, value in value }),
            "cleanup": .object(["after_days": .null, "keep_favourites": true])
        ])
    }

    @Test func uploadOnlyKeepsLegacyUploadsAndActiveBoardUsesTheNewItemsRow() throws {
        let uploadOnly = try SyncBoardSetup(board(sync: false))
        #expect(uploadOnly.revision == 0 && uploadOnly.hasPhotoApp && uploadOnly.uploadsNewItems)
        #expect(try !SyncBoardSetup(board(sync: true)).uploadsNewItems)
        let active: JSONValue = .object(["value": "to_hmfoto", "allowed": .array(["off", "to_hmfoto"])])
        #expect(try SyncBoardSetup(board(sync: true, rows: ["new_items": active])).uploadsNewItems)
    }

    @Test func unknownRowsAndDirectionsRefuseSetup() {
        let unknown: JSONValue = .object(["value": "future", "allowed": .array(["off", "future"])])
        for rows in [["new_items": unknown], ["future_row": unknown]] {
            #expect(throws: HMError.self) { try SyncBoardSetup(board(sync: true, rows: rows)) }
        }
    }
}
