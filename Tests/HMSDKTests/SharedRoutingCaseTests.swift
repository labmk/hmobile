import Foundation
import Testing
import HMSDK

/// Executes the new routing case from the pinned data through public SDK calls. This targeted
/// regression is not a claim of full shared-case conformance; that remains hmobile#46 work.
struct SharedRoutingCaseTests {
    @Test func automaticMetadataFromPinnedCase() async throws {
        let pin = Repo.root.appendingPathComponent("contract/1.29")
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: pin.appendingPathComponent("sdk-cases.json"))) as? [String: Any])
        let cases = try #require(manifest["cases"] as? [[String: Any]])
        let test = try #require(cases.first { $0["id"] as? String == "routing.automatic-metadata" })
        let steps = try #require(test["steps"] as? [[String: Any]])
        let files = try #require(manifest["files"] as? [String: [String: String]])
        let m = try await MockHMC.start(testControl: true)
        var clients: [String: HMCClient] = [:], spools: [String: Spooled] = [:]
        for step in steps {
            let op = try #require(step["op"] as? String)
            let args = step["args"] as? [String: String] ?? [:]
            let name = step["as"] as? String ?? ""
            switch op {
            case "client": clients[name] = HMCClient(origin: m.origin, store: MemoryCredentialStore())
            case "login":
                let c = try #require(clients[args["client"] ?? ""])
                _ = try await c.login(user: #require(args["user"]), passphrase: #require(args["passphrase"]))
            case "ingest":
                let c = try #require(clients[args["client"] ?? ""])
                let file = try #require(files[args["file"] ?? ""])
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data(try #require(file["text"]).utf8).write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                let result = try await c.ingest(file: url, filename: #require(file["name"]), mime: #require(file["type"]))
                spools[name] = result
                let normalized: [String: Any] = ["preselected": result.preselected.map(target),
                    "automatic": result.automatic.map { $0.map(target) } as Any? ?? NSNull(),
                    "targets": result.targets.map { ["app": $0.app, "hints": $0.hints] as [String: Any] }]
                let expect = try #require(step["expect"] as? [String: Any])
                try subset(#require(expect["result"]), actual: normalized)
            case "discard":
                let c = try #require(clients[args["client"] ?? ""])
                try await c.discard(spool: #require(spools[args["spool"] ?? ""]).spool)
            default: throw MockHMC.Missing(what: "unsupported targeted routing operation: \(op)")
            }
        }
    }

    private func target(_ t: IngestTarget) -> [String: Any] { ["app": t.app, "hint": t.hint as Any? ?? NSNull()] }
    private func subset(_ expected: Any, actual: Any) throws {
        if let object = expected as? [String: Any] {
            let got = try #require(actual as? [String: Any])
            for (key, value) in object {
                guard !key.hasPrefix("$") else { throw MockHMC.Missing(what: "unknown routing matcher \(key)") }
                try subset(value, actual: #require(got[key]))
            }
        } else if let array = expected as? [Any] {
            let got = try #require(actual as? [Any]); try #require(array.count == got.count)
            for (a, b) in zip(array, got) { try subset(a, actual: b) }
        } else {
            #expect((expected as AnyObject).isEqual(actual))
        }
    }
}
