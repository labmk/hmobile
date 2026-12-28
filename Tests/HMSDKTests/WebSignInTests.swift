import Foundation
import Testing
@testable import HMSDK

private final class SignInWire: URLProtocol, @unchecked Sendable {
    struct Sent: Sendable { let path: String; let body: [String: String]; let authorization: String? }
    static let lock = NSLock()
    nonisolated(unsafe) private static var log: [Sent] = []
    nonisolated(unsafe) private static var refusal = false
    static var sent: [Sent] { lock.withLock { log } }
    static func reset(refuse: Bool = false) { lock.withLock { log = []; refusal = refuse } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 2048)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(contentsOf: buffer.prefix(n)) }
        }
        let path = request.url!.path
        let refuse = Self.lock.withLock {
            Self.log.append(.init(path: path, body: (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:], authorization: request.value(forHTTPHeaderField: "Authorization")))
            return Self.refusal
        }
        let token = path.hasSuffix("/delete") ? "replacement" : "initial"
        let pair = "{\"token_type\":\"Bearer\",\"access_token\":\"\(token)\",\"refresh_token\":\"refresh-\(token)\",\"expires_in\":900,\"user\":\"alice\"}"
        let body: String
        let status: Int
        switch path {
        case "/_hmc/version": body = #"{"app_signin":true,"passkey_rp_id":"example.invalid"}"#; status = 200
        case "/_hmc/api/passkeys": body = #"{"rp_id":"example.invalid","allowed":true,"passkeys":[{"id":"invented-key","nickname":"Invented phone","created":1,"last_used":null}]}"#; status = 200
        case "/_hmc/api/passkeys/invented-key/rename": body = ""; status = 204
        case "/_hmc/api/passkeys/invented-key/delete": body = pair; status = 200
        case "/_hmc/api/login/code": body = refuse ? #"{"error":"Invented expired code"}"# : pair; status = refuse ? 400 : 200
        case "/_hmc/api/me": body = #"{"sub":"alice","exp":9999999999}"#; status = 200
        default: body = #"{"error":"unexpected path"}"#; status = 404
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct WebSignInTests {
    static let origin = URL(string: "https://hmc.example.invalid")!
    private static func client(_ store: MemoryCredentialStore) -> HMCClient {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [SignInWire.self]
        return HMCClient(origin: origin, store: store, session: URLSession(configuration: configuration))
    }
    private static func callback(_ attempt: WebSignIn) -> URL {
        URL(string: "hmobile://signin?state=\(attempt.state)&code=invented-code")!
    }
    @Test func challengeMatchesRFC7636AndEachAttemptIsFresh() throws {
        #expect(WebSignIn.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let a = try WebSignIn(origin: Self.origin), b = try WebSignIn(origin: Self.origin)
        #expect(a.verifier.count == 43 && a.state.count == 43)
        #expect(a.verifier != b.verifier && a.state != b.state)
        let query = try #require(URLComponents(url: a.authorizationURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first { $0.name == "code_challenge_method" }?.value == "S256")
        #expect(query.first { $0.name == "redirect_uri" }?.value == WebSignIn.redirect)
        #expect(query.first { $0.name == "code_challenge" }?.value == WebSignIn.challenge(a.verifier))
        #expect(!a.authorizationURL.absoluteString.contains(a.verifier))
    }
    @Test func invalidCallbacksNeverReachTheExchange() async throws {
        SignInWire.reset(); let store = MemoryCredentialStore(), client = Self.client(store)
        let attempt = try WebSignIn(origin: Self.origin)
        let valid = Self.callback(attempt).absoluteString
        for url in [valid.replacingOccurrences(of: "hmobile:", with: "other:"), valid.replacingOccurrences(of: "signin?", with: "signin/path?"), valid + "&state=again", valid + "#fragment", "hmobile://signin?code=x&state=wrong", "hmobile://elsewhere?code=x&state=\(attempt.state)"] {
            await #expect(throws: HMError.self) { try await client.finishWebSignIn(attempt, callback: URL(string: url)!) }
        }
        let another = try WebSignIn(origin: URL(string: "https://other.invalid")!)
        await #expect(throws: HMError.self) { try await client.finishWebSignIn(another, callback: Self.callback(another)) }
        #expect(SignInWire.sent.isEmpty && (try store.refreshToken()) == nil)
    }
    @Test func publicExchangeStoresTokensAndManagementUsesReplacementPair() async throws {
        SignInWire.reset(); let store = MemoryCredentialStore(), client = Self.client(store)
        #expect(try await client.appSignInSupport().available)
        let attempt = try WebSignIn(origin: Self.origin)
        #expect(try await client.finishWebSignIn(attempt, callback: Self.callback(attempt)).user == "alice")
        #expect(try store.refreshToken() == "refresh-initial")
        #expect(try await client.passkeys().passkeys.first?.nickname == "Invented phone")
        try await client.renamePasskey("invented-key", nickname: "Renamed phone")
        try await client.removePasskey("invented-key")
        #expect(try store.refreshToken() == "refresh-replacement")
        _ = try await client.me()
        let sent = SignInWire.sent
        #expect(sent[1].path == "/_hmc/api/login/code" && sent[1].authorization == nil)
        #expect(sent[1].body == ["code": "invented-code", "code_verifier": attempt.verifier, "redirect_uri": WebSignIn.redirect])
        #expect(sent[2].authorization == "Bearer initial")
        #expect(sent[3].body == ["nickname": "Renamed phone"])
        #expect(sent[5].authorization == "Bearer replacement")
    }
    @Test func refusedCodeIsNotRetriedAndDoesNotReplaceStoredSession() async throws {
        SignInWire.reset(refuse: true); let store = MemoryCredentialStore(); try store.setRefreshToken("existing-refresh")
        let client = Self.client(store), attempt = try WebSignIn(origin: Self.origin)
        await #expect(throws: HMError.self) { try await client.finishWebSignIn(attempt, callback: Self.callback(attempt)) }
        #expect(SignInWire.sent.count == 1)
        #expect(try store.refreshToken() == "existing-refresh")
    }
    @Test func oldServersAndUnsafeOriginsDoNotAdvertiseTheFallback() throws {
        #expect(try !JSONDecoder().decode(AppSignInSupport.self, from: Data("{}".utf8)).available)
        #expect(try !JSONDecoder().decode(AppSignInSupport.self, from: Data(#"{"app_signin":true,"passkey_rp_id":""}"#.utf8)).available)
        for text in ["http://remote.invalid", "https://user:secret@hmc.invalid", "https://hmc.invalid/path", "https://hmc.invalid?query=1"] {
            #expect(throws: HMError.self) { try WebSignIn(origin: URL(string: text)!) }
        }
    }
}
