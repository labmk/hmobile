import CryptoKit
import Foundation

public struct PhotoCorrectionFinding: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let uri: String
    public let sha256: String
    public let kind: String
    public let confidence: Double
    public let review: Bool
    public let correctable: Bool
    public let auto: Bool
    public let state: String
}

public struct PhotoCorrectionFindings: Codable, Sendable {
    public let items: [PhotoCorrectionFinding]
    public let next: String?
}

public struct PhotoVersion: Codable, Equatable, Sendable {
    public let id: Int
    public let uri: String
    public let sha256: String
    public let corrected: String?
    public let at: String
}

public struct PhotoVersions: Codable, Sendable {
    public let versions: [PhotoVersion]
    public let next: String?
}

public enum PhotoVersionImage: Sendable {
    case png(Data)
    case changed
}

extension AppClient {
    public func correctionFindings(state: String? = nil, uri: String? = nil, after: Int? = nil,
                                   limit: Int? = nil, using declaration: PhotoSyncDeclaration) async throws(HMError) -> PhotoCorrectionFindings {
        let reply = try await correctionRead("corrections", query: [
            ("state", state), ("uri", uri), ("after", after.map(String.init)), ("limit", limit.map(String.init))
        ], using: declaration)
        guard reply.status == 200 else { throw HTTP.error(reply.status, reply.body) }
        return try HTTP.decode(PhotoCorrectionFindings.self, reply.body)
    }

    public func correctionPreview(id: Int, after: Bool, using declaration: PhotoSyncDeclaration) async throws(HMError) -> Data {
        guard id > 0 else { throw .contract(["Invalid photo finding identifier"]) }
        let reply = try await correctionRead("corrections/\(id)/preview", query: [("side", after ? "after" : "before")], using: declaration)
        guard reply.status == 200 else { throw HTTP.error(reply.status, reply.body) }
        return try readCorrectionPNG(reply)
    }

    public func decideCorrections(_ decisions: [JSONValue], key: String,
                                  using declaration: PhotoSyncDeclaration) async throws(HMError) -> JSONValue {
        try correctionCapability(declaration)
        return try await photoSyncPost("corrections/decide", fields: ["decisions": .array(decisions)], key: key, using: declaration)
    }

    public func acceptCorrectionsAbove(_ confidence: Double, uris: [String]? = nil, key: String,
                                       using declaration: PhotoSyncDeclaration) async throws(HMError) -> JSONValue {
        try correctionCapability(declaration)
        guard (0...1).contains(confidence) else { throw .contract(["Invalid minimum correction confidence"]) }
        var body: [String: JSONValue] = ["min_confidence": .number(confidence)]
        if let uris { body["uris"] = .array(uris.map(JSONValue.string)) }
        return try await photoSyncPost("corrections/accept-above", fields: body, key: key, using: declaration)
    }

    public func photoVersions(after: Int? = nil, limit: Int? = nil,
                              using declaration: PhotoSyncDeclaration) async throws(HMError) -> PhotoVersions {
        let reply = try await correctionRead("versions", query: [
            ("after", after.map(String.init)), ("limit", limit.map(String.init))
        ], using: declaration)
        guard reply.status == 200 else { throw HTTP.error(reply.status, reply.body) }
        return try HTTP.decode(PhotoVersions.self, reply.body)
    }

    public func photoVersionImage(uri: String, corrected: String,
                                  using declaration: PhotoSyncDeclaration) async throws(HMError) -> PhotoVersionImage {
        guard ItemURI(uri) != nil, photoDigest(corrected) else { throw .contract(["Invalid corrected version identity"]) }
        let reply = try await correctionRead("versions/file", query: [("uri", uri), ("corrected", corrected)], using: declaration)
        if reply.status == 404, (try? HTTP.decode(JSONValue.self, reply.body))?["error"]?.string == "changed" { return .changed }
        guard reply.status == 200 else { throw HTTP.error(reply.status, reply.body) }
        let png = try readCorrectionPNG(reply)
        guard reply.headers["etag"] == "\"\(corrected)\"",
              SHA256.hash(data: png).map({ String(format: "%02x", $0) }).joined() == corrected else {
            throw .decoding("The corrected image does not match the requested version")
        }
        return .png(png)
    }

    private typealias CorrectionReply = (status: Int, body: Data, headers: [String: String])

    private func correctionCapability(_ declaration: PhotoSyncDeclaration) throws(HMError) {
        guard declaration.corrections == true else { throw .contract(["HMFoto does not offer photo corrections"]) }
    }

    private func correctionRead(_ path: String, query: [(String, String?)],
                                using declaration: PhotoSyncDeclaration) async throws(HMError) -> CorrectionReply {
        try correctionCapability(declaration)
        let endpoint = try photoSyncURL(path, using: declaration)
        guard let auth, var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: true) else {
            throw .unauthenticated("Photo corrections require an account")
        }
        let params = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        if !params.isEmpty { url.queryItems = params }
        guard let target = url.url else { throw .contract(["Invalid photo correction URL"]) }
        var request = URLRequest(url: target)
        request.timeoutInterval = 120
        var token = try await auth.accessToken()
        for attempt in 0..<2 {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let reply = try await syncResponse(request)
            if reply.status != 401 || attempt == 1 { return reply }
            token = try await auth.renew(after: token)
        }
        throw .unauthenticated("Photo corrections require an account")
    }

    private func readCorrectionPNG(_ reply: CorrectionReply) throws(HMError) -> Data {
        guard reply.headers["content-type"]?.split(separator: ";").first?.lowercased() == "image/png",
              reply.body.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw .decoding("HMFoto did not return a PNG")
        }
        return reply.body
    }
}

func photoDigest(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
