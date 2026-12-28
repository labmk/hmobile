import HMSDK
import SwiftUI

struct ScanShortcut: Identifiable {
    static let type = "com.arzumani.hmobile.scan"
    let id = UUID()
    let origin: String
    let account: String

    init?(item: UIApplicationShortcutItem) {
        // iOS may still show a shortcut from the previous build until Home refreshes.
        guard item.type == Self.type || item.type.hasPrefix(Self.type + "."),
              let origin = item.userInfo?["origin"] as? String,
              let account = item.userInfo?["account"] as? String else { return nil }
        self.origin = origin
        self.account = account
    }
}

final class ScanSceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published var shortcut: ScanShortcut?
    @Published var widgetTap: WidgetTap?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { _ = receive(item) }
        self.scene(scene, openURLContexts: options.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        if let link = contexts.lazy.compactMap({ WidgetLink(url: $0.url) }).first {
            widgetTap = WidgetTap(link: link)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        receive(item)
    }

    @discardableResult func receive(_ item: UIApplicationShortcutItem) -> Bool {
        guard let shortcut = ScanShortcut(item: item) else { return false }
        self.shortcut = shortcut
        return true
    }
}

extension AppDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication { configuration.delegateClass = ScanSceneDelegate.self }
        return configuration
    }
}

@MainActor @Observable final class ScanActions {
    struct Request: Identifiable {
        let id = UUID()
        let apps: [AppEntry]
        let client: HMCClient
        let limit: Home.UploadLimit?
    }

    private var client: HMCClient?
    private var account: String?
    var request: Request?
    var error: String?
    private(set) var labels: [String] = []

    func attach(_ client: HMCClient, account: String) {
        if self.client !== client || self.account != account { clear() }
        self.client = client
        self.account = account
    }

    func clear() {
        client = nil
        account = nil
        request = nil
        error = nil
        labels = []
        UIApplication.shared.shortcutItems = []
    }

    func accept(_ home: Home, from client: HMCClient) {
        guard self.client === client, let account, (home.me?.handle ?? account) == account else { return }
        let available = home.apps.contains { $0.scan != nil }
        UIApplication.shared.shortcutItems = available ? [
            UIApplicationShortcutItem(type: ScanShortcut.type, localizedTitle: translated("Scan"),
                                      localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "doc.viewfinder"),
                                      userInfo: ["origin": client.origin.absoluteString as NSString,
                                                 "account": account as NSString])
        ] : []
        labels = available ? [translated("Scan")] : []
    }

    func open(_ shortcut: ScanShortcut) async {
        guard request == nil, let client, shortcut.origin == client.origin.absoluteString,
              shortcut.account == account else { return }
        do {
            let home = try await client.home()
            guard !Task.isCancelled, self.client === client, shortcut.account == account, request == nil else { return }
            guard (home.me?.handle ?? shortcut.account) == shortcut.account else { return }
            present(home, client)
        } catch {
            guard !Task.isCancelled, self.client === client else { return }
            self.error = SignInView.message(error)
        }
    }

    /// From an app's own tools: the page goes to that app.
    func open(app: String) async {
        guard request == nil, let client else { return }
        do {
            let home = try await client.home()
            guard !Task.isCancelled, self.client === client, request == nil else { return }
            present(home, client, only: app)
        } catch {
            guard !Task.isCancelled, self.client === client else { return }
            self.error = SignInView.message(error)
        }
    }

    private func present(_ home: Home, _ client: HMCClient, only app: String? = nil) {
        let apps = home.apps.filter { $0.scan != nil && (app == nil || $0.app == app) }
        guard !apps.isEmpty else {
            error = translated("No apps offer document scanning.")
            return
        }
        request = Request(apps: apps, client: client, limit: home.upload)
    }
}
