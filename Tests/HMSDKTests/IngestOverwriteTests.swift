import Foundation
import Testing
import HMSDK

/// Contract 1.56 `place`, `overwrite` and `overwrite_manual` (hmobile#193, Fix metadata).
struct IngestOverwriteTests {
    @Test func placeIsPosixDecimalDegrees() {
        // Invented coordinates; a comma-decimal locale must not reach the wire.
        #expect(IngestPlace.string(latitude: 48.8566, longitude: 2.3522) == "48.856600,2.352200")
        #expect(IngestPlace.string(latitude: -33.5, longitude: -70.25) == "-33.500000,-70.250000")
    }

    /// Runs `routing.ingest-overwrite` from the pinned contract through the public SDK call.
    /// Its `overwrite_manual` alone step is a refusal the SDK cannot build (IngestOverwrite has no
    /// such case), so it is skipped here; HMC's own tests run it.
    @Test func pinnedCase() async throws {
        let pin = Repo.root.appendingPathComponent("contract/\(HMContract.pinned)")
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: pin.appendingPathComponent("sdk-cases.json"))) as? [String: Any])
        let cases = try #require(manifest["cases"] as? [[String: Any]])
        let test = try #require(cases.first { $0["id"] as? String == "routing.ingest-overwrite" })
        let files = try #require(manifest["files"] as? [String: [String: String]])
        let m = try await MockHMC.start(testControl: true)
        var clients: [String: HMCClient] = [:]
        var receipts: [String: Receipt] = [:]
        var ran = 0
        for step in try #require(test["steps"] as? [[String: Any]]) {
            let args = step["args"] as? [String: Any] ?? [:]
            let expect = step["expect"] as? [String: Any] ?? [:]
            switch try #require(step["op"] as? String) {
            case "client": clients[step["as"] as? String ?? ""] = HMCClient(origin: m.origin, store: MemoryCredentialStore())
            case "login":
                let c = try #require(clients[args["client"] as? String ?? ""])
                _ = try await c.login(user: #require(args["user"] as? String), passphrase: #require(args["passphrase"] as? String))
            case "ingest":
                let manual = args["overwrite_manual"] as? String == "1"
                let overwrite: IngestOverwrite = args["overwrite"] as? String == "1" ? (manual ? .manual : .machine) : .none
                if manual && overwrite == .none { continue }
                let c = try #require(clients[args["client"] as? String ?? ""])
                let file = try #require(files[args["file"] as? String ?? ""])
                let targets = try #require(args["targets"] as? [[String: String]]).map { IngestTarget(app: $0["app"]!, hint: $0["hint"], into: $0["into"]) }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data(try #require(file["text"]).utf8).write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                do {
                    let got = try await c.ingest(file: url, filename: #require(file["name"]), mime: #require(file["type"]),
                                                 targets: .apps(targets), taken: args["taken"] as? String,
                                                 place: args["place"] as? String, overwrite: overwrite)
                    let want = try #require((expect["result"] as? [String: Any])?["receipts"] as? [[String: String]])
                    #expect(got.map(\.app) == want.map { $0["app"]! })
                    #expect(got.map { "\($0.result)" } == want.map { $0["result"]! })
                    if let name = step["as"] as? String { receipts[name] = got.first }
                } catch let HMError.http(status, _) {
                    #expect(expect["error"] as? String == "http" && expect["status"] as? Int == status)
                }
                ran += 1
            case "undo":
                let c = try #require(clients[args["client"] as? String ?? ""])
                let receipt = try #require(receipts[args["receipt"] as? String ?? ""])
                let result = try await c.undo(receipt: receipt.id)
                #expect(result == (expect["result"] as? [String: Any])?["result"] as? String)
                ran += 1
            default: throw MockHMC.Missing(what: "unsupported operation \(step["op"] ?? "")")
            }
        }
        #expect(ran >= 5)
    }
}
