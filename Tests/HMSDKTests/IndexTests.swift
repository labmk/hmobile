import Foundation
import Testing
@testable import HMSDK

/// HMC's upload index (1.10 as proposed in labmk/hmkit#218 and comment 6496) against canned
/// answers: neither the pinned contract nor mock-hmc has it yet. A 1.9 HMC's 404 must leave the
/// client exactly as it was.
@Suite("Upload index (stubbed)")
struct IndexTests {
    func client(_ answer: @escaping @Sendable (URLRequest) -> (Int, String)) async -> (HMCClient, Stub.Log) {
        await RoutingTests().client(answer)
    }

    static func body(_ r: URLRequest) -> Data {
        if let d = r.httpBody { return d }
        guard let s = r.httpBodyStream else { return Data() }
        s.open(); defer { s.close() }
        var d = Data(), buf = [UInt8](repeating: 0, count: 4096)
        while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
        return d
    }

    @Test func noIndexOnA19HMC() async throws {
        let (c, _) = await client { _ in (404, #"{"error":"not found"}"#) }
        #expect(try await c.uploadIndex() == nil)
    }

    /// Pages follow `next` until it is null; a row without a source or a size still decodes.
    @Test func indexPagesUntilNextIsNull() async throws {
        let (c, log) = await client { r in
            let after = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "after" }?.value
            switch after {
            case nil: return (200, #"{"sources":[{"source":"ios-cloud:A","sha256":"aa","bytes":10}],"next":"c1"}"#)
            case "c1": return (200, #"{"sources":[{"source":null,"sha256":"bb"}],"next":null}"#)
            default: return (500, "{}")
            }
        }
        let rows = try #require(try await c.uploadIndex())
        #expect(rows == [IndexRow(source: "ios-cloud:A", sha256: "aa", bytes: 10), IndexRow(source: nil, sha256: "bb", bytes: nil)])
        #expect(log.requests.map(\.url!.path) == ["/_hmc/api/ingest/sources", "/_hmc/api/ingest/sources"])
    }

    /// A server repeating its cursor does not loop the client forever.
    @Test func indexStopsOnARepeatedCursor() async throws {
        let (c, log) = await client { _ in (200, #"{"sources":[{"source":"x","sha256":"aa"}],"next":"same"}"#) }
        await #expect(throws: HMError.contract(["Upload index repeated its cursor"])) {
            _ = try await c.uploadIndex()
        }
        #expect(log.requests.count == 2)
    }

    @Test func claimSendsAtMost500APost() async throws {
        let (c, log) = await client { r in
            let items = ((try? JSONSerialization.jsonObject(with: Self.body(r))) as? [String: Any])?["items"] as? [[String: String]] ?? []
            let claimed = items.compactMap { $0["sha256"] }.filter { $0.hasSuffix("0") }
            return (200, String(decoding: try! JSONSerialization.data(withJSONObject: ["claimed": claimed]), as: UTF8.self))
        }
        let items = (0..<1200).map { (sha256: String(format: "%064x", $0), source: "ios-local:\($0)") }
        let got = try await c.claim(items)
        #expect(log.requests.count == 3 && log.requests.allSatisfy { $0.url?.path == "/_hmc/api/ingest/claim" && $0.httpMethod == "POST" })
        #expect(got.count == 1200 / 16 && got.allSatisfy { $0.hasSuffix("0") })
    }

    @Test func multipartCarriesSourceOnlyWhenGiven() throws {
        let f = try RoutingTests().photo()
        let with = try Multipart.file(f, filename: "p.jpg", mime: "image/jpeg", targets: .auto, source: "ios-cloud:A")
        let text = String(decoding: try Data(contentsOf: with.url), as: UTF8.self)
        #expect(text.contains("name=\"source\"\r\n\r\nios-cloud:A\r\n"))
        let without = try Multipart.file(f, filename: "p.jpg", mime: "image/jpeg", targets: .auto)
        #expect(!String(decoding: try Data(contentsOf: without.url), as: UTF8.self).contains("name=\"source\""))
        let broken = try Multipart.file(f, filename: "p.jpg", mime: "image/jpeg", targets: .auto, source: "a\r\nb")
        #expect(!String(decoding: try Data(contentsOf: broken.url), as: UTF8.self).contains("name=\"source\""))
    }

    /// 1.10 pages receipts with `before`; a 1.9 HMC ignores it and answers fewer than a page, and
    /// the client stops after one request.
    @Test func receiptPagesWalkBack() async throws {
        @Sendable func row(_ id: Int) -> String { RoutingTests.receipt.replacingOccurrences(of: #""id":7"#, with: #""id":\#(id)"#) }
        let (c, log) = await client { r in
            let q = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let before = q.first { $0.name == "before" }?.value.flatMap(Int.init) ?? 6
            let ids = (max(before - 2, 1)..<before).reversed()
            return (200, #"{"receipts":[\#(ids.map(row).joined(separator: ","))]}"#)
        }
        let all = try await c.receipts(pages: 10, limit: 2)
        #expect(all.map(\.id) == [5, 4, 3, 2, 1])
        #expect(log.requests.count == 3)

        let (old, oldLog) = await client { _ in (200, #"{"receipts":[\#(row(9))]}"#) }
        #expect(try await old.receipts(pages: 10, limit: 2).map(\.id) == [9])
        #expect(oldLog.requests.count == 1)
    }

    @Test func receiptDecodesSource() throws {
        let r = try JSONDecoder().decode(Receipt.self, from: Data(RoutingTests.receipt.replacingOccurrences(of: #""detail":"""#, with: #""detail":"","source":"ios-cloud:A""#).utf8))
        #expect(r.source == "ios-cloud:A")
        #expect(try JSONDecoder().decode(Receipt.self, from: Data(RoutingTests.receipt.utf8)).source == nil)
    }
}
