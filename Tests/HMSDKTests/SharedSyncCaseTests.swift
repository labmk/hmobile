import Foundation
import CryptoKit
import Testing
@testable import HMSDK

@Suite(.serialized) struct SharedSyncCaseTests {
    static let required = ["sync.snapshot-paging", "sync.since", "sync.tombstone", "sync.stale-cursor", "sync.scope", "sync.idempotent-write", "sync.if-match", "sync.stage-put", "sync.stage-attach", "sync.stage-attached", "sync.stage-person"]
    @Test(arguments: required) func pinnedSyncCase(_ id: String) async throws {
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/sdk-cases.json"))) as? [String: Any])
        let files = try #require(manifest["files"] as? [String: [String: String]])
        let all = try #require(manifest["cases"] as? [[String: Any]])
        try #require(Set(all.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("sync.") }) == Set(Self.required))
        let test = try #require(all.first { $0["id"] as? String == id }), steps = try #require(test["steps"] as? [[String: Any]])
        let mock = try await MockHMC.start(testControl: true)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        var clients: [String: HMCClient] = [:], apps: [String: AppClient] = [:], docs: [String: AppContract] = [:], views: [String: ViewsDocument] = [:], saved: [String: Any] = [:]
        for (index, step) in steps.enumerated() {
            let op = try #require(step["op"] as? String), args = step["args"] as? [String: Any] ?? [:]
            let expected = step["expect"] as? [String: Any] ?? [:]
            var result: Any = NSNull()
            do {
                let c = clients[args["client"] as? String ?? ""], appName = args["app"] as? String ?? "", app = apps[appName], doc = docs[appName]
                switch op {
                case "client": clients[try #require(step["as"] as? String)] = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
                case "login": _ = try await #require(c).login(user: #require(args["user"] as? String), passphrase: #require(args["passphrase"] as? String))
                case "app":
                    let client = try #require(c), entry = try #require(try await client.apps().first { $0.app == args["app"] as? String })
                    let name = try #require(step["as"] as? String), app = client.app(entry)
                    apps[name] = app; docs[name] = try await app.contract()
                case "views":
                    let name = try #require(step["as"] as? String)
                    views[name] = try await #require(app).views(at: #require(doc?.views))
                case "stage", "stage_get", "stage_delete":
                    let app = try #require(app), declaration = try #require(doc?.sync), id = try #require(args["id"] as? String)
                    if op == "stage" {
                        let file = try #require(files[args["file"] as? String ?? ""])
                        let path = temporary.appendingPathComponent(UUID().uuidString)
                        try Data(try #require(file["text"]).utf8).write(to: path)
                        let answer = try await app.stageFile(declaration, id: id, file: path, filename: #require(file["name"]), mime: #require(file["type"]))
                        var stage = try #require(try object(answer.stage) as? [String: Any]); stage["attached"] = answer.stage.attached as Any? ?? NSNull()
                        result = ["status": answer.status, "stage": stage]
                    } else if op == "stage_get" {
                        let stage = try await app.stage(declaration, id: id)
                        var value = try #require(try object(stage) as? [String: Any]); value["attached"] = stage.attached as Any? ?? NSNull(); result = value
                    } else { try await app.deleteStage(declaration, id: id) }
                case "sync", "sync_all":
                    let app = try #require(app), doc = try #require(doc), declaration = try #require(doc.sync)
                    let since: String?
                    if let handle = args["since"] as? String, let value = saved[handle] as? [String: Any], let rev = value["as_of"] as? Int { since = String(rev) }
                    else if let value = args["since"] { since = String(describing: value) } else { since = nil }
                    if op == "sync" {
                        let after = (saved[args["after"] as? String ?? ""] as? [String: Any])?["next"] as? String
                        result = try object(try await app.syncPage(declaration, app: doc.app, since: since, after: after, limit: args["limit"] as? Int ?? 200))
                    } else {
                        let walk = try await app.syncAll(declaration, app: doc.app, since: since, limit: args["limit"] as? Int ?? 200)
                        result = ["as_of": walk.asOf, "scope": walk.scope, "changes": try walk.changes.map(object)]
                    }
                case "act", "write":
                    let app = try #require(app), doc = try #require(doc), v = try #require(views[args["views"] as? String ?? ""])
                    let kind = try #require(args["kind"] as? String), entity = try #require(v.entity(kind)), action = try #require(entity.actions.first { $0.id == args["action"] as? String })
                    let form = try JSONDecoder().decode([String: JSONValue].self, from: JSONSerialization.data(withJSONObject: args["form"] ?? [:]))
                    let itemID = args["id"] as? String
                    if op == "act" {
                        let item = if let itemID { try await app.perform(action, itemID, form) } else { try await app.create(action, form) }
                        result = try item.map(object) as Any? ?? NSNull()
                    } else {
                        let base: Int?
                        if let value = args["base_rev"] as? [String: Any] {
                            let handle = try #require(value["walk"] as? String)
                            let prior = try #require(saved[handle] as? [String: Any])
                            if let uri = value["uri"] as? String {
                                base = try #require((prior["changes"] as? [[String: Any]])?.first { $0["uri"] as? String == uri }?["rev"] as? Int)
                            } else { base = try #require(prior["rev"] as? Int) }
                        } else { base = args["base_rev"] as? Int }
                        let answer = try await app.syncWrite(action, app: doc.app, kind: kind, id: itemID, opID: #require(args["op_id"] as? String), baseRev: base, form: form)
                        var value: [String: Any] = ["status": answer.status]
                        if answer.accepted {
                            value["rev"] = answer.rev as Any? ?? NSNull(); value["uri"] = answer.uri as Any? ?? NSNull(); value["item"] = try answer.item.map(object) as Any? ?? NSNull()
                        } else if answer.status == 412 {
                            value["rev"] = answer.rev as Any? ?? NSNull(); value["current"] = try answer.current.map(object) as Any? ?? NSNull()
                        } else if let tombstone = answer.tombstone { value["tombstone"] = try object(tombstone) }
                        if let stage = answer.stage { value["stage"] = stage }
                        result = value
                    }
                case "detail", "list_all":
                    let app = try #require(app), kind = try #require(args["kind"] as? String)
                    let entity = try #require(views[args["views"] as? String ?? ""]?.entity(kind))
                    if op == "detail" { result = try object(try await app.item(entity, #require(args["id"] as? String))) }
                    else {
                        var items: [Item] = [], cursor: String?, seen: Set<String> = []
                        repeat {
                            let page = try await app.items(entity, after: cursor); items += page.items; cursor = page.next
                            if let cursor { try #require(seen.insert(cursor).inserted) }
                        } while cursor != nil
                        result = ["items": try items.map(object)]
                    }
                case "set_access":
                    try await #require(c).setAccess(#require(args["handle"] as? String), levels: args["levels"] as? [String: String] ?? [:])
                case "mock":
                    var request = URLRequest(url: mock.origin.appendingPathComponent("_mock/control")); request.httpMethod = "POST"; request.timeoutInterval = 10
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = try JSONSerialization.data(withJSONObject: args)
                    let (_, response) = try await URLSession.shared.data(for: request); try #require([200, 204].contains((response as? HTTPURLResponse)?.statusCode ?? 0))
                default: throw MockHMC.Missing(what: "Unknown sync case operation \(op)")
                }
                try #require(expected["error"] == nil, "Expected shared error at \(id)/\(index)")
            } catch let error as HMError {
                let wanted = try #require(expected["error"] as? String, "Unexpected SDK failure at \(id)/\(index): \(error)")
                switch error {
                case .http(let status, _): try #require(wanted == "http" && status == expected["status"] as? Int)
                case .forbidden: try #require(wanted == "forbidden")
                case .unauthenticated: try #require(wanted == "unauthenticated")
                case .contract: try #require(wanted == "contract")
                case .decoding: try #require(wanted == "decoding")
                case .transport: try #require(wanted == "transport")
                }
            }
            if let name = step["as"] as? String { saved[name] = result }
            if let value = expected["result"] { let matched = try matches(substitute(value, files: files), result); try #require(matched, "Shared result mismatch at \(id)/\(index)") }
        }
        print("shared-sync: \(id) passed")
    }
    private func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    private func substitute(_ value: Any, files: [String: [String: String]]) -> Any {
        if let string = value as? String, string.hasPrefix("$sha256:"), let text = files[String(string.dropFirst(8))]?["text"] {
            return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        if let values = value as? [String: Any] { return values.mapValues { substitute($0, files: files) } }
        if let values = value as? [Any] { return values.map { substitute($0, files: files) } }
        return value
    }
    private func matches(_ expected: Any, _ actual: Any) throws -> Bool {
        if let object = expected as? [String: Any] {
            if object.keys.contains(where: { $0.hasPrefix("$") }) {
                for (key, value) in object {
                    switch key {
                    case "$len": guard (actual as? [Any])?.count == value as? Int else { return false }
                    case "$type":
                        let good = switch value as? String { case "string": actual is String; case "object": actual is [String: Any]; case "array": actual is [Any]; default: false }
                        guard good else { return false }
                    case "$has":
                        guard let array = actual as? [Any], try array.contains(where: { try matches(value, $0) }) else { return false }
                    default: throw MockHMC.Missing(what: "Unknown sync matcher \(key)")
                    }
                }
                return true
            }
            guard let got = actual as? [String: Any] else { return false }
            for (key, value) in object { guard let actual = got[key], try matches(value, actual) else { return false } }
            return true
        }
        if let array = expected as? [Any] {
            guard let got = actual as? [Any], got.count == array.count else { return false }
            for (a, b) in zip(array, got) { if try !matches(a, b) { return false } }
            return true
        }
        return (expected as AnyObject).isEqual(actual)
    }
}
