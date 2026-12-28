import Foundation

// HMC's routing client API: ingest, send, receipts, undo, search, resolve.
//
// Built from spec §4 (contract 1.9, pinned); RoutingMockTests runs every call against mock-hmc.

/// Where a file goes. `auto` lets HMC decide (its preselection, else the person's default
/// target): the phone never carries a routing rule (silent routing).
public enum IngestTargets: Sendable, Equatable {
    case auto
    case apps([IngestTarget])

    /// The `targets` value, as a multipart field or a JSON body member.
    var wire: Any {
        switch self {
        case .auto: return "auto"
        case .apps(let targets): return targets.map { target in
            var value = ["app": target.app]
            if let hint = target.hint { value["hint"] = hint }
            if let into = target.into { value["into"] = into }
            return value
        }
        }
    }

    var field: String {
        switch self {
        case .auto: return "auto"
        case .apps:
            let d = (try? JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys])) ?? Data("[]".utf8)
            return String(decoding: d, as: UTF8.self)
        }
    }
}

public struct IngestTarget: Sendable, Equatable, Codable {
    public let app: String
    public let hint: String?
    public let into: String?
    public init(app: String, hint: String? = nil, into: String? = nil) { self.app = app; self.hint = hint; self.into = into }
}

/// An app the file could go to, for a person choosing by hand (HMC's send table).
public struct IngestOption: Sendable, Equatable, Codable {
    public let app: String
    public let label: String
    public let hints: [String]
    public let into: [String]?
    public let intoOnly: Bool?
    enum CodingKeys: String, CodingKey { case app, label, hints, into, intoOnly = "into_only" }
    public init(app: String, label: String, hints: [String], into: [String]? = nil, intoOnly: Bool? = nil) {
        self.app = app; self.label = label; self.hints = hints; self.into = into; self.intoOnly = intoOnly
    }
}

/// `POST ingest` without targets: the file is held by HMC until `send` or `discard`, a day at most.
public struct Spooled: Sendable, Equatable, Codable {
    public let spool: String
    public let sha256: String
    public let preselected: [IngestTarget]
    /// HMC's effective automatic routes (1.19), independent of workflow preselection.
    /// Nil from older servers; offered targets must never be used to guess a fallback.
    public let automatic: [IngestTarget]?
    public let targets: [IngestOption]

    public func automaticTargets(adding hint: String) -> IngestTargets {
        guard let automatic else { return .auto }
        return .apps(automatic.map { target in
            let allowed = targets.contains { $0.app == target.app && $0.hints.contains(hint) }
            guard allowed, target.hint == nil || target.hint == "" else { return target }
            return IngestTarget(app: target.app, hint: hint, into: target.into)
        })
    }
}

/// One delivery in HMC's ledger. A client reads these fields only and ignores any other.
public struct Receipt: Sendable, Equatable, Decodable, Identifiable {
    public enum Result: Sendable, Equatable, Decodable {
        case pending, delivered, duplicate, refused, failed, undone
        /// A value a newer HMC added; shown as text, never treated as final.
        case other(String)

        public init(from d: Decoder) throws {
            let s = try d.singleValueContainer().decode(String.self)
            switch s {
            case "pending": self = .pending
            case "delivered": self = .delivered
            case "duplicate": self = .duplicate
            case "refused": self = .refused
            case "failed": self = .failed
            case "undone": self = .undone
            default: self = .other(s)
            }
        }

        /// Nothing more will happen to it without the person.
        public var isFinal: Bool {
            switch self {
            case .pending, .other: return false
            default: return true
            }
        }
    }

    public let id: Int
    public let parent: Int?
    public let recovers: Int?
    public let at: Int
    public let sha256: String?
    public let filename: String
    public let app: String
    public let hint: String?
    public let uri: String?
    public let label: String?
    public let via: String
    public let result: Result
    public let detail: String
    /// What the client sent as `source` (1.10, proposed in hmkit#218); nil before, or for none.
    public let source: String?
    public let bytes: Int?

    /// An automatic copy (`classify` above threshold), made by HMC after the delivery to `parent`.
    public var isAutomaticCopy: Bool { via == "auto" }
}

/// One live receipt of the caller in HMC's upload index (1.10, proposed in hmkit#218 with the
/// Android requests of comment 6496). Not pinned yet: decoding is lenient and every caller treats
/// a 404 as "this HMC has no index" and carries on as 1.9.
public struct IndexRow: Sendable, Equatable, Decodable {
    /// What the client sent with the file; nil for a file sent before 1.10.
    public let source: String?
    public let sha256: String
    public let bytes: Int?
    /// `live` while any receipt of the content is live (1.11); nil from an HMC before 1.11.
    public let result: String?

