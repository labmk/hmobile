import CryptoKit
import Foundation
import Testing
@testable import HMSDK

/// The pinned `uploads.*` cases (contract 1.59, 1.60): uploads in parts through the SDK calls the
/// queue uses.
@Suite(.serialized) struct SharedUploadPartsCaseTests {
    static let required = ["uploads.parts-assemble", "uploads.resume", "uploads.refusals", "uploads.sha256-differs",
                           "uploads.expire", "uploads.limit-by-path", "uploads.parts-above"]
    @Test(arguments: required) func pinnedUploadCase(_ id: String) async throws {
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/sdk-cases.json"))) as? [String: Any])
        let all = try #require(manifest["cases"] as? [[String: Any]])
        try #require(Set(all.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("uploads.") }) == Set(Self.required))
        let files = try #require(manifest["files"] as? [String: [String: String]])
        let steps = try #require(all.first { $0["id"] as? String == id }?["steps"] as? [[String: Any]])
        let mock = try await MockHMC.start(testControl: true)
        var clients: [String: HMCClient] = [:]
        var uploads: [String: PartUpload] = [:], spools: [String: String] = [:]
        func file(_ name: Any?) throws -> (name: String, type: String, data: Data) {
            let key = try #require(name as? String)
            let f = try #require(files[key])
            let n = try #require(f["name"]), t = try #require(f["type"]), text = try #require(f["text"])
            return (n, t, Data(text.utf8))
        }
        for step in steps {
            let op = try #require(step["op"] as? String), args = step["args"] as? [String: Any] ?? [:]
            let expect = step["expect"] as? [String: Any]
            let c = clients[args["client"] as? String ?? ""]
            var result: Any = NSNull()
            do throws(HMError) {
                switch op {
                case "client": clients[step["as"] as! String] = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
                case "login": _ = try await c!.login(user: args["user"] as! String, passphrase: args["passphrase"] as! String)
                case "mock": try! await control(mock, args)
                case "apps":
                    let u = try await c!.home().upload
                    result = ["upload": u.map { ["max_bytes": $0.maxBytes, "hmc_max_bytes": $0.hmcMaxBytes as Any? ?? NSNull(), "via_edge": $0.viaEdge ?? false,
                                                 "parts": $0.parts ?? false, "parts_above": $0.partsAbove ?? $0.maxBytes] } as Any? ?? NSNull()]
                case "upload_start":
                    let f = try! file(args["file"])
                    let sha = try! file(args["sha256_of"] ?? args["file"]).data
                    let u = try await c!.startUpload(bytes: args["bytes"] as? Int ?? f.data.count, sha256: Self.hex(sha), name: f.name, type: f.type)
                    if let name = step["as"] as? String { uploads[name] = u }
                    result = ["upload": u.upload, "part_bytes": u.partBytes, "expires": u.expires]
                case "upload_parts":
                    let u = uploads[args["upload"] as! String]!, data = try! file(args["file"]).data
                    let only = args["only"] as? [Int] ?? Array(0..<u.count(data.count))
                    for n in only {
                        let r = u.range(n, of: data.count)
                        var slice = r.isEmpty ? Data() : data.subdata(in: r)
                        if args["short"] as? Bool == true { slice = slice.dropLast() }
                        try await c!.putPart(u.upload, n, slice)
                    }
                case "upload_status":
                    let s = try await c!.uploadStatus(uploads[args["upload"] as! String]!.upload)
                    result = ["bytes": s.bytes, "part_bytes": s.partBytes, "received": s.received, "expires": s.expires]
                case "upload_complete":
                    let targets: IngestTargets? = switch args["targets"] {
                    case let s as String where s == "auto": .auto
                    case let list as [[String: String]]: .apps(list.map { IngestTarget(app: $0["app"]!, hint: $0["hint"], into: $0["into"]) })
                    default: nil
                    }
                    let body = try await c!.completeUpload(uploads[args["upload"] as! String]!.upload,
                        fields: PartFields(targets: targets, source: args["source"] as? String, taken: args["taken"] as? String, place: args["place"] as? String))
                    result = (try? JSONSerialization.jsonObject(with: body)) ?? NSNull()
                    if let name = step["as"] as? String, let spool = (result as? [String: Any])?["spool"] as? String { spools[name] = spool }
                case "upload_cancel": try await c!.cancelUpload(uploads[args["upload"] as! String]!.upload)
                case "discard": try await c!.discard(spool: spools[args["spool"] as! String]!)
                default: Issue.record("Unsupported upload case operation \(op)")
                }
                #expect(expect?["error"] == nil, "\(id) \(op) should have failed")
                if let expected = expect?["result"] { try! match(expected, result) }
            } catch {
                guard case .http(let status, _) = error else { Issue.record("\(id) \(op): \(error)"); continue }
                #expect(expect?["error"] as? String == "http", "\(id) \(op): HTTP \(status)")
                #expect(expect?["status"] as? Int == status, "\(id) \(op)")
            }
        }
    }

    @Test func partsSplitByTheAnsweredSize() {
        let u = PartUpload(upload: "u", partBytes: 4, expires: "")
        #expect(u.count(10) == 3 && u.count(8) == 2 && u.count(1) == 1)
        #expect(u.range(2, of: 10) == 8..<10)
        #expect(Home.UploadLimit(maxBytes: 99, parts: true, partsAbove: 64).splitAbove == 64)
        #expect(Home.UploadLimit(maxBytes: 99, parts: true).splitAbove == 99)
        #expect(Home.UploadLimit(maxBytes: 99, partsAbove: 64).splitAbove == nil)
    }

    static func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
    private func control(_ mock: MockHMC, _ body: [String: Any]) async throws {
        var request = URLRequest(url: mock.origin.appendingPathComponent("_mock/control")); request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.data(for: request)
        try #require([200, 204].contains((response as? HTTPURLResponse)?.statusCode ?? 0))
    }
    private func match(_ expected: Any, _ actual: Any) throws {
        if let object = expected as? [String: Any] {
            if let type = object["$type"] as? String { try #require(type == "string" && actual is String); return }
            if let count = object["$len"] as? Int { try #require((actual as? [Any])?.count == count); return }
            let got = try #require(actual as? [String: Any])
            for (key, value) in object { try #require(!key.hasPrefix("$")); let v = try #require(got[key], "missing \(key)"); try match(value, v) }
        } else if let array = expected as? [Any] {
            let got = try #require(actual as? [Any]); try #require(array.count == got.count)
            for (a, b) in zip(array, got) { try match(a, b) }
        } else { #expect((expected as AnyObject).isEqual(actual), "\(expected) != \(actual)") }
    }
}
