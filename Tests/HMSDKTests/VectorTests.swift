import CryptoKit
import Foundation
import Testing
@testable import HMSDK

/// hm-access/1 vectors from the pinned contract (contract/1.29/vectors.json), offline.
struct Vectors: Decodable {
    struct Case: Decodable { let name, token, expect: String }
    let iss, aud: String
    let now, leeway: Int
    let jwks: JWKS
    let cases: [Case]

    static let pinned: Vectors = {
        let d = try! Data(contentsOf: Repo.root.appendingPathComponent("contract/1.29/vectors.json"))
        return try! JSONDecoder().decode(Vectors.self, from: d)
    }()
}

enum Repo {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
}

@Suite struct AccessTokenVectors {
    static let v = Vectors.pinned
    let verifier = AccessTokenVerifier(jwks: v.jwks, audience: v.aud, issuer: v.iss, leeway: v.leeway)

    @Test func thereAreVectors() { #expect(Self.v.cases.count >= 16) }

    @Test(arguments: v.cases.map(\.name))
    func verdict(_ name: String) {
        let c = Self.v.cases.first { $0.name == name }!
        let got: String
        do { _ = try verifier.verify(c.token, now: Self.v.now); got = "valid" } catch { got = error.rawValue }
        #expect(got == c.expect, "\(c.name)")
    }

    @Test func validClaims() throws {
        let c = try verifier.verify(Self.v.cases[0].token, now: Self.v.now)
        #expect(c.sub == "alice" && c.exp - c.iat == 900 && c.jti == "v1")
    }

    /// Beyond the vectors: a float time (the vectors carry the boolean one).
    @Test func floatTimesAreNotIntegers() {
        // Written by hand: JSONSerialization prints 1789999940.0 as 1789999940.
        let tok = signedRaw(#"{"iss":"hmc","aud":"https://hmc.example","sub":"alice","iat":1789999940.0,"exp":1790000840}"#)
        #expect(throws: TokenVerdict.exp) { try verifier.verify(tok, now: Self.v.now) }
    }
    @Test func nonObjectPartsAreMalformed() {
        let arr = Base64URL.encode(Data("[1]".utf8))
        #expect(throws: TokenVerdict.malformed) { try verifier.verify("\(arr).\(arr).AAAA", now: Self.v.now) }
        #expect(throws: TokenVerdict.malformed) { try verifier.verify("a+b.c.d", now: Self.v.now) }
        #expect(throws: TokenVerdict.malformed) { try verifier.verify("", now: Self.v.now) }
    }
    @Test func unconfiguredMeansNothingVerifies() {
        let off = AccessTokenVerifier(keys: [:], audience: Self.v.aud)
        #expect(throws: TokenVerdict.kid) { try off.verify(Self.v.cases[0].token, now: Self.v.now) }
    }
}

/// Mints a token with the published RFC 8032 test-1 key (the vectors' and the mock's key,
/// contract/make_vectors.py) for cases the vectors do not carry. Never a key anything trusts.
func signed(_ claims: [String: Any], kid: String = "mock-1") -> String {
    signedRaw(String(decoding: try! JSONSerialization.data(withJSONObject: claims), as: UTF8.self), kid: kid)
}

func signedRaw(_ claims: String, kid: String = "mock-1") -> String {
    let seed = Data((0..<32).map { i in
        UInt8("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60".dropFirst(i * 2).prefix(2), radix: 16)!
    })
    let key = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    let h = Base64URL.encode(try! JSONSerialization.data(withJSONObject: ["alg": "EdDSA", "typ": "JWT", "kid": kid]))
    let c = Base64URL.encode(Data(claims.utf8))
    return "\(h).\(c)." + Base64URL.encode(try! key.signature(for: Data("\(h).\(c)".utf8)))
}
