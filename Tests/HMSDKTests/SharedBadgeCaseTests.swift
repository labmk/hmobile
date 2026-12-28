import Foundation
import Testing
import HMSDK

@Suite(.serialized) struct SharedBadgeCaseTests {
    static let required = ["person.badges", "person.badges.once", "person.badges.hmc", "person.badges.member", "person.badges.failed"]
    @Test(arguments: required) func pinnedBadgeCase(_ id: String) async throws {
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/sdk-cases.json"))) as? [String: Any])
        let all = try #require(manifest["cases"] as? [[String: Any]])
        try #require(Set(all.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("person.badges") }) == Set(Self.required))
        let steps = try #require(all.first { $0["id"] as? String == id }?["steps"] as? [[String: Any]])
        let mock = try await MockHMC.start(testControl: true)
        var clients: [String: HMCClient] = [:]
        for step in steps {
            let op = try #require(step["op"] as? String), args = step["args"] as? [String: Any] ?? [:]
            let expected = (step["expect"] as? [String: Any])?["result"]
            let c = clients[args["client"] as? String ?? ""]
            var result: Any = NSNull()
            switch op {
            case "client": clients[try #require(step["as"] as? String)] = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
            case "login": _ = try await #require(c).login(user: #require(args["user"] as? String), passphrase: #require(args["passphrase"] as? String))
            case "apps":
                let home = try await #require(c).home()
                result = ["apps": home.apps.map { ["app": $0.app, "badge": $0.badge as Any? ?? NSNull()] }, "contract": home.contract as Any? ?? NSNull(), "hmc": home.hmc as Any? ?? NSNull()]
            case "badges":
                if let snapshot = try await #require(c).badges() { result = normalize(snapshot) }
                else { result = ["available": false] }
            case "attention": result = ["summary": ["acked": try await #require(c).attention().summary.acked]]
            case "acknowledge": _ = try await #require(c).acknowledge(key: #require(args["key"] as? String), reason: args["reason"] as? String)
            case "set_access": try await #require(c).setAccess(#require(args["handle"] as? String), levels: args["levels"] as? [String: String] ?? [:])
            case "mock": _ = try await control(mock, "POST", "control", args)
            case "mark": _ = try await control(mock, "DELETE", "requests")
            case "requests":
                let payload = try await control(mock, "GET", "requests")
                var counts = payload["counts"] as? [String: Any] ?? [:]
                for key in (expected as? [String: Any] ?? [:]).keys where counts[key] == nil { counts[key] = 0 }
                result = counts
            default: throw MockHMC.Missing(what: "Unsupported badge case operation \(op)")
            }
            if let expected { try match(expected, result) }
        }
    }
    private func normalize(_ snapshot: BadgeSnapshot) -> [String: Any] {
        ["available": true, "as_of": snapshot.asOf, "complete": snapshot.complete, "total": snapshot.total,
         "hmc": ["attention": snapshot.hmc.attention], "apps": snapshot.apps.map { row in
            ["app": row.app, "state": row.state.rawValue, "count": row.count, "attention": row.attention,
             "incoming": row.incoming as Any? ?? NSNull(), "as_of": row.asOf as Any? ?? NSNull()] as [String: Any]
         }]
    }
    private func control(_ mock: MockHMC, _ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: mock.origin.appendingPathComponent("_mock/" + path)); request.httpMethod = method
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        try #require([200, 204].contains((response as? HTTPURLResponse)?.statusCode ?? 0))
        if data.isEmpty { return [:] }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func match(_ expected: Any, _ actual: Any) throws {
        if let object = expected as? [String: Any] {
            if let type = object["$type"] as? String { try #require(type == "string" && actual is String); return }
            if let count = object["$len"] as? Int { try #require((actual as? [Any])?.count == count); return }
            let got = try #require(actual as? [String: Any])
            for (key, value) in object { try #require(!key.hasPrefix("$")); try match(value, #require(got[key])) }
        } else if let array = expected as? [Any] {
            let got = try #require(actual as? [Any]); try #require(array.count == got.count)
            for (a, b) in zip(array, got) { try match(a, b) }
        } else if expected as? String == "$pinned" {
            #expect(actual as? String == HMContract.pinned.description)
        } else { #expect((expected as AnyObject).isEqual(actual)) }
    }
}
