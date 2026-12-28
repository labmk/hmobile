import CryptoKit
import Foundation

/// HMC's optional app sign-in handoff. Absent on older installations.
public struct AppSignInSupport: Decodable, Sendable, Equatable {
    public let passkeyRPID: String?
    public let appSignIn: Bool?
    public var available: Bool { appSignIn == true && !(passkeyRPID ?? "").isEmpty }
    enum CodingKeys: String, CodingKey { case passkeyRPID = "passkey_rp_id", appSignIn = "app_signin" }
}

/// One browser attempt, tied to the chosen origin. Secrets stay in memory only.
public struct WebSignIn: Sendable {
    public static let redirect = "hmobile://signin"
    public let origin: URL
    public let authorizationURL: URL
    let verifier: String
    let state: String

    public init(origin: URL) throws(HMError) {
        try self.init(origin: origin, verifier: Self.random(), state: Self.random())
    }
    init(origin: URL, verifier: String, state: String) throws(HMError) {
        guard origin.scheme == "https" || (origin.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(origin.host ?? "")),
              origin.host != nil, origin.user == nil, origin.password == nil,
              origin.query == nil, origin.fragment == nil, ["", "/"].contains(origin.path),
              (43...128).contains(verifier.count), verifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-._~".contains($0)) }), !state.isEmpty else {
            throw .contract(["Browser sign-in requires a secure HMC origin."])
        }
        self.origin = origin; self.verifier = verifier; self.state = state
        var url = URLComponents(url: origin.appendingPathComponent("_hmc/app/signin"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "redirect_uri", value: Self.redirect), URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.challenge(verifier)), URLQueryItem(name: "code_challenge_method", value: "S256")]
        authorizationURL = url.url!
    }
    public func code(from callback: URL) throws(HMError) -> String {
        guard let url = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              url.scheme == "hmobile", url.host == "signin", url.path.isEmpty,
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let items = url.queryItems, items.count == 2,
              Set(items.map(\.name)) == ["state", "code"],
              items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty, code.count <= 1024 else {
            throw .decoding("HMC sign-in returned an invalid callback. Please try again.")
        }
        return code
    }
    static func challenge(_ verifier: String) -> String { base64(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    private static func random() -> String {
        var random = SystemRandomNumberGenerator()
        return base64(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) }))
    }
    private static func base64(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

public struct PasskeyList: Decodable, Sendable {
    public struct Entry: Decodable, Sendable, Identifiable {
        public let id: String
        public let nickname: String
    }
    public let rpID: String
    public let allowed: Bool
    public let passkeys: [Entry]
    enum CodingKeys: String, CodingKey { case rpID = "rp_id", allowed, passkeys }
}

extension HMCClient {
    public func appSignInSupport() async throws(HMError) -> AppSignInSupport {
        let (status, body) = try await http.send(URLRequest(url: origin.appendingPathComponent("_hmc/version")))
        guard status == 200 else { throw HTTP.error(status, body) }
        return try HTTP.decode(AppSignInSupport.self, body)
    }
    @discardableResult
    public func finishWebSignIn(_ attempt: WebSignIn, callback: URL) async throws(HMError) -> SignIn {
        guard origin == attempt.origin else { throw .contract(["HMC address changed during sign-in."]) }
        let code = try attempt.code(from: callback)
        let (status, body) = try await http.send(.post(api("login/code"), json: ["code": code, "code_verifier": attempt.verifier, "redirect_uri": WebSignIn.redirect]))
        return try adopt(status, body)
    }
    public func passkeys() async throws(HMError) -> PasskeyList {
        try HTTP.decode(PasskeyList.self, await HTTP.authorized(URLRequest(url: api("passkeys")), auth: self, http: http))
    }
    public func renamePasskey(_ id: String, nickname: String) async throws(HMError) {
        let url = api("passkeys").appendingPathComponent(id).appendingPathComponent("rename")
        _ = try await HTTP.authorized(.post(url, json: ["nickname": nickname]), auth: self, http: http)
    }
    @discardableResult
    public func removePasskey(_ id: String) async throws(HMError) -> SignIn {
        let url = api("passkeys").appendingPathComponent(id).appendingPathComponent("delete")
        let body = try await HTTP.authorized(.post(url, json: [:]), auth: self, http: http)
        return try adopt(200, body)
    }
}
