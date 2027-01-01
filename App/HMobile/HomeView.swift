import HMSDK
import os
import SwiftUI
import WidgetKit

/// HMC's own pages, as HMC's bar links them. Settings are HMC's web pages, every one of them, and the
/// app holds no copy of any (docs/architecture.md; scripts/web-settings-check fails one that
/// comes back). Account and Info are about the person using the app and stay native.
struct HMCPage: Hashable {
    let title: String
    let path: String

    /// The bar's views (HMC app/pages.py `VIEWS`), administrators only, as there.
    static var people: HMCPage { HMCPage(title: translated("People"), path: "_hmc/people") }
    static var settings: HMCPage { HMCPage(title: translated("Settings"), path: "_hmc/settings") }
    static var apps: HMCPage { HMCPage(title: translated("Apps"), path: "_hmc/registry") }
    static var system: HMCPage { HMCPage(title: translated("System"), path: "_hmc/system") }
    static var store: HMCPage { HMCPage(title: translated("App Store"), path: "_hmc/registry/catalogue") }
    static var views: [HMCPage] { [people, apps, settings, system] }
    static var account: HMCPage { HMCPage(title: translated("Account"), path: "_hmc/account") }
    /// HMC's and each app's version (hmobile#254, contract 1.57), native.
    static var info: HMCPage { HMCPage(title: translated("Info"), path: "_hmc/info") }

    /// HMC web pages use their declared path. Settings and System reject a trailing slash.
    func url(in origin: URL) -> URL { origin.appendingPathComponent(path) }
}

