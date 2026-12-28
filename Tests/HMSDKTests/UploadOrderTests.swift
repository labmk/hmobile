import Foundation
import Testing
@testable import HMSDK

/// Newest first, then history: the queue sends what was made last before a
/// backlog, whenever each was queued.
@Suite struct UploadOrderTests {
    func entry(_ id: String, added: TimeInterval, taken: String? = nil) -> UploadQueue.Entry {
        var e = UploadQueue.Entry(id: id, source: nil, filename: id, mime: "image/jpeg", sha256: "", added: Date(timeIntervalSince1970: added),
                                  state: .queued, task: nil, attempts: 0, receipts: [], app: nil, detail: "")
        e.taken = taken
        return e
    }

    @Test func newestTakenGoesFirstWhateverTheQueueOrder() {
        let backlog = [entry("2019", added: 1_000, taken: "2019-05-01T10:00:00+02:00"),
                       entry("2024", added: 1_001, taken: "2024-05-01T10:00:00+02:00"),
                       entry("2021", added: 1_002, taken: "2021-05-01T10:00:00+02:00")]
        let justTaken = entry("now", added: 2_000, taken: "2026-11-21T12:00:00+01:00")
        #expect(UploadQueue.newestFirst(backlog + [justTaken]).map(\.id) == ["now", "2024", "2021", "2019"])
    }

    @Test func aSharedFileWithoutTakenIsAsNewAsItsQueueing() {
        let old = entry("old", added: 1_000, taken: "2020-01-01T00:00:00Z")
        let shared = entry("shared", added: Date(timeIntervalSince1970: 1_700_000_000).timeIntervalSince1970)
        #expect(UploadQueue.newestFirst([old, shared]).map(\.id) == ["shared", "old"])
    }

    @Test func tiesAndUnreadableDatesKeepQueueOrder() {
        let a = entry("a", added: 5, taken: "2020-01-01T00:00:00Z"), b = entry("b", added: 6, taken: "2020-01-01T00:00:00Z")
        let c = entry("c", added: 1, taken: "not a date")
        #expect(UploadQueue.newestFirst([b, a, c]).map(\.id) == ["a", "b", "c"])
    }
}
