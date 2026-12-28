import Foundation
import Testing
@testable import HMSDK

struct ArchiveDeleteHistoryTests {
    @Test func baselinesShieldOtherPhotosAndReviewBursts() throws {
        let start = try #require(photoSyncDate("2026-12-01T10:00:00Z"))
        let now = start.addingTimeInterval(60)
        var journal = DeviceDeleteJournal()
        journal.archiveDeleteHistory = .init(activation: start, revision: 3)
        let keys = (0..<21).map { "local-\($0)" }
        let originals = keys.map { PhotoOriginalDelivery(uri: "hm://hmfoto/photograph/\($0)", sha256: String(repeating: "a", count: 64)) }
        journal.sources = Dictionary(uniqueKeysWithValues: zip(originals.map(\.uri), keys.map { [$0] }))
        journal.originalDeliveries = Dictionary(uniqueKeysWithValues: zip(keys, originals.map { [$0] }))
        journal.freed = ["local-2", "local-5"]
        journal.removedByHMFoto = ["local-3"]
        journal.observeArchiveDeletes(.init(token: Data([1]), baseline: true, deleted: ["local-4"]), present: ["local-5"], now: now)
        #expect(journal.archiveDeleteHistory?.pending.isEmpty == true)
        #expect(journal.freed == ["local-2"])
        // Two exact post-baseline changes trigger the 10% safeguard. Two other
        // changes are suppressed and a source without an exact receipt is ignored.
        journal.observeArchiveDeletes(.init(token: Data([2]), baseline: false,
                                            deleted: ["local-0", "local-1", "local-2", "local-3", "unknown", "local-4"]),
                                      present: ["local-4"], now: now)
        let history = try #require(journal.archiveDeleteHistory)
        #expect(history.pending.map(\.local) == ["local-0", "local-1"])
        #expect(history.pending.first?.original == originals[0])
        #expect(history.review?.count == 2)
        #expect(history.review?.revision == 3)
    }
}
