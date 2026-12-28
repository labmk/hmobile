import Foundation

/// Push (spec §4 *Push*, contract 2.35): a signed-in phone registers its APNs token and HMC sends
/// it each new Attention item. The token goes out in `registerPush` only; no answer holds it.
public struct PushInstallation: Sendable, Equatable, Decodable {
    public let id: String
    public let platform: String
    public let environment: String
    public let name: String
    /// What HMC sends this person now: `attention` for an administrator, nothing for anyone else.
    public let kinds: [String]
    public let updated: String
}

public struct PushState: Sendable, Equatable, Decodable {
    /// What this HMC holds a credential for; empty until an administrator stored one.
    public let platforms: [String]
    public let installations: [PushInstallation]
    public var sendsToApple: Bool { platforms.contains("apns") }
}

/// Which of Apple's two push services the build's tokens belong to. A token of one is refused by
/// the other, so it is read from what the build was signed for, never from its configuration: a
/// Release build put on a phone from Xcode is still a development one.
public enum PushEnvironment: String, Sendable {
    case production, development

    /// `profile` is the bundle's `embedded.mobileprovision`. TestFlight and the App Store remove
    /// it, and both deliver through production.
    public init(profile: Data?) {
        guard let profile, let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil),
              let entitlements = (plist as? [String: Any])?["Entitlements"] as? [String: Any],
              let value = entitlements["aps-environment"] as? String else { self = .production; return }
        self = Self(rawValue: value) ?? .production
    }
}

/// The `hm` part of a message. It names the item only; the app reads Attention itself, so a
/// message can never send a person to an address.
public enum PushMessage {
    public static func attentionKey(_ payload: [AnyHashable: Any]) -> String? {
        guard let hm = payload["hm"] as? [String: Any], hm["kind"] as? String == "attention",
              let key = hm["key"] as? String, !key.isEmpty else { return nil }
        return key
    }
}

extension Home {
    /// `push`, contract 2.35. An older HMC is not asked.
    public var supportsPush: Bool {
        guard let contract, let version = ContractVersion(contract) else { return false }
        return version.major > 2 || (version.major == 2 && version.minor >= 35)
    }
}

extension HMCClient {
    /// Nil when this HMC has no push.
    public func push() async throws(HMError) -> PushState? {
        guard try await home().supportsPush else { return nil }
        return try HTTP.decode(PushState.self, try await callOK("GET", "push"))
    }

    /// `id` is a lower-case UUID the app made once for this installation. Sending the same id again
    /// renews its token. 409 when HMC holds no Apple credential.
    @discardableResult
    public func registerPush(id: String, token: String, environment: PushEnvironment, name: String) async throws(HMError) -> PushInstallation {
        try HTTP.decode(PushInstallation.self, try await callOK("PUT", "push/" + id, [
            "platform": "apns", "token": .string(token), "environment": .string(environment.rawValue),
            "name": .string(String(name.prefix(40))),
        ]))
    }

    /// No error when HMC no longer knows the installation.
    public func removePush(id: String) async throws(HMError) {
        _ = try await callOK("DELETE", "push/" + id)
    }
}
