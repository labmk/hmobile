import Foundation

/// An item's public identity, independent of a private route or list title.
public struct ItemURI: Sendable, Equatable, Hashable, Codable {
    public let app: String
    public let kind: String
    public let id: String
    public let raw: String
    public static func make(app: String, kind: String, id: String) -> ItemURI? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let kind = kind.addingPercentEncoding(withAllowedCharacters: allowed),
              let id = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return ItemURI("hm://\(app)/\(kind)/\(id)")
    }
    public init?(_ raw: String) {
        guard let u = URLComponents(string: raw), u.scheme == "hm", let app = u.host,
              !app.isEmpty, u.user == nil, u.password == nil, u.port == nil,
              u.query == nil, u.fragment == nil else { return nil }
        let parts = u.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].isEmpty,
              let kind = String(parts[1]).removingPercentEncoding, !kind.isEmpty,
              let id = String(parts[2]).removingPercentEncoding, !id.isEmpty else { return nil }
        self.app = app; self.kind = kind; self.id = id; self.raw = raw
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        guard let value = Self(raw) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid item URI") }
        self = value
    }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }
}

public struct SyncResource: Sendable, Equatable, Codable {
    public let path: String
    public let sha256: String
    public let bytes: Int
    public let mime: String
    public let optional: Bool
    public let storageClass: String?
    public let at: String?
    enum CodingKeys: String, CodingKey { case path, sha256, bytes, mime, optional, at; case storageClass = "class" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path); sha256 = try c.decode(String.self, forKey: .sha256)
        bytes = try c.decode(Int.self, forKey: .bytes); mime = try c.decode(String.self, forKey: .mime)
        optional = try c.decode(Bool.self, forKey: .optional)
        storageClass = try c.decodeIfPresent(String.self, forKey: .storageClass)
        at = try c.decodeIfPresent(String.self, forKey: .at)
        guard (storageClass == nil && !c.contains(.at) && !c.contains(.storageClass)) ||
              (storageClass != nil && c.contains(.at) && optional && (at == nil || OfflineWindow.date(at) != nil)) else {
            throw DecodingError.dataCorruptedError(forKey: .storageClass, in: c, debugDescription: "Invalid resource class or date")
        }
        guard FileResource.relative(path), sha256.count == 64,
              sha256.allSatisfy({ "0123456789abcdef".contains($0) }), bytes >= 0,
              mime.range(of: #"^[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*$"#, options: .regularExpression) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: c, debugDescription: "Invalid sync resource")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(sha256, forKey: .sha256)
        try c.encode(bytes, forKey: .bytes)
        try c.encode(mime, forKey: .mime)
        try c.encode(optional, forKey: .optional)
        if let storageClass {
            try c.encode(storageClass, forKey: .storageClass)
            try c.encode(at, forKey: .at)
        }
    }
}

public struct SyncChange: Sendable, Equatable, Codable {
    public let uri: String
    public let rev: Int
    public let deleted: Bool?
    public let reason: String?
    public let item: Item?
    public let resources: [SyncResource]?
    public var identity: ItemURI { ItemURI(uri)! } // checked on decode
    public var isDeleted: Bool { deleted == true }
    enum CodingKeys: CodingKey { case uri, rev, deleted, reason, item, resources }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = try c.decode(String.self, forKey: .uri); rev = try c.decode(Int.self, forKey: .rev)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted); reason = try c.decodeIfPresent(String.self, forKey: .reason)
        item = try c.decodeIfPresent(Item.self, forKey: .item); resources = try c.decodeIfPresent([SyncResource].self, forKey: .resources)
        guard let identity = ItemURI(uri), rev >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .uri, in: c, debugDescription: "Invalid sync identity or revision")
        }
        if c.contains(.deleted) {
            guard deleted == true, !c.contains(.item), !c.contains(.resources), (!c.contains(.reason) || reason == "revoked") else {
                throw DecodingError.dataCorruptedError(forKey: .deleted, in: c, debugDescription: "Invalid tombstone")
            }
        } else {
            guard let item, item.id == identity.id, resources != nil, !c.contains(.reason) else {
                throw DecodingError.dataCorruptedError(forKey: .item, in: c, debugDescription: "Invalid carried item")
            }
        }
    }
}

