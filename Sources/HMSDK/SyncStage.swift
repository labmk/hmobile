import Foundation

/// Public staged-file identity. An attach action names this UUID, never a local file path.
public struct SyncStage: Sendable, Equatable, Codable {
    public let id: String
    public let sha256: String
    public let bytes: Int
    public let mime: String
    public let name: String
    public let expires: String
    public let attached: String?
}

public struct SyncStageResult: Sendable, Equatable, Codable {
    public let status: Int
    public let stage: SyncStage
}

extension AppClient {
    /// Repeat the same UUID/bytes after a lost answer. A conflict preserves the existing stage.
    public func stageFile(_ declaration: AppContract.Sync, id: String, file: URL,
                          filename: String, mime: String) async throws(HMError) -> SyncStageResult {
        let path = try stagePath(declaration, id)
        guard mime.range(of: #"^[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*$"#, options: .regularExpression) != nil else {
            throw .contract(["Invalid file media type"])
        }
        let hash: String
        do { hash = try CarriedDisk.hash(file).0 } catch { throw .transport("Cannot read staged file") }
        let body = try Multipart.file(file, filename: filename, mime: mime, targets: nil, fields: ["sha256": hash])
        defer { try? FileManager.default.removeItem(at: body.url) }
        var request = URLRequest(url: resolve(path, against: base))
        request.httpMethod = "PUT"; request.timeoutInterval = 120
        request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        let answer = try await stageResponse(request, bodyFile: body.url)
        guard [200, 201, 409].contains(answer.status) else { throw HTTP.error(answer.status, answer.body) }
        let stage: SyncStage
        if answer.status == 409 {
            struct Conflict: Decodable { let stage: SyncStage }
            stage = try HTTP.decode(Conflict.self, answer.body).stage
        } else { stage = try HTTP.decode(SyncStage.self, answer.body) }
        try validate(stage, id: id)
        if answer.status != 409 {
            guard stage.sha256 == hash, stage.bytes == (try? CarriedDisk.hash(file).1) else { throw .decoding("Staged bytes do not match the file") }
        }
        return SyncStageResult(status: answer.status, stage: stage)
    }
    public func stage(_ declaration: AppContract.Sync, id: String) async throws(HMError) -> SyncStage {
        let request = URLRequest(url: resolve(try stagePath(declaration, id), against: base))
        let answer = try await stageResponse(request)
        guard answer.status == 200 else { throw HTTP.error(answer.status, answer.body) }
        let value = try HTTP.decode(SyncStage.self, answer.body); try validate(value, id: id); return value
    }
    public func deleteStage(_ declaration: AppContract.Sync, id: String) async throws(HMError) {
        var request = URLRequest(url: resolve(try stagePath(declaration, id), against: base)); request.httpMethod = "DELETE"
        let answer = try await stageResponse(request)
        guard answer.status == 204 else { throw HTTP.error(answer.status, answer.body) }
    }
    private func stagePath(_ declaration: AppContract.Sync, _ id: String) throws(HMError) -> String {
        guard let path = declaration.stage, FileResource.relative(path), UUID(uuidString: id) != nil else {
            throw .contract(["Staging needs a declared route and a file UUID"])
        }
        return path + "/" + id
    }
    private func validate(_ stage: SyncStage, id: String) throws(HMError) {
        guard stage.id.lowercased() == id.lowercased(), stage.bytes >= 0,
              stage.sha256.count == 64, stage.sha256.allSatisfy({ "0123456789abcdef".contains($0) }),
              stage.attached == nil || stage.attached.flatMap(ItemURI.init) != nil,
              ISO8601DateFormatter().date(from: stage.expires) != nil else { throw .decoding("Invalid staged-file response") }
    }
    private func stageResponse(_ request: URLRequest, bodyFile: URL? = nil) async throws(HMError) -> (status: Int, body: Data, headers: [String: String]) {
        var token = try await auth?.accessToken()
        for attempt in 0..<2 {
            var request = request
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            request.setValue(AppLanguage.code, forHTTPHeaderField: "Accept-Language")
            let answer = try await syncResponse(request, bodyFile: bodyFile)
            if answer.status == 401, attempt == 0, let auth, let refused = token { token = try await auth.renew(after: refused); continue }
            return answer
        }
        throw .unauthenticated("refused after renewal")
    }
}
