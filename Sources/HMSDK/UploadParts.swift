import Foundation

// Uploads in parts (contract 1.59, `parts_above` 1.60, hmobile#266). A file over the household's
// `parts_above` is announced with `POST ingest/uploads`, sent as fixed-length `PUT`s of
// `part_bytes` (the answer's, never `GET apps`': the setting may change meanwhile), and joined
// with `complete`, which is then the same ingest as one `POST ingest`. Every part and the
// `complete` are plain requests with a fixed body, so a background session carries them from a
// file while the app is suspended, and a dropped part costs that part only.

/// HMC's answer to announcing a file (`POST ingest/uploads`).
public struct PartUpload: Sendable, Equatable, Codable {
    public let upload: String
    public let partBytes: Int
    public let expires: String
    enum CodingKeys: String, CodingKey { case upload, partBytes = "part_bytes", expires }
    public init(upload: String, partBytes: Int, expires: String) {
        self.upload = upload; self.partBytes = partBytes; self.expires = expires
    }
    /// `ceil(bytes / part_bytes)`: the last part is the remainder.
    public func count(_ bytes: Int) -> Int { partBytes > 0 ? (bytes + partBytes - 1) / partBytes : 0 }
    /// Part `n`'s byte range in a file of `bytes`.
    public func range(_ n: Int, of bytes: Int) -> Range<Int> { min(n * partBytes, bytes)..<min((n + 1) * partBytes, bytes) }
}

/// What HMC holds of an upload (`GET ingest/uploads/<upload>`).
public struct PartStatus: Sendable, Equatable, Codable {
    public let bytes: Int
    public let partBytes: Int
    public let received: [Int]
    public let expires: String
    enum CodingKeys: String, CodingKey { case bytes, partBytes = "part_bytes", received, expires }
}

/// `complete` answered 409: these parts are not on HMC.
public struct PartsMissing: Sendable, Equatable, Decodable { public let missing: [Int] }

/// The fields `complete` takes besides the file: `POST ingest`'s, as JSON.
public struct PartFields: Sendable, Equatable {
    public var targets: IngestTargets?
    public var source: String?
    public var taken: String?
    public var place: String?
    public var overwrite: IngestOverwrite
    public init(targets: IngestTargets? = nil, source: String? = nil, taken: String? = nil, place: String? = nil, overwrite: IngestOverwrite = .none) {
        self.targets = targets; self.source = source; self.taken = taken; self.place = place; self.overwrite = overwrite
    }
    var json: [String: Any] {
        var out: [String: Any] = IngestPlace.fields(place: place, overwrite: overwrite)
        if let targets { out["targets"] = targets.wire }
        if let source { out["source"] = source }
        if let taken { out["taken"] = taken }
        return out
    }
}

