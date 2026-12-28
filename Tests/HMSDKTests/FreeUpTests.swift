import Foundation
import Testing
@testable import HMSDK

/// Free up space (hmobile#41): the rule, and the index it trusts against the pinned mock-hmc.
@Suite struct FreeUpTests {
    let old = Date(timeIntervalSince1970: 1_600_000_000)
    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func filtersInReviewOrder() {
        let f = FreeUp.Filter(before: cutoff)
        #expect(FreeUp.keep(.init(created: old, video: false), f) == nil)
        #expect(FreeUp.keep(.init(created: cutoff, video: false), f) == .newer)
        #expect(FreeUp.keep(.init(created: nil, video: false), f) == .newer)
        #expect(FreeUp.keep(.init(created: old, video: false, favorite: true), f) == .favorite)
        #expect(FreeUp.keep(.init(created: old, video: false, favorite: true), .init(keepFavorites: false)) == nil)
        #expect(FreeUp.keep(.init(created: old, video: false, inKeptAlbum: true), f) == .album)
        #expect(FreeUp.keep(.init(created: old, video: true), .init(keepVideos: true)) == .video)
        #expect(FreeUp.keep(.init(created: old, video: false), .init(keepVideos: true)) == nil)
        #expect(FreeUp.keep(.init(created: old, video: false), .init(keepPhotos: true)) == .photo)
    }

    /// Every part must be a live upload; the original decides first, then motion, then edit.
    @Test func everyPartConfirmed() {
        let held = FreeUp.held([
            IndexRow(source: "ios-cloud:A", sha256: "aa", bytes: 10),
            IndexRow(source: "ios-cloud:A#motion", sha256: "mm", bytes: 20),
            IndexRow(source: "ios-cloud:A#edit", sha256: "ee", bytes: 30),
        ])
        let a = (sha256: "aa", bytes: 10), m = (sha256: "mm", bytes: 20), e = (sha256: "ee", bytes: 30)
        #expect(FreeUp.check(held, parts: [.main: a]) == nil)
        #expect(FreeUp.check(held, parts: [.main: a], expected: [.main, .motion]) == .live)
        #expect(FreeUp.check(held, parts: [.main: a], expected: [.main, .edit]) == .edited)
        #expect(FreeUp.check(held, parts: [.main: a, .motion: m, .edit: e],
                             expected: [.main, .motion, .edit, .editMotion]) == .live)
        #expect(FreeUp.check(held, parts: [.main: a, .motion: m, .edit: e]) == nil)
        #expect(FreeUp.check(held, parts: [.main: nil, .motion: m]) == .notLocal)
        #expect(FreeUp.check(held, parts: [.main: (sha256: "xx", bytes: 10), .motion: m]) == .unconfirmed)
        #expect(FreeUp.check(held, parts: [.main: a, .motion: nil]) == .live)
        #expect(FreeUp.check(held, parts: [.main: a, .motion: m, .edit: (sha256: "e2", bytes: 30)]) == .edited)
        #expect(FreeUp.check(held, parts: [.main: a, .edit: e, .editMotion: (sha256: "zz", bytes: 1)]) == .live)
    }

    @Test func partKeys() {
        #expect(PhotoPart.expected(live: false, edited: false) == [.main])
        #expect(PhotoPart.expected(live: true, edited: true) == [.main, .motion, .edit, .editMotion])
        #expect(PhotoPart.motion.key("ios-cloud:X") == "ios-cloud:X#motion")
        #expect(PhotoPart.main.key("photos:X/L0/001") == "photos:X/L0/001")
        #expect(PhotoPart.split("ios-cloud:X#edit-motion") == ("ios-cloud:X", .editMotion))
        #expect(PhotoPart.split("photos:X/L0/001") == ("photos:X/L0/001", .main))
        #expect(PhotoPart.split("share:a#b") == ("share:a#b", .main))
        #expect(PhotoPart.split("x#main") == ("x#main", .main))
        #expect(PhotoPart.editedName(original: "IMG_0001.HEIC", rendered: "FullSizeRender.jpg") == "IMG_0001-edited.jpg")
        #expect(PhotoPart.editedName(original: "IMG_0002.MOV", rendered: "FullSizeRender.mov") == "IMG_0002-edited.mov")
    }

    @Test func confirmedByHashAndKnownSize() {
        let held = FreeUp.held([
            IndexRow(source: "ios-cloud:A", sha256: "aa", bytes: 10, result: "live"),
            IndexRow(source: nil, sha256: "bb", bytes: nil),
            IndexRow(source: "ios-cloud:C", sha256: "cc", bytes: 5, result: "undone"),
        ])
        #expect(FreeUp.confirms(held, sha256: "aa", bytes: 10))
        #expect(!FreeUp.confirms(held, sha256: "aa", bytes: 11))
        #expect(FreeUp.confirms(held, sha256: "bb", bytes: 99))
        #expect(!FreeUp.confirms(held, sha256: "cc", bytes: 5))
        #expect(!FreeUp.confirms(held, sha256: "dd", bytes: 1))
    }

    /// The pinned mock's index (1.11): a claimed upload is listed live with its size and source;
    /// once taken back it is gone from the default listing, so it confirms nothing.
    @Test func indexAgainstMockHMC() async throws {
        let m = try await MockHMC.start()
        let c = try await RoutingAgainstMockHMC.signedIn(m)
        let text = "free-up-\(UUID().uuidString)"
        let sent = try await c.ingest(file: try RoutingAgainstMockHMC.file(text), filename: "f.txt",
                                      mime: "text/plain", targets: .auto)
        let sha = try #require(sent.first?.sha256)
        #expect(try await c.claim([(sha, "ios-cloud:F1")]) == [sha])

        let rows = try #require(try await c.uploadIndex())
        let row = try #require(rows.first { $0.sha256 == sha })
        #expect(row.source == "ios-cloud:F1" && row.result == "live" && row.bytes == text.utf8.count)
        #expect(FreeUp.confirms(FreeUp.held(rows), sha256: sha, bytes: text.utf8.count))

        _ = try await c.undo(receipt: sent[0].id)
        let after = try #require(try await c.uploadIndex())
        #expect(!FreeUp.confirms(FreeUp.held(after), sha256: sha, bytes: text.utf8.count))
    }
}
