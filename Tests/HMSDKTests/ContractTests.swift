import Foundation
import Testing
@testable import HMSDK

@Suite struct ContractDocument {
    /// mock-hmc's demo app, which passes contract-check.
    nonisolated(unsafe) static let demo: [String: Any] = [
        "contract": "2.0", "app": "demo", "name": "HMdemo", "version": "0.0.1",
        "base_path": "/demo", "icon": "icon.svg", "health": "healthz",
        "managed_by": "hmc", "anonymous": false, "sso": ["accepts": "hm-access/1"],
        "settings": [String](),
        "admin": ["backup": "api/v1/admin/backup"],
        "search": "api/v1/search", "entities": ["note"],
    ]
    static let base = URL(string: "http://127.0.0.1:8790/demo/")!

    func parse(_ edit: (inout [String: Any]) -> Void = { _ in }, base: URL? = Self.base) throws(HMError) -> AppContract {
        var d = Self.demo
        edit(&d)
        return try AppContract.parse(try! JSONSerialization.data(withJSONObject: d), fetchedFrom: base)
    }

    func errors(_ edit: (inout [String: Any]) -> Void) -> [String] {
        do { _ = try parse(edit); return [] } catch {
            guard case .contract(let e) = error else { return ["\(error)"] }
            return e
        }
    }

    @Test func demoIsValid() throws {
        let c = try parse()
        #expect(c.app == "demo" && c.isManaged && c.sso?.accepts == "hm-access/1" && c.search == "api/v1/search")
    }

    @Test func pinnedVersionNamesVendoredContract() {
        #expect(FileManager.default.fileExists(atPath: Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/PIN").path))
    }

    @Test func versionParsing() {
        #expect(ContractVersion("1.12") == ContractVersion(major: 1, minor: 12))
        for bad in ["1", "1.", ".1", "1.0.0", "1.x", "", "１.0"] { #expect(ContractVersion(bad) == nil, "\(bad)") }
    }

    @Test func requiredKeys() {
        for k in ["app", "version", "health", "settings"] {
            #expect(errors { $0[k] = nil }.contains { $0.contains("missing required '\(k)'") }, "\(k)")
        }
    }

    @Test func unknownKeyRefusedAtPinnedMinor() {
        #expect(errors { $0["colour"] = "red" } == ["$: unknown key 'colour'"])
        #expect(!errors { $0["sso"] = ["accepts": "hm-access/1", "extra": 1] }.isEmpty)
    }

    /// A key from a minor this SDK predates is ignored (spec §0, §1).
    @Test func unknownKeyIgnoredAtHigherMinor() throws {
        let next = "2.\(HMContract.pinned.minor + 1)"
        let c = try parse { $0["contract"] = next; $0["colour"] = "red" }
        #expect(c.contract == next)
        // ...but the keys it does know are still held to the schema.
        #expect(!errors { $0["contract"] = next; $0["health"] = "/healthz" }.isEmpty)
    }

    @Test func otherMajorRefused() {
        #expect(errors { $0["contract"] = "1.70" }.first?.contains("major 1") == true)
        #expect(errors { $0["contract"] = "1" }.first?.contains("MAJOR.MINOR") == true)
    }

    @Test func carriedDeclarationFromPreviousInstallIsStillReadable() throws {
        var old = Self.demo
        old["contract"] = "1.70"
        old.removeValue(forKey: "settings")
        old["admin"] = ["schema": "api/admin/schema", "config": "api/admin/config", "backup": "api/admin/backup"]
        old["views"] = "api/v1/views"
        let bytes = try JSONSerialization.data(withJSONObject: old)
        let carried = try AppContract.parseCarried(bytes, fetchedFrom: Self.base)
        #expect(carried.views == "api/v1/views" && carried.admin?.backup == "api/admin/backup")
        #expect(throws: HMError.self) { try AppContract.parse(bytes, fetchedFrom: Self.base) }
        #expect(throws: HMError.self) { try AppContract.parseCarried(bytes, fetchedFrom: URL(string: "http://localhost/other")!) }
    }

    @Test(arguments: ["/healthz", "https://x.example/h", "../up", "http:healthz", "a b"])
    func urlsAreRelative(_ u: String) {
        #expect(!errors { $0["health"] = u }.isEmpty, "\(u)")
    }

    @Test func patternsAndTypes() {
        #expect(!errors { $0["app"] = "Demo" }.isEmpty)
        #expect(!errors { $0["name"] = "demo" }.isEmpty)
        #expect(!errors { $0["version"] = "1.0" }.isEmpty)
        #expect(!errors { $0["anonymous"] = 0 }.isEmpty)           // an integer is not a boolean
        #expect(!errors { $0["entities"] = ["Note"] }.isEmpty)
        #expect(!errors { $0["sso"] = ["accepts": "hm-access/2"] }.isEmpty)
        #expect(!errors { $0["ingest"] = ["url": "in", "accepts": ["image/*"], "max_bytes": 0] }.isEmpty)
        #expect(!errors { $0["ingest"] = ["url": "in", "accepts": ["image/*"], "max_bytes": true] }.isEmpty)
        #expect(errors { $0["ingest"] = ["url": "in", "accepts": ["image/*"], "max_bytes": 1] }.isEmpty)
        #expect(!errors { $0["managed_by"] = NSNull() }.isEmpty)
    }

    @Test func basePathMustMatchWhereFetched() throws {
        #expect(throws: HMError.self) { try parse(base: URL(string: "http://h/other/")!) }
        _ = try parse({ $0["base_path"] = "/" }, base: URL(string: "http://h/")!)
        _ = try parse({ $0["base_path"] = "/" }, base: URL(string: "http://h")!)
        _ = try parse(base: URL(string: "http://h/demo")!)
    }

    @Test func notJSON() {
        #expect(throws: HMError.contract(["$: not JSON"])) { try AppContract.parse(Data("<html>".utf8)) }
    }

    @Test func resolvesAgainstBase() {
        #expect(resolve("api/v1/search", against: URL(string: "https://hmc.example/hmtrip")!).absoluteString
                == "https://hmc.example/hmtrip/api/v1/search")
        #expect(resolve(".well-known/hm-app.json", against: URL(string: "http://10.0.0.5:8080/")!).absoluteString
                == "http://10.0.0.5:8080/.well-known/hm-app.json")
    }

    /// The bundled schema is the vendored schema, byte for byte.
    @Test func bundledSchemaIsPinned() throws {
        let bundled = try Data(contentsOf: SchemaValidator.url)
        let pinned = try Data(contentsOf: Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/hm-app.schema.json"))
        #expect(bundled == pinned)
    }
}
