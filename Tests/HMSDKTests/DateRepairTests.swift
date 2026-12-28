import CoreGraphics
import Foundation
import ImageIO
import Testing
import HMSDK

/// The "Fix dates" pass (hmobile#193): only a live copy on HMC without its own EXIF date is resent.
struct DateRepairTests {
    /// An invented 4x4 image, with or without EXIF DateTimeOriginal.
    private func image(_ type: String, exifDate: String?) throws -> URL {
        let ctx = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (type == "public.png" ? ".png" : ".jpg"))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let exifDate { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: exifDate] }
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    @Test func exifDateIsTheFilesOwn() throws {
        let dated = try image("public.jpeg", exifDate: "2020:03:23 15:40:36")
        let bare = try image("public.jpeg", exifDate: nil)
        let png = try image("public.png", exifDate: nil)
        defer { [dated, bare, png].forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(DateRepair.hasOwnDate(dated))
        #expect(!DateRepair.hasOwnDate(bare))
        #expect(!DateRepair.hasOwnDate(png))
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("not an image".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        #expect(!DateRepair.hasOwnDate(junk))
    }

    @Test func onlyLiveBytesWithoutADateAreSent() throws {
        let dated = try image("public.jpeg", exifDate: "2020:03:23 15:40:36")
        let bare = try image("public.png", exifDate: nil)
        defer { [dated, bare].forEach { try? FileManager.default.removeItem(at: $0) } }
        let live = DateRepair.live([
            IndexRow(source: "ios-local:a", sha256: try UploadQueue.sha256(dated), bytes: 1, result: "live"),
            IndexRow(source: "ios-local:b", sha256: try UploadQueue.sha256(bare), bytes: 1, result: nil),
            IndexRow(source: "ios-local:c", sha256: "undone-sha", bytes: 1, result: "undone"),
        ])
        #expect(!live.contains("undone-sha"))
        #expect(try DateRepair.decide(file: bare, live: live) == .send)
        #expect(try DateRepair.decide(file: dated, live: live) == .ownDate)
        #expect(try DateRepair.decide(file: bare, live: []) == .notOnHMC)
    }

    /// Only a delivered receipt, or a duplicate naming its item, says where the content was filed;
    /// those items are resolved before a resend, since a receipt outlives an item deleted in the app.
    @Test func itemsComeFromReceiptsThatNameOne() throws {
        func receipt(_ id: Int, _ sha: String?, _ uri: String?, _ result: String) throws -> Receipt {
            let sha = sha.map { "\"\($0)\"" } ?? "null", uri = uri.map { "\"\($0)\"" } ?? "null"
            let json = #"{"id":\#(id),"parent":null,"at":1,"sha256":\#(sha),"filename":"x.png","app":"hmfoto","hint":null,"uri":\#(uri),"label":null,"via":"upload","result":"\#(result)","detail":""}"#
            return try JSONDecoder().decode(Receipt.self, from: Data(json.utf8))
        }
        let items = DateRepair.items([
            try receipt(1, "a", "hm://hmfoto/photograph/1", "delivered"),
            try receipt(2, "a", "hm://hmfoto/photograph/1", "duplicate"),
            try receipt(3, "b", "hm://hmfoto/photograph/2", "undone"),
            try receipt(4, "c", nil, "pending"),
            try receipt(5, nil, "hm://hmfoto/photograph/3", "delivered"),
            try receipt(6, "d", "hm://hmfoto/photograph/4", "duplicate"),
        ])
        #expect(items == ["a": ["hm://hmfoto/photograph/1"], "d": ["hm://hmfoto/photograph/4"]])
    }
}
