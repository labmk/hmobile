import Foundation
import Testing
import HMSDK

/// Contract 1.55 `taken` (hmobile#193): a Photos asset's creation date travels with the upload,
/// so a picture without EXIF stops sorting under the upload day.
struct IngestTakenTests {
    @Test func formatIsPosixGregorianWithTheDeviceOffset() throws {
        // 2020-03-23 14:40:36 UTC, an invented moment.
        let date = Date(timeIntervalSince1970: 1_584_974_436)
        #expect(IngestTaken.string(date, timeZone: try #require(TimeZone(identifier: "Europe/Prague"))) == "2020-03-23T15:40:36+01:00")
        #expect(IngestTaken.string(date, timeZone: try #require(TimeZone(identifier: "UTC"))) == "2020-03-23T14:40:36+00:00")
        #expect(IngestTaken.string(date, timeZone: try #require(TimeZone(identifier: "Asia/Kolkata"))) == "2020-03-23T20:10:36+05:30")
    }

    /// Runs `routing.ingest-taken` from the pinned contract through the public SDK call.
    @Test func pinnedCase() async throws {
        let pin = Repo.root.appendingPathComponent("contract/\(HMContract.pinned)")
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: pin.appendingPathComponent("sdk-cases.json"))) as? [String: Any])
        let cases = try #require(manifest["cases"] as? [[String: Any]])
        let test = try #require(cases.first { $0["id"] as? String == "routing.ingest-taken" })
        let files = try #require(manifest["files"] as? [String: [String: String]])
        let m = try await MockHMC.start(testControl: true)
        var clients: [String: HMCClient] = [:]
        for step in try #require(test["steps"] as? [[String: Any]]) {
            let args = step["args"] as? [String: Any] ?? [:]
            switch try #require(step["op"] as? String) {
            case "client": clients[step["as"] as? String ?? ""] = HMCClient(origin: m.origin, store: MemoryCredentialStore())
            case "login":
                let c = try #require(clients[args["client"] as? String ?? ""])
                _ = try await c.login(user: #require(args["user"] as? String), passphrase: #require(args["passphrase"] as? String))
            case "ingest":
                let c = try #require(clients[args["client"] as? String ?? ""])
                let file = try #require(files[args["file"] as? String ?? ""])
                let targets = try #require(args["targets"] as? [[String: String]]).map { IngestTarget(app: $0["app"]!, hint: $0["hint"], into: $0["into"]) }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data(try #require(file["text"]).utf8).write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                let expect = try #require(step["expect"] as? [String: Any])
                do {
                    let receipts = try await c.ingest(file: url, filename: #require(file["name"]), mime: #require(file["type"]),
                                                      targets: .apps(targets), taken: args["taken"] as? String)
                    let want = try #require((expect["result"] as? [String: Any])?["receipts"] as? [[String: String]])
                    #expect(receipts.map(\.app) == want.map { $0["app"]! })
                    #expect(receipts.map { "\($0.result)" } == want.map { $0["result"]! })
                } catch let HMError.http(status, _) {
                    #expect(expect["error"] as? String == "http" && expect["status"] as? Int == status)
                }
            default: throw MockHMC.Missing(what: "unsupported operation \(step["op"] ?? "")")
            }
        }
    }
}
