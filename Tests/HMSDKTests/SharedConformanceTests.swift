import os
import CryptoKit
import Foundation
@testable import HMSDK
import Testing

private struct SharedCase: Decodable, Sendable, CustomTestStringConvertible {
    struct Step: Decodable, Sendable {
        let op: String
        let args: [String: JSONValue]?
        let expect: [String: JSONValue]?
        let handle: String?
        let steps: [Step]?
        enum CodingKeys: String, CodingKey { case op, args, expect, steps, handle = "as" }
    }
    let id: String
    let mock: [String]?
    let steps: [Step]
    var testDescription: String { id }

    /// People, tokens, settings, audit and the registry are HMC's web pages; the app calls none of it
    /// (docs/architecture.md), so the shared cases of a client that administers are not its own.
    var isAdministration: Bool { !id.hasPrefix("sync.") && (id == "person.access" || steps.contains(where: Self.administers)) }
    private static let webOnly: Set = ["people", "person", "create_person", "update_person", "set_passphrase",
        "reset_passphrase", "settings_schema", "put_settings", "create_token", "set_token_scopes", "revoke_token",
        "ops_apps", "audit_events", "audit_all", "system"]
    private static func administers(_ step: Step) -> Bool {
        webOnly.contains(step.op) || ["restart", "rollback"].contains(step.args?["action"]?.string ?? "")
            || (step.steps ?? []).contains(where: administers)
    }
}

