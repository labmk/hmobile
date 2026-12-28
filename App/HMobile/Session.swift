import Foundation
import HMSDK
import Observation
import os

/// The one HMC session the app holds (M-4: sign in once, one token for every managed app).
/// The refresh token lives in the Keychain, keyed by HMC's host; the access token stays in memory
/// inside `HMCClient`.
@MainActor @Observable
final class Session {
    enum State: Equatable { case starting, signedOut, signedIn(String) }

    /// The public demo HMC: App Review and a newcomer land there. A household types its own
    /// address once; the origin signed in to is stored (Shared.originKey) and wins from then on.
    static let defaultOrigin = URL(string: "https://hmc-demo.example.com")!

    private(set) var state: State = .starting

    /// Who signed in last, readable before `me` answers (a background relaunch).
    static var lastUser: String? { Shared.lastUser }
    private(set) var origin: URL
    private var readIsForeground = true
    private(set) var recoveryID = UUID()
    private(set) var client: HMCClient
    let badges = BadgeModel()
    let scans = ScanActions()
    let push = PushModel()
    private(set) var carried: CarriedLibrary?
    private(set) var collectionAlbums: CollectionAlbums?
    private static let launchLog = OSSignposter(subsystem: "com.arzumani.hmobile", category: "Startup")
    private var identityKey: String { "carried.account." + CarriedIdentity(origin: origin, account: "", app: "_identity").storageKey }

    private func activate(_ account: String, verified: Bool) async {
        WarmCache.activate(client, account: account)
        if verified { Shared.defaults.set(account, forKey: identityKey) }
        var createdAlbums: CollectionAlbums?
        if carried?.account != account || carried?.origin != origin {
            await carried?.lock()
            await collectionAlbums?.stop()
            let albums = CollectionAlbums(account: account, hmc: client)
            collectionAlbums = albums
            createdAlbums = albums
            let library = CarriedLibrary(account: account, hmc: client)
            carried = library
            await library.restoreLauncher()
        }
        if verified { collectionAlbums?.confirmAccount() }
        scans.attach(client, account: account)
        badges.attach(client, account: account) { [weak self] in self?.expired() }
        push.attach(client, origin: origin, account: account) { [weak self] in self?.expired() }
        if verified {
            Shared.defaults.set(account, forKey: Shared.userKey)
            WidgetAccount.activate(origin: origin, user: account)
        }
        state = .signedIn(account)
        if let albums = createdAlbums {
            Task(priority: .utility) { await albums.restore() }
        }
    }

    init() {
        Shared.migrateDefaults()
        #if DEBUG
        // Probe launches must not silently reuse another server from App Group preferences.
        // Loopback fixtures keep credentials in memory and sign in explicitly on each launch.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-hmPinchProbe"), let i = args.firstIndex(of: "-hmcOrigin"), i + 1 < args.count,
           let url = URL(string: args[i + 1]), ["http", "https"].contains(url.scheme ?? ""), url.host() != nil {
            origin = url
            client = Self.makeClient(url, scans: scans)
            return
        }
        #endif
        let o = Shared.origin ?? Self.defaultOrigin
        origin = o
        client = Self.makeClient(o, scans: scans)
    }

    private static func makeClient(_ origin: URL, scans: ScanActions) -> HMCClient {
        let observed: @Sendable (HMCClient, Home) async -> Void = { [weak scans] client, home in
            await scans?.accept(home, from: client)
        }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // The text share probe opens the installed extension, which reads the shared Keychain.
        if args.contains("-hmPinchProbe"), origin.host() == "127.0.0.1",
           !args.contains("-hmCarriedProbe"), !args.contains("-hmShareText") {
            return HMCClient(origin: origin, store: MemoryCredentialStore(), readRecovery: ReadRecovery(), didReadHome: observed)
        }
        #endif
        return Shared.client(origin, readRecovery: ReadRecovery(), didReadHome: observed)
    }

    func readForeground(_ active: Bool) async {
        readIsForeground = active
        await client.readRecovery?.setActive(active)
    }
    private func retireReads() async {
        WarmCache.retire()
        scans.clear()
        badges.clear()
        await collectionAlbums?.stop(); collectionAlbums = nil
        await client.readRecovery?.invalidate()
    }

