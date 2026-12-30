import CryptoKit
import Foundation
import HMSDK

/// What the app and its share extension both hold (docs/architecture.md): the App Group, the
/// Keychain group, the signed-in HMC and person, the queue directory. Compiled into both targets.
enum Shared {
    private static func info(_ key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The app's bundle id, also from inside the extension.
    static let appBundle: String = {
        guard let id = info("HMAppBundle") else {
            preconditionFailure("HMAppBundle is missing from Info.plist")
        }
        return id
    }()
    static let appGroup = info("HMAppGroup") ?? "group.\(appBundle)"
    static let keychainGroup = info("HMKeychainGroup")
    /// The extension's background session; iOS wakes the app with it when the extension is gone.
    static let shareSession = appBundle + ".uploads.share"

    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }
    nonisolated(unsafe) static let defaults = UserDefaults(suiteName: appGroup) ?? .standard  // UserDefaults is thread-safe
    /// `upload.parts_above` as HMC last said (1.60), written by the app, read by the extension too.
    static let partsAboveKey = "hmUploadPartsAbove"

    /// The household language as the app last read it; the extensions run without the app and read it here.
    static let languageKey = "hmLanguage"
    static func useLanguage() { AppLanguage.use(defaults.string(forKey: languageKey)) }

    static let originKey = "hmcOrigin"
    static let userKey = "lastUser"

    /// The HMC signed in to, and who signed in last (readable before `me` answers).
    static var origin: URL? { defaults.string(forKey: originKey).flatMap(URL.init(string:)) }
    static var lastUser: String? { defaults.string(forKey: userKey) }

    /// Before Part E these lived in the app's own defaults, which the extension cannot read.
    static func migrateDefaults() {
        for k in [originKey, userKey] where defaults.object(forKey: k) == nil {
            if let v = UserDefaults.standard.string(forKey: k) { defaults.set(v, forKey: k) }
        }
    }

    /// The one client per HMC, in either process. The refresh lock keeps the app and the extension
    /// from spending the same rotating refresh token at once.
    static func client(_ origin: URL, readRecovery: ReadRecovery? = nil,
                       didReadHome: (@Sendable (HMCClient, Home) async -> Void)? = nil) -> HMCClient {
        HMCClient(origin: origin,
                  store: KeychainCredentialStore(account: origin.host() ?? origin.absoluteString, accessGroup: keychainGroup),
                  refreshLock: container.map { FileLock($0.appendingPathComponent("refresh.lock")) },
                  readRecovery: readRecovery, didReadHome: didReadHome)
    }

    @MainActor static func photoSyncDeviceID() -> String {
        let key = "photoSync.installation"
        if let value = defaults.string(forKey: key) { return value }
        let value = UUID().uuidString
        defaults.set(value, forKey: key)
        return value
    }

    /// One queue per HMC and person, so a different sign-in never sends someone else's files. In
    /// the App Group when there is one; Application Support otherwise (and before Part E).
    /// Named by the complete origin and stamped with it (QueueOwner, hmobile#210): two HMCs on
    /// one host no longer share a ledger, sources, pause marker or share entries. A pre-0.97
    /// host-only queue is adopted only by the HMC this device was last signed in to.
    static func queueDirectory(origin: URL, user: String) -> URL {
        let legacyKey = "Uploads/\(origin.host() ?? "hmc")/\(user)"
        let local = URL.applicationSupportDirectory.appendingPathComponent(legacyKey)
        let root = (container ?? URL.applicationSupportDirectory).appendingPathComponent("Uploads")
        if let container, FileManager.default.fileExists(atPath: local.path) {
            move(local, into: container.appendingPathComponent(legacyKey))
        }
        if let claimed = try? QueueOwner.claim(root: root, origin: origin, user: user, lastOrigin: Self.origin) { return claimed }
        // Never fall back to a shared host-only directory: an unclaimable queue stays empty.
        return root.appendingPathComponent(QueueOwner.name(origin) + ".unclaimed").appendingPathComponent(user)
    }