    public init(source: String?, sha256: String, bytes: Int?, result: String? = nil) {
        self.source = source; self.sha256 = sha256; self.bytes = bytes; self.result = result
    }
}

/// spec §11: a cross-app row names its item.
public struct ItemRef: Sendable, Equatable, Decodable {
    public let app: String
    public let uri: String
    public let label: String
}

public struct SearchRow: Sendable, Equatable, Decodable {
    public let from: ItemRef
    public let snippet: String?
    /// The app's own; never compared across apps (spec §11).
    public let score: Double?
}

/// One app's answer. `status` is `ok`, `late` (past HMC's deadline) or `HTTP <code>`.
public struct SearchApp: Sendable, Equatable, Decodable {
    public let app: String
    public let label: String
    public let status: String
    public let rows: [SearchRow]
    public let partial: Bool

    public var answered: Bool { status == "ok" }
}

public struct SearchAnswer: Sendable, Equatable, Decodable {
    public let q: String
    public let apps: [SearchApp]
}

public struct AppSearchAnswer: Sendable, Equatable, Decodable {
    public let rows: [SearchRow]
    public let partial: Bool
}

extension AppClient {
    public func search(_ q: String, at path: String) async throws(HMError) -> AppSearchAnswer {
        try HTTP.decode(AppSearchAnswer.self, try await send("GET", path, query: ["q": q]).1)
    }
}

/// spec §4 (1.8): `url` is absolute from HMC's origin.
public struct Resolved: Sendable, Equatable, Decodable {
    public let uri: String
    public let label: String
    public let url: String
    public let kind: String
    public let app: String
}

