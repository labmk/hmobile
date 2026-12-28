import CryptoKit
import Foundation

/// The first rule of spec §3 a token fails. Raw values are the `expect` names in vectors.json.
public enum TokenVerdict: String, Error, Sendable {
    case malformed, alg, kid, signature, iss, aud, sub, exp, ttl, expired, iat
}

/// Claims of a verified `hm-access/1` token. Identity only: no roles, no app list (§3).
public struct AccessClaims: Sendable, Equatable {
    public let sub: String
    public let iat: Int
    public let exp: Int
    public let jti: String?
}

/// HMC's public keys, `GET /_hmc/api/keys` (a JWKS of Ed25519 keys).
public struct JWKS: Sendable, Decodable {
    public struct Key: Sendable, Decodable {
        public let kty: String
        public let crv: String?
        public let alg: String?
        public let kid: String?
        public let x: String?
    }
    public let keys: [Key]

    /// Usable keys by kid: `kty: OKP`, `crv: Ed25519`, a 32-byte `x`. Anything else is skipped.
    public func ed25519() -> [String: Curve25519.Signing.PublicKey] {
        var out: [String: Curve25519.Signing.PublicKey] = [:]
        for k in keys where k.kty == "OKP" && k.crv == "Ed25519" {
            guard let kid = k.kid, let x = k.x, let raw = Base64URL.decode(x),
                  let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { continue }
            out[kid] = pub
        }
        return out
    }
}

/// Verifies `hm-access/1` tokens locally (spec §3), in the spec's order: nothing in the claims is
/// read as true before the signature holds.
///
/// hmobile does not need this to call HMC, which verifies its own tokens. It exists so the SDK
/// is held to the vectors every verifier is held to, and for a standalone app that hands the
/// phone a token to check.
public struct AccessTokenVerifier: Sendable {
    public static let maxTTL = 900
    public let keys: [String: Curve25519.Signing.PublicKey]
    public let audience: String
    public let issuer: String
    public let leeway: Int

    public init(keys: [String: Curve25519.Signing.PublicKey], audience: String, issuer: String = "hmc", leeway: Int = 30) {
        self.keys = keys; self.audience = audience; self.issuer = issuer; self.leeway = leeway
    }

    public init(jwks: JWKS, audience: String, issuer: String = "hmc", leeway: Int = 30) {
        self.init(keys: jwks.ed25519(), audience: audience, issuer: issuer, leeway: leeway)
    }

    public func verify(_ token: String, now: Int = Int(Date().timeIntervalSince1970)) throws(TokenVerdict) -> AccessClaims {
        // 1. three base64url parts, header and claims JSON objects
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let hRaw = Base64URL.decode(parts[0]), let cRaw = Base64URL.decode(parts[1]),
              let sig = Base64URL.decode(parts[2]),
              let hdr = (try? JSONSerialization.jsonObject(with: hRaw)) as? [String: Any],
              let clm = (try? JSONSerialization.jsonObject(with: cRaw)) as? [String: Any]
        else { throw .malformed }
        // 2. alg exactly EdDSA
        guard let alg = hdr["alg"] as? String, JSONType.of(alg) == "string", alg == "EdDSA" else { throw .alg }
        // 3. kid is a configured key
        guard let kid = hdr["kid"] as? String, let key = keys[kid] else { throw .kid }
        // 4. signature over the received bytes, not re-encoded JSON
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        guard key.isValidSignature(sig, for: signed) else { throw .signature }
        // 5-7
        guard str(clm["iss"]) == issuer else { throw .iss }
        guard str(clm["aud"]) == audience else { throw .aud }
        guard let sub = str(clm["sub"]), !sub.isEmpty else { throw .sub }
        // 8. integers, and a JSON boolean is not one
        guard let iat = int(clm["iat"]), let exp = int(clm["exp"]) else { throw .exp }
        // 9-11
        guard exp - iat <= Self.maxTTL else { throw .ttl }
        guard now <= exp + leeway else { throw .expired }
        guard iat <= now + leeway else { throw .iat }
        return AccessClaims(sub: sub, iat: iat, exp: exp, jti: str(clm["jti"]))
    }

    private func str(_ v: Any?) -> String? {
        guard let v, JSONType.of(v) == "string" else { return nil }
        return v as? String
    }
    private func int(_ v: Any?) -> Int? {
        guard let v, JSONType.isInteger(v) else { return nil }
        return (v as? NSNumber)?.intValue
    }
}

enum Base64URL {
    static func encode(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Strict: the base64url alphabet only, unpadded, no length that cannot occur.
    static func decode<S: StringProtocol>(_ s: S) -> Data? {
        guard s.utf8.allSatisfy({ b in
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || b == 0x2D || b == 0x5F
        }), s.utf8.count % 4 != 1 else { return nil }
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        t += String(repeating: "=", count: (4 - t.utf8.count % 4) % 4)
        return Data(base64Encoded: t)
    }
}
