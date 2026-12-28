import Foundation
import Testing
import HMSDK

/// Targeted shared cases, not a full SDK conformance report.
struct SharedAttentionCaseTests {
    @Test(arguments: ["person.attention.header", "person.attention.actions", "person.attention.legacy"])
    func pinnedCase(_ id: String) async throws {
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf:
            Repo.root.appendingPathComponent("contract/1.29/sdk-cases.json"))) as? [String: Any])
        let test = try #require((manifest["cases"] as? [[String: Any]])?.first { $0["id"] as? String == id })
        let steps = try #require(test["steps"] as? [[String: Any]])
        let mock = try await MockHMC.start(testControl: true)
        let client = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
        // Preserve optional action presence for the reference normalization. The SDK's compatibility
        // default is intentionally not presented as an action actually declared by an older server.
        for step in steps {
            let op = try #require(step["op"] as? String)
            let args = step["args"] as? [String: Any] ?? [:]
            var result: Any = NSNull()
            switch op {
            case "client": break
            case "login": _ = try await client.login(user: #require(args["user"] as? String), passphrase: #require(args["passphrase"] as? String))
            case "mock": _ = try await control(mock, "POST", "control", args)
            case "mark": _ = try await control(mock, "DELETE", "requests")
            case "attention":
                let value = try await client.attention()
                result = ["items": value.items.map { item -> [String: Any] in
                    var value: [String: Any] = ["key": item.key, "subject": item.subject as Any? ?? NSNull(),
                        "status": item.status as Any? ?? NSNull(), "reason": item.reason as Any? ?? NSNull(),
                        "facts": item.facts?.map { ["label": $0.label, "value": $0.value] } as Any? ?? NSNull(), "update": NSNull()]
                    if let u = item.update {
                        // The fixture's legacy case explicitly omits the action. SDK retains its raw
                        // optional declaration separately from the safe compatibility dispatch.
                        var update: [String: Any] = ["app": u.app, "tag": u.tag, "running": u.running as Any? ?? NSNull()]
                        if let action = u.declaredAction { update["action"] = action }
                        value["update"] = update
                    }
                    return value
                }]
            case "attention_update":
                let item = try #require(try await client.attention().items.first { $0.key == args["key"] as? String })
                let u = try #require(item.update)
                var started: Any = NSNull()
                switch u.action {
                case .hmc: started = ["tag": try await client.updateHMC(tag: u.tag).tag]
                case .update: started = ["op": try await client.update(u.app, tag: u.tag)]
                case .refresh: started = ["op": try await client.refreshApp(u.app, tag: u.tag)]
                case .other: break
                }
                result = ["action": u.declaredAction as Any? ?? NSNull(), "started": started]
            case "requests":
                let payload = try await control(mock, "GET", "requests")
                var counts = payload["counts"] as? [String: Any] ?? [:]
                let wanted = (step["expect"] as? [String: Any])?["result"] as? [String: Any] ?? [:]
                for key in wanted.keys where counts[key] == nil { counts[key] = 0 }
                result = counts
            default: throw MockHMC.Missing(what: "unsupported shared Attention operation \(op)")
            }
            if let expected = (step["expect"] as? [String: Any])?["result"] {
                try match(expected, result)
            }
        }
    }
    /// 1.53 Dismiss (hmobile#239), the pinned 1.55 case step by step.
    @Test func dismissCase() async throws {
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf:
            Repo.root.appendingPathComponent("contract/1.55/sdk-cases.json"))) as? [String: Any])
        let test = try #require((manifest["cases"] as? [[String: Any]])?.first { $0["id"] as? String == "person.attention.dismiss" })
        let steps = try #require(test["steps"] as? [[String: Any]])
        let mock = try await MockHMC.start(testControl: true)
        let client = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
        for step in steps {
            let args = step["args"] as? [String: Any] ?? [:]
            switch try #require(step["op"] as? String) {
            case "client": break
            case "login": _ = try await client.login(user: #require(args["user"] as? String), passphrase: #require(args["passphrase"] as? String))
            case "acknowledge":
                let expect = try #require(step["expect"] as? [String: Any])
                do {
                    let value = try await client.acknowledge(key: #require(args["key"] as? String), reason: args["reason"] as? String,
                                                             dismiss: args["dismiss"] as? Bool ?? false)
                    try #require(expect["error"] == nil, "expected an error, got \(value)")
                    let result = try #require(expect["result"] as? [String: Any])
                    let summary = try #require(result["summary"] as? [String: Any])
                    #expect(value.summary.level == (summary["level"] as? String).map { ["red": AttentionLevel.red, "yellow": .yellow, "green": .green][$0] ?? .other($0) })
                    for (key, got) in [("red", value.summary.red), ("yellow", value.summary.yellow), ("acked", value.summary.acked)] {
                        if let want = summary[key] as? Int { #expect(got == want, "\(key)") }
                    }
                    if let items = result["items"] as? [[String: Any]] {
                        #expect(value.items.map(\.key) == items.compactMap { $0["key"] as? String })
                    }
                } catch HMError.http(let status, _) {
                    #expect(expect["status"] as? Int == status)
                }
            default: Issue.record("unsupported step")
            }
        }
    }
    private func control(_ mock: MockHMC, _ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: mock.origin.appendingPathComponent("_mock/" + path))
        request.httpMethod = method; request.timeoutInterval = 10
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        try #require([200, 204].contains((response as? HTTPURLResponse)?.statusCode ?? 0))
        if data.isEmpty { return [:] }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func match(_ expected: Any, _ actual: Any) throws {
        if let object = expected as? [String: Any] {
            let got = try #require(actual as? [String: Any])
            for (key, value) in object {
                if key == "$type" { try #require(value as? String == "object"); continue }
                try #require(!key.hasPrefix("$"), "Unknown matcher")
                try match(value, #require(got[key]))
            }
        } else if let array = expected as? [Any] {
            let got = try #require(actual as? [Any]); try #require(array.count == got.count)
            for (a, b) in zip(array, got) { try match(a, b) }
        } else { #expect((expected as AnyObject).isEqual(actual)) }
    }
}
