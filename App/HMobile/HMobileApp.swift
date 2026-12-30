import HMSDK
import os
import SwiftUI
import WidgetKit

@main
struct HMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if let stage = UserDefaults.standard.string(forKey: "hmCacheProbe"),
               ProcessInfo.processInfo.arguments.contains("-hmPinchProbe"),
               delegate.session.server?.origin.host() == "127.0.0.1" {
                WarmCacheProbe(session: delegate.session, stage: stage)
            } else { root }
            #else
            root
            #endif
        }
    }

    private var root: some View {
        RootView()
            .environment(delegate.session)
            .environment(delegate.uploads)
            .environment(delegate.photos)
            .environment(delegate.forced)
            .task { ImageDisk.trim(); await delegate.session.resume() }
    }
}

struct RootView: View {
    @Environment(Session.self) private var session
    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos
    @Environment(ForcedSync.self) private var forced
    @EnvironmentObject private var scanScene: ScanSceneDelegate
    @Environment(\.scenePhase) private var phase
    private let language = ShownLanguage.shared
    #if DEBUG
    @State private var didProbeSignIn = false
    #endif

    @State private var widgetTap: WidgetTap?
    @State private var widgetSignIn = false

    private static let launchLog = OSSignposter(subsystem: "com.arzumani.hmobile", category: "Startup")

    private var readyShortcut: ScanShortcut? {
        guard case .signedIn = session.state else { return nil }
        return scanScene.shortcut
    }

