import Foundation
import Security

/// Where the long-lived credential lives. Only the refresh token is stored: the access token is
/// kept in memory and never beyond its life (spec §4).
public protocol CredentialStore: Sendable {
    func refreshToken() throws -> String?
    func setRefreshToken(_ token: String?) throws
}

public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    public init(_ token: String? = nil) { self.token = token }
    public func refreshToken() -> String? { lock.withLock { token } }
    public func setRefreshToken(_ t: String?) { lock.withLock { token = t } }
}

/// A generic-password Keychain item per account (one per HMC or standalone app). `accessGroup`
/// is the group shared with the share extension (M-30); nil uses the app's default group.
public struct KeychainCredentialStore: CredentialStore {
    public let service: String
    public let account: String
    public let accessGroup: String?

    public init(service: String = "com.arzumani.hmobile", account: String, accessGroup: String? = nil) {
        self.service = service; self.account = account; self.accessGroup = accessGroup
    }

    private var query: [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func refreshToken() throws -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecItemNotFound { return nil }
        guard st == errSecSuccess, let d = out as? Data else { throw KeychainError(status: st) }
        return String(decoding: d, as: UTF8.self)
    }

    public func setRefreshToken(_ token: String?) throws {
        let del = SecItemDelete(query as CFDictionary)
        guard del == errSecSuccess || del == errSecItemNotFound else { throw KeychainError(status: del) }
        guard let token else { return }
        var q = query
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else { throw KeychainError(status: st) }
    }
}

public struct KeychainError: Error, Sendable, Equatable { public let status: OSStatus }