    /// Item by item, not the directory: a share made before the app's first launch after the
    /// update has already created the shared one.
    private static func move(_ from: URL, into to: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        for item in (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            let dest = to.appendingPathComponent(item.lastPathComponent)
            let dir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if dir { move(item, into: dest) } else if !fm.fileExists(atPath: dest.path) { try? fm.moveItem(at: item, to: dest) }
        }
        try? fm.removeItem(at: from)
    }
}


/// Binds a widget selection to a sign-in and verifies that a refreshed card still names
/// the displayed item. Widget URLs carry only the scope ID and a keyed item proof.
struct WidgetAccount: Codable, Equatable, Sendable {
    private static let key = "widget.account"
    let id: UUID
    let origin: URL
    let user: String
    private let secret: Data

    static var current: Self? {
        guard let data = Shared.defaults.data(forKey: key),
              let account = try? JSONDecoder().decode(Self.self, from: data),
              account.origin == Shared.origin, account.user == Shared.lastUser else { return nil }
        return account
    }

    @MainActor static func activate(origin: URL, user: String) {
        if let current, current.origin == origin, current.user == user { return }
        clear()
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let account = Self(id: UUID(), origin: origin, user: user, secret: secret)
        if let data = try? JSONEncoder().encode(account) { Shared.defaults.set(data, forKey: key) }
    }

    @MainActor static func clear() {
        Shared.defaults.removeObject(forKey: key)
        if let receipts = Shared.container?.appendingPathComponent("WidgetItems") {
            try? FileManager.default.removeItem(at: receipts)
        }
    }

    func proof(_ item: ItemURI, surface: WidgetSurface, card: String, row: Int?) -> String {
        let message = "\(surface.rawValue)\n\(card)\n\(row ?? -1)\n\(item.raw)"
        return HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: secret))
            .map { String(format: "%02x", $0) }.joined()
    }

    private var widgetItems: URL? {
        Shared.container?.appendingPathComponent("WidgetItems").appendingPathComponent(id.uuidString)
    }

    private func proof(_ item: ItemURI, for link: WidgetLink) -> String {
        proof(item, surface: link.surface, card: (link.album ? "album/" : "") + link.card, row: link.row)
    }

    /// Keep the drawn item off the system URL and its target on this device. A tap then opens
    /// what the widget shows, also after the feed has moved on (an album read again would
    /// rotate the image). Nil when it could not be kept: an album link then opens its app.
    func remember(_ target: ItemURI, for link: WidgetLink) -> String? {
        guard Self.current == self, link.app == target.app, let directory = widgetItems else { return nil }
        let proof = proof(target, for: link)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let cutoff = Date().addingTimeInterval(-172800)
            for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) {
                if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   modified < cutoff { try? fm.removeItem(at: url) }
            }
            try Data(target.raw.utf8).write(to: directory.appendingPathComponent(proof),
                                            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return proof
        } catch { return nil }
    }

    /// The item this link was drawn with, when this account's widget kept it in the last two days.
    func rememberedItem(for link: WidgetLink) -> ItemURI? {
        guard link.scope == id, let proof = link.itemProof,
              let url = widgetItems?.appendingPathComponent(proof),
              let updated = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              Date().timeIntervalSince(updated) < 172800,
              let text = try? String(contentsOf: url, encoding: .utf8), let target = ItemURI(text),
              target.app == link.app, proof == self.proof(target, for: link) else { return nil }
        return target
    }

    /// A widget drawn before receipts were kept: find its item in today's feed. A newer feed can
    /// move a headline to another index, so match the proof with the original slot in any slot.
    func listedItem(for link: WidgetLink, in feed: WidgetFeed) -> ItemURI? {
        guard !link.album, link.scope == id, let proof = link.itemProof, let card = feed.card(for: link) else { return nil }
        let candidates = link.row == nil ? [card.target()] : (0..<5).map { card.target(row: $0) }
        return candidates.compactMap { $0 }.first { proof == self.proof($0, for: link) }
    }

    func verifiedClient() async throws(HMError) -> HMCClient {
        let client = Shared.client(origin)
        guard try await client.me().sub == user, Self.current == self else {
            throw .unauthenticated(translated("Widget account changed"))
        }
        return client
    }
}