public struct SyncPage: Sendable, Equatable, Codable {
    public let asOf: Int
    public let scope: String
    public let next: String?
    public let changes: [SyncChange]
    enum CodingKeys: String, CodingKey { case asOf = "as_of", scope, next, changes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asOf = try c.decode(Int.self, forKey: .asOf); scope = try c.decode(String.self, forKey: .scope)
        next = try c.decodeIfPresent(String.self, forKey: .next); changes = try c.decode([SyncChange].self, forKey: .changes)
        guard c.contains(.next), asOf >= 0, !scope.isEmpty, next != "",
              changes.allSatisfy({ $0.rev <= asOf }), Set(changes.map(\.uri)).count == changes.count else {
            throw DecodingError.dataCorruptedError(forKey: .changes, in: c, debugDescription: "Invalid sync boundary or duplicate item")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(asOf, forKey: .asOf); try c.encode(scope, forKey: .scope)
        try c.encode(next, forKey: .next); try c.encode(changes, forKey: .changes)
    }

}

public struct SyncWalk: Sendable, Equatable, Codable {
    public let asOf: Int
    public let scope: String
    public let changes: [SyncChange]
    public init(asOf: Int, scope: String, changes: [SyncChange]) { self.asOf = asOf; self.scope = scope; self.changes = changes }
}

/// Accepted writes and explicit conflicts keep their structured answer for the durable outbox.
public struct SyncWrite: Sendable, Equatable, Codable {
    public let status: Int
    public let rev: Int?
    public let uri: String?
    public let item: Item?
    public let current: Item?
    public let tombstone: SyncChange?
    public let message: String?
    public var stage: String? = nil
    public var accepted: Bool { (200..<300).contains(status) }
}

extension AppClient {
    public func syncPage(_ declaration: AppContract.Sync, app: String, since: String? = nil,
                         after: String? = nil, limit: Int = 200) async throws(HMError) -> SyncPage {
        guard FileResource.relative(declaration.url) else { throw .contract(["Invalid sync route"]) }
        var query = ["limit": String(limit)]
        if let after { query["after"] = after } else if let since { query["since"] = since }
        let page = try HTTP.decode(SyncPage.self, try await send("GET", declaration.url, query: query).1)
        guard page.changes.allSatisfy({ $0.identity.app == app && declaration.kinds.contains($0.identity.kind) }) else {
            throw .decoding("Sync includes an undeclared app or kind")
        }
        return page
    }

    public func syncAll(_ declaration: AppContract.Sync, app: String, since: String? = nil,
                        limit: Int = 200) async throws(HMError) -> SyncWalk {
        var after: String?, first: SyncPage?, changes: [SyncChange] = [], cursors: Set<String> = [], uris: Set<String> = []
        repeat {
            let page = try await syncPage(declaration, app: app, since: since, after: after, limit: limit)
            if let first {
                guard page.asOf == first.asOf, page.scope == first.scope else { throw .contract(["Sync boundary moved within a walk"]) }
            } else { first = page }
            for change in page.changes {
                guard uris.insert(change.uri).inserted else { throw .contract(["Sync repeated an item"]) }
                changes.append(change)
            }
            after = page.next
            if let after, !cursors.insert(after).inserted { throw .contract(["Sync repeated a cursor"]) }
        } while after != nil
        guard let first else { throw .decoding("Missing sync page") }
        return SyncWalk(asOf: first.asOf, scope: first.scope, changes: changes)
    }