extension HMCClient {
    /// Spool one file and get HMC's preselection back (the send table's first step).
    public func ingest(file: URL, filename: String, mime: String,
                       progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws(HMError) -> Spooled {
        let body = try Multipart.file(file, filename: filename, mime: mime, targets: nil)
        defer { try? FileManager.default.removeItem(at: body.url) }
        return try HTTP.decode(Spooled.self, try await upload(body, progress: progress))
    }

    /// Send one file at once. With `.auto`, HMC routes it silently.
    public func ingest(file: URL, filename: String, mime: String, targets: IngestTargets, taken: String? = nil,
                       place: String? = nil, overwrite: IngestOverwrite = .none, source: String? = nil,
                       progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws(HMError) -> [Receipt] {
        var metadata = IngestPlace.fields(place: place, overwrite: overwrite)
        metadata["source"] = source
        metadata["taken"] = taken
        return try await ingest(file: file, filename: filename, mime: mime, targets: targets, metadata: metadata, progress: progress)
    }

    /// Sends explicit contract §11 metadata as received from another client or stored record.
    /// HMC validates the combinations and values, just as with the typed overload.
    public func ingest(file: URL, filename: String, mime: String, targets: IngestTargets,
                       metadata: [String: String],
                       progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws(HMError) -> [Receipt] {
        let allowed = Set(["source", "taken", "place", "overwrite", "overwrite_manual"])
        guard Set(metadata.keys).isSubset(of: allowed) else { throw .contract(["Unknown ingest metadata field"]) }
        let body = try Multipart.file(file, filename: filename, mime: mime, targets: targets, fields: metadata)
        defer { try? FileManager.default.removeItem(at: body.url) }
        return try Self.receipts(from: try await upload(body, progress: progress))
    }

    public func send(spool: String, targets: IngestTargets) async throws(HMError) -> [Receipt] {
        var r = URLRequest(url: api("ingest/" + Self.segment(spool) + "/send"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["targets": targets.wire])
        return try Self.receipts(from: try await HTTP.authorized(r, auth: self, http: http))
    }

    public func discard(spool: String) async throws(HMError) {
        var r = URLRequest(url: api("ingest/" + Self.segment(spool)))
        r.httpMethod = "DELETE"
        _ = try await HTTP.authorized(r, auth: self, http: http)
    }

    public struct ReceiptPage: Sendable, Decodable {
        public let receipts: [Receipt]
        public let next: Int?
    }

    /// The caller's own receipts, newest first, using the cursor returned by HMC.
    public func receiptPage(app: String? = nil, via: String? = nil,
                            before: Int? = nil, limit: Int? = nil,
                            result: String? = nil, query: String? = nil) async throws(HMError) -> ReceiptPage {
        var c = URLComponents(url: api("receipts"), resolvingAgainstBaseURL: false)!
        let q = [("app", app), ("via", via), ("before", before.map(String.init)),
                 ("limit", limit.map(String.init)), ("result", result), ("q", query)]
            .compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        if !q.isEmpty { c.queryItems = q }
        return try HTTP.decode(ReceiptPage.self, await HTTP.authorized(URLRequest(url: c.url!), auth: self, http: http))
    }

    public func receipts(app: String? = nil, via: String? = nil, before: Int? = nil, limit: Int? = nil) async throws(HMError) -> [Receipt] {
        try await receiptPage(app: app, via: via, before: before, limit: limit).receipts
    }

    /// Up to `pages` pages of receipts, newest first. A page that does not move past the last one
    /// (a 1.9 HMC ignoring `before`) ends it.
    public func receipts(pages: Int, limit: Int = 1000) async throws(HMError) -> [Receipt] {
        var out = try await receipts(limit: limit)
        for _ in 1..<max(pages, 1) {
            guard out.count % limit == 0, let last = out.last?.id else { break }
            let next = try await receipts(before: last, limit: limit)
            guard let first = next.first, first.id < last else { break }
            out += next
        }
        return out
    }

    public struct SourcePage: Sendable, Decodable {
        public let sources: [IndexRow]
        public let next: String?
    }

    public func sourcePage(prefix: String? = nil, since: String? = nil, after: String? = nil,
                           limit: Int? = nil) async throws(HMError) -> SourcePage {
        var c = URLComponents(url: api("ingest/sources"), resolvingAgainstBaseURL: false)!
        let q = [("prefix", prefix), ("since", since), ("after", after), ("limit", limit.map(String.init))]
            .compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        if !q.isEmpty { c.queryItems = q }
        return try HTTP.decode(SourcePage.self, await HTTP.authorized(URLRequest(url: c.url!), auth: self, http: http))
    }

    /// Nil on a server that does not offer the index. A malformed walk cannot prove an item is absent.
    public func uploadIndex(prefix: String? = nil, since: String? = nil, limit: Int? = nil) async throws(HMError) -> [IndexRow]? {
        var rows: [IndexRow] = [], after: String?
        var seen = Set<String>()
        for _ in 0..<10_000 {
            let page: SourcePage
            do { page = try await sourcePage(prefix: prefix, since: since, after: after, limit: limit) }
            catch .http(404, _) where after == nil { return nil }
            rows += page.sources
            guard let next = page.next else { return rows }
            guard seen.insert(next).inserted else { throw .contract(["Upload index repeated its cursor"]) }
            after = next
        }
        throw .contract(["Upload index exceeded its page limit"])
    }

    public struct ClaimResult: Sendable, Decodable {
        public let claimed: [String]
        public let unknown: [String]
        private enum CodingKeys: String, CodingKey { case claimed, unknown }

        init(claimed: [String], unknown: [String]) { self.claimed = claimed; self.unknown = unknown }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            claimed = try values.decode([String].self, forKey: .claimed)
            unknown = try values.decodeIfPresent([String].self, forKey: .unknown) ?? []
        }
    }

    /// Records a source against its existing live receipt, in batches of no more than 500.
    public func claimResult(_ items: [(sha256: String, source: String)]) async throws(HMError) -> ClaimResult {
        var claimed: [String] = [], unknown: [String] = []
        for start in stride(from: 0, to: items.count, by: 500) {
            let part = items[start..<min(start + 500, items.count)].map { ["sha256": $0.sha256, "source": $0.source] }
            var r = URLRequest(url: api("ingest/claim"))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["items": part])
            let result = try HTTP.decode(ClaimResult.self, await HTTP.authorized(r, auth: self, http: http))
            claimed += result.claimed
            unknown += result.unknown
        }
        return ClaimResult(claimed: claimed, unknown: unknown)
    }

    public func claim(_ items: [(sha256: String, source: String)]) async throws(HMError) -> Set<String> {
        Set(try await claimResult(items).claimed)
    }

    /// Removes the item from its app; the receipt becomes `undone`. 403 when the app keeps it.
    @discardableResult
    public func undo(receipt id: Int) async throws(HMError) -> String {
        var r = URLRequest(url: api("receipts/\(id)/undo"))
        r.httpMethod = "POST"
        struct R: Decodable { let result: String }
        return try HTTP.decode(R.self, try await HTTP.authorized(r, auth: self, http: http)).result
    }

    public enum ReceiptRecovery: Sendable {
        case linked(original: Int, by: Int, state: String)
        case refused(reason: String)
    }

    /// Correlates two existing receipts. Repeating the same pair reads its current state.
    public func recoverReceipt(_ original: Int, by copy: Int) async throws(HMError) -> ReceiptRecovery {
        var r = URLRequest(url: api("receipts/\(original)/recovery"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("{\"by\":\(copy)}".utf8)
        let (status, data) = try await HTTP.authorizedWithStatus(r, auth: self, http: http, additionalStatus: 409)
        if status == 409 {
            struct Refusal: Decodable { let error: String }
            return .refused(reason: try HTTP.decode(Refusal.self, data).error)
        }
        struct Link: Decodable {
            let original: Int
            let by: Int
            let state: String
        }
        let link = try HTTP.decode(Link.self, data)
        return .linked(original: link.original, by: link.by, state: link.state)
    }

    public func search(_ q: String) async throws(HMError) -> SearchAnswer {
        var c = URLComponents(url: api("search"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        return try HTTP.decode(SearchAnswer.self, try await HTTP.authorized(URLRequest(url: c.url!), auth: self, http: http))
    }

    public func resolve(uri: String, timeout: TimeInterval = 60) async throws(HMError) -> Resolved {
        var c = URLComponents(url: api("resolve"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "uri", value: uri)]
        return try HTTP.decode(Resolved.self, try await HTTP.authorized(URLRequest(url: c.url!, timeoutInterval: timeout), auth: self, http: http))
    }

    /// A ready request for a **background** upload task: iOS uploads `body` from the file even
    /// after the app is suspended, so the bearer token is attached now and is never renewed in
    /// flight. A task that starts after the token's life answers 401; the caller re-queues it.
    /// `bodyFile` is where the multipart body goes (a temporary file when nil): a queue keeps it
    /// in its own directory, which iOS does not purge while the task waits to start.
    /// `source` is recorded on HMC's receipts (1.10); send it only to an HMC known to have the index.
    public func backgroundIngest(file: URL, filename: String, mime: String, targets: IngestTargets? = .auto,
                                 source: String? = nil, taken: String? = nil, place: String? = nil,
                                 bodyFile: URL? = nil) async throws(HMError) -> (request: URLRequest, body: URL) {
        let body = try Multipart.file(file, filename: filename, mime: mime, targets: targets, source: source, taken: taken, out: bodyFile,
                                      fields: IngestPlace.fields(place: place, overwrite: .none))
        var r = URLRequest(url: api("ingest"))
        r.httpMethod = "POST"
        r.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        return (r, body.url)
    }

    /// The second stage uses the same durable background transport as the file upload.
    public func backgroundSend(spool: String, targets: IngestTargets,
                               bodyFile: URL) async throws(HMError) -> (request: URLRequest, body: URL) {
        do {
            try JSONSerialization.data(withJSONObject: ["targets": targets.wire]).write(to: bodyFile, options: .atomic)
        } catch { throw .transport("cannot write send body") }
        var r = URLRequest(url: api("ingest/" + Self.segment(spool) + "/send"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        return (r, bodyFile)
    }

    public nonisolated static func spoolAnswer(status: Int, body: Data) throws(HMError) -> Spooled {
        guard (200..<300).contains(status) else { throw HTTP.error(status, body) }
        return try HTTP.decode(Spooled.self, body)
    }

    /// Reads a finished background ingest's answer.
    public nonisolated static func ingestAnswer(status: Int, body: Data) throws(HMError) -> [Receipt] {
        guard (200..<300).contains(status) else { throw HTTP.error(status, body) }
        return try receipts(from: body)
    }

    // MARK: internals

    private func upload(_ body: Multipart.Body, progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws(HMError) -> Data {
        var r = URLRequest(url: api("ingest"))
        r.httpMethod = "POST"
        r.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        return try await HTTP.authorized(r, auth: self, http: http, bodyFile: body.url, progress: progress)
    }

    nonisolated static func receipts(from d: Data) throws(HMError) -> [Receipt] {
        struct R: Decodable { let receipts: [Receipt] }
        return try HTTP.decode(R.self, d).receipts
    }

    /// A spool id is HMC's own token; anything that could add a path segment is refused here
    /// and sent as `-`, which HMC answers 404.
    nonisolated static func segment(_ s: String) -> String {
        let ok = !s.isEmpty && s != "." && s != ".." && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        return ok ? s : "-"
    }
}

/// `multipart/form-data` written to a temporary file, never held in memory: a background
/// upload task needs a file, and a video or a scan can be larger than a phone wants to hold.
enum Multipart {
    struct Body { let url: URL; let contentType: String }

    static func file(_ src: URL, filename: String, mime: String, targets: IngestTargets?, source: String? = nil,
                     taken: String? = nil, out: URL? = nil, fields: [String: String] = [:]) throws(HMError) -> Body {
        let boundary = "hm-" + UUID().uuidString
        let out = out ?? FileManager.default.temporaryDirectory.appendingPathComponent("hm-ingest-\(UUID().uuidString).multipart")
        do {
            guard FileManager.default.createFile(atPath: out.path, contents: nil),
                  let w = try? FileHandle(forWritingTo: out) else { throw HMError.transport("cannot write \(out.lastPathComponent)") }
            defer { try? w.close() }
            var head = ""
            for key in fields.keys.sorted() {
                guard let value = fields[key], !value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) else {
                    throw HMError.contract(["Invalid multipart field"])
                }
                head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(key))\"\r\n\r\n\(value)\r\n"
            }
            if let targets {
                head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"targets\"\r\n\r\n\(targets.field)\r\n"
            }
            // By unicode scalar, as in `quoted`: a line break would end the part early.
            if let source, !source.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) {
                head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"source\"\r\n\r\n\(source)\r\n"
            }
            // 1.55: sent as given. HMC answers 400 to a malformed one (SDK case routing.ingest-taken),
            // so a caller's bad value surfaces instead of vanishing; IngestTaken.string makes a good one.
            if let taken {
                guard !taken.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) else { throw HMError.contract(["Invalid taken"]) }
                head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"taken\"\r\n\r\n\(taken)\r\n"
            }
            head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(quoted(filename))\"\r\n"
            head += "Content-Type: \(mime)\r\n\r\n"
            try w.write(contentsOf: Data(head.utf8))
            let r = try FileHandle(forReadingFrom: src)
            defer { try? r.close() }
            while let chunk = try r.read(upToCount: 1 << 20), !chunk.isEmpty { try w.write(contentsOf: chunk) }
            try w.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        } catch let e as HMError {
            try? FileManager.default.removeItem(at: out)
            throw e
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw .transport("multipart: \(error.localizedDescription)")
        }
        return Body(url: out, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    /// A filename in a part header: no quote, no backslash, no control character, nothing to end
    /// the header early. By unicode scalar, not Character: Swift reads "\r\n" as one Character,
    /// so a Character test lets a bare "\r" or "\n" through.
    static func quoted(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars { out.append(u == "\"" || u == "\\" || u.properties.generalCategory == .control ? "_" : u) }
        return String(out)
    }
}

/// `overwrite` and `overwrite_manual` on `POST ingest` (contract 1.56, spec §11): whether the
/// sent `taken` and `place` replace what the item holds. `.manual` also replaces a date or place a
/// person set by hand in the app; HMC refuses `overwrite_manual` without `overwrite`, so the two
/// are one choice here and the refused combination cannot be built.
public enum IngestOverwrite: Sendable, Equatable {
    case none, machine, manual
}

/// `place` on `POST ingest` (contract 1.56, spec §11): where the file was made as the sender
/// knows it, `<lat>,<lon>` in decimal degrees with `.` as the decimal point. Sent as given, as
/// `taken` is: HMC answers 400 to a malformed one (SDK case routing.ingest-overwrite).
public enum IngestPlace {
    /// POSIX formatting, so a comma-decimal locale cannot turn `48.8566` into `48,8566`.
    public static func string(latitude: Double, longitude: Double) -> String {
        String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
    }
    static func fields(place: String?, overwrite: IngestOverwrite) -> [String: String] {
        var out: [String: String] = [:]
        if let place { out["place"] = place }
        if overwrite != .none { out["overwrite"] = "1" }
        if overwrite == .manual { out["overwrite_manual"] = "1" }
        return out
    }
}

/// `taken` on `POST ingest` (contract 1.55, spec §11): when the file was made as the sender knows
/// it. The app keeps it only where the file carries no date of its own (a screenshot, a PNG, a
/// JPEG without EXIF), so such files stop sorting under the upload day (hmobile#193).
public enum IngestTaken {
    /// ISO 8601 with the device's offset, e.g. `2020-03-23T15:40:36+01:00`. POSIX locale and the
    /// Gregorian calendar, so a Buddhist or Japanese calendar setting on the phone cannot change
    /// the year, and a 12-hour setting cannot change the hour.
    public static func string(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxxxx"
        return f.string(from: date)
    }
}