extension HMCClient {
    /// Delivers a foreground file to its chosen targets, following the current Home upload limit.
    public func ingest(file: URL, filename: String, mime: String, targets: IngestTargets,
                       limit: Home.UploadLimit?, progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws(HMError) -> [Receipt] {
        guard let limit else {
            return try await ingest(file: file, filename: filename, mime: mime, targets: targets, progress: progress)
        }
        guard let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw .transport(translated("Could not read the upload size."))
        }
        guard let split = limit.splitAbove, bytes > split else {
            guard bytes <= limit.maxBytes else { throw .transport(translated("File exceeds the upload limit.")) }
            return try await ingest(file: file, filename: filename, mime: mime, targets: targets, progress: progress)
        }
        guard limit.hmcMaxBytes.map({ bytes <= $0 }) ?? true else { throw .transport(translated("File exceeds the upload limit.")) }
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw .transport(translated("Could not read the upload file.")) }
        defer { try? handle.close() }
        let plan = try await startUpload(bytes: bytes, sha256: UploadQueue.sha256(file), name: filename, type: mime)
        do throws(HMError) {
            guard plan.partBytes > 0 else { throw .transport(translated("HMC returned an invalid upload part size.")) }
            for index in 0..<plan.count(bytes) {
                let range = plan.range(index, of: bytes)
                guard let data = try? handle.read(upToCount: range.count), data.count == range.count else {
                    throw .transport(translated("Upload file ended before the last part."))
                }
                try await putPart(plan.upload, index, data)
                progress?(TransferProgress(sent: Int64(range.upperBound), total: Int64(bytes)))
            }
        } catch {
            try? await cancelUpload(plan.upload)
            throw error
        }
        return try Self.receipts(from: await completeUpload(plan.upload, fields: PartFields(targets: targets)))
    }

    /// Announces a file that goes in parts: its length, sha256, name and media type.
    public func startUpload(bytes: Int, sha256: String, name: String, type: String) async throws(HMError) -> PartUpload {
        var r = URLRequest(url: api("ingest/uploads"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["bytes": bytes, "sha256": sha256, "name": name, "type": type])
        return try HTTP.decode(PartUpload.self, try await HTTP.authorized(r, auth: self, http: http))
    }

    /// Sends part `n` from memory (tests, small files). A part sent again replaces it.
    public func putPart(_ upload: String, _ n: Int, _ data: Data) async throws(HMError) {
        var r = Self.partRequest(api(Self.partPath(upload, n)))
        r.httpBody = data
        _ = try await HTTP.authorized(r, auth: self, http: http)
    }

    public func uploadStatus(_ upload: String) async throws(HMError) -> PartStatus {
        try HTTP.decode(PartStatus.self, try await HTTP.authorized(URLRequest(url: api("ingest/uploads/" + Self.segment(upload))), auth: self, http: http))
    }

    /// Joins the parts. With targets it answers receipts, without them a spool, as `POST ingest`.
    public func completeUpload(_ upload: String, fields: PartFields) async throws(HMError) -> Data {
        var r = Self.completeRequest(api("ingest/uploads/" + Self.segment(upload) + "/complete"))
        r.httpBody = try? JSONSerialization.data(withJSONObject: fields.json)
        return try await HTTP.authorized(r, auth: self, http: http)
    }

    public func cancelUpload(_ upload: String) async throws(HMError) {
        var r = URLRequest(url: api("ingest/uploads/" + Self.segment(upload)))
        r.httpMethod = "DELETE"
        _ = try await HTTP.authorized(r, auth: self, http: http)
    }

    /// A ready request for a **background** part: `range` of `file` is copied to `bodyFile`, which
    /// iOS uploads even after the app is suspended. The token is attached now (as
    /// `backgroundIngest`); one part is far under its 15 minutes.
    public func backgroundPart(_ upload: String, _ n: Int, file: URL, range: Range<Int>,
                               bodyFile: URL) async throws(HMError) -> (request: URLRequest, body: URL) {
        do {
            let h = try FileHandle(forReadingFrom: file)
            defer { try? h.close() }
            try h.seek(toOffset: UInt64(range.lowerBound))
            let data = try h.read(upToCount: range.count) ?? Data()
            guard data.count == range.count else { throw HMError.transport("staged file is shorter than part \(n)") }
            try data.write(to: bodyFile, options: .atomic)
        } catch let e as HMError { throw e } catch { throw .transport("cannot write part \(n)") }
        var r = Self.partRequest(api(Self.partPath(upload, n)))
        r.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        return (r, bodyFile)
    }

    /// `complete` as an upload task with a small JSON body file: a background session takes no
    /// data tasks, and the wake handler that starts it may be suspended before it answers.
    public func backgroundComplete(_ upload: String, fields: PartFields,
                                   bodyFile: URL) async throws(HMError) -> (request: URLRequest, body: URL) {
        do { try JSONSerialization.data(withJSONObject: fields.json).write(to: bodyFile, options: .atomic) }
        catch { throw .transport("cannot write complete body") }
        var r = Self.completeRequest(api("ingest/uploads/" + Self.segment(upload) + "/complete"))
        r.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        return (r, bodyFile)
    }

    nonisolated static func partPath(_ upload: String, _ n: Int) -> String { "ingest/uploads/" + segment(upload) + "/parts/\(n)" }
    nonisolated static func partRequest(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "PUT"
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return r
    }
    nonisolated static func completeRequest(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }
}