/// The home screen, as HMC's PWA draws it ("more like an HMC pwa"): the mark
/// and the bar's views at the top, the account menu at the right, search and the upload tools,
/// then the launcher grid of apps and links (HMC `launcher()`, `.hmc-apps`).
struct HomeView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(Session.self) private var session
    @Environment(Uploads.self) private var uploads
    @Environment(\.openURL) private var openURL
    let user: String
    @State private var home: Home?
    /// `GET account` (1.12): the icon style for the account menu, and who this is when `apps`
    /// carries no `me` (HMC's own extra, not in the spec; mock-hmc leaves it out).
    @State private var account: Account?
    private var isAdmin: Bool { home?.me?.isAdmin ?? account?.isAdmin ?? false }
    @State private var savingStyle = false
    @State private var styleError: String?
    @State private var loaded = false
    @State private var error: String?
    /// The administrator's attention summary; nil hides the row (not an admin, or HMC without 1.12).
    @State private var attentionResponse: Attention?
    @State private var attentionRead = UUID()
    @State private var attentionLoading = false
    private var attention: AttentionSummary? { attentionResponse?.summary }
    private var updateApps: Set<String> {
        Set((attentionResponse?.items ?? []).compactMap { $0.ack == nil ? $0.update?.app : nil })
    }
    @State private var search = SearchModel()
    @State private var searching = false
    @State private var adminSearching = false
    @State private var statusShown = false
    @State private var homeLoading = false
    @State private var homeTask: Task<Void, Never>?
    @State private var homeRead = UUID()
    @State private var userRefreshing = false
    @State private var lastAttentionBadges: String?
    @State private var attentionCheckedAt = Date.distantPast
    @State private var savingHome = false
    @State private var preferenceError: String?
    @State private var rearranging = false
    @State private var draggingApp: String?
    @State private var consideredDefault = false
    @State private var retrying = false
    @State private var retrySerial = 0
    @State private var networkAvailable = Net.shared.available
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var searchFocused: Bool
    @Binding var widgetTap: WidgetTap?
    @State private var widgetMessage: String?
    @State private var path = NavigationPath()
    /// The app the bottom bar shows as open; nil on the launcher.
    @State private var current: String?
    /// The bottom bar is opt-in: the HMC mark top left is the way home.
    @AppStorage(AppBar.setting) private var showAppBar = false

    private static let launchLog = OSSignposter(subsystem: Shared.appBundle, category: "Startup")

    static let settingsRoute = "hm:settings"

    /// The bar sits under the stack in a VStack, not in a `safeAreaInset` on it: a pushed screen
    /// never got that inset, so the bar covered its bottom (the detail's buttons, a list's end).
    var body: some View {
        VStack(spacing: 0) {
            if carriedAccessBlocked { blockedCarriedCopy } else { stack }
            if showAppBar, let apps = home?.apps, !apps.isEmpty, !searchFocused {
                AppBar(apps: apps, current: current, icon: iconURL, home: showLauncher, open: open)
            }
        }
        .background(Theme.base0)
        .onDisappear {
            homeRead = UUID(); homeTask?.cancel(); homeTask = nil
            homeLoading = false; userRefreshing = false
            attentionRead = UUID()
        }
        .onChange(of: carriedAccessBlocked) { _, blocked in
            if blocked {
                // Drop the old stack, including its accessibility nodes and presented previews.
                if let app = current { var root = NavigationPath(); root.append(app); path = root }
                for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                    scene.windows.first(where: \.isKeyWindow)?.rootViewController?.dismiss(animated: false)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Net.changed)) { _ in
            networkAvailable = Net.shared.available
            if networkAvailable == false { session.badges.markNotCurrent() }
            // A working path is only a reason to recheck the actual HMC endpoint.
            if phase == .active, networkAvailable != false { requestHomeRefresh() }
        }
    }

    private var carriedAccessBlocked: Bool {
        guard let app = current, let library = session.carried,
              library.statuses[app]?.readable == false else { return false }
        // An online-only app reads with live authorization; there is no carried copy to unlock.
        if let entry = (home ?? library.home)?.apps.first(where: { $0.app == app }), library.isRemoved(entry) {
            return false
        }
        return true
    }

    private var stack: some View {
        NavigationStack(path: $path) {
            // Both stay in the tree: swapping the launcher for the list took the keyboard away
            // after the first letters (simulator, 2026-10-22).
            ZStack {
                launcher.accessibilityHidden(!search.query.trimmingCharacters(in: .whitespaces).isEmpty)
                if !search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    List { SearchResults(model: search) }
                }
            }
            .background(Theme.base0)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    homeBar
                    if searching { searchBar }
                }
            }
            .navigationTitle("HMC")
            .toolbar(.hidden, for: .navigationBar)
            .task(id: search.query) { await search.run(session.client, expired: session.expired) }
            .sheet(isPresented: $adminSearching) {
                SettingsSearchView { path.append($0) }
            }
            .navigationDestination(for: NativePage.self) { $0.content() }
            .navigationDestination(for: SettingsPlace.self) { place in
                WebAppView(title: place.title, url: place.url)
            }
            .navigationDestination(for: WidgetAppRoute.self) { route in
                WidgetAppView(route: route, onTop: { path.count == 1 && current == route.entry.app },
                              report: { widgetMessage = $0 }).id(route.id)
            }
            .navigationDestination(for: AttentionTap.self) { tap in
                AttentionView(dismissable: home?.supportsAttentionDismiss == true, tapped: tap.key).id(tap.id)
            }
            .navigationDestination(for: SearchTarget.self) { ResolvedItemView(target: $0) }
            .navigationDestination(for: HMCPage.self) { p in
                switch p {
                case .account: AccountView()
                case .info: InfoView()
                default: WebAppView(title: p.title, url: p.url(in: session.origin))
                }
            }
            .navigationDestination(for: String.self) { id in
                if id == UploadsView.route {
                    UploadsView()
                } else if id == ReceiptsView.route {
                    ReceiptsView(home: home)
                } else if id == PhotoSyncBoardView.route {
                    PhotoSyncBoardView(backLabel: translated("App settings"))
                } else if id == TakeBackView.route {
                    TakeBackView()
                } else if id == FreeUpView.route {
                    FreeUpView()
                } else if id == StorageView.route {
                    StorageView()
                } else if id == FixMetadataView.route {
                    FixMetadataView()
                } else if id == AttentionView.route {
                    AttentionView(dismissable: home?.supportsAttentionDismiss == true)
                } else if id == Self.settingsRoute {
                    SettingsView(person: home?.me, supportsPhotoSync: home?.supportsSyncBoard == true, offersPush: home?.supportsPush == true && isAdmin)
                } else if let entry = home?.apps.first(where: { $0.app == id }) {
                    // The bottom bar swaps one app's path for another's: without its own identity
                    // the page kept the first app's state and stayed on it.
                    AppHost(entry: entry).id(entry.app)
                }
            }
            .task(id: phase) { if phase == .active { await load() } }
        }
        .task(id: widgetTap?.id) {
            guard let tap = widgetTap else { return }
            await openWidget(tap)
            if !Task.isCancelled, widgetTap?.id == tap.id { widgetTap = nil }
        }
        .task(id: session.push.tap?.id) {
            guard let tap = session.push.tap else { return }
            session.push.tap = nil
            consideredDefault = true
            var destination = NavigationPath()
            destination.append(tap)
            path = destination; current = nil
        }
        .alert("Widget destination", isPresented: Binding(
            get: { widgetMessage != nil }, set: { if !$0 { widgetMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(widgetMessage ?? "") }
        .alert("Style was not changed", isPresented: Binding(
            get: { styleError != nil }, set: { if !$0 { styleError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(styleError ?? "") }
        .environment(\.pushNativePage, SteadyAction { page in path.append(page) })
        .environment(\.homeApps, home?.apps ?? [])
        .environment(\.goHome, SteadyAction { _ in showLauncher() })
        // Back on the launcher the summary may have changed (an item acknowledged).
        .onChange(of: path.count) { _, n in if n == 0 { current = nil; session.badges.refresh(); Task { await loadAttention() } } }
        .task(id: session.badges.snapshot) {
            guard home?.supportsBadges == true else { return }
            // Incoming receipts do not change administrator Attention. Keep its
            // bounded freshness check without reading the full list per upload.
            guard attentionBadgeKey != lastAttentionBadges || Date().timeIntervalSince(attentionCheckedAt) >= 60 else { return }
            // The modifier's next snapshot must not cancel an in-flight read.
            lastAttentionBadges = attentionBadgeKey; attentionCheckedAt = Date()
            Task { await loadAttention() }
        }
        .tint(Theme.accentText)
    }

    private var blockedCarriedCopy: some View {
        VStack(spacing: 16) {
            Text("Access needs verification").font(.headline)
            Text("Reconnect or sign in to verify access to this carried copy.").foregroundStyle(Theme.muted)
            Button("Retry connection") { session.carried?.syncNow() }.buttonStyle(.borderedProminent)
            Button("HMC Home") { showLauncher(); Task { await load() } }
                .accessibilityIdentifier("hm.carried.home")
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg).tint(Theme.accentText)
    }

    /// Opens an app from the launcher or the bottom bar: it replaces whatever was open, so the
    /// bar switches apps instead of stacking them.
    private func open(_ entry: AppEntry) {
        guard current != entry.app || path.count != 1 else { return }
        var p = NavigationPath()
        p.append(entry.app)
        path = p
        current = entry.app
    }

    private func openWidget(_ tap: WidgetTap) async {
        let interval = Self.launchLog.beginInterval("Route widget")
        defer { Self.launchLog.endInterval("Route widget", interval) }
        consideredDefault = true
        let client = session.client
        let link = tap.link
        guard let account = WidgetAccount.current, account.id == link.scope, account.user == user else {
            showLauncher()
            widgetMessage = translated("This widget was made for an earlier sign-in. It is refreshing now.")
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        guard let app = link.app else { showLauncher(); return }
        func valid() -> Bool { !Task.isCancelled && session.client === client && WidgetAccount.current == account }

        // The launcher this account already holds is what a manual tap opens from. Open from it
        // at once; the live launcher then confirms the mount behind the app.
        let held = (home ?? session.carried?.home)?.apps.first { $0.app == app }
        if let held { show(held, for: tap) }
        do throws(HMError) {
            let entry = try await client.home().apps.first { $0.app == app }
            guard valid(), held == nil || self.current == app else { return }
            guard let entry else {
                showLauncher()
                widgetMessage = translated("This app is unavailable.")
                return
            }
            if held?.basePath != entry.basePath { show(entry, for: WidgetTap(link: link)) }
        } catch {
            guard valid() else { return }
            switch error {
            case .unauthenticated: session.expired()
            case .forbidden:
                showLauncher()
                widgetMessage = translated("This app is unavailable.")
            default:
                if held == nil { widgetMessage = translated("Could not verify access to this app.") }
            }
        }
    }

    private func show(_ entry: AppEntry, for tap: WidgetTap) {
        var destination = NavigationPath()
        destination.append(WidgetAppRoute(id: tap.id, entry: entry, link: tap.link))
        path = destination
        current = entry.app
    }

    private func showLauncher() {
        consideredDefault = true
        path = NavigationPath(); current = nil
    }

    private func openSearch() {
        showLauncher()
        withAnimation(.snappy) { searching = true }
    }

    private func closeSearch() {
        search.query = ""
        searchFocused = false
        withAnimation(.snappy) { searching = false }
    }

    private var homeBar: some View {
        HStack(spacing: 0) {
            Button(action: showLauncher) {
                HMCMark(size: 28, tile: false)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Home")
            PaperHeader.Title(text: Text("HMC"))
            Spacer(minLength: 4)
            Button(action: openSearch) {
                Image(systemName: "magnifyingglass").font(.system(size: 20))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Search every app")
            light
            menu
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .background(PaperHeader.surface)
        .overlay(alignment: .bottom) { PaperHeader.Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hm.home.bar")
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.faint)
                TextField("Search every app", text: $search.query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    // With it on, fast typing left the query one letter short ("zebracrossin" for
                    // "zebracrossing", simulator 2026-10-21), and names are not words to correct.
                    .autocorrectionDisabled()
                if !search.query.isEmpty {
                    Button { search.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(Theme.faint)
                        .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 10).frame(minHeight: 38)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
            Button("Cancel", action: closeSearch)
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.base0)
        .transition(.move(edge: .top).combined(with: .opacity))
        .task { searchFocused = true }
    }

    private var launcher: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error, home == nil {
                    Text(error).foregroundStyle(Theme.danger).font(.subheadline)
                        .accessibilityIdentifier("hm.home.error")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised))
                }
                // No Home banner for a failed carried sync (hmobile#252): the
                // copy still opens, so the app's tile carries a mark and the app's own status band
                // holds the cause and Sync now. A red banner on each wake read as a breakage.
                tools
                if let preferenceError {
                    Text(preferenceError).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("hm.home.preference-error")
                }
                if networkAvailable != false, let summary = session.badges.currentSummary {
                    Text(summary).font(.subheadline).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("hm.home.badge-total")
                }
                if session.badges.permissionDenied, session.badges.currentSummary != nil {
                    Text("Phone icon badges are off. App tiles still show counts.").font(.caption).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("hm.home.badge-permission")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 160 : 96), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(launcherTiles) { tile in
                        if rearranging, tile.key != nil {
                            launcherTile(tile)
                                .modifier(HomeJiggle())
                                .onDrag { draggingApp = tile.key; return NSItemProvider(object: tile.id as NSString) }
                                .dropDestination(for: String.self) { values, _ in
                                    guard let dragged = draggingApp, values == [dragged], let key = tile.key,
                                          !savingHome, dragged != key else { return false }
                                    draggingApp = nil; move(dragged, to: key)
                                    return true
                                }
                        } else {
                            launcherTile(tile)
                                .contextMenu {
                                    if home?.supportsPreferences == true {
                                        if case .app(let entry) = tile {
                                            Button(home?.preferences?.defaultApp == entry.app ? "Stop opening first" : "Open first") {
                                                Task { await saveHome(defaultApp: home?.preferences?.defaultApp == entry.app ? .none : .app(entry.app)) }
                                            }
                                        }
                                        if tile.key != nil { Button("Rearrange") { rearranging = true } }
                                    }
                                }
                        }
                    }
                    if isAdmin {
                        NavigationLink(value: HMCPage.store) {
                            Tile(name: translated("Add an app"), shadowed: false) {
                                Image(systemName: "plus").font(.system(size: 32, weight: .medium))
                                    .foregroundStyle(Theme.muted).frame(width: 64, height: 64)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 12)
                                            .strokeBorder(Theme.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                    }
                            }
                        }.buttonStyle(TileStyle())
                            .accessibilityLabel("Add an app").accessibilityIdentifier("hm.home.catalogue")
                    }
                }
                if loaded && (home?.apps.isEmpty ?? true) && (home?.links.isEmpty ?? true) && error == nil {
                    Text("No apps are mounted for you yet.").foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity)
                }
                if !loaded { WorkProgress().frame(maxWidth: .infinity) }
            }
            .padding(16)
        }
        .refreshable { requestHomeRefresh(userInitiated: true) }
        // Upload receipts can invalidate counts repeatedly. Overlay progress so
        // refreshing the authoritative snapshot never moves launcher controls.
        .overlay(alignment: .top) {
            if savingHome {
                WorkProgress(translated("Saving Home")).accessibilityIdentifier("hm.home.preference-progress").allowsHitTesting(false)
            } else if userRefreshing && homeLoading {
                WorkProgress().padding(.horizontal, 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Refreshing Home").accessibilityValue("In progress")
                    .accessibilityIdentifier("hm.home.refresh-progress").allowsHitTesting(false)
            }
        }
    }

    /// Administration is one pull-down; members keep their own app settings.
    @ViewBuilder private var settingsButton: some View {
        if isAdmin {
            Menu {
                ForEach(HMCPage.views, id: \.self) { page in
                    Button { path.append(page) } label: { Label(page.title, systemImage: settingsSymbol(page)) }
                }
                Button { adminSearching = true } label: { Label("Search settings", systemImage: "magnifyingglass") }
            } label: { settingsIcon }
                .accessibilityLabel("Settings menu")
        } else {
            Button { path.append(Self.settingsRoute) } label: {
                settingsIcon
            }.accessibilityLabel("App settings")
        }
    }
    private var settingsIcon: some View {
        Image(systemName: "gearshape").font(.system(size: 20))
            .foregroundStyle(Theme.muted)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func settingsSymbol(_ page: HMCPage) -> String {
        switch page {
        case .people: "person.2"
        case .apps: "square.grid.2x2"
        case .system: "server.rack"
        default: "gearshape"
        }
    }
    private var tools: some View {
        HStack(spacing: 4) {
            settingsButton.buttonStyle(.plain)
            UploadsLink()
            Spacer()
            if rearranging {
                Button("Done") { rearranging = false; draggingApp = nil }
                    .accessibilityIdentifier("hm.home.rearrange-done")
            }
        }
    }
    private var status: HomeStatus {
        let level: HomeStatus.Attention
        if !isAdmin { level = .notRequired }
        else {
            switch attention?.level {
            case .green?: level = .green
            case .yellow?: level = .yellow
            case .red?: level = .red
            default: level = .unknown
            }
        }
        return HomeStatus.resolve(loaded: loaded, usable: home != nil, connectionFailed: error != nil || networkAvailable == false, attention: level)
    }
    private var statusText: String {
        switch status {
        case .loading: translated("Connecting to HMC")
        case .green: translated("HMC connected")
        case .yellow: error != nil || networkAvailable == false ? translated("HMC connection interrupted") : attention == nil ? translated("Attention status unavailable") : translated("HMC needs attention")
        case .red: error != nil && home == nil ? translated("HMC not answering") : translated("HMC needs urgent attention")
        }
    }
    private var light: some View {
        Button { statusShown = true } label: {
            HStack(spacing: 5) {
                Circle().fill(status == .green ? Theme.good : status == .yellow ? Theme.warning : status == .red ? Theme.danger : Theme.faint)
                    .frame(width: 10, height: 10)
                if let attention, attention.red + attention.yellow > 0 {
                    Text("\(attention.red + attention.yellow)")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(statusText + (attention.map { $0.red + $0.yellow > 0 ? ", " + translated("\($0.red + $0.yellow) need attention") : "" } ?? "")).accessibilityValue(status.rawValue)
        .accessibilityIdentifier("hm.home.status")
        .popover(isPresented: $statusShown) {
            VStack(alignment: .leading, spacing: 4) {
                Text(statusText).font(.headline).padding(.bottom, 8)
                if isAdmin, let attention {
                    Button {
                        statusShown = false
                        path.append(AttentionView.route)
                    } label: { statusRow(translated("Needs attention"), "\(attention.red + attention.yellow)") }
                        .buttonStyle(.plain).foregroundStyle(attention.red + attention.yellow > 0 ? Theme.accentText : Color.primary)
                        .accessibilityIdentifier("hm.status.attention")
                        .accessibilityHint(attention.red + attention.yellow > 0 ? "Open Attention" : "Open Attention history")
                } else if isAdmin {
                    statusRow(translated("Needs attention"), translated("Unavailable"))
                        .accessibilityIdentifier("hm.status.attention")
                }
                // A member may not read the whole count, so its absence is no news to them.
                if let summary = session.badges.summary, session.badges.currentSummary == nil, isAdmin || (session.badges.snapshot?.total ?? 0) > 0 {
                    Text(summary).font(.footnote).foregroundStyle(Theme.muted)
                        .accessibilityIdentifier("hm.status.badge-total")
                }
                if loaded, home != nil, error == nil, networkAvailable != false {
                    statusRow(translated("Connection"), translated("OK")).accessibilityIdentifier("hm.status.connection")
                } else {
                    Button(action: retryConnection) { statusRow(translated("Connection"), translated("Not OK")) }
                        .buttonStyle(.plain).foregroundStyle(Theme.accentText)
                        .disabled(homeLoading || retrying)
                        .accessibilityIdentifier("hm.status.connection")
                        .accessibilityHint(retrying ? "Retrying connection" : "Retry connection")
                }
            }
            .padding().frame(width: 300).fixedSize(horizontal: false, vertical: true)
            .presentationCompactAdaptation(.popover)
            .sensoryFeedback(.impact(weight: .light), trigger: retrySerial)
        }
    }

    private func statusRow(_ label: String, _ value: String) -> some View {
        Text(label + ": " + value)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
    }

    private func retryConnection() {
        guard !homeLoading, !retrying else { return }
        retrying = true
        retrySerial += 1
        Task {
            await load(userInitiated: true)
            retrying = false
        }
    }

    /// `.hmc-menu`: who is signed in, then Account, this app's settings (Receipts is there),
    /// Info (hmobile#254), Sign out. Search and Uploads are buttons on Home already (hmobile#243).
    private var menu: some View {
        Menu {
            Section("\(home?.me?.display ?? account?.display ?? user) (\(home?.me?.handle ?? account?.handle ?? user))") {
                Button { path.append(HMCPage.account) } label: { Label("Account", systemImage: "person") }
                Button { path.append(Self.settingsRoute) } label: { Label("App settings", systemImage: "gearshape") }
                Button { path.append(HMCPage.info) } label: { Label("Info", systemImage: "info.circle") }
            }
            // Two rows in the menu itself, not a submenu. Not a Picker: in a menu it drops the caption.
            if let style = account?.style {
                Section("Style") {
                    ForEach(Self.styles(with: style), id: \.self) { word in
                        Toggle(word.prefix(1).uppercased() + word.dropFirst(), isOn: Binding(get: { word == style }, set: { _ in setStyle(word) }))
                    }
                }.disabled(savingStyle)
            }
            Button(role: .destructive) { session.asksSignOut = true } label: {
                Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
            }
        } label: {
            Text(String((home?.me?.display ?? account?.display ?? user).prefix(1)).uppercased())
                .font(.footnote.weight(.semibold).monospaced())
                .foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(width: 32, height: 32)
                .overlay { Circle().strokeBorder(Theme.borderStrong) }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Account: \(home?.me?.display ?? account?.display ?? user)")
    }

    /// A word a newer HMC added is shown as it is, ticked.
    private static func styles(with current: String) -> [String] {
        let known = ["sketchy", "brushy"]
        return known.contains(current) ? known : known + [current]
    }

    private func setStyle(_ style: String) {
        guard !savingStyle, style != account?.style else { return }
        savingStyle = true
        let client = session.client
        Task {
            defer { savingStyle = false }
            do throws(HMError) {
                let saved = try await client.setStyle(style)
                guard session.client === client else { return }
                account = saved
                // A read already on its way may carry the old drawings: let it end, then read again.
                await homeTask?.value
                await load()
            } catch .unauthenticated {
                if session.client === client { session.expired() }
            } catch {
                if session.client === client { styleError = SignInView.message(error) }
            }
        }
    }

    private var launcherTiles: [LauncherTile] {
        let tiles = (home?.apps ?? []).map(LauncherTile.app) + (home?.links ?? []).map(LauncherTile.link)
        let order = home?.preferences?.order ?? []
        let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return tiles.enumerated().sorted {
            let a = $0.element.key.flatMap { rank[$0] } ?? order.count
            let b = $1.element.key.flatMap { rank[$0] } ?? order.count
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }

    @ViewBuilder private func launcherTile(_ tile: LauncherTile) -> some View {
        switch tile {
        case .app(let entry): appTile(entry)
        case .link(let link):
            Button {
                if !rearranging, let u = URL(string: link.url, relativeTo: session.origin) { openURL(u.absoluteURL) }
            } label: {
                Tile(name: link.name, note: "link") {
                    AppIcon(url: link.icon.map { resolve($0, against: session.origin) }, name: link.name)
                }
            }
            .buttonStyle(TileStyle()).accessibilityIdentifier("hm.home.link." + link.url)
            .accessibilityLabel(link.name)
            .accessibilityHint("Opens a link")
            .disabled(savingHome)
            .accessibilityAction(named: "Move to first tile") {
                if let key = tile.key, let first = launcherTiles.first?.key { move(key, to: first) }
            }
        }
    }

    private func appTile(_ entry: AppEntry) -> some View {
        let badge = session.badges.label(for: entry, updates: updateApps, connected: networkAvailable != false)
        // After 3 minutes failing, not at the first failure (hmobile#252).
        let attention = session.carried?.marked.contains(entry.app) == true
        return Button { if !rearranging { open(entry) } } label: {
            Tile(name: entry.name ?? entry.app, badge: badge?.text, updateAvailable: badge?.updateAvailable ?? false, attention: attention) {
                AppIcon(url: iconURL(entry), name: entry.name ?? entry.app)
            }
        }
        .buttonStyle(TileStyle()).accessibilityIdentifier("hm.home.app." + entry.app)
        .accessibilityLabel(entry.name ?? entry.app)
        .accessibilityValue([badge?.value, attention ? translated("Sync needs attention") : nil, home?.preferences?.defaultApp == entry.app ? translated("Opens first") : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        .disabled(savingHome)
        .accessibilityAction(named: "Move to first tile") {
            if let first = launcherTiles.first?.key, home?.supportsPreferences == true { move(entry.app, to: first) }
        }
    }

    private func move(_ app: String, to target: String) {
        guard let home, home.supportsPreferences, let preferences = home.preferences else { return }
        let order = preferences.moving(app, to: target, apps: launcherTiles.compactMap(\.key))
        guard order != preferences.order else { return }
        Task { await saveHome(order: order) }
    }

    private func saveHome(order: [String]? = nil, defaultApp: HomeDefault = .unchanged) async {
        guard !savingHome, !homeLoading, home?.supportsPreferences == true else { return }
        let client = session.client
        savingHome = true; preferenceError = nil
        defer { savingHome = false }
        do {
            _ = try await client.putHome(order: order, defaultApp: defaultApp)
            let fresh = try await client.home()
            guard session.client === client else { return }
            home = fresh
            session.acceptBadgeHome(fresh)
            await session.carried?.accept(fresh)
        } catch {
            guard session.client === client else { return }
            // A lost answer can follow a committed write. Reconcile on the next
            // ordinary read; do not replay the write or present optimistic success.
            preferenceError = translated("Home could not be confirmed. ") + SignInView.message(error)
        }
    }

    private func openDefaultIfNeeded() {
        guard !consideredDefault, let home else { return }
        consideredDefault = true
        if path.isEmpty, let id = home.preferences?.defaultApp,
           let entry = home.apps.first(where: { $0.app == id }) { open(entry) }
    }

    private func load(userInitiated: Bool = false) async {
        await requestHomeRefresh(userInitiated: userInitiated)?.value
    }

    @discardableResult private func requestHomeRefresh(userInitiated: Bool = false) -> Task<Void, Never>? {
        guard !savingHome else { return nil }
        if userInitiated { userRefreshing = true }
        if let homeTask { return homeTask }
        let read = UUID(); homeRead = read
        // SwiftUI can cancel the refreshable/scene task while its request finishes.
        // One owned read survives those callers; all triggers await the same work.
        let work = Task {
            await readHome(read)
            guard homeRead == read else { return }
            homeTask = nil; userRefreshing = false
        }
        homeTask = work
        return work
    }

    private func readHome(_ read: UUID) async {
        let client = session.client
        let started = Date()
        Telemetry.trace("home GET /_hmc/api/apps started")
        if home == nil { home = session.carried?.home }
        if home != nil { Self.launchLog.emitEvent("Launcher available") }
        openDefaultIfNeeded()
        homeLoading = true
        defer {
            if homeRead == read { homeLoading = false }
            if Task.isCancelled { Telemetry.trace("home GET /_hmc/api/apps cancelled") }
            else if homeRead != read || session.client !== client { Telemetry.trace("home GET /_hmc/api/apps retired") }
        }
        do {
            let h = try await client.home()
            guard !Task.isCancelled, homeRead == read, session.client === client else { return }
            let recovering = error != nil
            home = h; error = nil; loaded = true
            Telemetry.trace("home GET /_hmc/api/apps succeeded in \(String(format: "%.2fs", Date().timeIntervalSince(started)))")
            session.acceptBadgeHome(h)
            TileIcons.shared.keep(only: Set(h.apps.compactMap(iconURL) + h.links.compactMap { $0.icon.map { resolve($0, against: session.origin) } }))
            await session.carried?.accept(h, forceSync: recovering, asked: userRefreshing)
            guard !Task.isCancelled, homeRead == read, session.client === client else { return }
            Self.launchLog.emitEvent("Launcher refreshed")
            openDefaultIfNeeded()
            let value = try? await client.account()
            guard !Task.isCancelled, homeRead == read, session.client === client else { return }
            if let value, !savingStyle { account = value }
            await HouseholdLanguage.refresh(client, account: value)
            guard !Task.isCancelled, homeRead == read, session.client === client else { return }
            await uploads.setLimit(h.upload)
        } catch .unauthenticated {
            guard !Task.isCancelled, homeRead == read, session.client === client else { return }
            session.expired()
        } catch .forbidden {
            guard !Task.isCancelled, homeRead == read, session.client === client else { return }
            session.badges.clear()
            home = nil
            await session.carried?.refuse()
            self.error = translated("Access to this launcher was refused")
        } catch {
            guard !Task.isCancelled, homeRead == read, session.client === client else { return }
            Telemetry.trace("home GET /_hmc/api/apps failed \(Telemetry.operationFailure(error)) in \(String(format: "%.2fs", Date().timeIntervalSince(started)))")
            let message: String
            if case .transport(let reason) = error { message = translated("HMC could not be reached: ") + reason }
            else { message = SignInView.message(error) }
            self.error = home == nil ? message : networkAvailable == false
                ? translated("Offline · using carried apps") : translated("Could not refresh HMC · using carried apps")
        }
        loaded = true
        guard !Task.isCancelled, homeRead == read, session.client === client else { return }
        openDefaultIfNeeded()
        Task { await loadAttention() }
    }

    private var attentionBadgeKey: String? {
        guard let snapshot = session.badges.snapshot else { return nil }
        return String(snapshot.hmc.attention) + "|" + snapshot.apps.sorted { $0.app < $1.app }
            .map { $0.app + ":" + String($0.attention) }.joined(separator: "|")
    }

    private func loadAttention() async {
        let read = UUID(); attentionRead = read
        lastAttentionBadges = attentionBadgeKey; attentionCheckedAt = Date()
        let client = session.client
        guard isAdmin else { attentionResponse = nil; return }
        attentionLoading = true
        defer { if attentionRead == read { attentionLoading = false } }
        do {
            let value = try await client.attention()
            guard !Task.isCancelled, attentionRead == read, session.client === client else { return }
            attentionResponse = value
        } catch .unauthenticated {
            guard !Task.isCancelled, attentionRead == read, session.client === client else { return }
            attentionResponse = nil; session.expired()
        } catch {
            guard !Task.isCancelled, attentionRead == read, session.client === client else { return }
            attentionResponse = nil
        }
    }

    private func iconURL(_ e: AppEntry) -> URL? {
        guard let icon = e.icon else { return nil }
        return resolve(icon, against: session.client.app(e).base)
    }
}

/// A tile's image (SVG too, TileIcons), or its first letter while there is none.
private struct AppIcon: View {
    let url: URL?
    let name: String

    var body: some View { TileIconView(url: url, name: name) }
}

/// `.hmc-tile:hover` as a press: the tile's own background shows while held.
private struct TileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8).fill(configuration.isPressed ? Theme.hover : .clear))
            .contentShape(Rectangle())
    }
}

/// Begin the animation after insertion; a constant angle on a newly inserted
/// edit branch does not animate from an earlier view's state.
private struct HomeJiggle: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt = false
    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(reduceMotion ? 0 : tilt ? 1.5 : -1.5))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15).repeatForever(autoreverses: true), value: tilt)
            .onAppear { tilt = true }
    }
}

private enum LauncherTile: Identifiable {
    case app(AppEntry), link(Home.Link)
    var key: String? {
        switch self {
        case .app(let entry): entry.app
        case .link(let link): link.id.map { "link:" + $0 }
        }
    }
    var id: String {
        if let key { return key }
        if case .link(let link) = self { return "legacy-link:" + link.url }
        preconditionFailure("An app always has a tile key")
    }
}

/// Home's uploads button. It reads the queue itself: read in Home's body, every upload's start,
/// progress and answer redrew Home and the screens pushed over it.
private struct UploadsLink: View {
    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos

    var body: some View {
        let snapshot = uploads.snapshot
        let paused = snapshot?.paused == true
        let failed = snapshot?.entries.filter { $0.state == .failed && $0.dismissed != true }.count ?? 0
        let waiting = snapshot?.waiting ?? 0
        let total = waiting + failed
        NavigationLink(value: UploadsView.route) {
            Image("Home-upload")
                .renderingMode(.template).resizable().scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(Theme.muted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .overlay(alignment: .topLeading) {
                    if paused { cue("pause.circle.fill", ink: Theme.accentText) }
                }
                .overlay(alignment: .topTrailing) {
                    if total > 0 {
                        Text(total > 99 ? "99+" : String(total))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.badgeInk)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 15, minHeight: 15)
                            .background(Theme.accentText, in: Capsule())
                            .padding(2)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if failed > 0 { cue("exclamationmark.circle.fill", ink: Theme.danger) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(paused: paused, failed: failed, waiting: waiting))
        .accessibilityIdentifier("hm.home.uploads")
    }

    private func cue(_ symbol: String, ink: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(ink)
            .background(Theme.raised, in: Circle()).padding(2)
            .accessibilityHidden(true).allowsHitTesting(false)
    }

    private func label(paused: Bool, failed: Int, waiting: Int) -> String {
        let states = [
            paused ? translated("paused") : nil,
            failed > 0 ? translated("\(failed) failed") : nil,
            waiting > 0 ? translated("\(waiting) waiting") : nil,
        ].compactMap { $0 }
        return translated("Uploads") + ", " + (states.isEmpty ? (photos.enabled ? translated("on") : translated("off")) : states.joined(separator: ", "))
    }
}
