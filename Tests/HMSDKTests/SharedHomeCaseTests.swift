import Foundation
import Testing
import HMSDK

@Suite(.serialized) struct SharedHomeCaseTests {
    static let required = ["person.home", "person.home.refused"]
    @Test(arguments: required) func pinnedHomeCase(_ id: String) async throws {
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/sdk-cases.json"))) as? [String: Any])
        let all = try #require(manifest["cases"] as? [[String: Any]])
        try #require(Set(all.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("person.home") }) == Set(Self.required))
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
                result = ["apps": try await #require(c).home().apps.map { ["app": $0.app, "default": $0.opensFirst as Any? ?? NSNull()] }]
            case "home":
                let home = try await #require(c).home()
                result = ["available": home.supportsPreferences, "order": home.preferences?.order ?? [], "default": home.preferences?.defaultApp as Any? ?? NSNull(), "apps": home.apps.map(\.app)]
            case "put_home":
                let change: HomeDefault = args.keys.contains("default") ? ((args["default"] as? String).map(HomeDefault.app) ?? .none) : .unchanged
                do {
                    let home = try await #require(c).putHome(order: args["order"] as? [String], defaultApp: change)
                    result = ["order": home.order, "default": home.defaultApp as Any? ?? NSNull()]
                    #expect((step["expect"] as? [String: Any])?["error"] == nil)
                } catch let error as HMError {
                    let expectation = try #require(step["expect"] as? [String: Any])
                    guard case .http(let status, _) = error else { throw error }
                    #expect(expectation["error"] as? String == "http")
                    #expect(expectation["status"] as? Int == status)
                }
            default: throw MockHMC.Missing(what: "Unsupported Home case operation \(op)")
            }
            if let expected { try match(expected, result) }
        }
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
        } else { #expect((expected as AnyObject).isEqual(actual)) }
    }
}

@Suite struct HomeOrderTests {
    @Test func opaqueSlotsAndUnlistedAppsSurviveMoves() {
        let prefs = HomePreferences(order: ["a", "link:9", "b", "opaque", "c"], defaultApp: "a")
        #expect(prefs.moving("c", to: "a", apps: ["a", "b", "c"]) == ["c", "link:9", "a", "opaque", "b"])
        #expect(prefs.moving("a", to: "c", apps: ["a", "b", "c"]) == ["b", "link:9", "c", "opaque", "a"])
        #expect(prefs.moving("new", to: "a", apps: ["a", "b", "c", "new"]) == ["new", "link:9", "a", "opaque", "b", "c"])
        #expect(prefs.moving("unknown", to: "a", apps: ["a", "b", "c"]) == prefs.order)
    }
    @Test func duplicateInputCannotCrashReordering() {
        let invalid = HomePreferences(order: ["a", "a", "b"], defaultApp: nil)
        #expect(invalid.moving("a", to: "b", apps: ["a", "b"]) == invalid.order)
    }
    @Test func linksDecodeWithStableIDsAndLegacyRowsRemainReadable() throws {
        let home = try JSONDecoder().decode(Home.self, from: Data(#"{"apps":[],"links":[{"id":9,"name":"Site","url":"https://example.invalid"},{"id":"other","name":"Other","url":"https://example.invalid/other"},{"name":"Legacy","url":"https://example.invalid/legacy"}]}"#.utf8))
        #expect(home.links.map(\.id) == ["9", "other", nil])
    }
    @Test func olderHomeDoesNotOfferPreferences() throws {
        let home = try JSONDecoder().decode(Home.self, from: Data(#"{"contract":"1.51","apps":[]}"#.utf8))
        #expect(!home.supportsPreferences)
    }
}
