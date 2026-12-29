import Foundation

/// The contract version this SDK was built against (spec §0). Kept in step with
/// `contract/<x.y>/` and the pin comment in Package.swift.
public enum HMContract {
    public static let pinned = ContractVersion(major: 2, minor: 36)
}

public struct ContractVersion: Sendable, Equatable, CustomStringConvertible {
    public let major: Int
    public let minor: Int

    public init(major: Int, minor: Int) { self.major = major; self.minor = minor }

    /// `MAJOR.MINOR`, digits only.
    public init?(_ s: String) {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let a = Int(parts[0]), let b = Int(parts[1]) else { return nil }
        major = a; minor = b
    }

    public var description: String { "\(major).\(minor)" }
}

/// `<base>/.well-known/hm-app.json` (spec §1). Typed view of the keys the SDK uses; the whole
/// document is validated against the pinned schema before one of these is built.
public struct AppContract: Sendable, Equatable, Decodable {
    public let contract: String
    public let app: String
    public let name: String?
    public let version: String
    public let basePath: String?
    public let icon: String?
    public let health: String
    public let managedBy: String?
    public let anonymous: Bool?
    public let sso: SSO?
    public let search: String?
    public let resolve: String?
    public let events: String?
    public let entities: [String]?
    public let ingest: Ingest?
    /// hm-views/1, rel to the base (1.13, spec §13).
    public let views: String?
    public let sync: Sync?
    public struct Sync: Sendable, Equatable, Codable {
        public let url: String
        public let kinds: [String]
        public var stage: String? = nil
        public var offline: [OfflineStorageClass]? = nil
        public var window: [String: Int]? = nil
    }
    public let photoSync: PhotoSyncDeclaration?
    public let admin: Admin?
    public struct Admin: Sendable, Equatable, Decodable {
        public let backup: String?
        public let reset: String?
        public let benchmark: String?
    }

    public struct SSO: Sendable, Equatable, Decodable { public let accepts: String }
    public struct Ingest: Sendable, Equatable, Decodable {
        public let url: String
        public let accepts: [String]
        public let hints: [String]?
        public let into: [String]?
        public let intoOnly: Bool?
        public let maxBytes: Int?
        public let resumable: Bool?
        public let scan: DocumentScan?
        enum CodingKeys: String, CodingKey { case url, accepts, hints, into, resumable, scan, maxBytes = "max_bytes", intoOnly = "into_only" }
    }

    enum CodingKeys: String, CodingKey {
        case contract, app, name, version, icon, health, anonymous, sso, search, resolve, events, entities, ingest, views, sync, admin
        case basePath = "base_path", managedBy = "managed_by", photoSync = "photo_sync"
    }

    /// Managed apps are reached only through their HMC (M-2).
    public var isManaged: Bool { managedBy != nil }

    /// Reuse a declaration already stored with a completed 1.x carried snapshot.
    /// Live declarations and new snapshots still use the live contract parser.
    static func parseCarried(_ data: Data, fetchedFrom base: URL) throws(HMError) -> AppContract {
        guard var stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = (stored["contract"] as? String).flatMap(ContractVersion.init),
              version.major == 1 else {
            return try parse(data, fetchedFrom: base)
        }
        stored["contract"] = HMContract.pinned.description
        if stored["settings"] == nil { stored["settings"] = [] as [String] }
        if var admin = stored["admin"] as? [String: Any] {
            for removed in ["schema", "config", "users", "access"] { admin.removeValue(forKey: removed) }
            stored["admin"] = admin
        }
        guard let migrated = try? JSONSerialization.data(withJSONObject: stored) else {
            throw .contract(["Invalid carried app declaration"])
        }
        return try parse(migrated, fetchedFrom: base)
    }

    /// Validates `data` as a contract document fetched from `base` and decodes it.
    ///
    /// - The major must equal the pinned major; a higher minor is accepted.
    /// - At the pinned minor or below, a key the schema does not know is refused, as
    ///   `contract-check` does. At a higher minor it is ignored: the key is from a minor this SDK
    ///   predates (spec §0, §1; settled in labmk/hmkit#121).
    /// - `base_path`, when present, must equal the path the document was fetched under (§1).
    public static func parse(_ data: Data, fetchedFrom base: URL? = nil) throws(HMError) -> AppContract {
        guard let doc = try? JSONSerialization.jsonObject(with: data) else {
            throw .contract(["$: not JSON"])
        }
        guard let obj = doc as? [String: Any], let raw = obj["contract"] as? String,
              let v = ContractVersion(raw) else {
            throw .contract(["$.contract: missing or not MAJOR.MINOR"])
        }
        guard v.major == HMContract.pinned.major else {
            throw .contract(["$.contract: major \(v.major), this SDK speaks \(HMContract.pinned.major)"])
        }
        let errors = SchemaValidator.pinned.validate(doc, ignoreUnknownKeys: v.minor > HMContract.pinned.minor)
        guard errors.isEmpty else { throw .contract(errors) }
        let c: AppContract
        do { c = try JSONDecoder().decode(AppContract.self, from: data) } catch { throw .contract(["$: \(error)"]) }
        if let base, let bp = c.basePath {
            let want = base.path.hasSuffix("/") && base.path.count > 1 ? String(base.path.dropLast()) : (base.path.isEmpty ? "/" : base.path)
            guard bp == want else {
                throw .contract(["$.base_path: \(bp) but fetched under \(want): the app builds links for somewhere else"])
            }
        }
        if let sync = c.sync {
            guard !sync.kinds.isEmpty, Set(sync.kinds).count == sync.kinds.count,
                  Set(sync.kinds).isSubset(of: Set(c.entities ?? [])), FileResource.relative(sync.url), sync.stage.map(FileResource.relative) ?? true,
                  (sync.window ?? [:]).allSatisfy({ sync.kinds.contains($0.key) && $0.value > 0 }),
                  Set((sync.offline ?? []).map(\.id)).count == (sync.offline ?? []).count else {
                throw .contract(["sync must name a relative route and unique declared entity kinds"])
            }
        }
        if let photoSync = c.photoSync, !FileResource.relative(photoSync.path) {
            throw .contract(["photo_sync must name a relative route"])
        }
        if let ingest = c.ingest, ingest.intoOnly == true, ingest.into?.isEmpty != false {
            throw .contract(["ingest.into_only requires nonempty ingest.into"])
        }
        return c
    }
}