    /// Ordinary §13 action with §16 replay/conflict semantics. opID stays unchanged on retry.
    public func syncWrite(_ action: ViewAction, app: String, kind: String, id: String? = nil,
                          opID: String, baseRev: Int? = nil, form: [String: JSONValue] = [:], query: [String: String] = [:],
                          timeout: TimeInterval = 120) async throws(HMError) -> SyncWrite {
        guard !opID.isEmpty, !opID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), baseRev.map({ $0 >= 0 }) ?? true,
              ["POST", "PUT", "PATCH", "DELETE"].contains(action.method),
              !action.onItem || (id?.isEmpty == false) else { throw .contract(["Invalid outbox operation identity or base revision"]) }
        let path = id.map { Self.path(action.path, $0) } ?? action.path
        guard FileResource.relative(path) else { throw .contract(["Invalid action route"]) }
        var url = resolve(path, against: base)
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            let values = query.sorted { $0.key < $1.key }.map { key, value in
                (key.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
            }.joined(separator: "&")
            components.percentEncodedQuery = [components.percentEncodedQuery, values].compactMap { $0 }.joined(separator: "&")
            guard let resolved = components.url else { throw .contract(["Invalid action query"]) }; url = resolved
        }
        var request = URLRequest(url: url); request.httpMethod = action.method; request.timeoutInterval = timeout
        request.setValue(opID, forHTTPHeaderField: "Idempotency-Key")
        if let baseRev { request.setValue("\"\(baseRev)\"", forHTTPHeaderField: "If-Match") }
        if !action.isDelete {
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                request.httpBody = try encoder.encode(form)
            }
            catch { throw .decoding("Outbox form could not be encoded") }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var token = try await auth?.accessToken()
        for attempt in 0..<2 {
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            request.setValue(AppLanguage.code, forHTTPHeaderField: "Accept-Language")
            let reply = try await syncResponse(request)
            if reply.status == 401, attempt == 0, let auth, let refused = token { token = try await auth.renew(after: refused); continue }
            guard (200..<300).contains(reply.status) || [409, 410, 412].contains(reply.status) else { throw HTTP.error(reply.status, reply.body) }
            let body = reply.body.isEmpty ? nil : try HTTP.decode(JSONValue.self, reply.body)
            let object: [String: JSONValue] = if case .object(let object)? = body { object } else { [:] }
            if (200..<300).contains(reply.status) {
                let rev: Int?
                if let tag = reply.headers["etag"] {
                    guard let number = Self.writeRevision(tag) else { throw .decoding("Invalid write ETag") }
                    rev = number
                } else { rev = nil }
                guard action.many || rev != nil else { throw .decoding("Single-item sync write omitted ETag") }
                let location = reply.headers["location"]
                if let location { guard ItemURI(location)?.app == app else { throw .decoding("Invalid write Location") } }
                let uri = location ?? id.flatMap { ItemURI.make(app: app, kind: kind, id: $0)?.raw }
                let item = reply.body.isEmpty || action.many ? nil : try HTTP.decode(Item.self, reply.body)
                return SyncWrite(status: reply.status, rev: rev, uri: uri, item: item, current: nil, tombstone: nil, message: nil)
            }
            let message = object["error"]?.string
            guard message != nil else { throw .decoding("Write refusal omitted its explanation") }
            if let stage = object["stage"]?.string, [409, 410].contains(reply.status) {
                return SyncWrite(status: reply.status, rev: nil, uri: nil, item: nil, current: nil, tombstone: nil, message: message, stage: stage)
            }
            if reply.status == 412 {
                struct Conflict: Decodable { let rev: Int; let current: Item }
                let conflict = try HTTP.decode(Conflict.self, reply.body)
                guard conflict.rev >= 0 else { throw .decoding("Invalid conflict revision") }
                return SyncWrite(status: 412, rev: conflict.rev, uri: nil, item: nil, current: conflict.current, tombstone: nil, message: message)
            }
            if reply.status == 410 {
                struct Gone: Decodable { let tombstone: SyncChange }
                let gone = try HTTP.decode(Gone.self, reply.body)
                guard gone.tombstone.isDeleted, gone.tombstone.identity.app == app else { throw .decoding("Invalid deleted-item refusal") }
                return SyncWrite(status: 410, rev: nil, uri: nil, item: nil, current: nil, tombstone: gone.tombstone, message: message)
            }
            return SyncWrite(status: 409, rev: nil, uri: nil, item: nil, current: nil, tombstone: nil, message: message)
        }
        throw .unauthenticated("refused after renewal")
    }

    /// The revision in a write's `ETag: "<rev>"`. A proxy that compresses the answer must mark the
    /// tag weak (`W/"<rev>"`, RFC 9110 8.8.1): away from home every answer passes Cloudflare, which
    /// does, and refusing it kept an applied change pending forever (hmobile#443). The revision is
    /// the same; `If-Match` is built from the number and stays strong.
    static func writeRevision(_ tag: String) -> Int? {
        let strong = tag.hasPrefix("W/") ? tag.dropFirst(2) : tag[...]
        guard strong.count >= 3, strong.first == "\"", strong.last == "\"" else { return nil }
        let digits = strong.dropFirst().dropLast()
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    func syncResponse(_ request: URLRequest, bodyFile: URL? = nil) async throws(HMError) -> (status: Int, body: Data, headers: [String: String]) {
        do {
            let (data, response) = try await http.bounded(request) {
                if let bodyFile { try await http.session.upload(for: request, fromFile: bodyFile) }
                else { try await http.session.data(for: request) }
            }
            guard let response = response as? HTTPURLResponse else { throw HMError.transport("Missing HTTP response") }
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { out, field in
                if let key = field.key as? String { out[key.lowercased()] = String(describing: field.value) }
            }
            await http.recordWrite(request, status: response.statusCode)
            return (response.statusCode, data, headers)
        } catch let error as HMError { throw error }
        catch { throw .transport(error.localizedDescription) }
    }
}
