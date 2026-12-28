import HMSDK
import Observation
import SwiftUI
import UserNotifications

/// A tapped notification. A new id for each tap, so the same item opens again.
struct AttentionTap: Hashable {
    let id = UUID()
    let key: String
}

/// This phone's push registration (spec §4 *Push*, hmobile#8). The switch belongs to one account on
/// one HMC. iOS is asked for permission when the person turns it on, never at launch, and the token
/// is sent again on every start, because Apple may change it and HMC forgets a silent phone.
@MainActor @Observable final class PushModel {
    /// Set by a tap, taken by Home when it is on screen.
    var tap: AttentionTap?
    private(set) var on = false
    private(set) var busy = false
    /// What this HMC can send to; nil until Settings has read it.
    private(set) var sends: Bool?
    private(set) var problem: Problem?
    enum Problem: Equatable { case notAllowed, failed(String) }

    private var client: HMCClient?
    private var scope: String?
    private var expired: (@MainActor () -> Void)?
    private var sending: Task<Void, Never>?
    /// True until HMC has taken this start's token.
    private var pending = false

    private static let installationKey = "push.installation"
    private static var installation: String {
        if let id = Shared.defaults.string(forKey: installationKey) { return id }
        let id = UUID().uuidString.lowercased()
        Shared.defaults.set(id, forKey: installationKey)
        return id
    }
    private static let environment: PushEnvironment = {
        #if targetEnvironment(simulator)
        .development
        #else
        PushEnvironment(profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) })
        #endif
    }()

    func attach(_ client: HMCClient, origin: URL, account: String, expired: @escaping @MainActor () -> Void) {
        let scope = "push.on." + CarriedIdentity(origin: origin, account: account, app: "_push").storageKey
        guard self.client !== client || self.scope != scope else { return }
        sending?.cancel(); sending = nil
        self.client = client; self.scope = scope; self.expired = expired
        sends = nil; problem = nil; busy = false
        on = Shared.defaults.bool(forKey: scope)
        // Another person's token must not stay alive on a phone whose person has push off.
        if on { renew() } else { UIApplication.shared.unregisterForRemoteNotifications() }
    }

    /// iOS answers with the token, the same or a new one, and `received` sends it.
    func renew() {
        guard on, client != nil else { return }
        pending = true
        UIApplication.shared.registerForRemoteNotifications()
        Task { await checkPermission() }
    }

    /// Back on screen: iOS Settings may have changed, and a send without a connection is repeated.
    func resumed() {
        guard on else { return }
        if pending { renew() } else { Task { await checkPermission() } }
    }

    func readServer() async {
        guard let client else { return }
        do throws(HMError) {
            let state = try await client.push()
            guard self.client === client else { return }
            sends = state?.sendsToApple == true
        } catch {
            guard self.client === client else { return }
            if case .unauthenticated = error { expired?() }
        }
    }

    func turn(_ wanted: Bool) async {
        guard !busy, wanted != on, let client, let scope else { return }
        busy = true; problem = nil
        defer { if self.client === client { busy = false } }
        if wanted {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            let allowed = await Self.allowed()
            guard self.client === client else { return }
            guard allowed else { problem = .notAllowed; return }
            on = true
            Shared.defaults.set(true, forKey: scope)
            renew()
        } else {
            await remove(client)
            guard self.client === client else { return }
            on = false; pending = false
            Shared.defaults.set(false, forKey: scope)
            UIApplication.shared.unregisterForRemoteNotifications()
        }
    }

    func received(_ token: Data) {
        guard on, let client else { return }
        let hex = token.map { String(format: "%02x", $0) }.joined()
        let previous = sending
        sending = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self, self.client === client, self.on else { return }
            do throws(HMError) {
                try await client.registerPush(id: Self.installation, token: hex, environment: Self.environment, name: UIDevice.current.name)
                guard !Task.isCancelled, self.client === client else { return }
                self.pending = false; self.sends = true
                if case .failed = self.problem { self.problem = nil }
                UploadLog.write("push: registered (\(Self.environment.rawValue))")
            } catch {
                guard !Task.isCancelled, self.client === client else { return }
                UploadLog.write("push: not registered: \(Telemetry.operationFailure(error))")
                switch error {
                case .unauthenticated: self.expired?()
                case .http(409, _): self.sends = false
                default: self.problem = .failed(SignInView.message(error))
                }
            }
        }
    }

    func failed(_ error: Error) {
        UploadLog.write("push: iOS gave no token: \(error.localizedDescription)")
        if on { problem = .failed(error.localizedDescription) }
    }

    /// Before the session ends: HMC forgets this phone, then iOS stops delivering even when HMC
    /// could not be reached. The person's choice stands for their next sign-in here.
    func signOut() async {
        if on, let client { await remove(client) }
        end()
    }

    /// The session is already gone, so only iOS can be told.
    func end() {
        sending?.cancel(); sending = nil
        client = nil; scope = nil; expired = nil
        on = false; pending = false; busy = false; sends = nil; problem = nil; tap = nil
        UIApplication.shared.unregisterForRemoteNotifications()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// A registration still on its way would arrive after the removal and undo it.
    private func remove(_ client: HMCClient) async {
        let held = sending
        sending = nil
        held?.cancel()
        await held?.value
        let id = Self.installation
        // A dead connection must not hold the person in the app; Apple refuses the token afterwards.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await client.removePush(id: id) }
            group.addTask { try? await Task.sleep(for: .seconds(8)) }
            await group.next()
            group.cancelAll()
        }
    }

    private func checkPermission() async {
        let allowed = await Self.allowed()
        guard on else { return }
        if !allowed { problem = .notAllowed } else if problem == .notAllowed { problem = nil }
    }

    private static func allowed() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
    }
}

/// App settings › Notifications.
struct PushSettings: View {
    let push: PushModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Toggle("Needs attention", isOn: Binding(get: { push.on }, set: { wanted in Task { await push.turn(wanted) } }))
                .disabled(push.busy || (!push.on && push.sends != true))
                .accessibilityIdentifier("hm.push.switch")
            switch push.problem {
            case .notAllowed:
                Text("iOS does not allow HMC to show notifications.").foregroundStyle(Theme.danger)
                    .accessibilityIdentifier("hm.push.problem")
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            case .failed(let text):
                Text("This phone is not registered: \(text)").foregroundStyle(Theme.danger)
                    .accessibilityIdentifier("hm.push.problem")
                Button("Try again") { push.renew() }
            case nil: EmptyView()
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text(push.sends == false
                 ? "HMC cannot send to iPhones yet. An administrator adds the Apple key in HMC, under Settings, Notifications, Phones."
                 : "A new item that needs attention is shown on this phone, also while the app is closed. Its text goes through Apple.")
        }
        .task { await push.readServer() }
    }
}