/// A managed app's Home Screen action for a scanned PDF (contract 1.64).
public struct DocumentScan: Sendable, Equatable, Codable {
    public let label: String
    public let hint: String?
}

/// Resolves a contract URL (relative to the base path, spec §1) against an app's base.
public func resolve(_ rel: String, against base: URL) -> URL {
    let b = base.absoluteString.hasSuffix("/") ? base : base.appendingPathComponent("")
    return URL(string: rel, relativeTo: b)!.absoluteURL
}

/// Interprets exactly the JSON Schema subset `hm-app.schema.json` uses, like hmkit's
/// `tools/hmcontract.py`: a keyword it does not know is an error, never a pass.
struct SchemaValidator: @unchecked Sendable {  // immutable after load
    static let known: Set<String> = ["$schema", "$id", "title", "description", "type", "required", "properties",
                                     "additionalProperties", "enum", "pattern", "items", "minimum", "$ref", "$defs"]
    let root: [String: Any]

    static let url = Bundle.module.url(forResource: "hm-app.schema", withExtension: "json")!
    static let pinned: SchemaValidator = {
        let obj = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return SchemaValidator(root: obj)
    }()

    func validate(_ doc: Any, ignoreUnknownKeys: Bool = false) -> [String] {
        check(doc, root, "$", ignoreUnknownKeys)
    }

    private func check(_ doc: Any, _ schema: [String: Any], _ at: String, _ lax: Bool) -> [String] {
        let bad = Set(schema.keys).subtracting(Self.known)
        if !bad.isEmpty { return ["\(at): schema uses unsupported keyword(s) \(bad.sorted())"] }
        if let ref = schema["$ref"] as? String {
            let name = String(ref.split(separator: "/").last ?? "")
            let defs = root["$defs"] as? [String: Any] ?? [:]
            guard let sub = defs[name] as? [String: Any] else { return ["\(at): unresolved $ref \(ref)"] }
            return check(doc, sub, at, lax)
        }
        var errs: [String] = []
        if let t = schema["type"] {
            let ts = (t as? [String]) ?? [t as? String ?? ""]
            if !ts.contains(where: { JSONType.of(doc) == $0 || ($0 == "number" && JSONType.of(doc) == "integer") }) {
                return ["\(at): expected \(ts.joined(separator: "/")), got \(JSONType.of(doc))"]
            }
        }
        if let e = schema["enum"] as? [Any], !e.contains(where: { JSONType.equal($0, doc) }) {
            errs.append("\(at): \(doc) not one of \(e)")
        }
        if let p = schema["pattern"] as? String, let s = doc as? String, JSONType.of(doc) == "string" {
            let re = try! NSRegularExpression(pattern: p)
            if re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil {
                errs.append("\(at): \"\(s)\" does not match \(p)")
            }
        }
        if let m = schema["minimum"] as? NSNumber, let n = doc as? NSNumber, JSONType.isNumber(doc), n.doubleValue < m.doubleValue {
            errs.append("\(at): \(n) < \(m)")
        }
        if let o = doc as? [String: Any], JSONType.of(doc) == "object" {
            for k in schema["required"] as? [String] ?? [] where o[k] == nil {
                errs.append("\(at): missing required '\(k)'")
            }
            let props = schema["properties"] as? [String: Any] ?? [:]
            for k in o.keys.sorted() {
                if let ps = props[k] as? [String: Any] {
                    errs += check(o[k]!, ps, "\(at).\(k)", lax)
                } else if let additional = schema["additionalProperties"] as? [String: Any] {
                    errs += check(o[k]!, additional, "\(at).\(k)", lax)
                } else if schema["additionalProperties"] as? Bool == false, !lax {
                    errs.append("\(at): unknown key '\(k)'")
                }
            }
        }
        if let a = doc as? [Any], JSONType.of(doc) == "array", let items = schema["items"] as? [String: Any] {
            for (i, v) in a.enumerated() { errs += check(v, items, "\(at)[\(i)]", lax) }
        }
        return errs
    }
}

/// JSON types of a JSONSerialization value. NSNumber hides the difference between a boolean, an
/// integer and a float, and the contract cares about all three.
enum JSONType {
    static func of(_ v: Any) -> String {
        switch v {
        case is NSNull: return "null"
        case is String: return "string"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "boolean" }
            return CFNumberIsFloatType(n) ? "number" : "integer"
        case is [String: Any]: return "object"
        case is [Any]: return "array"
        default: return "unknown"
        }
    }
    static func isNumber(_ v: Any) -> Bool { ["integer", "number"].contains(of(v)) }
    static func isInteger(_ v: Any) -> Bool { of(v) == "integer" }
    static func equal(_ a: Any, _ b: Any) -> Bool {
        guard of(a) == of(b) else { return false }
        return (a as? NSObject)?.isEqual(b) ?? false
    }
}
