import Foundation
import Testing
@testable import HMSDK

struct DeviceDeleteRequestsTests {
    @Test func cleanupMarksSurviveRestartAndOnlyKnownCancellationRollsBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("hmfoto-device-deletes.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = HMCClient(origin: URL(string: "http://127.0.0.1")!, store: MemoryCredentialStore())
        let queue = try UploadQueue(directory: directory, client: client, transport: URLSessionTransport(identifier: nil))
        try Data(#"{"sources":{},"cursor":12,"pending":["unrelated"]}"#.utf8).write(to: file)
        let legacy = try DeviceDeleteJournal(url: file)
        #expect(legacy.freed == nil)

        try await queue.freePhotos(["freed"]) {
            let prepared = try DeviceDeleteJournal(url: file)
            #expect(prepared.freed == ["freed"])
        }
        await #expect(throws: CancellationError.self) {
            try await queue.freePhotos(["freed", "cancelled"]) {
                let prepared = try DeviceDeleteJournal(url: file)
                #expect(prepared.freed == ["freed", "cancelled"])
                try await queue.completePhotoDeletes(["unrelated"])
                throw CancellationError()
            }
        }
        enum PhotosResult: Error { case uncertain }
        await #expect(throws: PhotosResult.self) {
            try await queue.freePhotos(["interrupted"]) { throw PhotosResult.uncertain }
        }
        let reopened = try DeviceDeleteJournal(url: file)
        #expect(reopened.freed == ["freed", "interrupted"])
        #expect(reopened.pending.isEmpty && reopened.cursor == 12)
    }

    private func receipt(_ uri: String, result: String, id: Int) throws -> Receipt {
        let wire: [String: Any] = ["uri": uri, "result": result, "id": id, "app": "hmfoto",
                                    "at": 1, "filename": "Invented", "detail": "", "via": "upload"]
        return try JSONDecoder().decode(Receipt.self, from: JSONSerialization.data(withJSONObject: wire))
    }

    private func page(_ uris: [String], after: Int = 0) throws -> DeviceDeletePage {
        let rows: [[String: Any]] = uris.enumerated().map { ["id": after + $0.offset + 1, "uri": $0.element] }
        let wire: [String: Any] = ["requests": rows, "next": after + uris.count]
        return try JSONDecoder().decode(DeviceDeletePage.self, from: JSONSerialization.data(withJSONObject: wire))
    }

    @Test func onlyExactDeliveredLocalIdentitySurvivesReplayAndRestart() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = "hm://hmfoto/photograph/1", video = "hm://hmfoto/photograph/2"
        let duplicate = "hm://hmfoto/photograph/3", unknown = "hm://hmfoto/photograph/4"
        var journal = DeviceDeleteJournal()
        #expect(journal.record([try receipt(original, result: "delivered", id: 1)], source: "photos:invented"))
        let motion = PhotoPart.motion
        #expect(journal.record([try receipt(video, result: "delivered", id: 2)], source: motion.key("photos:invented")))
        #expect(!journal.record([try receipt(duplicate, result: "duplicate", id: 3)], source: "photos:another"))
        #expect(!journal.record([try receipt(unknown, result: "delivered", id: 4)], source: "shared:invented"))
        let first = try page([unknown, original, video, duplicate])
        try journal.consume(first)
        try journal.save(to: file)
        var reopened = try DeviceDeleteJournal(url: file)
        #expect(reopened.cursor == 4 && reopened.pending == ["invented"])
        reopened.pending.remove("invented")
        try reopened.consume(first)
        #expect(reopened.pending.isEmpty)
        let newer = "hm://hmfoto/photograph/5"
        #expect(reopened.record([try receipt(newer, result: "delivered", id: 5)], source: "photos:invented"))
        try reopened.consume(try page([], after: 4))
        #expect(reopened.pending.isEmpty)
        try reopened.consume(try page([newer], after: 4))
        #expect(reopened.cursor == 5 && reopened.pending == ["invented"])
    }
    @Test func boardFeedMatchesOnlyCurrentOwnedRequestsAndPreservesExplicitWork() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("hmfoto-device-deletes.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = HMCClient(origin: URL(string: "http://127.0.0.1")!, store: MemoryCredentialStore())
        let queue = try UploadQueue(directory: directory, client: client, transport: URLSessionTransport(identifier: nil))
        let since = try #require(photoSyncDate("2026-12-01T10:00:00Z"))
        var journal = DeviceDeleteJournal()
        journal.pending = ["explicit-local"]
        journal.sources = ["old-uri": ["old"], "exact-uri": ["exact"],
                           "ambiguous-uri": ["one", "two"], "freed-uri": ["freed"]]
        journal.freed = ["freed"]
        journal.setBoardDeleteActivation(since)
        let page = try JSONDecoder().decode(BoardPhotoDeletePage.self, from: Data("""
        {"deletes":[
           {"id":1,"uri":"old-uri","kind":"item","origin":"board","at":"2026-11-30T20:00:00Z"},
           {"id":2,"uri":"exact-uri","kind":"item","origin":"explicit","at":"2026-12-01T10:00:01Z"},
           {"id":3,"uri":"unknown-uri","kind":"item","origin":"board","at":"2026-12-01T10:00:01Z"},
           {"id":4,"uri":"ambiguous-uri","kind":"item","origin":"board","at":"2026-12-01T10:00:01Z"},
           {"id":5,"uri":"freed-uri","kind":"item","origin":"board","at":"2026-12-01T10:00:01Z"},
           {"id":6,"uri":"exact-uri","kind":"item","origin":"board","at":"2026-12-01T10:00:00.001Z"}],"next":"6"}
        """.utf8))
        try journal.consume(page)
        try journal.save(to: file)
        #expect(try await queue.cachedBoardPhotoDeletes() == ["exact"])
        #expect(try await queue.pendingPhotoDeletes() == ["explicit-local"])
        await #expect(throws: CancellationError.self) {
            _ = try await queue.applyHMFotoDeletion(["exact"]) {
                #expect(try DeviceDeleteJournal(url: file).removedByHMFoto == ["exact"])
                throw CancellationError()
            }
        }
        #expect(try DeviceDeleteJournal(url: file).removedByHMFoto == [])
        #expect(try await queue.cachedBoardPhotoDeletes() == ["exact"])
        let deleted = try await queue.applyHMFotoDeletion(["exact"]) { ["exact"] }
        #expect(deleted == ["exact"])
        #expect(try DeviceDeleteJournal(url: file).removedByHMFoto == ["exact"])
        #expect(try await queue.cachedBoardPhotoDeletes().isEmpty)
        #expect(try await queue.pendingBoardPhotoDeletes(activation: nil).isEmpty)
        let reopened = try DeviceDeleteJournal(url: file)
        #expect(reopened.boardDeletes?.cursor == 6)
        #expect(reopened.pending == ["explicit-local"])
    }

}