    var body: some View {
        @Bindable var scans = session.scans
        @Bindable var asking = session
        Group {
            switch session.state {
            case .starting:
                HMCMark(size: 56).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.base0)
                    .accessibilityLabel("Starting HMC")
            case .signedOut:
                SignInView()
            case .signedIn(let user):
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-hmDirectedShareProbe") {
                    DirectedShareProbeView(client: session.client, user: user)
                } else {
                    HomeView(user: user, widgetTap: $widgetTap).id(session.origin.absoluteString + "|" + user + "|" + language.code)
                }
                #else
                HomeView(user: user, widgetTap: $widgetTap).id(session.origin.absoluteString + "|" + user + "|" + language.code)
                #endif
            }
        }
        .alert("Sign out of HMC?", isPresented: $asking.asksSignOut) {
            Button("Sign out", role: .destructive) { Task { await session.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("You need your passphrase or passkey to sign in again.") }
        .task(id: scanScene.widgetTap?.id) {
            guard let tap = scanScene.widgetTap else { return }
            if session.state == .signedOut { widgetSignIn = true }
            else { widgetTap = tap }
            scanScene.widgetTap = nil
        }
        .alert("Sign in to open this widget", isPresented: $widgetSignIn) {
            Button("OK", role: .cancel) {}
        }
        .task { Self.launchLog.emitEvent("Root appeared") }
        .task(id: readyShortcut?.id) {
            guard let shortcut = readyShortcut else { return }
            await scans.open(shortcut)
            if scanScene.shortcut?.id == shortcut.id { scanScene.shortcut = nil }
        }
        .onChange(of: session.state) { _, state in
            if state == .signedOut {
                scanScene.shortcut = nil
                session.push.tap = nil
                if widgetTap != nil { widgetTap = nil; widgetSignIn = true }
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
        .sheet(item: $scans.request) { DocumentScanView(request: $0) }
        .alert("Scan unavailable", isPresented: Binding(get: { scans.error != nil }, set: { if !$0 { scans.error = nil } })) {
            Button("OK") { scans.error = nil }
        } message: {
            Text(scans.error ?? "")
        }
        .environment(\.locale, EuropeanFormat.locale(Locale(identifier: language.code)))
        .environment(\.calendar, EuropeanFormat.calendar())
        #if DEBUG
        .safeAreaInset(edge: .bottom) {
            if ProcessInfo.processInfo.arguments.contains("-hmScanProbe"), session.server?.origin.host() == "127.0.0.1" {
                VStack {
                    Text(scans.labels.joined(separator: " | ")).accessibilityIdentifier("scan-shortcut-labels")
                    ForEach(UIApplication.shared.shortcutItems ?? [], id: \.type) { item in
                        Button(item.localizedTitle) { scanScene.receive(item) }.accessibilityIdentifier(item.type)
                    }
                }.padding().background(.bar)
            }
        }
        .environment(\.progressReduceMotion, ProcessInfo.processInfo.arguments.contains("-hmPinchProbe") && ProcessInfo.processInfo.arguments.contains("-hmProgressReduceMotion"))
        #endif
        .task(id: session.state) {
            #if DEBUG
            // `-hmSignIn user:pass` and `-hmSyncLibrary`: the reinstall check of hmobile#39 against
            // mock-hmc without typing into the simulator's secure field.
            let args = ProcessInfo.processInfo.arguments
            if !didProbeSignIn, session.state == .signedOut, let origin = session.server?.origin,
               let i = args.firstIndex(of: "-hmSignIn"), i + 1 < args.count {
                didProbeSignIn = true
                let up = args[i + 1].split(separator: ":", maxSplits: 1).map(String.init)
                if up.count == 2 { try? await session.signIn(origin: origin.absoluteString, user: up[0], passphrase: up[1]) }
                return
            }
            #endif
            session.carried?.requestSync()
            session.collectionAlbums?.requestSync()
            await uploads.follow(session)
            #if DEBUG
            if args.contains("-hmSyncLibrary") { photos.chooseLibrary() }
            // `-hmWriteReport`: the diagnostic report into Documents, for the simulator check.
            if ProcessInfo.processInfo.arguments.contains("-hmWriteReport"), uploads.queue != nil {
                let u = await Report(session: session, uploads: uploads, photos: photos).build()
                try? FileManager.default.copyItem(at: u, to: URL.documentsDirectory.appendingPathComponent("report.txt"))
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: Net.changed)) { _ in
            session.carried?.connectionChanged()
            if Net.shared.available != false { session.push.resumed() }
            if Net.shared.available != false { session.collectionAlbums?.requestSync() }
        }
        .onChange(of: phase) { old, p in
            if p == .active { session.push.resumed() }
            if p == .active { UploadLog.write("app: active"); Telemetry.trace("environment \(Telemetry.environment())"); Task {
                session.carried?.connectionChanged()
                session.collectionAlbums?.requestSync()
                if let home = session.carried?.home { Task { await session.carried?.refreshLocation(home) } }
                await uploads.collect(); await photos.run()
            } }
            // Still in the foreground here: iOS starts what it is given now at once. What the app
            // hands over from the background waits for iOS's own moment (phone log, 2026-10-21).
            if p == .inactive && old == .active { Task { await uploads.handOff() } }
            if p == .background { uploads.leaving(photos); photos.schedule(); session.carried?.scheduleBackground() }
        }
        .task(id: phase) {
            while phase == .active && !Task.isCancelled {
                await uploads.checkPhotoCorrections()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task(id: phase) {
            while phase == .active && !Task.isCancelled {
                await uploads.checkAutomaticCleanup(kind: photos.forced ? .force : .sync)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task(id: phase) {
            forced.setActive(phase == .active)
            await session.readForeground(phase == .active)
            // On screen, uploads iOS holds but never begins are sent again (UploadQueue.reclaim).
            while phase == .active && !Task.isCancelled {
                // Also picks up conditions with no notification of their own (albums chosen, sign-in).
                forced.setActive(true)
                session.carried?.requestSync()
                session.collectionAlbums?.requestSync()
                await uploads.reclaim()
                if !photos.forced, photos.exhausted || !photos.enabled, uploads.waiting == 0 {
                    await uploads.reportPhotoRun(kind: .sync)
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}

/// `VERSION` as stamped into the bundle at build time (M-54), readable before sign-in.
enum Build {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