private struct SharedManifest: Decodable, Sendable {
    let format: String
    let contract: String
    let files: [String: [String: String]]
    let fixtures: [String: JSONValue]
    let cases: [SharedCase]
    static let pinned = try! JSONDecoder().decode(Self.self, from: Data(contentsOf:
        Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/sdk-cases.json")))
}

@Suite(.serialized) struct SharedConformanceTests {
    @Test(arguments: SharedManifest.pinned.cases.filter { !$0.isAdministration })
    private func run(_ test: SharedCase) async throws {
        try #require(SharedManifest.pinned.format == "hm-sdk-cases/1")
        let ids = SharedManifest.pinned.cases.map(\.id)
        try #require(ids.count == Set(ids).count)
        do {
            if test.id.hasPrefix("sync.") {
                try await SharedSyncCaseTests().pinnedSyncCase(test.id)
                print("shared-conformance: \(test.id) passed")
                return
            }
            let result = try await SharedCaseRunner(test).run()
            try #require(result)
            print("shared-conformance: \(test.id) passed")
        } catch {
            print("shared-conformance: \(test.id) failed")
            throw error
        }
    }
}

/// Every case gets its own mock. Raw HTTP is reserved for the mock control plane.
private actor SharedCaseRunner {
    struct Failure: Error, CustomStringConvertible { let description: String }
    struct Snapshot: Sendable { let token: String? }
    struct ViewHandle: Sendable { let document: ViewsDocument; let language: String }
    let test: SharedCase
    let mock: MockHMC
    let directory: URL
    var handles: [String: any Sendable] = [:]
    let manifest = SharedManifest.pinned
    private let namedTimes = OSAllocatedUnfairLock(initialState: [String: String]())

    init(_ test: SharedCase) async throws {
        self.test = test
        mock = try await MockHMC.start(testControl: true, fresh: test.mock?.contains("--fresh") == true)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func run() async throws -> Bool {
        defer { try? FileManager.default.removeItem(at: directory) }
        for (index, step) in test.steps.enumerated() { try await run(step, at: "\(index)") }
        return true
    }

    func run(_ step: SharedCase.Step, at path: String) async throws {
        if step.op == "concurrent" {
            guard let children = step.steps else { throw Failure(description: "Missing concurrent steps") }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (index, child) in children.enumerated() {
                    group.addTask { try await self.run(child, at: "\(path).\(index)") }
                }
                try await group.waitForAll()
            }
            return
        }
        let expected = try (step.expect ?? [:]).mapValues(substitute)
        let args = try (step.args ?? [:]).mapValues(substitute)
        let result: any Sendable
        do {
            result = try await operation(step.op, args, expected["result"])
        } catch let failure as HMError {
            let actual: (String, Int?) = switch failure {
            case .unauthenticated: ("unauthenticated", 401)
            case .forbidden: ("forbidden", 403)
            case .http(let status, _): ("http", status)
            case .contract: ("contract", nil)
            case .decoding: ("decoding", nil)
            case .transport: ("transport", nil)
            }
            guard actual.0 == expected["error"]?.string,
                  expected["status"] == nil || actual.1 == expected["status"]?.int else {
                throw Failure(description: "Step \(path) \(step.op) returned \(actual.0) \(actual.1.map(String.init) ?? "")")
            }
            return
        } catch {
            // Values may be credential handles; never print raw responses or thrown payloads.
            throw Failure(description: "Step \(path) \(step.op): \((error as? Failure)?.description ?? "adapter failure")")
        }
        guard expected["error"] == nil else { throw Failure(description: "Step \(path) \(step.op) unexpectedly succeeded") }
        if let want = expected["result"], !matches(want, normalized(result)) {
            throw Failure(description: "Step \(path) \(step.op) disagreed with the result contract")
        }
        if let handle = step.handle { handles[handle] = result }
    }

    func substitute(_ value: JSONValue) throws -> JSONValue {
        switch value {
        case .array(let list): return .array(try list.map(substitute))
        case .object(let object): return .object(try object.mapValues(substitute))
        case .string("$now"): return .string(Date().formatted(.iso8601))
        case .string(let s) where s.hasPrefix("$now:"):
            return .string(namedTimes.withLock { times in
                if let timestamp = times[s] { return timestamp }
                let timestamp = Date().formatted(.iso8601)
                times[s] = timestamp
                return timestamp
            })
        case .string("$pinned"): return .string(manifest.contract)
        case .string("$next_minor"): return .string("\(HMContract.pinned.major).\(HMContract.pinned.minor + 1)")
        case .string(let s) where s.hasPrefix("$sha256:"):
            return .string(Self.sha(try bytes(String(s.dropFirst(8)))))
        default: return value
        }
    }

    func matches(_ expected: JSONValue, _ actual: JSONValue) -> Bool {
        switch expected {
        case .object(let object):
            if !object.isEmpty && object.keys.allSatisfy({ $0.hasPrefix("$") }) {
                return object.allSatisfy { key, want in
                    switch key {
                    case "$len": return (actual.elements?.count ?? actual.string?.unicodeScalars.count) == want.int
                    case "$type": return actual.kind == want.string
                    case "$min": return actual.numeric.map { $0 >= (want.numeric ?? .infinity) } ?? false
                    case "$max": return actual.numeric.map { $0 <= (want.numeric ?? -.infinity) } ?? false
                    case "$has": return actual.elements?.contains { matches(want, $0) } == true
                    default: return false
                    }
                }
            }
            guard let got = actual.fields else { return false }
            return object.allSatisfy { key, value in got[key].map { matches(value, $0) } ?? false }
        case .array(let list):
            guard let got = actual.elements, got.count == list.count else { return false }
            return zip(list, got).allSatisfy(matches)
        default: return expected == actual
        }
    }

    func get<T: Sendable>(_ name: String?, _: T.Type = T.self) throws -> T {
        guard let name, let typed = handles[name] as? T else { throw Failure(description: "missing operation handle") }
        return typed
    }
    func token(_ name: String?) throws -> String? {
        if let snapshot: Snapshot = try? get(name) { return snapshot.token }
        return try get(name, MemoryCredentialStore.self).refreshToken()
    }
    func bytes(_ file: String) throws -> Data {
        guard let text = manifest.files[file]?["text"] else { throw Failure(description: "missing file fixture") }
        return Data(text.utf8)
    }
    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func control(_ method: String, _ path: String, _ body: [String: JSONValue]? = nil) async throws -> JSONValue {
        var req = URLRequest(url: mock.origin.appendingPathComponent("_mock/" + path))
        req.httpMethod = method
        req.timeoutInterval = 10
        if let body {
            req.httpBody = try JSONEncoder().encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw Failure(description: "mock control failed")
        }
        return data.isEmpty ? .null : try Self.decode(data)
    }
    static func decode(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }
    static func encode(_ value: some Encodable) throws -> JSONValue { try decode(JSONEncoder().encode(value)) }
    func normalized(_ value: any Sendable) -> JSONValue {
        if let value = value as? JSONValue { return value }
        if let page = value as? PhotoVersions {
            let versions: [JSONValue] = page.versions.map {
                .object(["id": .number(Double($0.id)), "uri": .string($0.uri), "sha256": .string($0.sha256),
                         "corrected": .bool($0.corrected != nil), "at": .string($0.at)])
            }
            return .object(["versions": .array(versions), "next": j(page.next)])
        }
        if let view = value as? ViewHandle { return viewResult(view) }
        if let upload = value as? PartUpload { return (try? Self.encode(upload)) ?? .null }
        return .null
    }

    func operation(_ op: String, _ a: [String: JSONValue], _ expected: JSONValue?) async throws -> any Sendable {
        func word(_ key: String) throws -> String {
            guard let value = a[key]?.string else { throw Failure(description: "missing argument \(key)") }
            return value
        }
        func c() throws -> HMCClient { try get(a["client"]?.string) }
        func app() throws -> AppClient { try get(a["app"]?.string) }
        func signIn(_ value: SignIn) -> JSONValue {
            .object(["user": .string(value.user), "expires_in": .number(Double(value.expiresIn))])
        }
        switch op {
        case "store":
            let from = a["from"]?.string
            return try MemoryCredentialStore(from == "garbage" ? "never-issued" : (from == nil ? nil : token(from)))
        case "client":
            let store: MemoryCredentialStore = if let name = a["store"]?.string { try get(name) } else { MemoryCredentialStore() }
            let lock = a["lock"]?.string.map { FileLock(directory.appendingPathComponent($0)) }
            return HMCClient(origin: mock.origin, store: store, refreshLock: lock)
        case "login":
            let pass = try word("passphrase")
            return try await signIn(c().login(user: word("user"), passphrase: pass))
        case "refresh": return try await signIn(c().refresh())
        case "logout": try await c().logout(); return JSONValue.null
        case "healthy": return try await JSONValue.bool(c().healthy())
        case "keys":
            return try await JSONValue.object(["keys": .array(c().keys().keys.map {
                .object(["kid": j($0.kid), "kty": .string($0.kty), "crv": j($0.crv), "alg": j($0.alg)])
            })])
        case "me": return try await JSONValue.object(["sub": .string(c().me().sub)])
        case "apps":
            let home = try await c().home()
            var result = try Self.encode(home).fields ?? [:]
            result["apps"] = .array(try home.apps.map { row in
                var fields = try Self.encode(row).fields ?? [:]
                fields["badge"] = .bool(row.badge == true)
                fields["default"] = .bool(row.opensFirst == true)
                if fields["scan"] == nil { fields["scan"] = .null }
                return .object(fields)
            })
            if let upload = home.upload {
                var fields = try Self.encode(upload).fields ?? [:]
                fields["parts"] = .bool(upload.parts == true)
                fields["parts_above"] = .number(Double(upload.partsAbove ?? upload.maxBytes))
                result["upload"] = .object(fields)
            }
            return JSONValue.object(result)
        case "board":
            guard let board = try await c().syncBoard()?.fields else { return JSONValue.object(["available": false]) }
            return JSONValue.object(board.merging(["available": true]) { _, value in value })
        case "save_board":
            let changes = a.filter { ["preset", "sync", "rows", "cleanup"].contains($0.key) }
            switch try await c().saveSyncBoard(revision: try #require(a["revision"]?.int), changes: changes) {
            case .saved(let board): return JSONValue.object(["saved": true, "board": board])
            case .conflict(let current): return JSONValue.object(["saved": false, "board": current])
            }
        case "report_run":
            return try await c().reportPhotoSync(device: word("device"), name: word("name"), lastRun: a["last_run"])
        case "write":
            let app = try app()
            let kind = try word("kind")
            let actionID = try word("action")
            let entity = try entity(a)
            let action = try #require(entity.actions.first { $0.id == actionID })
            let document = try await app.contract()
            let result = try await app.syncWrite(action, app: document.app, kind: kind, id: a["id"]?.string,
                                                  opID: word("op_id"), baseRev: a["base_rev"]?.int, form: a["form"]?.fields ?? [:])
            return JSONValue.object(["status": .number(Double(result.status))])
        case "photo_findings", "photo_preview", "photo_decide", "photo_versions", "photo_version_file":
            return try await correctionOperation(op, a, app())
        case "photo_proof", "photo_bin", "photo_binned", "photo_restore", "photo_deletes", "photo_albums":
            return try await photoOperation(op, a, app())
        case "signed_in": return try await JSONValue.bool(c().isSignedIn)
        case "access_grant":
            return try await JSONValue.object(["expires_in": .number(floor(c().accessGrant().expires.timeIntervalSinceNow))])
        case "store_state": return try JSONValue.string(get(a["store"]?.string, MemoryCredentialStore.self).refreshToken() == nil ? "absent" : "present")
        case "snapshot": return try Snapshot(token: get(a["store"]?.string, MemoryCredentialStore.self).refreshToken())
        case "compare": return try JSONValue.string(token(a["a"]?.string) == token(a["b"]?.string) ? "same" : "differs")
        case "app":
            if a["client"] != nil {
                let id = try word("app")
                let client = try c()
                guard let entry = try await client.apps().first(where: { $0.app == id }) else { throw HMError.http(404, "") }
                return client.app(entry)
            }
            guard let base = try URL(string: word("base"), relativeTo: mock.origin)?.absoluteURL else {
                throw Failure(description: "invalid standalone base")
            }
            switch a["auth"]?.string {
            case nil, "none": return AppClient(base: base, auth: nil)
            case "garbage": return AppClient(base: base, auth: StaticToken("not.a.token"))
            case let name?: return try AppClient(base: base, auth: StaticToken(get(name, String.self)))
            }
        case "app_contract": return try await contract(app().contract())
        case "app_get": return try await Self.decode(app().get(word("path")))
        case "parse_version":
            guard let version = try ContractVersion(word("text")) else { throw HMError.contract([]) }
            return JSONValue.object(["major": .number(Double(version.major)), "minor": .number(Double(version.minor))])
        case "parse_contract":
            let data: Data
            if let raw = a["raw"]?.string { data = Data(raw.utf8) }
            else {
                guard var fixture = try manifest.fixtures[word("document")]?.fields else { throw Failure(description: "missing contract fixture") }
                fixture.merge(a["set"]?.fields ?? [:]) { _, new in new }
                for key in a["unset"]?.strings ?? [] { fixture.removeValue(forKey: key) }
                data = try JSONEncoder().encode(fixture)
            }
            return try contract(AppContract.parse(data, fetchedFrom: a["fetched_from"]?.string.flatMap { URL(string: $0) }))
        case "mint":
            guard let token = try await control("POST", "mint", a).fields?["token"]?.string else { throw Failure(description: "missing minted fixture token") }
            return token
        case "mock": _ = try await control("POST", "control", a); return JSONValue.null
        case "mark": _ = try await control("DELETE", "requests"); return JSONValue.null
        case "requests":
            var counts = try await control("GET", "requests").fields?["counts"]?.fields ?? [:]
            for key in expected?.fields?.keys.map({ $0 }) ?? [] where counts[key] == nil { counts[key] = 0 }
            return JSONValue.object(counts)
        case "ingest":
            let key = try word("file"), url = directory.appendingPathComponent(UUID().uuidString)
            let (name, mime) = try fileMetadata(key)
            try bytes(key).write(to: url)
            if let targets = a["targets"] {
                return try await receiptRows(c().ingest(file: url, filename: name, mime: mime,
                    targets: ingestTargets(targets), metadata: ingestMetadata(a)))
            }
            return try await spool(c().ingest(file: url, filename: name, mime: mime))
        case "send":
            return try await receiptRows(c().send(spool: heldObject(a, "spool")["spool"]?.string ?? "",
                targets: ingestTargets(a["targets"] ?? .null)))
        case "discard":
            try await c().discard(spool: heldObject(a, "spool")["spool"]?.string ?? "")
            return JSONValue.null
        case "undo":
            return try await JSONValue.object(["result": .string(c().undo(receipt: firstReceipt(a)["id"]?.int ?? 0))])
        case "recover":
            let original = try firstReceipt(a)["id"]?.int ?? 0
            let copy = try firstReceipt(["receipt": a["by"] ?? .null])["id"]?.int ?? 0
            switch try await c().recoverReceipt(original, by: copy) {
            case .linked(let original, let copy, let state):
                return JSONValue.object(["original": n(original), "by": n(copy), "state": .string(state)])
            case .refused(let reason):
                return JSONValue.object(["refused": .string(reason)])
            }
        case "receipts":
            let before = try a["before"].map { _ in try heldObject(a, "before")["next"]?.int } ?? nil
            let page = try await c().receiptPage(app: a["app"]?.string, via: a["via"]?.string,
                before: before, limit: a["limit"]?.int, result: a["result"]?.string, query: a["q"]?.string)
            return receiptRows(page.receipts, next: page.next.map { .number(Double($0)) } ?? .null)
        case "sources":
            let after = try a["after"].map { _ in try heldObject(a, "after")["next"]?.string } ?? nil
            let page = try await c().sourcePage(prefix: a["prefix"]?.string, since: a["since"]?.string, after: after, limit: a["limit"]?.int)
            return JSONValue.object(["sources": sourceRows(page.sources), "next": j(page.next)])
        case "sources_all":
            let rows = try await c().uploadIndex(prefix: a["prefix"]?.string, since: a["since"]?.string, limit: a["limit"]?.int)
            return JSONValue.object(["sources": sourceRows(rows ?? [])])
        case "claim":
            var items = try (a["files"]?.elements ?? []).map { entry -> (sha256: String, source: String) in
                guard let key = entry.fields?["file"]?.string, let source = entry.fields?["source"]?.string else {
                    throw Failure(description: "invalid claim fixture")
                }
                return (Self.sha(try bytes(key)), source)
            }
            items += (0..<(a["unknown"]?.int ?? 0)).map { (Self.sha(Data("unknown-\($0)".utf8)), "test-unknown:\($0)") }
            let result = try await c().claimResult(items)
            return JSONValue.object(["claimed": .array(result.claimed.map(JSONValue.string)), "unknown": .array(result.unknown.map(JSONValue.string))])
        case "search":
            let result = try await c().search(word("q"))
            return JSONValue.object(["q": .string(result.q), "apps": .array(result.apps.map { app in
                .object(["app": .string(app.app), "label": .string(app.label), "status": .string(app.status), "partial": .bool(app.partial),
                         "rows": .array(app.rows.map { .object(["from": .object(["app": .string($0.from.app), "uri": .string($0.from.uri), "label": .string($0.from.label)])]) })])
            })])
        case "resolve":
            let uri = try a["uri"]?.string ?? firstReceipt(a)["uri"]?.string ?? ""
            return try await resolved(c().resolve(uri: uri))
        case "upload_start":
            let file = try word("file")
            let (name, mime) = try fileMetadata(file)
            return try await c().startUpload(bytes: a["bytes"]?.int ?? bytes(file).count,
                sha256: Self.sha(bytes(a["sha256_of"]?.string ?? file)), name: name, type: mime)
        case "upload_parts":
            let plan: PartUpload = try get(a["upload"]?.string)
            let data = try bytes(word("file"))
            let client = try c()
            for index in a["only"]?.elements?.compactMap(\.int) ?? Array(0..<plan.count(data.count)) {
                var part = data.subdata(in: plan.range(index, of: data.count))
                if a["short"]?.bool == true && !part.isEmpty { part.removeLast() }
                try await client.putPart(plan.upload, index, part)
            }
            return JSONValue.null
        case "upload_status":
            return try await Self.encode(c().uploadStatus(get(a["upload"]?.string, PartUpload.self).upload))
        case "upload_complete":
            let plan: PartUpload = try get(a["upload"]?.string)
            let fields = try PartFields(targets: a["targets"].map(ingestTargets), source: a["source"]?.string,
                taken: a["taken"]?.string, place: a["place"]?.string,
                overwrite: a["overwrite_manual"] != nil ? .manual : a["overwrite"] != nil ? .machine : .none)
            return try await Self.decode(c().completeUpload(plan.upload, fields: fields))
        case "upload_cancel":
            try await c().cancelUpload(get(a["upload"]?.string, PartUpload.self).upload)
            return JSONValue.null
        case "views":
            let app = try app()
            let contract = try await app.contract()
            guard let path = contract.views else { throw HMError.contract(["Missing views route"]) }
            return try await ViewHandle(document: app.views(at: path), language: a["lang"]?.string ?? "en")
        case "parse_views":
            guard let document = try manifest.fixtures[word("document")] else { throw Failure(description: "missing views fixture") }
            return try ViewHandle(document: ViewsDocument.parse(JSONEncoder().encode(document)), language: a["lang"]?.string ?? "en")
        case "layout":
            let e = try entity(a)
            let modules = Set(a["modules"]?.strings ?? [])
            return JSONValue.string(e.layout(modules: modules).map(layout) ?? "web")
        case "list", "list_all":
            let entity = try entity(a), app = try app()
            let after = try a["after"].map { _ in try heldObject(a, "after")["next"]?.string } ?? nil
            let filters = a["filter"]?.fields?.compactMapValues(\.queryString) ?? [:], limit = a["limit"]?.int ?? 50
            let query = a["q"]?.string, until = a["until"]?.string
            let order = ListDateOrder(rawValue: a["order"]?.string ?? "") ?? .newest
            if a["order"]?.string == "random" {
                return try await JSONValue.object(["items": .array(app.random(entity, filters: filters, limit: limit).map(Self.encode)), "next": .null])
            }
            if a["match"]?.string == "picture" {
                return try await JSONValue.object(["items": .array(app.picture(entity, q: query ?? "", limit: limit).map(Self.encode)), "next": .null])
            }
            if op == "list_all" {
                return try await JSONValue.object(["items": .array(app.allItems(entity, q: query, until: until, filters: filters, limit: limit, order: order).map(Self.encode))])
            }
            let page = try await app.items(entity, after: after, q: query, until: until, filters: filters, limit: limit, order: order)
            return try JSONValue.object(["items": .array(page.items.map(Self.encode)), "next": j(page.next)])
        case "detail": return try await Self.encode(app().item(entity(a), word("id")))
        case "histogram":
            return try await JSONValue.object(["buckets": .array(app().histogram(entity(a), q: a["q"]?.string).map {
                .object(["key": .string($0.key), "count": n($0.count)])
            })])
        case "choices", "create_choice", "choice_seen":
            guard let filter = try entity(a).list.filters?.first(where: { $0.key == a["filter"]?.string }) else {
                throw Failure(description: "missing declared choice filter")
            }
            if op == "choices" {
                let page = try await app().choicePage(filter)
                var values: [String: JSONValue] = ["items": .array(page.items.map(choice))]
                if let unread = page.unread { values["unread"] = n(unread) }
                return JSONValue.object(values)
            }
            if op == "choice_seen" {
                try await app().markChoiceSeen(filter, id: a["id"]?.string)
                return JSONValue.null
            }
            return try await choice(app().createChoice(filter, a["form"]?.fields ?? [:]))
        case "act":
            let action = try viewAction(a), app = try app(), values = a["form"]?.fields ?? [:]
            let result: Item?
            if let id = a["id"]?.string { result = try await app.perform(action, id, values) }
            else if action.many {
                let items = try await app.performMany(action, a["ids"]?.strings ?? [], values)
                return try JSONValue.object(["items": .array(items.map(Self.encode))])
            }
            else { result = try await app.create(action, values) }
            return try result.map(Self.encode) ?? .null
        case "offered":
            let e = try entity(a)
            let item = try await app().item(e, word("id"))
            return JSONValue.array(e.itemActions(for: item).map { .string($0.id) })
        case "prefill":
            let item = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(heldObject(a, "item")))
            return try JSONValue.object(viewAction(a).prefill(item).values.compactMapValues(\.value))
        case "ask":
            let view: ViewHandle = try get(a["views"]?.string)
            guard let ask = view.document.ask else { throw HMError.contract(["Missing ask"]) }
            let result = try await app().ask(ask, word("q"), lang: a["lang"]?.string ?? view.language)
            return JSONValue.object(["answer": .string(result.answer), "refs": .array(result.refs.map(JSONValue.string))])
        case "open_ref":
            let raw = try word("uri"), view: ViewHandle = try get(a["views"]?.string)
            let app = try app()
            let appID = try await app.contract().app
            if let uri = ItemURI(raw), uri.app == appID, let entity = view.document.entity(uri.kind) {
                let item = try await app.item(entity, uri.id)
                return try JSONValue.object(["via": "detail", "kind": .string(uri.kind), "item": Self.encode(item)])
            }
            guard let hmc = app.auth as? HMCClient else { throw Failure(description: "no mounted client for resolve") }
            var value = try await resolved(hmc.resolve(uri: raw)).fields ?? [:]
            value["via"] = "resolve"
            return JSONValue.object(value)
        case "account": return try await account(c().account())
        case "set_email": return try await account(c().setEmail(word("email")))
        case "change_passphrase": return try await signIn(c().changePassphrase(current: word("current"), new: word("new")))
        case "attention": return try await attention(c().attention())
        case "acknowledge":
            return try await attention(c().acknowledge(key: word("key"), reason: a["reason"]?.string, dismiss: a["dismiss"]?.bool ?? false))
        case "attention_update":
            let client = try c(), key = try word("key")
            guard let update = try await client.attention().items.first(where: { $0.key == key })?.update else {
                throw HMError.http(404, "")
            }
            let started: JSONValue
            switch update.action {
            case .update: started = try await .object(["op": wireID(client.update(update.app, tag: update.tag))])
            case .refresh: started = try await .object(["op": wireID(client.refreshApp(update.app, tag: update.tag))])
            case .hmc: started = try await .object(["tag": .string(client.updateHMC(tag: update.tag).tag)])
            case .other: started = .null
            }
            return JSONValue.object(["action": j(update.declaredAction), "started": started])
        case "settings_config": return try await configuration(c().settingsConfig())
        case "set_access":
            try await c().setAccess(word("handle"), levels: a["levels"]?.fields?.compactMapValues(\.string) ?? [:])
            return JSONValue.null
        case "home":
            let home = try await c().home()
            guard home.supportsPreferences, let value = home.preferences else { return JSONValue.object(["available": false]) }
            var fields = preferences(value)
            fields["available"] = true
            fields["apps"] = .array(home.apps.map { .string($0.app) })
            return JSONValue.object(fields)
        case "put_home":
            let initial: HomeDefault = a["default"].map { $0.string.map(HomeDefault.app) ?? .none } ?? .unchanged
            let changed = try await c().putHome(order: a["order"]?.strings, defaultApp: initial)
            return JSONValue.object(preferences(changed))
        case "badges":
            guard let badge = try await c().badges() else { return JSONValue.object(["available": false]) }
            return JSONValue.object(["available": true, "as_of": .string(badge.asOf), "complete": .bool(badge.complete),
                "total": n(badge.total), "hmc": .object(["attention": n(badge.hmc.attention)]), "apps": .array(badge.apps.map {
                    .object(["app": .string($0.app), "state": .string($0.state.rawValue), "count": n($0.count),
                             "attention": n($0.attention), "incoming": n($0.incoming), "as_of": j($0.asOf)])
                })])
        case "push":
            guard let state = try await c().push() else { return JSONValue.object(["available": false]) }
            return JSONValue.object(["available": true, "platforms": .array(state.platforms.map(JSONValue.string)),
                                     "installations": .array(state.installations.map(installation))])
        case "push_register":
            guard let environment = try PushEnvironment(rawValue: word("environment")) else { throw Failure(description: "unknown push environment") }
            return try await installation(c().registerPush(id: word("id"), token: word("device_token"),
                                                           environment: environment, name: word("name")))
        case "push_remove": try await c().removePush(id: word("id")); return JSONValue.null
        case "update_hmc":
            let result = try await c().updateHMC(tag: word("tag"))
            return JSONValue.object(["tag": .string(result.tag), "from": .string(result.from)])
        case "ops_run":
            let client = try c(), app = try word("app_id")
            let operation: String
            switch try word("action") {
            case "update": operation = try await client.update(app, tag: word("tag"))
            case "refresh": operation = try await client.refreshApp(app, tag: word("tag"))
            default: throw Failure(description: "unknown app operation fixture")
            }
            return JSONValue.object(["op": wireID(operation)])
        case "ops_wait":
            let client = try c(), app = try word("app_id")
            guard let id = try heldObject(a, "op")["op"]?.int else { throw Failure(description: "missing operation id") }
            for try await operation in client.follow(app, String(id), every: .milliseconds(50)) where operation.isFinished {
                let state: String = switch operation.state {
                case .rolledBack: "rolled_back"; case .other(let word): word; default: String(describing: operation.state)
                }
                return JSONValue.object(["op": wireID(operation.op), "app": .string(operation.app), "kind": .string(operation.kind),
                    "state": .string(state), "from_image": j(operation.fromImage), "to_image": j(operation.toImage)])
            }
            throw Failure(description: "operation finished without a terminal state")
        default: throw Failure(description: "unsupported Swift operation")
        }
    }

    func installation(_ value: PushInstallation) -> JSONValue {
        .object(["id": .string(value.id), "platform": .string(value.platform), "environment": .string(value.environment),
                 "name": .string(value.name), "kinds": .array(value.kinds.map(JSONValue.string)), "updated": .string(value.updated)])
    }
    func preferences(_ value: HomePreferences) -> [String: JSONValue] {
        ["order": .array(value.order.map(JSONValue.string)), "default": j(value.defaultApp)]
    }
    func account(_ value: Account) -> JSONValue {
        .object(["handle": .string(value.handle), "display": .string(value.display), "email": .string(value.email),
                 "is_admin": .bool(value.isAdmin), "language": j(value.language)])
    }
    func wireID(_ value: String) -> JSONValue { Int(value).map { .number(Double($0)) } ?? .string(value) }
    func configuration(_ value: SettingsConfig) -> JSONValue {
        .object(["values": .object(value.values.mapValues {
            if let set = $0.set { return .object(["set": .bool(set), "source": j($0.source)]) }
            return .object(["value": $0.value ?? .null, "source": j($0.source)])
        })])
    }
    func summary(_ value: AttentionSummary) -> JSONValue {
        let level: String = switch value.level { case .other(let word): word; default: String(describing: value.level) }
        return .object(["level": .string(level), "red": n(value.red), "yellow": n(value.yellow), "acked": n(value.acked)])
    }
    func attention(_ value: Attention) -> JSONValue {
        .object(["summary": summary(value.summary), "items": .array(value.items.map { item in
            let severity: String = switch item.severity { case .other(let word): word; default: String(describing: item.severity) }
            let update: JSONValue = item.update.map {
                var fields: [String: JSONValue] = ["app": .string($0.app), "tag": .string($0.tag), "busy": .bool($0.busy), "running": j($0.running)]
                fields["action"] = $0.declaredAction.map(JSONValue.string)
                return .object(fields)
            } ?? .null
            return .object(["key": .string(item.key), "severity": .string(severity), "update": update,
                            "subject": j(item.subject), "status": j(item.status), "reason": j(item.reason),
                            "facts": item.facts.map { .array($0.map { .object(["label": .string($0.label), "value": .string($0.value)]) }) } ?? .null,
                            "ack": item.ack.map { .object(["by": .string($0.by), "reason": j($0.reason)]) } ?? .null])
        })])
    }

    func spool(_ result: Spooled) throws -> JSONValue {
        var fields = try Self.encode(result).fields ?? [:]
        func targets(_ entries: [IngestTarget]) -> JSONValue {
            .array(entries.map { .object(["app": .string($0.app), "hint": j($0.hint), "into": j($0.into)]) })
        }
        fields["preselected"] = targets(result.preselected)
        fields["automatic"] = result.automatic.map(targets)
        fields["targets"] = .array(result.targets.map {
            .object(["app": .string($0.app), "label": .string($0.label), "hints": .array($0.hints.map(JSONValue.string)),
                     "into": $0.into.map { .array($0.map(JSONValue.string)) } ?? .null, "into_only": $0.intoOnly.map(JSONValue.bool) ?? .null])
        })
        return .object(fields)
    }

    func entity(_ args: [String: JSONValue]) throws -> ViewEntity {
        let view: ViewHandle = try get(args["views"]?.string)
        guard let kind = args["kind"]?.string, let entity = view.document.entity(kind) else { throw Failure(description: "missing entity declaration") }
        return entity
    }
    func viewAction(_ args: [String: JSONValue]) throws -> ViewAction {
        guard let action = try entity(args).actions.first(where: { $0.id == args["action"]?.string }) else {
            throw Failure(description: "missing action declaration")
        }
        return action
    }
    func choice(_ choice: Choice) -> JSONValue {
        var values: [String: JSONValue] = ["id": .string(choice.id), "title": .string(choice.title)]
        if let unread = choice.unread { values["unread"] = n(unread) }
        return .object(values)
    }
    func layout(_ layout: ViewLayout) -> String {
        switch layout {
        case .list: "list"; case .gallery: "gallery"; case .timeline: "timeline"; case .map: "map"
        case .custom(let module): "custom:" + module
        }
    }
    func viewResult(_ view: ViewHandle) -> JSONValue {
        let language = view.language
        let document = view.document
        let theme: JSONValue = document.theme.map {
            .object(["scheme": j($0.scheme?.rawValue), "accent": j($0.accent.map { String(format: "#%06x", $0) })])
        } ?? .null
        let entities: [JSONValue] = document.entities.map { e in
            let fields: [JSONValue] = e.fields.map { field in
                .object(["key": .string(field.key), "type": .string(String(describing: field.type)),
                         "label": .string(field.label?.text(in: language) ?? field.key)])
            }
            let actions: [JSONValue] = e.actions.map {
                .object(["id": .string($0.id), "label": .string($0.label.text(in: language)), "method": .string($0.method),
                         "when": (try? $0.when.map(Self.encode)) ?? .null, "scope": $0.onItem ? "item" : $0.many ? "many" : "entity",
                         "form": .array($0.form.map { .string($0.key) }),
                         "input_text": .array($0.form.map { field in
                            .object(["key": .string(field.key), "label": .string(field.label(in: language)),
                                     "help": j(field.help(in: language)), "choices": .object(
                                        Dictionary(uniqueKeysWithValues: (field.choices ?? []).map {
                                            ($0, .string(field.choiceLabel($0, in: language)))
                                        }))])
                         })])
            }
            let filters: [JSONValue] = (e.list.filters ?? []).map { filter in
                let field = e.fields.first { $0.key == filter.key }
                let label = filter.label?.text(in: language) ?? field?.label?.text(in: language) ?? filter.key
                return .object(["key": .string(filter.key), "by": filter.isChoice ? "choice" : "field",
                                "label": .string(label), "create": .bool(filter.create != nil),
                                "default_label": j(filter.defaultLabel?.text(in: language)), "seen": .bool(filter.seen != nil)])
            }
            return .object(["kind": .string(e.kind), "title": .string(e.title.text(in: language)), "icon": j(e.icon),
                            "layouts": .array(e.layouts.map { .string(layout($0)) }), "page": .string(e.list.page ?? "cursor"),
                            "search": .bool(e.list.searchable), "random": .bool(e.list.randomizes),
                            "histogram": .bool(e.list.hasHistogram), "picture": .bool(e.list.byPicture),
                            "fields": .array(fields), "actions": .array(actions), "filters": .array(filters)])
        }
        return .object(["home": j(document.entities.first(where: \.isDrawable)?.kind), "help": j(document.help?.text(in: language)),
                        "theme": theme, "ask": .bool(document.ask != nil), "entities": .array(entities)])
    }

    func fileMetadata(_ key: String) throws -> (String, String) {
        guard let entry = manifest.files[key], let name = entry["name"], let mime = entry["type"] else {
            throw Failure(description: "missing file metadata")
        }
        return (name, mime)
    }
    func ingestMetadata(_ args: [String: JSONValue]) -> [String: String] {
        args.filter { ["source", "taken", "place", "overwrite", "overwrite_manual"].contains($0.key) }.compactMapValues(\.string)
    }
    func ingestTargets(_ raw: JSONValue) throws -> IngestTargets {
        if raw.string == "auto" { return .auto }
        guard let rows = raw.elements else { throw Failure(description: "invalid targets fixture") }
        return try .apps(rows.map { value in
            guard let row = value.fields, let app = row["app"]?.string else { throw Failure(description: "invalid target fixture") }
            return IngestTarget(app: app, hint: row["hint"]?.string, into: row["into"]?.string)
        })
    }
    func heldObject(_ args: [String: JSONValue], _ key: String) throws -> [String: JSONValue] {
        let value: JSONValue = try get(args[key]?.string)
        guard let fields = value.fields else { throw Failure(description: "expected an object handle") }
        return fields
    }
    func firstReceipt(_ a: [String: JSONValue]) throws -> [String: JSONValue] {
        guard let row = try heldObject(a, "receipt")["receipts"]?.elements?.first?.fields else {
            throw Failure(description: "missing receipt handle")
        }
        return row
    }
    func receiptRows(_ rows: [Receipt], next: JSONValue? = nil) -> JSONValue {
        var payload: [String: JSONValue] = ["receipts": .array(rows.map { r in
            let word: String = switch r.result {
            case .pending: "pending"; case .delivered: "delivered"; case .duplicate: "duplicate"
            case .refused: "refused"; case .failed: "failed"; case .undone: "undone"; case .other(let raw): raw
            }
            return .object(["id": n(r.id), "parent": n(r.parent), "sha256": j(r.sha256), "filename": .string(r.filename),
                            "app": .string(r.app), "hint": j(r.hint), "uri": j(r.uri), "label": j(r.label),
                            "via": .string(r.via), "result": .string(word), "detail": .string(r.detail),
                            "source": j(r.source), "bytes": n(r.bytes), "recovers": n(r.recovers)])
        })]
        payload["next"] = next
        return .object(payload)
    }
    func sourceRows(_ rows: [IndexRow]) -> JSONValue {
        .array(rows.map { .object(["sha256": .string($0.sha256), "bytes": n($0.bytes), "source": j($0.source), "result": j($0.result)]) })
    }
    func resolved(_ result: Resolved) -> JSONValue {
        .object(["uri": .string(result.uri), "label": .string(result.label), "url": .string(result.url),
                 "kind": .string(result.kind), "app": .string(result.app)])
    }
    func n(_ value: Int?) -> JSONValue { value.map { .number(Double($0)) } ?? .null }
    private func correctionOperation(_ op: String, _ args: [String: JSONValue],
                                     _ app: AppClient) async throws -> any Sendable {
        let contract = try await app.contract()
        let declaration = try #require(contract.photoSync)
        switch op {
        case "photo_findings":
            let page = try await app.correctionFindings(state: args["state"]?.string, uri: args["uri"]?.string,
                                                      limit: args["limit"]?.int, using: declaration)
            return try JSONValue.object(["items": .array(page.items.map(Self.encode)), "next": j(page.next)])
        case "photo_preview":
            _ = try await app.correctionPreview(id: try #require(args["id"]?.int), after: args["side"]?.string == "after",
                                                using: declaration)
            return JSONValue.object(["type": "image/png"])
        case "photo_decide":
            let key = try #require(args["key"]?.string)
            let response = if let confidence = args["min_confidence"]?.numeric {
                try await app.acceptCorrectionsAbove(confidence, uris: args["uris"]?.strings, key: key, using: declaration)
            } else {
                try await app.decideCorrections(try #require(args["decisions"]?.elements), key: key, using: declaration)
            }
            var result = try #require(response.fields)
            result["versions"] = .array(try #require(response["versions"]?.elements).map { version in
                var fields = try #require(version.fields)
                fields["corrected"] = .bool(fields["corrected"] != nil && fields["corrected"] != .null)
                return .object(fields)
            })
            return JSONValue.object(result)
        case "photo_versions":
            let after = try args["after"]?.string.flatMap { try get($0, PhotoVersions.self).next.flatMap(Int.init) }
            return try await app.photoVersions(after: after, limit: args["limit"]?.int, using: declaration)
        default:
            let page = try get(args["versions"]?.string, PhotoVersions.self)
            let uri = try #require(args["uri"]?.string)
            let digest = try #require(page.versions.reversed().first { $0.uri == uri && $0.corrected != nil }?.corrected)
            switch try await app.photoVersionImage(uri: uri, corrected: digest, using: declaration) {
            case .png: return JSONValue.object(["type": "image/png", "etag": true])
            case .changed: return JSONValue.object(["refused": "changed"])
            }
        }
    }

    private func photoOperation(_ op: String, _ args: [String: JSONValue], _ app: AppClient) async throws -> JSONValue {
        guard let declaration = try await app.contract().photoSync else { throw HMError.contract(["Missing photo_sync"]) }
        let after = try args["after"]?.string.map { try get($0, JSONValue.self).fields?["next"]?.int } ?? nil
        let limit = args["limit"]?.int
        switch op {
        case "photo_proof":
            let items = try #require(args["items"]?.elements)
            let reply = try await app.photoProof(items, using: declaration)
            let proofs = try #require(reply.fields?["items"]?.elements)
            return .object(["items": .array(try proofs.map {
                var proof = try #require($0.fields)
                proof["delivered"] = .bool(proof["delivered"].map { $0 != .null } ?? false)
                return .object(proof)
            })])
        case "photo_binned": return try await app.binnedPhotos(after: after, limit: limit, using: declaration)
        case "photo_deletes": return try await app.photoDeletes(after: after, limit: limit, using: declaration)
        case "photo_restore":
            return try await app.restoreBinnedPhotos(try #require(args["uris"]?.strings), key: try #require(args["key"]?.string),
                                                      using: declaration)
        default:
            let device = try #require(args["device"]?.string)
            let revision = try #require(args["board"]?.int)
            let key = try #require(args["key"]?.string)
            let write: PhotoSyncWrite
            if op == "photo_albums" {
                write = try await app.writePhotoAlbums(try #require(args["ops"]?.elements), device: device,
                                                       revision: revision, key: key, using: declaration)
            } else {
                let supplied = try #require(args["items"]?.elements)
                let count = args["repeat"]?.int ?? supplied.count
                let items = Array(repeating: supplied, count: count / supplied.count).flatMap { $0 }
                write = try await app.binPhotos(items, device: device, revision: revision, key: key,
                                                confirmed: args["confirmed"] == .bool(true), using: declaration)
            }
            switch write {
            case .applied(let reply): return reply
            case .boardChanged(let revision): return .object(["refused": "board", "revision": .number(Double(revision))])
            case .confirmationRequired(let count): return .object(["refused": "burst", "count": .number(Double(count))])
            }
        }
    }

    func contract(_ contract: AppContract) -> JSONValue {
        .object(["app": .string(contract.app), "contract": .string(contract.contract),
                 "base_path": j(contract.basePath), "managed": .bool(contract.isManaged)])
    }
    func j(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }
}

private extension JSONValue {
    var fields: [String: Self]? { if case .object(let o) = self { o } else { nil } }
    var elements: [Self]? { if case .array(let a) = self { a } else { nil } }
    var strings: [String] { elements?.compactMap(\.string) ?? [] }
    var queryString: String? {
        if let string { return string }
        if let bool { return bool ? "true" : "false" }
        if let int { return String(int) }
        return numeric.map { String($0) }
    }
    var numeric: Double? { if case .number(let n) = self { n } else { nil } }
    var kind: String {
        switch self {
        case .null: "null"
        case .object: "object"
        case .array: "array"
        case .string: "string"
        case .number: int == nil ? "number" : "integer"
        case .bool: "boolean"
        }
    }
}