    func acceptBadgeHome(_ home: Home) {
        guard case .signedIn(let user) = state else { return }
        if let handle = home.me?.handle {
            if handle == user { collectionAlbums?.confirmAccount() }
            else { collectionAlbums?.cancel() }
        }
        badges.attach(client, account: user) { [weak self] in self?.expired() }
        badges.acceptHome(home)
    }

    /// On launch: a stored refresh token is a session until HMC says otherwise. Offline keeps the
    /// user signed in (the list shows the error); only a 401 signs them out.
    func resume() async {
        let interval = Self.launchLog.beginInterval("Restore session")
        defer { Self.launchLog.endInterval("Restore session", interval) }
        let held = client
        let signedIn = await held.isSignedIn
        guard client === held else { return }
        guard signedIn else { WidgetAccount.clear(); WarmCache.retire(); scans.clear(); state = .signedOut; return }
        if let account = Shared.defaults.string(forKey: identityKey) {
            await activate(account, verified: false)
        }
        do {
            let user = try await held.me().sub
            guard client === held else { return }
            if let previous = carried?.account, previous != user {
                // Invalidate the authentication object held by old app clients, too.
                await retireReads()
                client = Self.makeClient(origin, scans: scans)
                await client.readRecovery?.setActive(readIsForeground)
                recoveryID = UUID()
            }
            await activate(user, verified: true)
        } catch .unauthenticated {
            guard client === held else { return }
            WarmCache.retire()
            scans.clear()
            badges.clear()
            push.end()
            await collectionAlbums?.stop(); collectionAlbums = nil
            await carried?.lock(); carried = nil; WidgetAccount.clear(); state = .signedOut
        } catch {
            guard client === held else { return }
            // A legacy last-user label is not proof of this origin/account's cache identity.
            if carried == nil { state = .signedIn(Shared.lastUser ?? "") }
        }
    }

    func signIn(origin raw: String, user: String, passphrase: String) async throws(HMError) {
        guard let url = ServerAddress.url(raw) else {
            throw .transport(translated("Enter a valid HTTP(S) server address."))
        }
        await retireReads()
        await carried?.lock(); carried = nil
        origin = url
        client = Self.makeClient(url, scans: scans)
        await client.readRecovery?.setActive(readIsForeground)
        recoveryID = UUID()
        let s = try await client.login(user: user, passphrase: passphrase)
        Shared.defaults.set(url.absoluteString, forKey: Shared.originKey)
        Shared.defaults.set(s.user, forKey: Shared.userKey)
        await activate(s.user, verified: true)
    }

    func finishWebSignIn(_ attempt: WebSignIn, callback: URL) async throws(HMError) {
        let target = Self.makeClient(attempt.origin, scans: scans)
        let signed = try await target.finishWebSignIn(attempt, callback: callback)
        await retireReads()
        await carried?.lock(); carried = nil
        origin = attempt.origin; client = target
        await client.readRecovery?.setActive(readIsForeground)
        recoveryID = UUID()
        Shared.defaults.set(origin.absoluteString, forKey: Shared.originKey)
        Shared.defaults.set(signed.user, forKey: Shared.userKey)
        await activate(signed.user, verified: true)
    }

    /// Every Sign out sets this; the root view asks once.
    var asksSignOut = false

    func signOut() async {
        WidgetAccount.clear()
        // While the session still authenticates: HMC forgets this phone first (spec §4 Push).
        await push.signOut()
        await retireReads()
        await carried?.lock(); carried = nil
        try? await client.logout()
        await WebCookie.clear(for: origin)
        WebPool.clear()
        state = .signedOut
    }

    /// Any call that ends in `.unauthenticated` (the refresh token died) lands here.
    func expired() {
        WidgetAccount.clear()
        push.end()
        WarmCache.retire()
        scans.clear()
        badges.clear()
        let albums = collectionAlbums; albums?.cancel(); collectionAlbums = nil
        let held = carried; carried = nil
        let recovery = client.readRecovery
        Task { await albums?.stop(); await recovery?.invalidate(); await held?.lock() }
        WebPool.clear()
        state = .signedOut
    }
}
