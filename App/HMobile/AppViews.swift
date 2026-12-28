import HMSDK
import ImageIO
import MapKit
import os
import SwiftUI
import WidgetKit

/// A queued entity create may omit a server-computed title. Keep its local
/// identity internal instead of presenting a UUID or guessing business rules.
extension Item {
    func contentTitle(in entity: ViewEntity) -> String {
        if let title = entity.field(.title).flatMap({ self[$0.key]?.string }), !title.isEmpty { return title }
        if id.hasPrefix("local:"), self["_hm_pending"] != nil { return translated("Pending item") }
        return id
    }
}

/// One app's content, native (hmobile#7, M3, contract 1.13 §13): the app's own `hm-app.json`
/// names `views`, the views document says per entity what to draw, and one generic list,
/// gallery, timeline or map draws it. An app without `views`, with no entity this client can
/// draw, or that fails before the first draw opens in the web view as before.
struct AppHost: View {
    @Environment(Session.self) private var session
    @Environment(\.goHome) private var goHome
    @Environment(\.pushNativePage) private var push
    let entry: AppEntry
    var widgetItem: WidgetItem? = nil
    var widgetItemMissing: () -> Void = {}
    /// One item of the app alone, for a search result: its own page, with Back to where it was tapped.
    var showing: FoundItem? = nil
    @State private var openedWidgetItem = false
    @State private var phase: Phase = .loading
    @State private var contract: AppContract?
    /// Whether the offline copy was removed when this app opened.
    @State private var openedOnline = false
    @State private var uploading = false
    @State private var help = false
    @State private var making = false
    /// Something was delivered while the Upload sheet was up, so the list reloads when it closes.
    @State private var changed = false

    enum Phase { case loading, native(AppViewsModel), web, failed(String) }
    private static let launchLog = OSSignposter(subsystem: "com.arzumani.hmobile", category: "Startup")
    private struct SettingsRoute: Hashable { let app: String; var kind: String? = nil }
    var body: some View {
        if let showing { found(showing) } else { screen }
    }

    @ViewBuilder private func found(_ item: FoundItem) -> some View {
        switch phase {
        case .loading:
            WorkProgress().paperPageTitle(item.title).task { await load() }
        case .native(let model) where model.all.entity(item.uri.kind)?.detail != nil:
            ItemPager(model: model, route: ItemRoute(kind: item.uri.kind, id: item.uri.id, title: item.title))
                .environment(\.contentInputs, ContentInputs(app: model.app, client: model.client, views: model.all))
        default:
            MountedWebPage(title: item.title, url: item.url, reuseWebView: false)
        }
    }

    @ViewBuilder private var screen: some View {
        switch phase {
        case .loading:
            WorkProgress()
                .paperPageTitle(title)
                .task { await load() }
        case .failed(let message):
            VStack(spacing: 16) {
                Text("Cannot open carried copy").font(.headline)
                Text(message).foregroundStyle(Theme.danger)
                Button("Retry") { session.carried?.syncNow(); reload() }
                Button("Open on the web") { phase = .web }
            }.padding().paperPageTitle(title)
        case .web:
            WebAppView(title: title, url: session.client.app(entry).base)
                .task { openWidgetItem() }
                .onChange(of: widgetItem?.target) { openWidgetItem() }
                .toolbar {
                    if let url = mountedDealsURL {
                        PaperHeaderItem(placement: .topBarTrailing) {
                            Button { openDeals(at: url) } label: { Label("Deals", systemImage: "tag").labelStyle(.iconOnly) }
                        }
                    }
                    if let url = mountedAccountURL {
                        PaperHeaderItem(placement: .topBarTrailing) {
                            Button { openMountedSettings(translated("Account"), at: url) } label: { Image(systemName: "person.crop.circle") }
                                .accessibilityLabel("Account")
                        }
                    } else if entry.app == "hmarchivist" {
                        PaperHeaderItem(placement: .topBarTrailing) {
                            Button {
                                let url = session.client.app(entry).base.appendingPathComponent("account")
                                openMountedSettings(translated("App settings"), at: url)
                            } label: { Image(systemName: "gearshape") }
                                .accessibilityLabel("App settings")
                        }
                    }
                }
        case .native(let model):
            AppViewsScreen(model: model, account: model.ownBars ? { AnyView(accountItems(model)) } : nil,
                           tools: { AnyView(tools(model)) }, search: contract?.search)
                .environment(\.commonTools, { AnyView(commonTools(model)) })
                .task { openWidgetItem(model: model) }
                // Back from Offline mode after its copy was removed or kept again: read from the right place.
                .onAppear { if let library = session.carried, library.isRemoved(entry) != openedOnline { reload() } }
                .onChange(of: widgetItem?.target) { openWidgetItem(model: model) }
                .environment(\.contentInputs, ContentInputs(app: model.app, client: model.client, views: model.all))
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let library = session.carried, let reader = model.client.carried {
                        CarriedStatusView(library: library, app: entry.app, reader: reader)
                    }
                }
                // Its own app's news only: another app's sync must not restart these lists (hmobile#455).
                .onChange(of: session.carried?.appRevisions[model.app]) { _, value in
                    model.changed.removeAll(); model.removed.removeAll()
                    model.carriedRevision = value ?? 0
                }
                .modifier(HostTitle(title: model.ownBars ? nil : title))
                // As the web view: the HMC mark replaces Back.
                .navigationBarBackButtonHidden(true)
                .background { NativeBackSwipe().frame(width: 0, height: 0) }
                .toolbar {
                    // HMFoto's, HMeme's, HMBI's and HMTrip's sections draw their own floating header (hmobile#466, #479).
                    if !model.ownBars {
                        PaperHeaderItem(placement: .topBarLeading) {
                            Button { goHome() } label: {
                                HMCMark(size: 28, tile: false)
                                    .frame(width: PaperHeader.target, height: PaperHeader.target)
                                    .contentShape(Rectangle())
                            }.accessibilityLabel("HMC home")
                        }
                        PaperHeaderItem(placement: .topBarTrailing) { toolsMenu(model) }
                        PaperHeaderItem(placement: .topBarTrailing) { accountMenu(model) }
                    }
                }
                .sheet(isPresented: $uploading, onDismiss: { if changed { reload() } }) {
                    if let ingest = contract?.ingest {
                        AppUploadView(app: entry.app, title: title, ingest: ingest) { changed = true }
                            .appTheme(model.all.theme)
                    }
                }
                .fullScreenCover(isPresented: $making, onDismiss: { if changed { reload() } }) {
                    MemeMaker(model: model) { changed = true }.appTheme(model.all.theme)
                }
                .sheet(isPresented: $help) {
                    AppHelpView(title: title, paragraphs: model.all.helpParagraphs(in: model.lang)).appTheme(model.all.theme)
                }
                // A value route, as the item rows it pushes: an `isPresented` push mixed with
                // value pushes reset the Ask screen and dropped the item on the sim.
                .navigationDestination(for: AppAskView.Route.self) { _ in
                    if let a = model.all.ask { AppAskView(model: model, ask: a).appTheme(model.all.theme) }
                }
                .navigationDestination(for: CarriedChangesRoute.self) { route in
                    if route.app == entry.app, let library = session.carried, let reader = model.client.carried {
                        CarriedChangesView(reader: reader, library: library, client: model.client)
                    }
                }
                .navigationDestination(for: ItemRoute.self) { ItemPager(model: model, route: $0).environment(\.contentInputs, ContentInputs(app: model.app, client: model.client, views: model.all)) }
                .navigationDestination(for: SettingsRoute.self) { route in
                    Group {
                        if let kind = route.kind, let entity = model.settingsEntities.first(where: { $0.kind == kind }) {
                            EntityView(model: model, entity: entity, heading: entity.title.text(in: model.lang))
                        } else {
                            List {
                                ForEach(model.settingsEntities) { entity in
                                    NavigationLink(value: SettingsRoute(app: entry.app, kind: entity.kind)) {
                                        Label(entity.title.text(in: model.lang), systemImage: AppViewsScreen.symbol(entity.icon))
                                    }
                                }
                            }
                            .paperPageTitle(model.product == "hmtree" ? translated("Trees and families") : translated("Settings"))
                        }
                    }
                    .appTheme(model.all.theme)
                }
                .appTheme(model.all.theme)
        }
    }

    private func openWidgetItem(model: AppViewsModel? = nil) {
        guard !openedWidgetItem, let item = widgetItem else { return }
        openedWidgetItem = true
        if let model, model.showsTrip(item.target.kind), item.resolved != nil || model.client.carried != nil {
            // The app's own first screen, on this trip: not a page of the trip's fields (refs #431).
            model.tripFocus = item.target
        } else if let model, model.all.entity(item.target.kind) != nil, item.resolved != nil || model.client.carried != nil {
            let route = ItemRoute(kind: item.target.kind, id: item.target.id, title: item.resolved?.label ?? title)
            push(NativePage {
                ItemPager(model: model, route: route)
                    .environment(\.contentInputs, ContentInputs(app: model.app, client: model.client, views: model.all))
            })
        } else if let resolved = item.resolved {
            push(NativePage { WidgetWebItem(item: resolved, appName: title) })
        } else {
            widgetItemMissing()
        }
    }

    private func accountMenu(_ model: AppViewsModel) -> some View {
        Menu { accountItems(model) } label: {
            Image(systemName: "person.crop.circle").frame(minWidth: PaperHeader.target, minHeight: PaperHeader.target)
        }
        .accessibilityLabel("\(title) menu")
    }

    @ViewBuilder private func tools(_ model: AppViewsModel) -> some View {
        if model.tripEntity != nil {
            if let url = mountedDealsURL {
                Button { openDeals(at: url) } label: { Label("Deals", systemImage: "tag") }
            }
            askItem(model)
            webItem
            helpItem(model)
        } else if model.sectioned {
            sectionTools(model)
        } else if model.calendarEntity == nil { photoTools(model) } else {
            Section {
                if let ingest = contract?.ingest, ingest.intoOnly != true {
                    Button { changed = false; uploading = true } label: { Label("Add from a document", systemImage: "doc.badge.plus") }
                }
            }
            Section {
                webItem
                helpItem(model)
            }
        }
    }

    /// HMFoto's tools, over Search: the app's own, then what its web keeps behind its wrench.
    /// HMeme's, beside the dice too: making one comes first.
    @ViewBuilder private func photoTools(_ model: AppViewsModel) -> some View {
        if model.memes {
            Section {
                Button { changed = false; making = true } label: { Label("Make a meme", systemImage: "face.smiling") }
                uploadItem
            }
            Section {
                Button { openWebTool("Describe a meme", "caption") } label: { Label("Describe a meme", systemImage: "text.below.photo") }
                askItem(model)
                webItem
                helpItem(model)
            }
        } else {
            pictureTools(model)
        }
    }

    /// The six apps' tools: what the person came to do first, then what is set up rarely (hmkit design/maui.md, P8).
    @ViewBuilder private func sectionTools(_ model: AppViewsModel) -> some View {
        let product = model.product ?? model.app
        Section {
            switch product {
            case "hmnews":
                Button { model.newsForm = .thread(.init()) } label: { Label("New thread", systemImage: "tag") }
                Button { model.newsForm = .rule(.init()) } label: { Label("New rule", systemImage: "bell") }
                webPage(translated("What the app is doing"), "chart.bar", "dashboard")
            case "hmtree":
                if let tree = model.treeEntity {
                    ForEach(tree.entityActions) { a in Button { model.asked = a } label: { Label(a.label.text(in: model.lang), systemImage: "person.badge.plus") } }
                }
                // The web opens its largest tree unless told which one is open here.
                webPage(translated("Check the data"), "checklist", "",
                        "review" + (UserDefaults.standard.string(forKey: "choice.\(model.app).person.tree").map { "&tree=" + $0 } ?? ""))
                ForEach(model.treeEntity?.choices.filter { $0.create != nil } ?? []) { f in
                    Button { model.askedChoice = f } label: { Label(f.create!.label.text(in: model.lang), systemImage: "plus.square") }
                }
                NavigationLink(value: SettingsRoute(app: entry.app)) { Label("Trees and families", systemImage: "tree") }
            default:
                uploadItem
                if product == "hmarchivist" {
                    if entry.scan != nil { Button { Task { await session.scans.open(app: entry.app) } } label: { Label("Scan", systemImage: "doc.viewfinder") } }
                    if let place = model.archive.place, !model.archive.webOnly {
                        Button { model.archive.naming = place } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    }
                }
            }
        }
        if product == "hmarchivist" {
            Section {
                if let rules = model.all.entity("rule") {
                    Button { push(NativePage {
                        EntityView(model: model, entity: rules).paperPageTitle(rules.title.text(in: model.lang)).appTheme(model.all.theme)
                            .navigationDestination(for: ItemRoute.self) { ItemPager(model: model, route: $0) }
                    }) } label: { Label(rules.title.text(in: model.lang), systemImage: "arrow.triangle.branch") }
                }
                webPage(translated("Operations"), "gearshape", "ops")
            }
        }
        commonTools(model)
    }

    private func commonTools(_ model: AppViewsModel) -> some View {
        Section {
            askItem(model)
            webItem
            helpItem(model)
        }
    }

    private func webPage(_ title: String, _ symbol: String, _ path: String, _ query: String? = nil) -> some View {
        Button {
            var url = URLComponents(url: session.client.app(entry).base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
            url?.query = query
            if let url = url?.url { push(NativePage { MountedWebPage(title: title, url: url, reuseWebView: false) }) }
        } label: { Label(title, systemImage: symbol) }
    }

    @ViewBuilder private func askItem(_ model: AppViewsModel) -> some View {
        if model.all.ask != nil {
            NavigationLink(value: AppAskView.Route(app: entry.app)) { Label("Ask AI", systemImage: "sparkles") }
        }
    }
    @ViewBuilder private var uploadItem: some View {
        if let ingest = contract?.ingest, ingest.intoOnly != true {
            Button { changed = false; uploading = true } label: { Label("Upload", systemImage: "square.and.arrow.up") }
        }
    }
    @ViewBuilder private func helpItem(_ model: AppViewsModel) -> some View {
        if model.all.help != nil {
            Button { help = true } label: { Label("Help", systemImage: "questionmark.circle") }
        }
    }
    private var webItem: some View {
        Button { phase = .web } label: { Label("Open on the web", systemImage: "safari") }
    }

    @ViewBuilder private func pictureTools(_ model: AppViewsModel) -> some View {
        Section { toolsItems(model) }
        Section {
            Button { openWebTool("Describe a photo", "caption") } label: { Label("Describe a photo", systemImage: "text.below.photo") }
            Button { openWebTool("Remove dust and glare", "corrections") } label: { Label("Remove dust and glare", systemImage: "wand.and.stars") }
            askItem(model)
        }
    }

    /// One of the web's own screens, named by its fragment.
    private func openWebTool(_ title: String, _ screen: String) {
        guard var url = URLComponents(url: session.client.app(entry).base, resolvingAgainstBaseURL: false) else { return }
        url.fragment = screen
        if let url = url.url { push(NativePage { MountedWebPage(title: title, url: url, reuseWebView: false) }) }
    }

    @ViewBuilder private func accountItems(_ model: AppViewsModel) -> some View {
        if let url = mountedAccountURL {
            Button { openMountedSettings("Account", at: url) } label: { Label("Account", systemImage: "person") }
        } else {
            NavigationLink(value: HMCPage.account) { Label("Account", systemImage: "person") }
        }
        if contract?.sync != nil, let library = session.carried {
            Button {
                push(NativePage {
                    OfflineModeView(entry: entry, library: library, lang: model.lang).appTheme(model.all.theme)
                })
            } label: { Label("Offline mode", systemImage: "arrow.down.circle") }
            .accessibilityIdentifier("hm.offline.settings")
        }
        NavigationLink(value: HMCPage.info) { Label("About", systemImage: "info.circle") }
        Button(action: reload) { Label("Reload", systemImage: "arrow.clockwise") }
        Button(role: .destructive) { session.asksSignOut = true } label: {
            Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
        }
    }

    /// Keep app-specific actions together. HMobile's settings are on HMC Home.
    private func toolsMenu(_ model: AppViewsModel) -> some View {
        Menu { toolsItems(model) } label: {
            Image(systemName: "wrench.and.screwdriver").frame(minWidth: PaperHeader.target, minHeight: PaperHeader.target)
        }
        .accessibilityLabel("\(title) tools")
    }

    @ViewBuilder private func toolsItems(_ model: AppViewsModel) -> some View {
        if !model.settingsEntities.isEmpty {
            NavigationLink(value: SettingsRoute(app: entry.app)) { Label("Settings", systemImage: "gearshape") }
        }
        uploadItem
        helpItem(model)
        if let url = mountedDealsURL {
            Button { openDeals(at: url) } label: { Label("Deals", systemImage: "tag") }
        }
        webItem
    }

    /// The personal Account destinations exposed by these apps' browser menus.
    private var mountedAccountURL: URL? {
        let path: String
        switch entry.product ?? entry.app {
        case "hmbi": path = "account"
        case "hmtrip": path = "settings"
        default: return nil
        }
        return session.client.app(entry).base.appendingPathComponent(path)
    }

    private func openMountedSettings(_ title: String, at url: URL) {
        push(NativePage { MountedWebPage(title: title, url: url) })
    }

    private var mountedDealsURL: URL? {
        guard (entry.product ?? entry.app) == "hmtrip" else { return nil }
        return session.client.app(entry).base.appendingPathComponent("deals")
    }

    private func openDeals(at url: URL) {
        // HMTrip remembers filters per person on the server. Reenter through a fresh
        // request so changes made in a browser are visible here.
        push(NativePage { MountedWebPage(title: translated("Deals"), url: url, reuseWebView: false) })
    }

    /// Fetches the contract and views again: a new app version, or what an upload added.
    private func reload() {
        Self.cache[cacheKey] = nil
        phase = .loading
    }

    private var title: String { entry.name ?? entry.app }
    private var cacheKey: String { "\(session.origin.absoluteString)/\(session.carried?.account ?? "")/\(entry.basePath)@\(entry.version)" }

    /// 1.15 (hmkit#241, #244): the views say what the web has, in its order, and how a gallery
    /// draws, so the client stops guessing. Proposed, not pinned: an app answering 1.15 is the
    /// scratch mock until homesrv lands it.
    static func declares(_ c: AppContract?) -> Bool {
        guard let v = c.flatMap({ ContractVersion($0.contract) }) else { return false }
        return v.major > 1 || (v.major == 1 && v.minor >= 15)
    }

    private func load() async {
        let interval = Self.launchLog.beginInterval("Open app")
        defer { Self.launchLog.endInterval("Open app", interval) }
        let owner = session.client
        var app = owner.app(entry)
        openedOnline = session.carried?.isRemoved(entry) == true
        do throws(HMError) {
            do {
                if let reader = try await session.carried?.reader(entry) { app = app.carrying(reader) }
            } catch { throw .transport(String(describing: error)) }
            let key = cacheKey
            let raw: ViewsDocument
            if let held = Self.cache[key], app.carried == nil, let contract, contract.sync == nil {
                raw = held
            } else {
                let c = try await app.contract()
                contract = c
                if c.sync != nil, app.carried == nil {
                    do {
                        if let reader = try await session.carried?.reader(entry, declared: true) { app = app.carrying(reader) }
                    } catch { throw .transport(String(describing: error)) }
                    session.carried?.requestSync()
                } else if c.sync == nil {
                    app.carried = nil
                }
                guard let rel = c.views else { phase = .web; return }
                raw = try await app.views(at: rel)
                if app.carried == nil { Self.cache[key] = raw }
            }
            let doc = raw.resolvingCustomLayouts(for: entry)
            // On 1.15 the first entity is the home, the one the web opens on (hmkit#244). Before,
            // an entity this client draws bespoke comes first (hmbi's calendar, hmobile#84).
            let declared = Self.declares(contract)
            let drawable = doc.entities.filter { $0.layout() != nil }
                .sorted { a, b in !declared && Self.bespoke(a) && !Self.bespoke(b) }
            guard !drawable.isEmpty else { phase = .web; return }
            let lang = app.carried != nil ? HouseholdLanguage.offline(session.client.origin) : await HouseholdLanguage.current(session.client)
            guard session.client === owner, !Task.isCancelled else { return }
            phase = .native(AppViewsModel(app: entry.app, product: entry.product ?? entry.app, client: app,
                                         entities: drawable, all: doc, lang: lang, declared: declared,
                                         ingest: contract?.ingest, expired: { [weak session] in
                if session?.client === owner { session?.expired() }
            }))
        } catch .unauthenticated {
            if session.client === owner { session.expired() }
        } catch {
            if app.carried != nil || session.carried?.statuses[entry.app]?.readable == false || session.carried?.isRemoved(entry) == true {
                phase = .failed(SignInView.message(error))
            } else {
                phase = .web
            }
        }
    }

    private static func bespoke(_ e: ViewEntity) -> Bool {
        if case .custom? = e.layout() { return true }
        return false
    }

    /// Per app and version: the views document is the same for every person (§13).
    @MainActor private static var cache: [String: ViewsDocument] = [:]
}

/// What every screen of one app's views shares: the client, the entities, the language, and
/// the items an action changed or removed, so a list behind a detail shows the change.
@Observable @MainActor final class AppViewsModel {
    let app: String
    let product: String
    let client: AppClient
    let warm: WarmCache?
    var listSnapshots: ListSnapshots? { client.carried == nil ? warm?.lists : nil }
    let entities: [ViewEntity]
    let all: ViewsDocument
    let lang: String
    let expired: () -> Void
    var changed: [String: Item] = [:] {
        didSet { families.removeAll(); familyGraphs.removeAll(); passDeck?.cancel(); passDeck = nil }
    }
    var removed: Set<String> = [] {
        didSet { families.removeAll(); familyGraphs.removeAll(); passDeck?.cancel(); passDeck = nil }
    }
    /// An item to show in its entity's gallery (the detail's gallery button): the entity's screen
    /// takes it, switches to the gallery and scrolls there.
    var reveal: Reveal?
    /// An action of the open list, asked for from the tools: that list has the form.
    var asked: ViewAction?
    /// The same for a new choice, a tree.
    var askedChoice: ViewEntity.Filter?
    /// A thread's or a rule's form, asked for from the tools, the plus or a line of Follow.
    var newsForm: NewsForm?
    /// HMArchive's folders and questions.
    let archive = ArchiveDesk()
    /// A trip or a booking a widget opened: the itinerary at the root turns to it.
    var tripFocus: ItemURI?
    var tripEntity: ViewEntity? {
        product == "hmtrip" ? entities.first { $0.layouts.contains(.custom(Itinerary.module)) && Itinerary.fits($0) } : nil
    }
    func showsTrip(_ kind: String) -> Bool {
        guard let trip = tripEntity else { return false }
        return kind == trip.kind || kind == trip.fields.first { $0.key == "itinerary" }?.of
    }
    var carriedRevision = 0
    var calendarMutation = 0
    /// Counts category changes, so a month and its bookings behind the changed one are read again.
    var financeMutation = 0
    /// Whether this HMFin has the routes of Accounts and Investments (2.34.0); nil until asked.
    var financePages: Bool?
    var mediaPeople: [Item]?
    var mediaPeopleLoading = false
    var mediaPeopleError: String?

    struct Reveal: Equatable {
        let kind: String
        let id: String
        /// The item's month (`YYYY-MM`), where a list with a histogram restarts (`until`).
        let month: String?
    }

    /// The app declares 1.15's views: layouts as its web has them, the gallery's tile and columns.
    let declared: Bool
    let ingest: AppContract.Ingest?

    var treeEntity: ViewEntity? {
        guard product == "hmtree" else { return nil }
        return entities.first { $0.kind == "person" && $0.drawable().contains(.custom(FamilyTree.module)) }
    }
    var calendarEntity: ViewEntity? {
        entities.first { $0.drawable().contains(.custom(Agenda.module)) }
    }
    var scanEntity: ViewEntity? {
        entities.first { $0.drawable().contains(.custom(CardScan.module)) }
    }
    var treeLayouts: [ViewLayout] {
        guard let treeEntity else { return [] }
        return [.custom(FamilyTree.module), .map, .timeline].filter { treeEntity.drawable().contains($0) }
    }

    /// hmtree declares management through the ordinary entity/action contract. Keep its tree
    /// records under the app's Settings; the person's canvas remains the main content.
    var settingsEntities: [ViewEntity] {
        guard product == "hmtree", entities.contains(where: { $0.kind == "person" }) else { return [] }
        if treeEntity != nil { return entities.filter { $0.kind != "person" } }
        return entities.filter { $0.kind == "tree" }
    }
    var contentEntities: [ViewEntity] {
        // HMTrip's web opens only the trip itinerary. Supporting entities remain available
        // for record/document detail routes, not as competing root screens (refs #155).
        if product == "hmtrip", let trip = entities.first(where: { $0.layouts.contains(.custom(Itinerary.module)) }) { return [trip] }
        // Bookings are read behind a month's totals, not as a root list of their own (refs #430).
        // An older HMFin declares no documents or watch and keeps the month list alone.
        if product == "hmfin", entities.contains(where: { $0.kind == "month" }) {
            return ["month", "document", "watch"].compactMap { kind in entities.first { $0.kind == kind } }
        }
        if product == "hmnews", let topic = entities.first(where: { $0.kind == "topic" }) { return [topic] }
        // HMCards' matches exist only for one scan, inside its page.
        if scanEntity != nil { return entities.filter { $0.kind != "match" } }
        return entities.filter { entity in !settingsEntities.contains(where: { $0.kind == entity.kind }) }
    }
    /// HMFoto, HMeme and their other instances: the pictures fill the screen and the bars float (hmobile#466).
    var floats: Bool { app == "hmfoto" || product == "hmfoto" || memes }
    /// Apps whose sections draw the bars themselves (`FloatingBars`).
    var ownBars: Bool { floats || calendarEntity != nil || tripEntity != nil || sectioned }
    /// Apps whose sections `AppHome` puts together (hmkit design/maui.md).
    var sectioned: Bool {
        switch product ?? app {
        case "hmnews": entities.contains { $0.kind == "topic" }
        case "hmcards": scanEntity != nil && CardScan.children(entities) != nil
        case "hmfin": entities.contains { $0.kind == "month" }
        case "hmarchivist": entities.contains { $0.kind == "item" }
        case "hmtree": treeEntity != nil
        default: false
        }
    }
    var memes: Bool { app == "hmeme" || product == "hmeme" }
    var randomTab: ViewEntity? {
        guard memes else { return nil }
        return contentEntities.first { $0.list.randomizes && $0.field(.thumb) != nil && $0.drawable().contains(.gallery) }
    }

    init(app: String, product: String, client: AppClient, entities: [ViewEntity], all: ViewsDocument, lang: String, declared: Bool = false, ingest: AppContract.Ingest? = nil, expired: @escaping () -> Void = {}) {
        self.warm = WarmCache.lease(for: client)
        self.expired = expired
        self.product = product
        self.declared = declared; self.ingest = ingest
        (self.app, self.client, self.entities, self.all, self.lang) = (app, client, entities, all, lang)
    }

    static func key(_ kind: String, _ id: String) -> String { kind + "/" + id }

    /// A picture's name for VoiceOver. A meme's is the file it came in, the same for most of them: its day says more.
    func spoken(_ item: Item, in entity: ViewEntity) -> String {
        let title = item.contentTitle(in: entity)
        guard memes, title.range(of: #"^\S+\.(jpe?g|png|gif|webp|mp4|mov)$"#, options: [.regularExpression, .caseInsensitive]) != nil else { return title }
        guard let day = entity.field(.date).flatMap({ item[$0.key]?.string }).flatMap(ItemDate.init) else { return translated("Meme") }
        return translated("Meme of \(ViewFormat.long(day))")
    }

    func current(_ kind: String, _ items: [Item]) -> [Item] {
        // On every redraw of a list: no key is made per item while nothing was changed here.
        if removed.isEmpty && changed.isEmpty { return items }
        return items.compactMap { removed.contains(Self.key(kind, $0.id)) ? nil : (changed[Self.key(kind, $0.id)] ?? $0) }
    }

    /// The complete selected tree. Membership and unions come from the web graph, while native
    /// entity details supply the cards. Cache keys include the choice filter, including All.
    @ObservationIgnored var families: [String: FamilyTree] = [:]
    @ObservationIgnored var familyGraphs: [String: Data] = [:]
    @ObservationIgnored private var passDeck: TripPassDeck?

    func boardingPasses(_ entity: ViewEntity, trip: String, ids: [String]) -> TripPassDeck {
        if let passDeck, passDeck.trip == trip, passDeck.ids == ids { return passDeck }
        passDeck?.cancel()
        let deck = TripPassDeck(client: client, entity: entity, trip: trip, ids: ids)
        passDeck = deck
        return deck
    }

    /// Per item, the picture a wide tile draws instead of the thumbnail ("" for none).
    @ObservationIgnored private var sharps: [String: String] = [:]

    /// The item's own picture (Marks.picture): from the list item when it carries one, else
    /// from its detail, which a list item may leave out (§13: only what its layouts draw).
    /// None for a video, whose picture field is the clip itself.
    func sharp(_ e: ViewEntity, _ it: Item) async -> String? {
        let k = Self.key(e.kind, it.id)
        if let r = sharps[k] { return r.isEmpty ? nil : r }
        let thumb = e.field(.thumb)?.key
        var rel: String?
        if let p = Marks.picture(e, it), p.key != thumb {
            rel = p.rel
        } else {
            guard let d = try? await client.item(e, it.id), !Task.isCancelled else { return nil }
            let moving = e.fields.contains { $0.type == .video && d[$0.key]?.string != nil }
            if !moving, let p = Marks.picture(e, d), p.key != thumb { rel = p.rel }
        }
        guard !Task.isCancelled else { return nil }
        sharps[k] = rel ?? ""
        return rel
    }
    /// A page's thumbnails, before the page is drawn: the stream lays its columns out by their
    /// shapes, and a grid of tiles that already have their picture scrolls and pinches without
    /// placeholders. Waits at most a moment; a slow thumbnail arrives on its own.
    func prefetch(_ e: ViewEntity, _ items: [Item]) async {
        guard let t = e.field(.thumb)?.key else { return }
        let client = client
        let rels = items.compactMap { $0[t]?.string }.filter { ImageStore.held(client, $0) == nil }
        guard !rels.isEmpty else { return }
        await withTaskGroup(of: Void.self) { g in
            g.addTask {
                await withTaskGroup(of: Void.self) { all in
                    for r in rels { all.addTask { _ = await ImageStore.load(client, r) } }
                }
            }
            g.addTask { try? await Task.sleep(for: .seconds(2)) }
            await g.next()
            g.cancelAll()
        }
    }
}

/// An item to open: its kind (one this app's views declare) and id. `ids` are the items of the
/// list it was opened from, in the order drawn, so the detail pages left and right through them.
/// Only kind and id are its identity: the same item reached from another list is the same route.
struct ItemRoute: Hashable {
    let kind: String
    let id: String
    let title: String
    var ids: [String] = []

    static func == (a: ItemRoute, b: ItemRoute) -> Bool { a.kind == b.kind && a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(kind); h.combine(id) }
}

/// The language the screens are drawn in (hmobile#518). A change redraws the signed-in screens and
/// the widgets; at launch it is the last one read, so the first screen is right without a network.
@MainActor @Observable final class ShownLanguage {
    static let shared = ShownLanguage()
    private(set) var code: String

    private init() {
        Shared.useLanguage()
        #if DEBUG
        // `-hmLanguage de`: the language check without an administrator changing the household's.
        if let forced = Self.forced { AppLanguage.use(forced) }
        #endif
        code = AppLanguage.code
    }

    func show(_ language: String) {
        #if DEBUG
        if Self.forced != nil { return }
        #endif
        Shared.defaults.set(language, forKey: Shared.languageKey)
        AppLanguage.use(language)
        guard code != AppLanguage.code else { return }
        code = AppLanguage.code
        WidgetCenter.shared.reloadAllTimelines()
    }

    #if DEBUG
    static var forced: String? { UserDefaults.standard.string(forKey: "hmLanguage") }
    #endif
}

/// The household language for an app's labels (§13): the account's `language` (5.35.0), which
/// every person reads; from an older HMC, the `language` setting, which only an admin may read.
/// Else the device's language; the app's text falls back to `en` when it has neither.
enum HouseholdLanguage {
    @MainActor private static var held: [URL: String] = [:]

    @MainActor static func offline(_ origin: URL) -> String {
        #if DEBUG
        if let forced = ShownLanguage.forced { return forced }
        #endif
        return held[origin] ?? Shared.defaults.string(forKey: "household.language." + origin.absoluteString) ?? Locale.current.language.languageCode?.identifier ?? "en"
    }

    @MainActor static func current(_ client: HMCClient) async -> String {
        #if DEBUG
        if let forced = ShownLanguage.forced { return forced }
        #endif
        if let held = held[client.origin] { return held }
        return await refresh(client)
    }

    /// Reads the household's choice from HMC. Without an answer the last one read stays, and nothing
    /// is stored: a lost connection must not turn a German household English.
    @discardableResult
    @MainActor static func refresh(_ client: HMCClient, account: Account? = nil) async -> String {
        #if DEBUG
        if let forced = ShownLanguage.forced { return forced }
        #endif
        let read: String?
        var known = account
        if known == nil { known = try? await client.account() }
        if let v = known?.language, v.count >= 2 {
            read = v
        } else {
            read = (try? await client.settingsConfig())?.values["language"]?.value?.string
        }
        guard let read, read.count >= 2 else { return offline(client.origin) }
        let lang = String(read.prefix(2)).lowercased()
        // A page kept open for the bar is still in the language before.
        if offline(client.origin) != lang { WebPool.clear() }
        held[client.origin] = lang
        Shared.defaults.set(lang, forKey: "household.language." + client.origin.absoluteString)
        ShownLanguage.shared.show(lang)
        return lang
    }
}

// MARK: entities

/// The usual header's title, or none where the screen draws a floating header.
private struct HostTitle: ViewModifier {
    let title: String?
    func body(content: Content) -> some View {
        if let title { content.paperHeaderTitle(title) } else { content }
    }
}

struct AppViewsScreen: View {
    let model: AppViewsModel
    /// The account's items for a floating header; nil where AppHost draws the usual one.
    var account: (() -> AnyView)?
    var tools: () -> AnyView = { AnyView(EmptyView()) }
    var search: String?
    @State private var peopleQuery = ""
    @State private var peopleBars = FloatingState()
    @State private var kind: String = ""
    @State private var filters: [String: String] = [:]
    @State private var searching = false
    private static let randomTab = "hmobile.random.tab"

    var body: some View {
        if model.sectioned, let account {
            AppHome(model: model, account: account, tools: tools)
        } else if let calendar = model.calendarEntity, let account {
            TimeHome(model: model, calendar: calendar, account: account, tools: tools, search: search)
        } else if let trip = model.tripEntity, let account {
            TripHome(model: model, entity: trip, account: account, tools: tools)
        } else {
            entityScreen
        }
    }

    @ViewBuilder private var entityScreen: some View {
        let available = model.contentEntities
        let random = kind == Self.randomTab
        let entity = random ? (model.randomTab ?? available[0]) : (available.first { $0.kind == kind } ?? available[0])
        // HMFoto's declared Places entity is a list. Its map used to be a second layout
        // of Photographs; the Places tab now owns that existing map-and-place-list screen.
        let photoMap = model.floats && !random && entity.kind == "place" ? available.first {
            $0.drawable().contains(.map) && $0.field(.geo) != nil && $0.filters.contains { $0.field.of == entity.kind }
        } : nil
        let host = account.map { account in
            FloatingHost(title: model.memes ? "HMeme" : "HMFoto",
                         sections: (model.randomTab == nil ? [] : [.init(id: Self.randomTab, title: translated("Random"), symbol: "die.face.5")])
                             + available.map { .init(id: $0.kind, title: $0.title.text(in: model.lang), symbol: Self.symbol($0.icon)) },
                         section: Binding(get: { random ? Self.randomTab : entity.kind }, set: { kind = $0 }), account: account, tools: tools,
                         filters: model.memes ? $filters : nil, searching: $searching, cornerLift: model.memes ? 19 : 2)
        }
        Group {
            if model.mediaPeopleEntity?.kind == entity.kind {
                if let host {
                    MediaPeopleView(model: model, search: $peopleQuery, bars: peopleBars)
                        .modifier(FloatingBars(host: host, state: peopleBars, subtitle: entity.title.text(in: model.lang), overPictures: false,
                                               query: $peopleQuery, noun: entity.title.text(in: model.lang)) {})
                } else {
                    MediaPeopleView(model: model)
                }
            } else {
                EntityView(model: model, entity: photoMap ?? entity,
                           preferredLayout: random ? EntityView.random : (photoMap == nil ? nil : .map),
                           placesMap: photoMap != nil, floating: host,
                           section: random ? translated("Random") : entity.title.text(in: model.lang))
            }
        }
            .id(random ? Self.randomTab : entity.kind)
            .safeAreaInset(edge: .top, spacing: 0) {
                if host == nil, available.count > 1 {
                    Picker("Show", selection: Binding(get: { entity.kind }, set: { kind = $0 })) {
                        ForEach(available) { e in
                            Label(e.title.text(in: model.lang), systemImage: Self.symbol(e.icon)).tag(e.kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Theme.bg)
                }
            }
            .onChange(of: model.reveal) { _, r in
                if let r, random || r.kind != entity.kind, model.entities.contains(where: { $0.kind == r.kind }) { kind = r.kind }
            }
    }

    /// An app's icon word on a symbol of this client's own; an unknown word draws the generic one.
    static func symbol(_ word: String?) -> String {
        switch word {
        case "people": "person.2.fill"
        case "person": "person.2"
        case "photo", "photograph", "picture": "photo"
        case "painting", "art": "paintpalette"
        case "meme": "face.smiling"
        case "recipe", "food": "fork.knife"
        case "trip", "travel": "airplane"
        case "place", "map": "mappin.and.ellipse"
        case "note", "notes": "note.text"
        case "tree": "tree"
        case "family": "figure.2.and.child.holdinghands"
        case "event", "calendar": "calendar"
        case "document", "file": "doc"
        case "news": "newspaper"
        case "video": "film"
        default: "square.grid.2x2"
        }
    }
}

/// A choice owns its list while the screen is open, including its cursor and scroll position.
struct NewsFeed: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.pushNativePage) private var push
    @Environment(Session.self) private var session
    let model: AppViewsModel
    let entity: ViewEntity
    let filter: ViewEntity.Filter?
    let host: FloatingHost
    @Environment(\.commonTools) private var common
    @State private var bars = FloatingState()
    /// Follow stands over the feed, so that the lists keep their places. One set of bars serves both.
    @State private var follow = NewsFollowModel()
    /// The web's own page for it, where HMNews has no routes for apps yet.
    @State private var web = WebBars(hides: true)
    private var following: Bool { host.section.wrappedValue == "follow" }
    private var webFollow: Bool { following && follow.webOnly }
    @State private var choices: [Choice] = []
    @State private var defaultUnread: Int?
    @State private var liveChoices = false
    @State private var displayed: Set<Tab> = []
    @State private var cleared: Set<Tab> = []
    @State private var selected: Tab = .unfiltered
    @State private var visited: Set<Tab> = [.unfiltered]

    @State private var downloaded: Set<Tab> = []
    @State private var searchText = ""
    @State private var searchAll = false
    @State private var downloadedResults = false
    /// How far a sideways finger has come; nil shortly after it rests.
    @State private var swipe: CGFloat?

    private enum Tab: Hashable {
        case unfiltered, choice(String)

        var choice: String? {
            if case .choice(let id) = self { return id }
            return nil
        }
    }

    private var tabs: [Tab] { [.unfiltered] + choices.map { .choice($0.id) } }

    private var isConnected: Bool { session.carried?.networkAvailable != false }
    private var offlineSearch: Bool { !isConnected || downloaded.contains(selected) }
    private var searchAvailable: Bool { offlineSearch ? model.client.carried != nil : entity.list.searchable }
    private var text: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var showingResults: Bool { searchAvailable && !text.isEmpty }
    private var searchScope: String? { searchAll ? nil : selected.choice }

    private var availableToMark: Tab? {
        filter?.seen != nil && isConnected && liveChoices && !showingResults
            && displayed.contains(selected) && !cleared.contains(selected) ? selected : nil
    }
    private struct ChoicesRequest: Equatable {
        let revision: Int
        let connected: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            if !text.isEmpty { searchBar }
            ZStack {
                ForEach(tabs, id: \.self) { tab in
                    if visited.contains(tab) {
                        let visible = tab == selected && !showingResults
                        EntityView(model: model, entity: entity, fixed: filters(for: tab.choice),
                                   choiceTabIsActive: visible,
                                   choicePageDisplayed: { held in
                                       displayed.insert(tab)
                                       if held { downloaded.insert(tab) } else { downloaded.remove(tab) }
                                   })
                            .opacity(visible ? 1 : 0)
                            .zIndex(visible ? 1 : 0)
                            .allowsHitTesting(visible)
                            .accessibilityHidden(!visible)
                    }
                }
                if showingResults {
                    EntityView(model: model, entity: entity, fixed: filters(for: searchScope),
                               choiceTabIsActive: true, choicePageDisplayed: { downloadedResults = $0 },
                               newsSearch: NewsSearchQuery(text: text, downloaded: offlineSearch))
                        .id(searchScope)
                        .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A finger that moves sideways lets go over a row, which would open it.
            .disabled(swipe != nil)
            .task(id: swipe) {
                guard swipe != nil, (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
                swipe = nil
            }
            .simultaneousGesture(DragGesture(minimumDistance: 24).onChanged { value in
                let delta = value.translation
                if text.isEmpty, abs(delta.width) > abs(delta.height) * 1.5 { swipe = delta.width }
            }.onEnded { value in
                let delta = value.translation
                guard text.isEmpty, abs(delta.width) >= 55, abs(delta.width) > abs(delta.height) * 1.5,
                      let current = tabs.firstIndex(of: selected) else { return }
                let next = current + (delta.width < 0 ? 1 : -1)
                if tabs.indices.contains(next) { select(tabs[next]) }
            })
        }
        .background(Theme.bg)
        .accessibilityHidden(following)
        .overlay {
            if following, !follow.webOnly {
                NewsFollowList(model: model, follow: follow)
                    .task(id: isConnected) { await follow.load(model) }
                    // A thread made or removed there is a tab here.
                    .onDisappear { Task { await loadChoices() } }
            } else if following {
                WebAppView(title: host.title, url: model.client.base.appendingPathComponent("follow"), reuseWebView: false, bars: web)
                    .background(Theme.bg)
                    // A thread made or removed there is a tab here.
                    .onDisappear { Task { await loadChoices() } }
            }
        }
        .modifier(FloatingBars(host: host, state: webFollow ? web.state : following ? follow.bars : bars,
                               subtitle: webFollow ? web.page?.context ?? "" : following ? follow.context : subtitle,
                               overPictures: false, ruled: true, query: webFollow ? nil : $searchText, noun: translated("news"),
                               strip: following ? nil : strip,
                               corner: webFollow ? WebSection.corner(web, host, common)
                                   : following ? (follow.page == nil ? nil : AnyView(NewsFollowAdd(model: model, admin: follow.page?.admin == true)))
                                   : AnyView(ToolsCorner(host: host)),
                               hasOptions: webFollow && web.page?.options.isEmpty == false,
                               back: webFollow && web.page?.back == true ? { web.back() } : nil) {
            WebBarRows(bars: web, menu: "options", rows: web.page?.options ?? [])
        })
        // The search looks through the news, so its results stand there.
        .onChange(of: searchText) { _, s in if following, !s.isEmpty { host.section.wrappedValue = "topic" } }
        .sheet(item: Bindable(model).newsForm) { form in
            NewsFormSheet(model: model, form: form, known: follow.page) { Task { await follow.load(model); await loadChoices() } }
        }
        .onChange(of: searchText.isEmpty) { _, empty in if empty { searchAll = false; downloadedResults = false } }
        .task(id: ChoicesRequest(revision: session.carried?.appRevisions[model.app] ?? 0,
                                 connected: isConnected)) { await loadChoices() }
        .task(id: availableToMark) {
            guard let filter, let tab = availableToMark else { return }
            await Task.yield()
            guard !Task.isCancelled, availableToMark == tab else { return }
            if (try? await model.client.markChoiceSeen(filter, id: tab.choice)) == true {
                cleared.insert(tab)
            }
        }
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selected.choice != nil {
                Toggle("Search all news", isOn: $searchAll)
                    .font(.subheadline)
                    .accessibilityIdentifier("hm.news.search-all")
            }
            if (offlineSearch && searchAvailable) || (showingResults && downloadedResults) {
                Text("Searching downloaded news").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("hm.news.search-downloaded")
            } else if !searchAvailable {
                Text(offlineSearch ? "Downloaded news is unavailable" : "Online news search is unavailable")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func filters(for choice: String?) -> [String: String] {
        guard let filter, let choice else { return [:] }
        return [filter.key: choice]
    }

    private var subtitle: String {
        selected.choice.flatMap { id in choices.first { $0.id == id }?.title } ?? EuropeanFormat.string(Date(), .dayMonthYear)
    }

    /// Everything first, then the threads, each with what is new in it.
    private var strip: AnyView? {
        guard let filter, !choices.isEmpty else { return nil }
        func count(_ tab: Tab, _ n: Int?) -> Int { isConnected && liveChoices && !cleared.contains(tab) ? n ?? 0 : 0 }
        let first = SubjectStrip.Subject(id: "", title: filter.defaultLabel?.text(in: model.lang) ?? entity.title.text(in: model.lang), count: count(.unfiltered, defaultUnread))
        return AnyView(SubjectStrip(subjects: [first] + choices.map { .init(id: $0.id, title: $0.title, count: count(.choice($0.id), $0.unread)) },
                                    current: selected.choice ?? "", label: "Threads") { select($0.isEmpty ? .unfiltered : .choice($0)) })
    }

    private func select(_ tab: Tab) {
        if selected != tab { searchAll = false; downloadedResults = false }
        visited.insert(tab)
        selected = tab
    }

    private func loadChoices() async {
        guard let filter else { return }
        do throws(HMError) {
            let page = try await model.client.choicePage(filter, in: entity)
            guard !Task.isCancelled else { return }
            var ids: Set<String> = []
            choices = page.items.filter { ids.insert($0.id).inserted }
            defaultUnread = page.unread
            liveChoices = !page.isCarried
            cleared.removeAll()
            visited.formIntersection(tabs)
            displayed.formIntersection(tabs)
            downloaded.formIntersection(tabs)
            if !tabs.contains(selected) { select(.unfiltered) }
        } catch .unauthenticated {
            session.expired()
        } catch {
            // The unfiltered feed and any choices already visible remain usable.
            if !Task.isCancelled { liveChoices = false }
        }
    }
}

struct NewsSearchQuery {
    let text: String
    let downloaded: Bool
}

/// One entity, a page at a time, in the layout the person last picked for it, else the first
/// this client draws.
struct EntityView: View {
    @Environment(\.pushNativePage) private var push
    @Environment(\.appAccent) private var accent
    @Environment(Session.self) private var session
    @Environment(Uploads.self) private var uploads
    @Environment(\.scenePhase) private var scenePhase
    let model: AppViewsModel
    let entity: ViewEntity
    /// Filters this screen is opened with and keeps (a place's photos, hmobile#73).
    var fixed: [String: String] = [:]
    /// The screen's title where it is pushed (the place's name).
    var heading: String?
    var preferredLayout: ViewLayout? = nil
    /// HMFoto's Places tab: the map alone, big, with no search, chips, album tabs or place list
    /// (operator, hmobile#268).
    var placesMap = false
    /// HMFoto's own sections float their bars over the content (hmobile#466); a pushed page (a
    /// place's or a person's photos) keeps the header with Back.
    var floating: FloatingHost? = nil
    var section = ""
    /// A caller owns the choice controls and keeps inactive lists mounted for their scroll state.
    var choiceTabIsActive: Bool? = nil
    var choicePageDisplayed: ((Bool) -> Void)? = nil
    var newsSearch: NewsSearchQuery? = nil
    @State private var paging = EntityPaging()
    private var items: [Item] { paging.items }
    private var next: String? { paging.next }
    private var stopsAutomaticPaging: Bool {
        entity.stopsAutomaticPaging(after: items.last, order: dateOrder)
    }
    @State private var loaded = false
    @State private var error: String?
    @State private var query = ""
    @State private var publisher: NewsPublisher?
    @State private var newsPageDownloaded = false
    @State private var dateOrder: ListDateOrder = .newest
    /// The `loadKey` a search by picture was asked for (1.16, hmobile#72): while it still
    /// matches, the list is the picture's likenesses, one page, marked as such.
    @State private var pictured: String?
    /// The chips' values (`list.filters`, proposed 1.15): key to `true` or a choice.
    @State private var ownFilters: [String: String] = [:]
    /// HMeme's are its host's: the stream and the dice show the same memes.
    private var filtering: [String: String] {
        get { floating?.filters?.wrappedValue ?? ownFilters }
        nonmutating set { if let shared = floating?.filters { shared.wrappedValue = newValue } else { ownFilters = newValue } }
    }
    /// The query and filters the list was last loaded for (`loadKey`).
    @State private var listed: String?
    @State private var completedChoiceTabLoad: String?
    /// Each choice filter's choices (1.15), by key, once read; and the one being created into (1.16).
    @State private var choiceLists: [String: [Choice]] = [:]
    @State private var creatingChoice: ViewEntity.Filter?
    /// The places under the map (a ref filter's entity), and the one opened.
    @State private var places: [Item] = []
    @State private var chosen: ViewLayout?
    /// The item the gallery scrolls to and outlines for a moment (`AppViewsModel.reveal`).
    @State private var revealed: String?
    /// The family canvas' focus person: the last one centred, else the list's first.
    @State private var focus: String?
    /// The whole archive by month (`list.histogram`, 1.14), for the year ruler.
    @State private var months: [MonthBucket] = []
    /// The month the list restarted at (`until`), nil from the newest.
    @State private var until: String?
    @State private var jump: Task<Void, Never>?
    /// The map's camera, and the region it last settled on, which sizes the pins' clusters.
    @State private var mapPosition: MapCameraPosition = .automatic
    @State private var mapRegion: MKCoordinateRegion?
    @State private var mapMoved = false
    @State private var streetMap = false
    /// A cluster on one point, listed in a sheet.
    @State private var place: PlaceItems?
    /// The pin the map just selected; cleared at once, so the same pin taps again.
    @State private var pinned: MapCluster?
    /// Select mode (hmobile#76): taps pick items, the bar below acts on the picks.
    @State private var selecting = false
    @State private var listSelectionFrames = TileFrames()
    @State private var picked: Set<String> = []
    @State private var confirming = false
    /// The form action being filled in for the picks.
    @State private var bulk: ViewAction?
    @State private var working = false
    /// Where the last bulk action stopped, with the count done.
    @State private var note: String?
    /// The picked photos' files being read for the share sheet, how far that is, and the sheet.
    @State private var fetching: Task<Void, Never>?
    @State private var fetched: String?
    @State private var sharing: SharedOriginals?
    /// The entity action being filled in (1.15): Start a trip, New Event.
    @State private var creating: Creating?
    /// The item it made, shown in the list once its sheet has gone (hmobile#102): a new item
    /// is one of many, so the list, the feed or the calendar stays, scrolled to it and lit for a
    /// moment, instead of the item's own page (0.46).
    @State private var made: String?
    /// Counts what this screen made: the calendar, which reads its own window, reads it again.
    @State private var makes = 0
    @State private var refused: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Tasks: the finished ones shown too, the ones being ticked, and why one could not be.
    @State private var showFinished = false
    @State private var ticking: Set<String> = []
    @State private var ticked: String?
    @State private var photoGrouping: GalleryGrouping?
    @State private var bars = FloatingState()
    /// What the floating bars cover, which the gallery leaves free at its two ends.
    @State private var covered = EdgeInsets()
    /// A search on the phone, where the app declares none (HMFoto's albums).
    @State private var find = ""
    @State private var finder = PlaceFinder()
    @State private var histogramGeneration = UUID()
    @State private var metadataRequest = UUID()

    private var photoControls: Bool { model.floats && preferredLayout != .map && preferredLayout != Self.random && entity.drawable().contains(.gallery) }
    private var photoHeadings: Binding<GalleryGrouping> {
        // The floating header names the top row's date, so headings start off there, under a key
        // of their own: the old one may hold a choice made for the old layout.
        let key = columnsKey + (floating == nil ? ".group" : ".headings")
        return Binding(get: { photoGrouping ?? GalleryGrouping.stored(key, else: floating == nil ? .day : .none) }, set: {
            photoGrouping = $0
            UserDefaults.standard.set($0.rawValue, forKey: key)
        })
    }
    private var floatingGallery: Bool { floating != nil && photoControls }
    private var floatingRandom: Bool { floating != nil && current == Self.random }
    private var findsHere: Bool { floating != nil && !placesMap && !entity.list.searchable && entity.field(.title) != nil }
    /// Dated pictures and the map are looked at edge to edge; albums are a page of covers.
    private var overPictures: Bool { floating != nil && (placesMap || photoControls && entity.field(.date) != nil) }

    private var layouts: [ViewLayout] {
        let l = Self.shown(entity, declared: model.declared)
        // A place's photos are a gallery to look through, not a draw over the whole archive.
        if model.product == "hmtrip", l.contains(.custom(Itinerary.module)) { return [.custom(Itinerary.module)] }
        if l.contains(.custom(Agenda.module)) { return [.custom(Agenda.module)] }
        if l.contains(.custom(CardScan.module)) { return [.custom(CardScan.module)] }
        if let preferredLayout, l.contains(preferredLayout) { return [preferredLayout] }
        if photoControls { return [.gallery] }
        return fixed.isEmpty ? l : l.filter { $0 != Self.random }
    }
    /// What every list call narrows by: the chips, and the screen's own, which win.
    private var active: [String: String] { filtering.merging(fixed) { _, f in f } }
    private var newsTopic: Bool { model.product == "hmnews" && entity.kind == "topic" }
    private var offlineNews: Bool { session.carried?.networkAvailable == false || newsPageDownloaded || newsSearch?.downloaded == true }
    private var textQuery: String { (newsSearch?.text ?? query).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canOrderDates: Bool { entity.list.order == true && entity.field(.date) != nil }
    private var choiceTabsShown: Bool { choiceTabIsActive == nil && fixed.isEmpty && !photoControls && !placesMap }
    private var albumOpen: Bool { entity.choices.contains { active[$0.key] != nil } }
    private var loadKey: String {
        let revision = session.carried?.appRevisions[model.app] ?? 0
        let newsContext = newsTopic ? "|\(session.carried?.networkAvailable != false)|\(newsSearch?.downloaded == true)" : ""
        return String(revision) + "|" + (newsSearch?.text ?? query) + "|" + dateOrder.rawValue
            + "|" + active.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }.joined(separator: "&") + newsContext
    }
    private var current: ViewLayout {
        if let chosen, layouts.contains(chosen) { return chosen }
        return layouts.first ?? .list
    }
    /// Per app and kind, so hmfoto keeps its gallery across launches.
    private var layoutKey: String { "layout.\(model.app).\(entity.kind)" + (fixed.isEmpty ? "" : ".in") }
    /// A new key with 0.32: the old one held 3, the gallery's default before the stream.
    private var columnsKey: String { "grid.\(model.app).\(entity.kind)" }
    private var focusKey: String { "focus.\(model.app).\(entity.kind)" }
    /// Random, drawn as one of the entity's views: on the web it is the first (hmedia's mark).
    static let random = ViewLayout.custom("hmobile.random")

    /// The views the app's own web UI has, in its order ("remove views
    /// which aren't on the web"). The apps declare every generic layout their data allows, and
    /// the web draws fewer: a list where a gallery or a bespoke view exists is a view nobody
    /// opens there, a gallery of people where the tree exists likewise, and a timeline beside a
    /// gallery with a year ruler is the same pictures again. Random comes first where the list
    /// draws at random, as hmedia's web opens on it. hmkit#241 asks for the apps to declare only
    /// what their web has; this filter is then a no-op. List stays only where nothing else can
    /// be drawn ("I still see a list view in every app, hide or remove"):
    /// no app's web has a plain list beside its other views. An app on 1.15 declares only its
    /// web's views (hmkit#241), so they are drawn as declared.
    static func shown(_ e: ViewEntity, declared: Bool = false) -> [ViewLayout] {
        var l = e.drawable()
        if declared {
            if e.list.randomizes, e.field(.thumb) != nil { l.insert(random, at: 0) }
            return l
        }
        let custom = l.contains { if case .custom = $0 { true } else { false } }
        if l.count > 1 { l.removeAll { $0 == .list } }
        if custom { l.removeAll { $0 == .gallery } }
        if l.contains(.gallery), e.list.hasHistogram { l.removeAll { $0 == .timeline } }
        if e.list.randomizes, e.field(.thumb) != nil { l.insert(random, at: 0) }
        return l
    }

    var body: some View {
        let shown = found(leaving(model.current(entity.kind, items)))
        content(shown)
            .ignoresSafeArea(.container, edges: under)
            .background {
                if floatingGallery {
                    Color.clear.onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { covered = $0 }
                }
            }
            // The calendar renders its own loading/error state and remains a usable grid with
            // no occurrences. A list's empty placeholder must not cover it, nor the card scan's
            // two photo buttons, which draw their own state too. With a place list,
            // the map renders its state inside the map viewport (map(_:)).
            .overlay { if current != .custom(Agenda.module) && current != .custom(CardScan.module) && !tripsKnown && !(current == .map && placeSource != nil && !placesMap) { state(shown) } }
            .background(Theme.bg)
            // Inside the top bar's inset, so the chips sit under the search row.
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    // Not in photo mode: albums have their own place in
                    // the Places, Albums and People picker, so the main page carries no album tabs.
                    if model.sectioned, floating != nil {
                        EmptyView()
                    } else if choiceTabsShown {
                        ForEach(entity.choices) { f in
                            ChoiceTabs(filter: f, choices: choiceLists[f.key] ?? [], lang: model.lang,
                                       selected: Binding(get: { filtering[f.key] }, set: { choose(f, $0) }),
                                       create: { refused = nil; creatingChoice = f })
                        }
                    }
                    if floatingGallery {
                        EmptyView()
                    } else if photoControls {
                        PhotoControls(noun: entity.title.text(in: model.lang), query: $query, favorite: Binding(get: { filtering["favorite"] == "true" }, set: { filtering["favorite"] = $0 ? "true" : nil }),
                                      headings: photoHeadings, selecting: $selecting,
                                      canFavorite: entity.filters.contains { $0.id == "favorite" && $0.field.type == .bool }, canSelect: selectable,
                                      dateOrder: canOrderDates ? $dateOrder : nil, albumOpen: albumOpen)
                    } else if chipsShown, floating == nil { FilterChips(model: model, entity: entity, values: $ownFilters) }
                    if byPicture, !items.isEmpty {
                        Label(translated("Picture matches for \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D}"), systemImage: "photo.on.rectangle")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal).padding(.vertical, 6)
                    }
                }
            }
            .modifier(TopBar(search: floating == nil && !newsTopic && !photoControls && !placesMap && entity.list.searchable && current != Self.random && current != .custom(Agenda.module) && current != .custom(Itinerary.module), query: $query, layouts: floating != nil && model.sectioned ? [] : layouts,
                             layout: Binding(get: { current }, set: { pick($0) }),
                             select: floating == nil && !photoControls && selectable ? $selecting : nil,
                             create: floating != nil || selecting || current == .custom(Itinerary.module) || current == .custom(CardScan.module) ? [] : entity.entityActions, lang: model.lang, start: start))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selecting, selectable, floating == nil { selectBar(shown) }
            }
            .modifier(floatingBars(shown))
            .confirmationDialog("Delete \(picks(shown).count) items?",
                                isPresented: $confirming, titleVisibility: .visible) {
                ForEach(deleteActions) { action in
                    Button(action.label.text(in: model.lang), role: .destructive) {
                        let ids = picks(shown)
                        Task { await remove(action, ids) }
                    }
                }
            } message: {
                Text("This cannot be undone here.")
            }
            .sheet(item: $publisher) { $0.ignoresSafeArea() }
            .sheet(item: $bulk) { a in
                NavigationStack {
                    SettingsForm(schema: a.formSchema, config: a.prefill(Item(id: "", values: [:])), bulk: true) { values throws(HMError) in
                        try await change(a, values, picks(shown))
                    }
                    .paperHeaderTitle(a.label.text(in: model.lang))
                    .toolbar {
                        PaperHeaderItem(placement: .topBarLeading) { Button("Cancel") { bulk = nil } }
                    }
                }
            }
            .sheet(item: $creating, onDismiss: {
                if let m = made { made = nil; Task { await show(m) } }
            }) { c in
                let a = c.action
                let initial = a.prefill(c.from)
                NavigationStack {
                    SettingsForm(schema: a.formSchema, config: initial) { values throws(HMError) in
                        // Prefilled values on a new item are part of the create, even if untouched.
                        let submitted = initial.values.compactMapValues(\.value).merging(values) { _, edited in edited }
                        return try await create(a, submitted)
                    }
                    .meant(for: .init(a, product: model.product, item: nil, app: model.app))
                    .paperHeaderTitle(a.label.text(in: model.lang))
                    .toolbar {
                        PaperHeaderItem(placement: .topBarLeading) { Button("Cancel") { creating = nil } }
                    }
                }
            }
            .sheet(item: $creatingChoice) { f in
                if let c = f.create {
                    NavigationStack {
                        SettingsForm(schema: c.formSchema, config: c.blank) { values throws(HMError) in
                            try await createChoice(f, values)
                        }
                        .paperHeaderTitle(c.label.text(in: model.lang))
                        .toolbar {
                            PaperHeaderItem(placement: .topBarLeading) { Button("Cancel") { creatingChoice = nil } }
                        }
                    }
                }
            }
            .task(id: entity.kind) { if choiceTabIsActive == nil { await loadChoices() } }
            .onChange(of: selectable) { _, on in if !on { leave() } }
            .onChange(of: selecting) { _, on in if !on { picked = []; note = nil; stopSharing() } }
            .onDisappear { if sharing == nil { stopSharing() } }
            .sheet(item: $sharing) { files in
                OriginalFilesShare(urls: files.urls) { done in
                    sharing = nil
                    if done { leave() }
                }
            }
            // Only a pushed place's screen: on the app's own, AppHost's title stands.
            .modifier(Heading(text: heading))
            .refreshable {
                // The spinner turns under the header; the header says it.
                let date = bars.date
                if floatingGallery { bars.date = translated("Updating") }
                await first(fresh: true)
                if floatingGallery, bars.date == translated("Updating") { bars.date = date }
            }
            .onAppear {
                if chosen == nil, let raw = UserDefaults.standard.string(forKey: layoutKey) {
                    chosen = layouts.first { Self.name($0) == raw }
                }
                if focus == nil { focus = UserDefaults.standard.string(forKey: focusKey) }
            }
            // Only for a new query: `.task` runs again whenever the screen reappears (back from a
            // detail), and a reload there threw away a restarted list (ruler, gallery button).
            .task(id: choiceTabIsActive == false ? nil : loadKey) {
                guard choiceTabIsActive != false else { return }
                let key = loadKey
                let completed = choiceTabIsActive == true ? completedChoiceTabLoad : listed
                if loaded, completed == key { return }
                if loaded { try? await Task.sleep(for: .milliseconds(300)) }
                guard !Task.isCancelled, loadKey == key else { return }
                listed = key
                await first()
                if choiceTabIsActive == true, !Task.isCancelled { completedChoiceTabLoad = key }
            }
            // Metadata must arrive before images, but not walk an entire archive.
            // Actual viewport entries advance a bounded speculative window.
            .task(id: "\(metadataRequest) \(current)") {
                let generation = paging.generation
                while !Task.isCancelled, current == .gallery, loaded,
                      paging.generation == generation, loadKey == listed, items.count < paging.metadataLimit,
                      next != nil, error == nil, !stopsAutomaticPaging {
                    // A ruler/manual retry can share this list. Do not spin or lose
                    // the continuation if that read currently owns the paging flag.
                    if paging.loadingMore { try? await Task.sleep(for: .milliseconds(50)) }
                    else { await more() }
                }
            }
            .task(id: model.reveal) { await reveal() }
            .onChange(of: model.asked?.id) { _, _ in if let a = model.asked, floating != nil { model.asked = nil; start(a) } }
            .onChange(of: model.askedChoice?.key) { _, _ in if let f = model.askedChoice, floating != nil { model.askedChoice = nil; refused = nil; creatingChoice = f } }
            // Words are looked for in the whole list, not in the pages read so far.
            .task(id: "\(find.isEmpty)|\(items.count)") {
                if findsHere, !find.isEmpty, next != nil, error == nil { await more() }
            }
    }

    /// The list was read; a failure over rows already there is told beside them.
    private var known: Bool { loaded && (error == nil || !items.isEmpty) }
    /// HMTrip's page says itself that there are no trips, and offers the first one.
    private var tripsKnown: Bool { current == .custom(Itinerary.module) && floating != nil && known }

    private func found(_ all: [Item]) -> [Item] {
        guard findsHere, let key = entity.field(.title)?.key else { return all }
        return AppViewsModel.matching(all, key: key, query: find)
    }

    /// Loading, failing, or nothing to show; an entity action is offered on an empty list (1.15).
    @ViewBuilder private func state(_ shown: [Item]) -> some View {
        if working { WorkProgress(translated("Sending request")) }
        if let error, items.isEmpty {
            ContentUnavailableView {
                Label("Cannot load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") { Task { await first(fresh: true) } }.buttonStyle(AccentButtonStyle())
            }
        } else if !loaded {
            WorkProgress()
        } else if shown.isEmpty {
            if !find.isEmpty {
                if next == nil { ContentUnavailableView.search(text: find) } else { WorkProgress() }
            } else if textQuery.isEmpty && active.isEmpty && !(entity.entityActions.isEmpty && emptyChoices.isEmpty) {
                ContentUnavailableView {
                    Label(emptyHeading, systemImage: AppViewsScreen.symbol(entity.icon))
                } description: {
                    if let refused { Text(refused) }
                } actions: {
                    // A choice filter with no choices yet offers its create (1.16: Create a tree).
                    ForEach(emptyChoices) { f in
                        Button(f.create!.label.text(in: model.lang)) { refused = nil; creatingChoice = f }.buttonStyle(AccentButtonStyle())
                    }
                    ForEach(entity.entityActions) { a in
                        Button(a.label.text(in: model.lang)) { start(a) }.buttonStyle(AccentButtonStyle())
                    }
                }
            } else if pictureOffered {
                // As the web: words that found nothing may still look like something (1.16).
                ContentUnavailableView {
                    Label("No match", systemImage: AppViewsScreen.symbol(entity.icon))
                } actions: {
                    Button { Task { await searchByPicture() } } label: {
                        Label("Search by picture", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(AccentButtonStyle())
                }
            } else {
                ContentUnavailableView(emptyTree ? "No people yet" : byPicture ? "No picture matches" : textQuery.isEmpty && filtering.isEmpty ? (model.product == "hmcards" && entity.kind != model.scanEntity?.kind ? "No cards yet" : "Nothing yet") : "No match",
                                       systemImage: AppViewsScreen.symbol(entity.icon))
            }
        }
    }

    /// The list is a search by picture's answer for what is typed now.
    private var byPicture: Bool { pictured != nil && pictured == loadKey }
    /// A text search found nothing: its words may be tried as a picture. Not with chips or a
    /// place's screen, since a picture search takes no filter (1.16).
    private var pictureOffered: Bool {
        entity.list.byPicture && !byPicture && active.isEmpty && error == nil
            && !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func searchByPicture() async {
        pictured = loadKey
        loaded = false
        await first()
    }

    /// A new item in the list: paged to (bounded, as `reveal`), then scrolled to and lit.
    private func show(_ id: String) async {
        var pages = 0
        while !items.contains(where: { $0.id == id }), next != nil, pages < 40, error == nil, !Task.isCancelled {
            await more()
            pages += 1
        }
        if items.contains(where: { $0.id == id }) { revealed = id }
    }

    /// The detail's gallery button: the gallery, from the item's month when the list has a
    /// histogram (else paged from the newest until the item is in), scrolled to the item.
    private func reveal() async {
        guard let r = model.reveal, r.kind == entity.kind, layouts.contains(.gallery) else { return }
        // Cleared at the end: clearing it changes this task's id, which cancels the loads below.
        defer { if model.reveal == r { model.reveal = nil } }
        pick(.gallery)
        // The first page's load (on appear, or after a kind switch) would replace a restart made before it.
        while !loaded, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        if !items.contains(where: { $0.id == r.id }) {
            if let m = r.month, entity.list.hasHistogram { await restart(at: m) }
            var pages = 0
            while !items.contains(where: { $0.id == r.id }), next != nil, pages < 40, error == nil, !Task.isCancelled {
                await more()
                pages += 1
            }
        }
        revealed = r.id
    }

    /// A single stack-owned value route prevents a retained destination binding
    /// from restoring this item above its pushed references or resource pages.
    private func openItem(_ route: ItemRoute) {
        push(NativePage { ItemPager(model: model, route: route) })
    }

    @ViewBuilder private func content(_ shown: [Item]) -> some View {
        switch current {
        case Self.random:
            RandomView(model: model, entity: entity, filters: floating == nil ? nil : filtering, tools: floating?.tools) { it in
                openItem(ItemRoute(kind: entity.kind, id: it.id, title: title(it), ids: [it.id]))
            }
        case .gallery: gallery(shown)
        case .timeline:
            // hmtree's web Timeline draws lifespans (hmobile#80); gated to the tree's entity, as
            // a trip's start and end dates would draw bars no web here has.
            if let end = entity.spanEnd, entity.drawable().contains(.custom(FamilyTree.module)), let start = entity.field(.date) {
                Lifespans(items: shown, start: start.key, end: end.key, title: title, subtitle: entity.field(.subtitle)?.key,
                          route: { route($0, in: $1) }, lit: lit, more: more, paging: next != nil)
                    .accessibilityIdentifier("hm.tree.lifespans")
            } else {
                timeline(shown)
            }
        case .map: map(shown)
        case .custom(FamilyTree.module): family(shown)
        case .custom(Itinerary.module):
            ItineraryView(model: model, entity: entity, trips: shown, known: known, host: floating, open: openItem, reload: { Task { await first() } })
        case .custom(Agenda.module):
            if let floating {
                CalendarView(model: model, entity: entity, reload: makes, host: floating, open: openItem,
                             slot: CalendarView.maker(model.all).map { m in { at in startSlot(m, at) } },
                             makers: CalendarView.makers(model.all), make: start)
            }
        case .custom(CardScan.module):
            CardScanView(model: model, entity: entity, scans: shown, failure: items.isEmpty ? error : nil,
                         open: openItem, reload: { Task { await first(fresh: true) } })
        default: if tasks { taskList(shown) } else { list(shown) }
        }
    }

    private func pick(_ l: ViewLayout) {
        chosen = l
        UserDefaults.standard.set(Self.name(l), forKey: layoutKey)
    }

    static func name(_ l: ViewLayout) -> String {
        switch l {
        case .list: "list"
        case .gallery: "gallery"
        case .timeline: "timeline"
        case .map: "map"
        case .custom(let m): "custom:" + m
        }
    }

    // MARK: layouts

    /// HMBI's tasks, by when they are due (hmobile#479).
    private var tasks: Bool { floating != nil && entity.kind == "task" && model.calendarEntity != nil }

    private func taskList(_ shown: [Item]) -> some View {
        let groups = TaskGroup.of(shown, finished: showFinished)
        return List {
            if let error, !items.isEmpty { Text(error).foregroundStyle(Theme.danger) }
            if let ticked { Text(ticked).foregroundStyle(Theme.danger) }
            ForEach(groups) { g in
                Section {
                    ForEach(g.items) { it in
                        HStack(spacing: 4) {
                            Button { tick(it) } label: {
                                Image(systemName: TaskGroup.done(it) != ticking.contains(it.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22)).foregroundStyle(TaskGroup.done(it) != ticking.contains(it.id) ? accent : Theme.faint)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(ticking.contains(it.id))
                            .accessibilityLabel(TaskGroup.done(it) ? "Open again" : "Finish")
                            .accessibilityValue(title(it))
                            .accessibilityIdentifier("hm.task.tick." + it.id)
                            Button { openItem(route(it, in: g.items)) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title(it)).font(.body.weight(.medium)).lineLimit(typeSize.isAccessibilitySize ? 5 : 2)
                                    if let due = TaskGroup.due(it) {
                                        Text(TaskGroup.words(due)).font(.subheadline).foregroundStyle(Theme.muted)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 14))
                        .listRowBackground(it.id == revealed ? Theme.accentQuiet : Theme.raised)
                    }
                } header: { Text(g.title).font(.headline).foregroundStyle(.primary).textCase(nil) }
            }
            if next != nil { listContinuation }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if groups.isEmpty, !items.isEmpty, next == nil { ContentUnavailableView("No open tasks", systemImage: "checklist") }
        }
        .accessibilityIdentifier("hm.tasks")
        .modifier(TopMargin())
        .modifier(TuckOnScroll(state: bars))
        // In groups by date a page at a time would leave tasks out of the group they belong to.
        .task(id: items.count) { if next != nil, items.count < 2000 { await more() } }
    }

    private func tick(_ it: Item) {
        guard let edit = entity.itemActions(for: it).first(where: { $0.method == "PATCH" && $0.form.contains { $0.key == "completed" } }) else { return }
        ticking.insert(it.id); ticked = nil
        Task {
            defer { ticking.remove(it.id) }
            do throws(HMError) {
                if let now = try await model.client.perform(edit, it.id, ["completed": .bool(!TaskGroup.done(it))]) {
                    withAnimation { model.changed[AppViewsModel.key(entity.kind, it.id)] = now }
                }
            } catch .unauthenticated { model.expired() } catch { ticked = SignInView.message(error) }
        }
    }

    private func list(_ shown: [Item]) -> some View {
        ScrollViewReader { proxy in
        List {
            if let error, !items.isEmpty { Text(error).foregroundStyle(Theme.danger) }
            ForEach(shown) { it in
                Group {
                    if selecting {
                        Button {
                            if !listSelectionFrames.blocksSelectionTap { toggle(it) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: picked.contains(it.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(picked.contains(it.id) ? accent : Theme.faint)
                                ItemRow(model: model, entity: entity, item: it)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(picked.contains(it.id) ? .isSelected : [])
                        .accessibilityIdentifier("hm.list.selection." + it.id)
                        .modifier(TileFrame(id: it.id, frames: listSelectionFrames, space: .global))
                    } else if newsTopic {
                        newsRow(it, in: shown)
                    } else {
                        link(it, in: shown) { ItemRow(model: model, entity: entity, item: it) }
                    }
                }
                .onAppear { if it.id == items.last?.id, !stopsAutomaticPaging { Task { await more() } } }
                .listRowBackground(lit(it))
            }
            if next != nil { listContinuation }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if selecting {
                SlideSelection(surface: .list, frames: listSelectionFrames, order: shown.map(\.id), selection: rangePicks)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier(choiceTabIsActive == false ? "hm.entity.list.inactive" : "hm.entity.list.active")
        .modifier(Reveal(revealed: $revealed, proxy: proxy))
        // Starts where the pictures do.
        .modifier(OptionalModifier(modifier: floating == nil ? nil : TopMargin()))
        .modifier(TuckOnScroll(state: floating == nil ? nil : bars))
        }
    }

    @ViewBuilder private var listContinuation: some View {
        if paging.loadingMore || (!stopsAutomaticPaging && error == nil) {
            HStack { Spacer(); WorkProgress(); Spacer() }
        } else {
            Button(error == nil ? "More" : "Retry") { Task { await more() } }
                .frame(minHeight: 44)
                .accessibilityIdentifier("hm.list.more")
        }
    }

    /// A revealed row's background: the accent, faint, until `Reveal` lets it go.
    private func lit(_ it: Item) -> Color? { revealed == it.id ? accent.opacity(0.18) : nil }

    /// The pictures as the web draws them (GalleryStyle), pinched between column counts, with the
    /// year ruler at the side as the timeline has (the web's scrubber is on its gallery).
    private func gallery(_ shown: [Item]) -> some View {
        // Likenesses are best first and one page: there is no year to jump to.
        let years = byPicture || photoControls ? [] : rulerYears(shown)
        return PictureGrid(model: model, entity: entity, items: shown, key: columnsKey, revealed: revealed,
                           selected: selecting ? picked : [], loading: next != nil, identity: (until ?? "start") + dateOrder.rawValue, trailingRoom: years.count >= 3 ? 22 : 0,
                           trailing: years.count >= 3 ? { AnyView(ruler(years, $0)) } : nil,
                           headings: photoControls ? photoHeadings : nil,
                           start: floatingGallery && model.memes ? 2 : nil,
                           rangeSelection: selecting ? rangePicks : nil,
                           covered: floatingGallery ? covered : nil,
                           moved: { bars.moved($0, date: $1.flatMap(headDate)) },
                           appeared: { item in
                               guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                               // Page-sized steps avoid cancelling a read for each entering tile.
                               let demand = (index / 50 + 3) * 50
                               if paging.raiseLimit(to: demand) {
                                   metadataRequest = UUID()
                               }
                           },
                           open: { if selecting { toggle($0) } else { openItem(route($0, in: shown)) } })
            .overlay(alignment: .bottom) {
                if let error {
                    HStack {
                        Text(error).font(.footnote)
                        Button("Retry") {
                            Task {
                                if next == nil { await first(fresh: true) }
                                else { await more(); metadataRequest = UUID() }
                            }
                        }
                            .frame(minWidth: 44, minHeight: 44)
                    }.padding(8).background(Theme.raised)
                        // Clear of the bars and of the button above their corner.
                        .padding(.bottom, floatingGallery ? covered.bottom + 58 + (floating?.cornerLift ?? 0) : 0)
                }
            }
            .task(id: revealed) {
                guard revealed != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { withAnimation { revealed = nil } }
            }
    }

    /// The ruler's years for items in the order drawn: from the histogram when there is one.
    private func rulerYears(_ shown: [Item]) -> [TimelineRuler.Year] {
        guard let key = entity.field(.date)?.key else { return [] }
        let sections = TimelineSection.group(shown.map { ($0, $0[key]?.string.flatMap(ItemDate.init)) })
        return months.isEmpty ? TimelineSection.years(sections) : TimelineSection.years(months, sections)
    }

    /// The year ruler: a loaded year scrolls to its first item, one not loaded restarts the list
    /// at it (`until`) once the finger rests.
    private func ruler(_ years: [TimelineRuler.Year], _ proxy: ScrollViewProxy) -> some View {
        TimelineRuler(years: years, canLoadMore: next != nil,
                      select: { y in
                          jump?.cancel()
                          if let a = y.anchor { proxy.scrollTo(a, anchor: .top); return }
                          jump = Task {
                              try? await Task.sleep(for: .milliseconds(250))
                              if Task.isCancelled { return }
                              await restart(at: y.id == years.first?.id ? nil : y.id + "-12")
                          }
                      },
                      loadMore: { Task { await more() } })
            .padding(.vertical, 8)
    }

    /// The family around the focus; while a search is typed, its hits, and a tap on one centres
    /// the tree on them. Nothing to centre on (an empty list) leaves the overlay's "Nothing yet".
    @ViewBuilder private func family(_ shown: [Item]) -> some View {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            List(shown) { it in
                Button { centre(it.id); query = "" } label: { ItemRow(model: model, entity: entity, item: it) }
                    .buttonStyle(.plain)
            }
            .scrollContentBackground(.hidden)
        } else if !shown.isEmpty, let f = focus ?? shown.first?.id {
            FamilyCanvas(model: model, entity: entity, focus: f, fallback: shown.first?.id,
                         treeID: filtering["tree"] ?? fixed["tree"], recenter: centre, open: openItem)
                .id(filtering["tree"] ?? fixed["tree"] ?? "all")
        } else {
            Color.clear
        }
    }

    @AppStorage(TreeShow.living) private var livingOnly = false
    /// The people the tree's options leave in, on the map and the timeline too.
    private func leaving(_ all: [Item]) -> [Item] {
        guard livingOnly, floating != nil, model.product == "hmtree" else { return all }
        return all.filter { TreeShow.isLiving($0, start: entity.field(.date)?.key, end: entity.spanEnd?.key) }
    }

    private func centre(_ id: String) {
        focus = id
        UserDefaults.standard.set(id, forKey: focusKey)
    }

    private func timeline(_ shown: [Item]) -> some View {
        let key = entity.field(.date)!.key
        let dated = shown.map { ($0, $0[key]?.string.flatMap(ItemDate.init)) }
            .sorted { a, b in
                switch (a.1, b.1) {
                case let (x?, y?): y < x
                case (nil, _?): false
                case (_?, nil): true
                default: false
                }
            }
        let order = dated.map(\.0)
        // Sections by month (by year for an item dated only to the year), newest first; undated last.
        let sections = TimelineSection.group(dated)
        let years = months.isEmpty ? TimelineSection.years(sections) : TimelineSection.years(months, sections)
        // A ruler for a short archive is noise.
        let ruler = years.count >= 3
        return ScrollViewReader { proxy in
            List {
                if let error, !items.isEmpty { Text(error).foregroundStyle(Theme.danger) }
                ForEach(sections) { s in
                    Section(s.title) {
                        ForEach(s.rows, id: \.0.id) { it, date in
                            link(it, in: order) {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(date.map(ViewFormat.short) ?? "")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        .frame(width: 32, alignment: .leading)
                                    ItemRow(model: model, entity: entity, item: it, hide: key)
                                }
                            }
                            .onAppear { if it.id == items.last?.id, !stopsAutomaticPaging { Task { await more() } } }
                            .listRowBackground(lit(it))
                        }
                    }
                }
                if next != nil { listContinuation }
            }
            .scrollContentBackground(.hidden)
            // A restarted list is a new list, opening at its top: scrolling the old one to the
            // new first row kept the old offset (simulator, 2026-10-23).
            .id(until ?? "newest")
            // Room for the ruler, so it does not cover the rows' trailing edge.
            .contentMargins(.trailing, ruler ? 22 : 0, for: .scrollContent)
            .overlay(alignment: .trailing) {
                if ruler { self.ruler(years, proxy) }
            }
            .modifier(Reveal(revealed: $revealed, proxy: proxy))
        }
    }

    /// One pin per cluster (MapCluster): the newest item's thumbnail with the count on it. A tap
    /// on one item opens it; on a cluster, zooms to it; on a cluster zooming cannot split (one
    /// place), lists its items. Titles stay off: a photograph's title is its file name.
    /// The map, and under it the places when the list narrows by a ref to an entity with a
    /// place on the map (hmedia's `place`, proposed 1.15): as the web's Places, a world map
    /// then the places with their counts; one opens its photos (hmobile#73).
    @ViewBuilder private func map(_ shown: [Item]) -> some View {
        if !placesMap, let (f, pe) = placeSource {
            VStack(spacing: 0) {
                pins(shown).overlay { state(shown) }.frame(maxHeight: .infinity)
                PlaceList(model: model, entity: pe, places: places) { it in
                    let title = it.contentTitle(in: pe)
                    push(NativePage {
                        EntityView(model: model, entity: entity, fixed: [f.id: it.id], heading: title).appTheme(model.all.theme)
                    })
                }
                .frame(maxHeight: .infinity)
            }
            .task(id: pe.kind) {
                guard places.isEmpty else { return }
                places = (try? await model.client.items(pe, limit: 200).items) ?? []
            }
        } else {
            pins(shown)
        }
    }

    /// The ref filter whose entity draws on a map, with that entity; not on a screen that is
    /// already one place's.
    private var placeSource: (OfferedFilter, ViewEntity)? {
        for f in entity.filters where f.field.type == .ref && fixed[f.id] == nil {
            if let of = f.field.of, let pe = model.all.entity(of), pe.isDrawable, pe.field(.geo) != nil { return (f, pe) }
        }
        return nil
    }

    private var chipsShown: Bool {
        guard !placesMap, entity.filters.contains(where: { $0.field.type != .ref }) else { return false }
        return [.gallery, .list, .timeline, .map].contains(current)
    }

    private func pins(_ shown: [Item]) -> some View {
        let key = entity.field(.geo)!.key
        let thumb = entity.field(.thumb)?.key
        let byId = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let points = shown.compactMap { it in Geo(it[key]).map { (id: it.id, geo: $0) } }
        // About five pins across a phone's width, in power-of-two steps: a cell that followed every
        // small camera move would regroup the pins on each frame.
        let span = mapRegion?.span ?? MKCoordinateSpan(latitudeDelta: 60, longitudeDelta: 60)
        let step = { (d: Double) in pow(2, (log2(max(d, 1e-6))).rounded()) }
        // Only the pins around the view: the rest are drawn when the map settles nearer them.
        let near = mapRegion.map { MapCluster.near(points, lat: $0.center.latitude, lon: $0.center.longitude,
                                                   latSpan: span.latitudeDelta, lonSpan: span.longitudeDelta) } ?? points
        let clusters = MapCluster.group(near, cellLat: step(span.latitudeDelta / 8), cellLon: step(span.longitudeDelta / 5))
        return ZStack {
            if model.client.carried != nil && !streetMap {
                CarriedMap(clusters: clusters,
                           region: mapPosition.region ?? mapRegion ?? Self.fit(points.map(\.geo)) ?? MKCoordinateRegion(center: .init(latitude: 0, longitude: 0), span: .init(latitudeDelta: 120, longitudeDelta: 300)),
                           count: points.count,
                           title: { c in c.count == 1 ? byId[c.id].map(title) ?? c.id : translated("\(c.count) items") },
                           pin: { c in AnyView(MapPin(client: model.client, rel: thumb.flatMap { byId[c.id]?[$0]?.string }, count: c.count, pictures: thumb != nil)) },
                           changed: { region, moved in
                               mapRegion = region
                               if moved { mapMoved = true; mapPosition = .region(region) }
                           }, select: { tap($0, byId, in: shown) }, home: session.carried?.location, showsPerson: finder.shown)
            } else {
                // Pins are selected by the map itself, not a Button in each: a Button took the
                // touch, so a pinch with a finger on a pin only panned.
                Map(position: $mapPosition, selection: $pinned) {
                    if finder.shown { UserAnnotation() }
                    if let home = session.carried?.location?.inside(mapRegion), let coordinate = home.coordinate {
                        MapCircle(center: coordinate, radius: home.radiusM ?? 0)
                            .foregroundStyle(.orange.opacity(0.13)).stroke(.orange, lineWidth: 2)
                        Annotation(translated("Home"), coordinate: coordinate) {
                            Label("Home", systemImage: "house.fill").font(.caption).padding(6)
                                .background(Theme.bg, in: Capsule()).foregroundStyle(.orange)
                        }
                    }
                    ForEach(clusters) { c in
                        Annotation("", coordinate: .pin(c.lat, c.lon), anchor: .center) {
                            MapPin(client: model.client, rel: thumb.flatMap { byId[c.id]?[$0]?.string },
                                   count: c.count, pictures: thumb != nil)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(c.count == 1 ? byId[c.id].map(title) ?? c.id : translated("\(c.count) items"))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { tap(c, byId, in: shown) }
                        }
                        .annotationTitles(.hidden)
                        .tag(c)
                    }
                }
                .onChange(of: pinned) { _, c in
                    guard let c else { return }
                    pinned = nil
                    tap(c, byId, in: shown)
                }
                .onMapCameraChange(frequency: .onEnd) { mapRegion = $0.region }
                .onMapCameraChange(frequency: .continuous) { _ in if mapPosition.positionedByUser { mapMoved = true } }
            }
        }
        // Places is the map alone, so it takes the whole screen under the bars, as the Photos
        // app's map does; its controls float over it (operator, hmobile#270).
        .ignoresSafeArea(.container, edges: placesMap ? .all : [])
        .overlay(alignment: .bottom) {
            if floating != nil {
                if let notice = mapNotice {
                    FloatingText(text: notice).padding(.bottom, 10).allowsHitTesting(false)
                }
            } else if model.client.carried != nil {
                HStack {
                    Text(streetMap ? "Street map requires internet" : (CarriedMap.available ? "Offline country map" : "Country outlines unavailable"))
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button(streetMap ? "Country map" : "Street map") { streetMap.toggle() }
                        .frame(minHeight: 44).buttonStyle(.bordered)
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .alert("Your location is not available", isPresented: $finder.refused) {
            Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Allow HMC to use your location in Settings, or try again where there is a signal.") }
        // The area each map was left on, for the session: Places reopens there, not framed anew.
        .onAppear {
            guard !mapMoved, let r = model.warm?.regions[mapKey] else { return }
            mapMoved = true
            mapPosition = .region(r)
            mapRegion = r
        }
        .onChange(of: mapRegion.map { [$0.center.latitude, $0.center.longitude, $0.span.latitudeDelta, $0.span.longitudeDelta] }) {
            if mapMoved, let r = mapRegion { model.warm?.regions[mapKey] = r }
        }
        // Framed on every point, again as pages arrive, until the person moves the map. Not
        // `.automatic`: it frames the pins again whenever they change, a regroup changes them,
        // and camera and clusters chased each other (simulator, 2026-10-24: main thread at 99%).
        .onChange(of: points.count, initial: true) {
            guard !mapMoved, let r = Self.fit(points.map(\.geo)) else { return }
            mapPosition = .region(r)
            mapRegion = r
        }
        #if DEBUG
        // Anonymous acceptance evidence from the actual camera callback, never coordinates.
        .overlay(alignment: .topLeading) {
            if GalleryPinchProbe.shared.enabled {
                Text(mapMoved ? "moved" : "stationary").font(.system(size: 1)).foregroundStyle(.clear)
                    .frame(width: 1, height: 1).clipped()
                    .accessibilityLabel(mapMoved ? "moved" : "stationary")
                    .accessibilityIdentifier("hm.navigation.map")
                    .accessibilityValue(mapRegion.map { String($0.span.longitudeDelta) } ?? "")
                    .accessibilityHidden(false).allowsHitTesting(false)
                // A new value is a list read anew (hmobile#455).
                Text("list").font(.system(size: 1)).foregroundStyle(.clear)
                    .frame(width: 1, height: 1).clipped()
                    .accessibilityIdentifier("hm.navigation.list")
                    .accessibilityValue(paging.generation.uuidString)
                    .accessibilityHidden(false).allowsHitTesting(false)
            }
        }
        #endif
        .sheet(item: $place) { p in
            MapPlace(model: model, entity: entity, items: p.items, columnsKey: columnsKey) { it in
                place = nil
                // The sheet must be gone before the push, or the push is lost (as Random).
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    openItem(route(it, in: p.items))
                }
            }
        }
        // Remote lists stay bounded. A complete local snapshot must show every pin.
        .task(id: next) { if next != nil && !stopsAutomaticPaging && !usesMapIndex && (model.client.carried != nil || items.count < 2000) { await more() } }
        // Back in the foreground: the index is asked again, a 304 when nothing changed.
        .onChange(of: scenePhase) { _, phase in if phase == .active, usesMapIndex { Task { await readMapIndex() } } }
    }

    /// What the map cannot draw now; its kind is on the button.
    private var mapNotice: String? {
        if streetMap { return session.carried?.networkAvailable == false ? translated("Street map requires internet") : nil }
        return model.client.carried != nil && !CarriedMap.available ? translated("Country outlines unavailable") : nil
    }

    private var mapKind: some View {
        Button { streetMap.toggle() } label: {
            FloatingIcon(label: streetMap ? "Country map" : "Street map", symbol: streetMap ? "globe.europe.africa" : "map", size: 50)
        }
        .accessibilityIdentifier("photo-map-kind")
    }

    private var locate: some View {
        Button {
            Task {
                guard let at = await finder.find() else { return }
                // Streets around the person; the country map has only borders, so it stays wide.
                let span = model.client.carried != nil && !streetMap ? 8.0 : 0.02
                let region = MKCoordinateRegion(center: at, span: .init(latitudeDelta: span, longitudeDelta: span))
                mapMoved = true
                withAnimation { mapPosition = .region(region) }
                mapRegion = region
            }
        } label: {
            FloatingIcon(label: "My location", symbol: finder.shown ? "location.fill" : "location", size: 50)
                .opacity(finder.looking ? 0.5 : 1)
        }
        .disabled(finder.looking)
        .accessibilityIdentifier("photo-locate")
    }

    @ViewBuilder private var corner: some View {
        if floatingRandom {
            EmptyView()   // The tools stand in the dice's row.
        } else if placesMap {
            locate
        } else if photoControls, entity.field(.date) != nil, let floating {
            Menu {
                floating.tools()
                Section { createItems }
            } label: { FloatingIcon(label: "Tools", symbol: "wrench.and.screwdriver", size: 50) }
                .menuOrder(.fixed).tint(.primary)
                .accessibilityIdentifier("photo-tools")
        } else if entity.entityActions.count == 1, let a = entity.entityActions.first {
            Button { start(a) } label: { FloatingIcon(label: LocalizedStringKey(a.label.text(in: model.lang)), symbol: "plus", size: 50) }
                .accessibilityIdentifier("photo-create")
        } else if !entity.entityActions.isEmpty {
            Menu { createItems } label: { FloatingIcon(label: "New", symbol: "plus", size: 50) }
                .accessibilityIdentifier("photo-create")
        }
    }

    private var createItems: some View {
        ForEach(entity.entityActions) { a in Button(a.label.text(in: model.lang), systemImage: "plus") { start(a) } }
    }

    private var mapKey: String { model.app + "|" + entity.kind + "|" + active.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }.joined(separator: "&") }

    /// The region holding every point, with a margin for the pins.
    static func fit(_ g: [Geo]) -> MKCoordinateRegion? {
        guard let lat0 = g.map(\.lat).min(), let lat1 = g.map(\.lat).max(),
              let lon0 = g.map(\.lon).min(), let lon1 = g.map(\.lon).max() else { return nil }
        return MKCoordinateRegion(center: .init(latitude: (lat0 + lat1) / 2, longitude: (lon0 + lon1) / 2),
                                  span: .init(latitudeDelta: min(max((lat1 - lat0) * 1.4, 0.02), 170),
                                              longitudeDelta: min(max((lon1 - lon0) * 1.4, 0.02), 360)))
    }

    private func tap(_ c: MapCluster, _ byId: [String: Item], in shown: [Item]) {
        if c.count == 1, let it = byId[c.id] {
            openItem(route(it, in: shown))
        } else {
            // Any cluster opens its whole list, newest first; pinching zooms (operator,
            // 2026-11-22: a tap zoomed into subclusters, only small ones opened the list).
            let d = entity.field(.date)?.key
            let members = c.ids.compactMap { byId[$0] }.enumerated().sorted { a, b in
                let x = d.flatMap { a.element[$0]?.string }, y = d.flatMap { b.element[$0]?.string }
                if let x, let y, x != y { return x > y }
                if (x == nil) != (y == nil) { return x != nil }
                return a.offset < b.offset
            }.map(\.element)
            place = PlaceItems(id: c.id, items: members)
        }
    }

    // MARK: select

    /// The actions that take one item's `{id}`: a delete, or a form, which select mode runs on
    /// many. Only the gallery and the list select: the other layouts have no tile to tick.
    private var selectable: Bool {
        (current == .gallery || current == .list) && (!entity.itemActions.filter { $0.isDelete || !$0.form.isEmpty }.isEmpty || !entity.manyActions.isEmpty)
    }

    private var selectedItems: [Item] { model.current(entity.kind, items).filter { picked.contains($0.id) } }
    private var deleteActions: [ViewAction] {
        entity.itemActions.filter { action in action.isDelete && selectedItems.allSatisfy { action.offered(on: $0) } }
    }
    /// An item's form run once per pick, then the `many` actions, which go in one call (1.15).
    private var formActions: [ViewAction] { entity.itemActions.filter { a in !a.isDelete && !a.form.isEmpty && selectedItems.allSatisfy { a.offered(on: $0) } } + entity.manyActions }
    /// The bar's order: what is made for many first, then an item's own forms.
    private var barActions: [ViewAction] { formActions.filter(\.many) + formActions.filter { !$0.many } }
    /// A picture or a video beyond the tile's own: people and albums have a cover, not a file.
    private var shares: Bool { current == .gallery && entity.fields.contains { ($0.type == .image || $0.type == .video) && $0.role != .thumb } }

    /// An entity action: its form in a sheet, or straight away when it has none.
    private func start(_ a: ViewAction) {
        refused = nil
        if !a.form.isEmpty { creating = Creating(action: a); return }
        Task {
            do throws(HMError) { _ = try await create(a, [:]); if let m = made { made = nil; Task { await show(m) } } }
            catch .unauthenticated { session.expired() }
            catch { refused = SignInView.message(error) }
        }
    }

    /// A long press on the calendar (hmobile#111): the app's New for a timed item, its first
    /// datetime input at the slot and a second one (the end) an hour on.
    private func startSlot(_ a: ViewAction, _ at: Date) {
        let times = a.form.filter { $0.type == .datetime }.map(\.key)
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        var v: [String: JSONValue] = [:]
        if let s = times.first { v[s] = .string(f.string(from: at)) }
        if times.count > 1 { v[times[1]] = .string(f.string(from: at.addingTimeInterval(3600))) }
        refused = nil
        creating = Creating(action: a, from: Item(id: "", values: v))
    }

    /// Runs it, reads the list again so the new item is in it, and keeps the item made (1.15:
    /// a 201 with the new Item) to show once the sheet has gone.
    private func create(_ a: ViewAction, _ values: [String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig> {
        let choices = active.filter { key, _ in entity.choices.contains { $0.key == key } }
        let it = try await model.client.create(a, values, filters: choices)
        await first()
        // An item of another entity (New event from the calendar of occurrences) is not in this
        // list: the calendar reads its window again instead.
        if entity.entityActions.contains(a) { made = it?.id }
        makes += 1
        creating = nil
        return Partial(value: a.prefill(Item(id: "", values: [:])))
    }

    /// The choice filters read and found empty that can be created into.
    private var emptyChoices: [ViewEntity.Filter] {
        entity.choices.filter { $0.create != nil && choiceLists[$0.key]?.isEmpty == true }
    }

    private var emptyHeading: String {
        entity.drawable().contains(.custom(FamilyTree.module)) && emptyChoices.contains { $0.key == "tree" }
            ? translated("No tree yet") : emptyTree ? translated("No people yet") : translated("Nothing yet")
    }

    private var emptyTree: Bool {
        entity.drawable().contains(.custom(FamilyTree.module)) && query.isEmpty
            && active.keys.allSatisfy { $0 == "tree" } && choiceLists["tree"]?.isEmpty == false
    }

    private func choiceKey(_ f: ViewEntity.Filter) -> String { "choice.\(model.app).\(entity.kind).\(f.key)" }

    /// Selects a choice (nil is All) and keeps it per app, kind and filter, as the web keeps a tree.
    private func choose(_ f: ViewEntity.Filter, _ id: String?) {
        filtering[f.key] = id
        UserDefaults.standard.set(id, forKey: choiceKey(f))
    }

    /// Reads every choice filter's choices; the kept choice comes back while it is still one.
    private func loadChoices() async {
        for f in entity.choices {
            guard let list = try? await model.client.choices(f) else { continue }
            choiceLists[f.key] = list
            let previous = filtering[f.key] ?? UserDefaults.standard.string(forKey: choiceKey(f))
            let resolved = if let previous { try? await model.client.carried?.outbox.resolved(previous)?.id } else { nil as String? }
            let kept = resolved ?? previous
            // Without tabs a kept album would narrow the photos with nothing on screen to undo it.
            filtering[f.key] = choiceTabsShown && list.contains { $0.id == kept } ? kept : nil
        }
    }

    /// Creates a choice (1.16), reads the choices again and selects the new one.
    private func createChoice(_ f: ViewEntity.Filter, _ values: [String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig> {
        let made = try await model.client.createChoice(f, values)
        if let list = try? await model.client.choices(f) { choiceLists[f.key] = list }
        if !(choiceLists[f.key] ?? []).contains(where: { $0.id == made.id }) { choiceLists[f.key, default: []].append(made) }
        choose(f, made.id)
        creatingChoice = nil
        return Partial(value: f.create!.blank)
    }

    /// The picks that are still in the list drawn: a search that dropped one must not act on it.
    private func picks(_ shown: [Item]) -> [String] { shown.map(\.id).filter(picked.contains) }

    private var rangePicks: Binding<Set<String>> {
        Binding(get: { picked }, set: { picked = $0; note = nil })
    }

    private func toggle(_ it: Item) {
        if !picked.insert(it.id).inserted { picked.remove(it.id) }
        note = nil
    }

    /// Clearing the picks is `selecting`'s onChange, so the top bar's Done does it too.
    private func leave() { selecting = false }

    /// The date a row of pictures is announced by in the floating header.
    private func headDate(_ it: Item) -> String? {
        guard let key = entity.field(.date)?.key else { return nil }
        guard let d = it[key]?.string.flatMap(ItemDate.init) else { return translated("Undated") }
        guard d.month > 0, d.day > 0 else { return GallerySection.head(d, .month).1 }
        let c = DateComponents(year: d.year, month: d.month, day: d.day)
        return Calendar(identifier: .gregorian).date(from: c).map { EuropeanFormat.string($0, .dayMonthYear) }
    }

    private func floatingBars(_ shown: [Item]) -> some ViewModifier {
        // The calendar and the trip know their own days, so they draw their bars themselves.
        OptionalModifier(modifier: (current == .custom(Agenda.module) || current == .custom(Itinerary.module) ? nil : floating).map { host in
            let n = picks(shown).count
            let all = !shown.isEmpty && n == shown.count
            let noQuery: Binding<String>? = nil
            let strip = host.strip ?? (model.sectioned && choiceTabsShown ? entity.choices.first.flatMap(subjects) : nil)
            return FloatingBars(host: host, state: bars, subtitle: host.subtitle ?? treeLine(shown) ?? section, overPictures: overPictures, ruled: strip != nil, canSelect: selectable && !model.sectioned,
                                selection: selectable ? FloatingSelection(on: $selecting, count: n, all: all, toggleAll: {
                                    picked = all ? [] : Set(shown.map(\.id)); note = nil
                                }, actions: AnyView(floatingActions(shown, none: n == 0))) : nil,
                                query: floatingRandom || current == .custom(CardScan.module) ? noQuery : findsHere ? $find : !placesMap && entity.list.searchable ? $query : nil,
                                searchElsewhere: (floatingRandom || current == .custom(CardScan.module)) && entity.list.searchable ? {
                                    host.searching?.wrappedValue = true
                                    host.section.wrappedValue = floatingRandom ? entity.kind : "cards"
                                } : nil,
                                noun: entity.title.text(in: model.lang), strip: strip,
                                main: placesMap && model.client.carried != nil ? AnyView(mapKind) : nil, corner: host.corner ?? AnyView(corner),
                                hasOptions: host.options != nil || tasks || layoutChoice || model.sectioned && !choiceFilters.isEmpty || (photoControls || floatingRandom) && (entity.field(.date) != nil || !choiceFilters.isEmpty || canFavorite),
                                filtered: host.filtered || filtering.keys.contains { key in !model.sectioned || !entity.choices.contains { $0.key == key } }) {
                                    host.options
                                    photoOptions
                                }
        })
    }

    @ViewBuilder private var photoOptions: some View {
        if tasks { Toggle("Show finished", isOn: $showFinished) }
        if layoutChoice {
            Picker("Show as", selection: Binding(get: { current }, set: { pick($0) })) {
                Label("List", systemImage: "list.bullet").tag(ViewLayout.list)
                Label("Pictures", systemImage: "square.grid.2x2").tag(ViewLayout.gallery)
            }
            .pickerStyle(.inline).labelsHidden()
        }
        if model.sectioned { kindOptions }
        if photoControls || floatingRandom {
            Section {
                if canFavorite {
                    Toggle(isOn: Binding(get: { filtering["favorite"] == "true" }, set: { filtering["favorite"] = $0 ? "true" : nil })) {
                        Label("Favorites only", systemImage: "heart")
                    }
                }
                if canOrderDates, !floatingRandom {
                    Picker(selection: $dateOrder) {
                        Text("Newest first").tag(ListDateOrder.newest)
                        Text("Oldest first").tag(ListDateOrder.oldest)
                    } label: { Label("Order", systemImage: "arrow.up.arrow.down") }
                        .pickerStyle(.menu).disabled(albumOpen)
                }
                if floatingRandom {
                    EmptyView()
                } else if model.memes, entity.field(.date) != nil {
                    Toggle(isOn: Binding(get: { photoHeadings.wrappedValue == .month }, set: { photoHeadings.wrappedValue = $0 ? .month : .none })) {
                        Label("Month headings", systemImage: "calendar")
                    }
                } else if entity.field(.date) != nil {
                    Picker(selection: photoHeadings) {
                        ForEach(GalleryGrouping.allCases) { Text($0.label).tag($0) }
                    } label: { Label("Headings", systemImage: "calendar") }
                        .pickerStyle(.menu)
                }
            }
            // The web's shelves (Art, Food): one at a time, a second tap shows everything again.
            ForEach(choiceFilters) { f in
                Section {
                    if f.id == "lang" {
                        Picker("Language", selection: Binding(get: { filtering[f.id] }, set: { filtering[f.id] = $0 })) {
                            Text("All languages").tag(String?.none)
                            ForEach(f.field.choices ?? [], id: \.self) { Text(Self.language($0)).tag(String?.some($0)) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } else { ForEach(f.field.type == .bool ? ["true"] : f.field.choices ?? [], id: \.self) { c in
                        Toggle(isOn: Binding(get: { filtering[f.id] == c }, set: { filtering[f.id] = $0 ? c : nil })) {
                            Label(f.field.type == .bool ? f.title(in: model.lang) : FilterChips.word(c), systemImage: Self.filterSymbol(c))
                        }
                    } }
                }
            }
        }
    }

    /// What runs on under the bars.
    private var under: Edge.Set {
        if floatingGallery { return .all }
        if photoControls && !selecting { return .bottom }
        return model.sectioned && floating != nil && current == .map ? .bottom : []
    }

    private func subjects(_ f: ViewEntity.Filter) -> AnyView? {
        let all = choiceLists[f.key] ?? []
        guard all.count > 1 || filtering[f.key] != nil else { return nil }
        let first = SubjectStrip.Subject(id: "", title: f.defaultLabel?.text(in: model.lang) ?? translated("All"))
        return AnyView(SubjectStrip(subjects: [first] + all.map { .init(id: $0.id, title: $0.title) }, current: filtering[f.key] ?? "",
                                    label: LocalizedStringKey(f.label?.text(in: model.lang) ?? translated("Choice"))) { choose(f, $0.isEmpty ? nil : $0) })
    }

    private var layoutChoice: Bool { model.sectioned && preferredLayout == nil && layouts.contains(.list) && layouts.contains(.gallery) }
    /// HMTree's line under the name: how many people stand here.
    private func treeLine(_ shown: [Item]) -> String? {
        guard model.product == "hmtree", entity.kind == "person", loaded else { return nil }
        if current == .map { return translated("Where they lived") }
        let n = String(shown.count) + (next == nil ? "" : "+")
        return query.isEmpty ? (n == "1" ? translated("1 person") : translated("\(n) people")) : translated("\(n) found")
    }

    /// A plain list's choices, each a menu of its own with everything first.
    private var kindOptions: some View {
        ForEach(choiceFilters.filter { $0.field.type == .enum }) { f in
            Picker(f.title(in: model.lang), selection: Binding(get: { filtering[f.id] }, set: { filtering[f.id] = $0 })) {
                Text("All").tag(String?.none)
                ForEach(f.field.choices ?? [], id: \.self) { Text(FilterChips.word($0)).tag(String?.some($0)) }
            }
            .pickerStyle(.menu)
        }
    }

    private var canFavorite: Bool { entity.filters.contains { $0.id == "favorite" && $0.field.type == .bool } }
    private var choiceFilters: [OfferedFilter] { entity.filters.filter { $0.field.type != .ref && $0.id != "favorite" } }
    private static func language(_ code: String) -> String {
        AppLanguage.locale.localizedString(forLanguageCode: code).map(FilterChips.word) ?? FilterChips.word(code)
    }
    private static func filterSymbol(_ choice: String) -> String {
        switch choice {
        case "art": "paintpalette"
        case "food": "fork.knife"
        default: "tag"
        }
    }

    /// Select mode's actions, floating: what the app declares for its pictures, by its own words.
    private func floatingActions(_ shown: [Item], none: Bool) -> some View {
        VStack(spacing: 8) {
            if let note {
                Text(note).font(.footnote).foregroundStyle(Theme.danger).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
            }
            if let fetched {
                HStack(spacing: 10) { ProgressView(); Text(fetched).font(.footnote) }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.raised, in: Capsule())
                    .accessibilityElement(children: .combine)
            }
            HStack(spacing: 10) {
                if shares {
                    Button { share(picks(shown)) } label: { FloatingIcon(label: "Share", symbol: "square.and.arrow.up", size: 50) }
                        .accessibilityIdentifier("photo-select-share")
                }
                // As many in words as there is room for; the rest is in the menu. A row to be
                // pushed sideways hid Add to album behind the edge (hmobile#523).
                // Counted, not tried out: ViewThatFits over these menus laid out without end.
                GeometryReader { g in
                    actionRow(shown, words: FloatingText.fitting(barActions.map { $0.label.text(in: model.lang) }, in: g.size.width))
                }
                if !deleteActions.isEmpty {
                    Button { note = nil; confirming = true } label: { FloatingIcon(label: "Delete", symbol: "trash", size: 50) }
                }
            }
            .frame(height: 50)
            .disabled(none || working || fetching != nil).opacity(none || working || fetching != nil ? 0.5 : 1)
        }
    }

    private func actionRow(_ shown: [Item], words: Int) -> some View {
        HStack(spacing: 8) {
            ForEach(barActions.prefix(words)) { a in
                Button { run(a, shown) } label: { FloatingText(text: a.label.text(in: model.lang)).fixedSize() }
            }
            if words < barActions.count {
                Menu {
                    ForEach(barActions.dropFirst(words)) { a in Button(a.label.text(in: model.lang)) { run(a, shown) } }
                } label: { FloatingIcon(label: "More", symbol: "ellipsis", size: 50) }
                    .menuOrder(.fixed).tint(.primary)
                    .accessibilityIdentifier("photo-select-more")
            }
        }
    }

    /// Reads each pick's own file, then opens one share sheet with all of them. All or nothing:
    /// a sheet with one photo missing would not say which.
    private func share(_ ids: [String]) {
        guard fetching == nil, !ids.isEmpty else { return }
        note = nil
        fetching = Task {
            defer { if !Task.isCancelled { fetching = nil; fetched = nil } }
            do {
                let files = try SharedOriginals()
                for (n, id) in ids.enumerated() {
                    fetched = translated("Preparing original \(n + 1) of \(ids.count)")
                    try await files.add(id, of: entity, from: model.client)
                    try Task.checkCancellation()
                }
                sharing = files
            } catch HMError.unauthenticated {
                if !Task.isCancelled { session.expired() }
            } catch {
                guard !Task.isCancelled else { return }
                note = (error as? HMError).map(SignInView.message) ?? error.localizedDescription
            }
        }
    }

    private func stopSharing() {
        fetching?.cancel()
        fetching = nil; fetched = nil
    }

    private func run(_ a: ViewAction, _ shown: [Item]) {
        note = nil
        guard a.form.isEmpty else { bulk = a; return }
        Task {
            do throws(HMError) { _ = try await change(a, [:], picks(shown)) }
            catch .unauthenticated { session.expired() } catch {}
        }
    }

    private func selectBar(_ shown: [Item]) -> some View {
        let n = picks(shown).count
        let all = !shown.isEmpty && n == shown.count
        return VStack(alignment: .leading, spacing: 8) {
            if let note { Text(note).font(.caption).foregroundStyle(Theme.danger) }
            HStack {
                Text("\(n) selected").font(.subheadline.weight(.semibold))
                Spacer()
                Button(all ? "Select none" : "Select all") { picked = all ? [] : Set(shown.map(\.id)); note = nil }
                    .font(.subheadline)
            }
            HStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(formActions) { a in
                            Button(a.label.text(in: model.lang)) { run(a, shown) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if !deleteActions.isEmpty {
                    Button { note = nil; confirming = true } label: { Label("Delete", systemImage: "trash") }
                        .buttonStyle(.bordered)
                        .tint(Theme.danger)
                        .foregroundStyle(Theme.danger)
                }
            }
            .disabled(n == 0 || working)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.raised)
        .overlay(alignment: .top) { Divider() }
    }

    /// One DELETE per pick, in order: the first failure stops the rest, so what was done is known.
    private func remove(_ a: ViewAction, _ ids: [String]) async {
        working = true
        defer { working = false }
        let device = a.requestsHMFotoDeviceDeletion(app: model.app)
        var client = model.client
        if device { client.carried = nil }
        var done = 0
        var issue: String?
        for id in ids {
            do throws(HMError) {
                _ = try await client.perform(a, id)
                model.removed.insert(AppViewsModel.key(entity.kind, id))
                picked.remove(id)
                done += 1
            } catch .unauthenticated {
                session.expired()
                return
            } catch {
                issue = SignInView.message(error) + " " + translated("(\(done) of \(ids.count) deleted)")
                break
            }
        }
        if device, done > 0 {
            let uris = Set(ids.prefix(done).compactMap { ItemURI.make(app: model.app, kind: entity.kind, id: $0)?.raw })
            if let status = await uploads.reviewSelectedDeviceDeletions(uris, app: client.withoutReadRecovery()) {
                issue = [issue, status].compactMap { $0 }.joined(separator: " ")
            }
        }
        note = issue
    }

    /// The form's save for every pick: only the keys the person touched are sent, so what they
    /// left alone stays as each item has it. The error carries the count, since the form shows
    /// it where the person is looking.
    private func change(_ a: ViewAction, _ values: [String: JSONValue], _ ids: [String]) async throws(HMError) -> Partial<SettingsConfig> {
        working = true
        defer { working = false }
        if a.many {
            do throws(HMError) {
                let fresh = try await model.client.performMany(a, ids, values)
                for it in fresh { model.changed[AppViewsModel.key(entity.kind, it.id)] = it }
                // A 204 says nothing of what changed: the list is read again.
                if fresh.isEmpty { await first() }
            } catch .unauthenticated(let m) {
                throw .unauthenticated(m)
            } catch {
                note = SignInView.message(error)
                throw .http(0, SignInView.message(error))
            }
            bulk = nil
            leave()
            return Partial(value: a.prefill(Item(id: "", values: [:])))
        }
        var done = 0
        for id in ids where !values.isEmpty {
            do throws(HMError) {
                var fresh = try await model.client.perform(a, id, values)
                if fresh == nil { fresh = try await model.client.item(entity, id) }
                if let fresh { model.changed[AppViewsModel.key(entity.kind, id)] = fresh }
                done += 1
            } catch .unauthenticated(let m) {
                throw .unauthenticated(m)
            } catch {
                let why = SignInView.message(error) + " " + translated("(\(done) of \(ids.count) changed)")
                note = why
                throw .http(0, why)
            }
        }
        bulk = nil
        leave()
        return Partial(value: a.prefill(Item(id: "", values: [:])))
    }

    // MARK: rows

    private func newsRow(_ item: Item, in order: [Item]) -> some View {
        let detail = route(item, in: order)
        let source = NewsTopic.publisherURL(item["source"])
        let url = offlineNews ? nil : source
        let identifier = choiceTabIsActive == false ? "hm.news.inactive." : "hm.news."
        return HStack(spacing: 4) {
            Button {
                if let url { publisher = NewsPublisher(url: url) }
                else { openItem(detail) }
                // Offline, a headline tap reads the carried digest and queues the same mark.
                if source != nil { Task { await model.markNewsRead(item, in: entity) } }
            } label: {
                ItemRow(model: model, entity: entity, item: item)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityHint(url == nil ? "Shows the topic" : "Opens at the publisher")
            .accessibilityIdentifier(identifier + "topic." + item.id)
            .contextMenu {
                Button("Topic and sources", systemImage: "list.bullet") { openItem(detail) }
                if !offlineNews {
                    Button("Follow", systemImage: "tag") { model.newsForm = .follow(topic: item.id) }
                    Button("Mute", systemImage: "bell.slash") { model.newsForm = .mute(topic: item.id) }
                }
            }
            Button { openItem(detail) } label: {
                Image(systemName: "list.bullet").frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.accentText)
            .accessibilityLabel("Sources for \(title(item))")
            .accessibilityIdentifier(identifier + "sources." + item.id)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(choiceTabIsActive == false)
    }

    private func link<L: View>(_ it: Item, in order: [Item], @ViewBuilder _ label: () -> L) -> some View {
        NavigationLink(value: route(it, in: order)) { label() }.buttonStyle(.plain)
    }

    /// `order` is the list as drawn, which the detail pages through.
    private func route(_ it: Item, in order: [Item]) -> ItemRoute {
        ItemRoute(kind: entity.kind, id: it.id, title: title(it), ids: order.map(\.id))
    }

    private func title(_ it: Item) -> String {
        it.contentTitle(in: entity)
    }

    // MARK: load

    /// The list as last drawn for this query (ListSnapshots), the person's own refresh aside.
    private var snapshotKey: String { model.client.base.absoluteString + "|" + model.app + "|" + entity.kind + "|" + loadKey }

    private func first(fresh: Bool = false) async {
        let histogramID = UUID()
        histogramGeneration = histogramID
        until = nil
        if usesMapIndex { await readMapIndex(); return }
        if byPicture {
            let generation = paging.begin(), listing = loadKey
            do throws(HMError) {
                let found = try await model.client.picture(entity, q: query.trimmingCharacters(in: .whitespaces))
                guard !Task.isCancelled, paging.generation == generation, loadKey == listing else { return }
                paging.replaceUnpaged(found)
                (months, error) = ([], nil)
            } catch {
                guard !Task.isCancelled, paging.generation == generation, loadKey == listing else { return }
                fail(error)
            }
            loaded = true
            return
        }
        pictured = nil
        guard !model.floats, entity.list.hasHistogram, entity.field(.date) != nil else {
            await restart(at: nil, fresh: fresh)
            return
        }
        let listing = loadKey
        let client = model.client, entity = entity
        let text = query.trimmingCharacters(in: .whitespaces), filters = active
        months = []
        // The metadata page and the ruler's aggregate are independent requests.
        async let buckets = try? client.histogram(entity, q: text, filters: filters)
        await restart(at: nil, fresh: fresh)
        let result = await buckets
        guard !Task.isCancelled, histogramID == histogramGeneration, listing == loadKey, !byPicture else { return }
        months = result ?? []
    }

    /// Places with a declared map index (1.61, hmobile#270): the index as last answered at once,
    /// then asked again with its tag; 304 keeps it. Every placed item in one answer, no paging.
    private var usesMapIndex: Bool { placesMap && entity.map != nil && model.client.carried == nil && active.isEmpty && query.isEmpty }

    /// A map over a carried copy takes its whole list in one local read instead of paging it
    /// (hmobile#455). A list switched to its map completes itself the same way.
    private var readsWhole: Bool {
        model.client.carried != nil && newsSearch == nil && entity.field(.geo) != nil && (placesMap || current == .map)
    }

    /// Without the revision, so the last pins stand until the new ones are read.
    private var pinsKey: String { mapKey + "|" + textQuery + "|" + dateOrder.rawValue }

    private func readMapIndex() async {
        let generation = paging.begin()
        error = nil
        let key = snapshotKey
        let kept = await model.listSnapshots?.index(key)
        guard !Task.isCancelled, paging.generation == generation else { return }
        if let kept {
            paging.replaceUnpaged(kept.items(for: entity))
            loaded = true
        }
        do throws(HMError) {
            let mark = Perf.log.beginInterval("map index", id: Perf.log.makeSignpostID())
            defer { Perf.log.endInterval("map index", mark) }
            let answer = try await model.client.mapIndex(entity, etag: kept?.etag)
            guard !Task.isCancelled, paging.generation == generation else { return }
            if case .fresh(let index)? = answer {
                paging.replaceUnpaged(index.items(for: entity))
                model.listSnapshots?.put(key, index: index)
            }
        } catch {
            guard !Task.isCancelled, paging.generation == generation else { return }
            // A kept index still draws; only an empty map says it could not load.
            if kept == nil { fail(error) }
        }
        if paging.generation == generation { loaded = true }
    }

    /// The list from `until` (`YYYY-MM`, histogram only) or from the newest. From the newest,
    /// the last list drawn for the query shows at once and its first page is read behind: the
    /// same first page keeps it, pages and all (hmobile#270: Places paged up to 2000 items on
    /// every visit); a different one replaces it. A pull to refresh always replaces it.
    private func restart(at month: String?, fresh: Bool = false) async {
        let generation = paging.begin()
        error = nil
        let key = snapshotKey
        let kept = month == nil && !fresh ? await model.listSnapshots?.get(key) : nil
        guard !Task.isCancelled, paging.generation == generation, loadKey == listed else { return }
        if let kept {
            paging.restore(kept.items, next: kept.next)
            loaded = true
        }
        let pins = readsWhole && placesMap && month == nil ? pinsKey : nil
        if let pins, items.isEmpty, let last = model.warm?.pins, last.key == pins {
            paging.restore(last.items, next: nil)
            loaded = true
        }
        do throws(HMError) {
            let mark = Perf.log.beginInterval("list page", id: Perf.log.makeSignpostID())
            defer { Perf.log.endInterval("list page", mark) }
            let p = try await readPage(until: month)
            guard !Task.isCancelled, paging.generation == generation, loadKey == listed else { return }
            let extended = paging.receiveFirst(p.items, next: p.next, keeping: kept.map { ($0.items, $0.next) })
            let downloaded = p.isCarried && (entity.list.window != nil || newsSearch != nil)
            newsPageDownloaded = newsTopic && downloaded
            choicePageDisplayed?(downloaded)
            until = month
            error = nil
            if month == nil { model.listSnapshots?.put(key, items: items, next: next, extending: extended) }
            if let pins, next == nil { model.warm?.pins = (pins, items) }
        } catch {
            guard !Task.isCancelled, paging.generation == generation, loadKey == listed else { return }
            // A copy that no longer opens (signed out, access withdrawn) leaves no pins behind.
            if pins != nil { model.warm?.pins = nil; paging.replaceUnpaged([]) }
            fail(error)
        }
        if paging.generation == generation {
            loaded = true
            metadataRequest = UUID()
        }
    }

    private func more() async {
        guard choiceTabIsActive != false, let after = paging.claimNext() else { return }
        let generation = paging.generation
        let month = until
        defer { paging.finishNext(generation: generation) }
        do throws(HMError) {
            let p = try await readPage(after: after, until: month)
            guard !Task.isCancelled, paging.generation == generation, loadKey == listed else { return }
            if !paging.receiveNext(p.items, after: after, next: p.next) {
                error = translated("The gallery returned a repeated page. Refresh to try again.")
            } else {
                error = nil
                if month == nil, !byPicture { model.listSnapshots?.put(snapshotKey, items: items, next: next, extending: true) }
            }
        } catch {
            guard !Task.isCancelled, paging.generation == generation, loadKey == listed else { return }
            fail(error)
        }
    }

    private func readPage(after: String? = nil, until: String?) async throws(HMError) -> ItemPage {
        let q = textQuery
        let searchFields = newsSearch.map { _ in [entity.field(.title)?.key ?? "title", "summary"] }
        if newsSearch?.downloaded == true {
            guard let reader = model.client.carried,
                  let page = try await reader.items(entity, after: after, q: q, until: until, filters: active,
                                                    limit: 50, order: dateOrder, searchFields: searchFields) else {
                throw .transport(translated("Downloaded news is unavailable."))
            }
            return page
        }
        if readsWhole, let page = try await model.client.carried?.whole(entity, q: q, until: until, filters: active,
                                                                        order: dateOrder, placed: placesMap) { return page }
        return try await model.client.items(entity, after: after, q: q, until: until, filters: active, order: dateOrder,
                                            carriedSearchFields: searchFields)
    }

    private func fail(_ e: HMError) {
        if case .unauthenticated = e { session.expired(); return }
        error = SignInView.message(e)
    }
}

/// Scrolls a list to the revealed row and lets it go after a moment, as the gallery does.
private struct Reveal: ViewModifier {
    @Binding var revealed: String?
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content.task(id: revealed) {
            guard let r = revealed else { return }
            // After the list has laid out the rows it was just given.
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation { proxy.scrollTo(r, anchor: .center) }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation { revealed = nil } }
        }
    }
}

private struct Heading: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if let text { content.paperPageTitle(text) } else { content }
    }
}

/// A place opened from the list under the map: the photos with `f.<key>=<id>`.
private struct PlaceRoute: Hashable, Identifiable {
    let key: String
    let id: String
    let title: String
}

/// The places under the map: title, subtitle and the place's count (its first number field),
/// most photos first when there is a count.
private struct PlaceList: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let places: [Item]
    let open: (Item) -> Void

    var body: some View {
        let count = entity.fields.first { $0.type == .number && $0.role == nil }?.key
        let sorted = count.map { k in places.sorted { ($0[k]?.int ?? 0) > ($1[k]?.int ?? 0) } } ?? places
        List(sorted) { it in
            Button { open(it) } label: {
                HStack {
                    ItemRow(model: model, entity: entity, item: it)
                    if let k = count, let n = it[k]?.int {
                        Text("\(n)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay { if places.isEmpty { WorkProgress() } }
    }
}

/// A choice filter's tabs (1.15, hmobile#79): All first, then the choices in the app's order, as
/// the web's tabs above a view; a single choice draws no switch. Segments while they fit a phone,
/// a menu past that (a household with many trees). Its create (1.16) is the + at the end.
/// An entity action being filled in, with what its form opens with: empty, or the slot a long
/// press on the calendar picked (hmobile#111). One value, so the sheet never sees one without the other.
private struct Creating: Identifiable {
    let action: ViewAction
    var from = Item(id: "", values: [:])
    var id: String { action.id }
}

private struct ChoiceTabs: View {
    let filter: ViewEntity.Filter
    let choices: [Choice]
    let lang: String
    @Binding var selected: String?
    let create: () -> Void

    private var defaultTitle: String { filter.defaultLabel?.text(in: lang) ?? translated("All") }

    var body: some View {
        if choices.count > 1 || filter.create != nil && !choices.isEmpty {
            HStack(spacing: 8) {
                if !choices.isEmpty {
                    if choices.count <= 3 {
                        Picker(filter.label?.text(in: lang) ?? "", selection: $selected) {
                            Text(defaultTitle).tag(String?.none)
                            ForEach(choices) { Text($0.title).tag(String?.some($0.id)) }
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Menu {
                            Picker(filter.label?.text(in: lang) ?? "", selection: $selected) {
                                Text(defaultTitle).tag(String?.none)
                                ForEach(choices) { Text($0.title).tag(String?.some($0.id)) }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(choices.first { $0.id == selected }?.title ?? defaultTitle).lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption2)
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(Theme.hover, in: Capsule())
                        }
                        .accessibilityLabel(filter.label?.text(in: lang) ?? translated("Choice"))
                        Spacer(minLength: 0)
                    }
                } else {
                    Spacer(minLength: 0)
                }
                if let c = filter.create {
                    Button(action: create) { Image(systemName: "plus") }
                        .frame(width: 32, height: 32)
                        .background(Theme.hover, in: Circle())
                        .accessibilityLabel(c.label.text(in: lang))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .background(Theme.bg)
        }
    }
}

/// The list's chips (`list.filters`, 1.16, hmobile#70): a bool on and off, an enum a
/// menu of its choices. A ref is narrowed from its own entity's screen (Places), not a chip.
struct FilterChips: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.onAccent) private var onAccent
    let model: AppViewsModel
    let entity: ViewEntity
    @Binding var values: [String: String]

    var body: some View {
        // Keep the filters in the inset and wrap whole controls at larger text sizes.
        ActionRows(spacing: 4) {
            ForEach(entity.filters.filter { $0.field.type != .ref }) { f in
                if f.field.type == .bool { toggle(f) } else { menu(f) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(Theme.bg)
    }

    private func toggle(_ f: OfferedFilter) -> some View {
        let on = values[f.id] == "true"
        return Button { values[f.id] = on ? nil : "true" } label: {
            chip(on: on) {
                Image(systemName: Marks.toggleSymbol(f.id, on: on))
                Text(f.title(in: model.lang))
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("filter-" + f.id)
    }

    private func menu(_ f: OfferedFilter) -> some View {
        let v = values[f.id]
        return Menu {
            Button("All") { values[f.id] = nil }
            ForEach(f.field.choices ?? [], id: \.self) { c in
                Button { values[f.id] = c } label: {
                    if v == c { Label(Self.word(c), systemImage: "checkmark") } else { Text(Self.word(c)) }
                }
            }
        } label: {
            chip(on: v != nil) {
                if v != nil { Image(systemName: "checkmark").font(.caption.weight(.semibold)) }
                Text(v.map(Self.word) ?? f.title(in: model.lang))
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .accessibilityLabel(f.title(in: model.lang))
        .accessibilityValue(v.map(Self.word) ?? translated("All"))
        .accessibilityAddTraits(v == nil ? [] : .isSelected)
        .accessibilityIdentifier("filter-" + f.id)
    }

    private func chip<C: View>(on: Bool, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 4, content: content)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 32)
            .foregroundStyle(on ? onAccent : Color.primary)
            .background(on ? accent : Theme.hover, in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    /// A choice as a word: the views carry no label for one.
    static func word(_ c: String) -> String { c.prefix(1).uppercased() + c.dropFirst().replacingOccurrences(of: "_", with: " ") }
}

/// The items of one map cluster, as its sheet lists them.
private struct PlaceItems: Identifiable {
    let id: String
    let items: [Item]
}

/// A map pin: the face item's thumbnail in a white frame, the count on its corner; a plain pin
/// for an entity without pictures.
private struct MapPin: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.onAccent) private var onAccent
    let client: AppClient
    let rel: String?
    let count: Int
    let pictures: Bool

    var body: some View {
        Group {
            if pictures {
                AuthImage(client: client, rel: rel, fill: true)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            } else {
                Image(systemName: "mappin.circle.fill")
                    .font(.title).foregroundStyle(.white, accent)
            }
        }
        .overlay(alignment: .topTrailing) {
            if count > 1 {
                Text(count < 1000 ? "\(count)" : "999+")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .lineLimit(1)
                    .foregroundStyle(onAccent)
                    .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                    .background(accent, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
                    .fixedSize(horizontal: true, vertical: true)
                    .offset(x: 8, y: -8)
            }
        }
        .padding(8)
        .contentShape(Rectangle())
    }
}

/// One place's items as a grid of thumbnails (a list without pictures), pinched like the
/// gallery; a tap opens one.
private struct MapPlace: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let entity: ViewEntity
    let items: [Item]
    let columnsKey: String
    let open: (Item) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if entity.field(.thumb) != nil {
                    PictureGrid(model: model, entity: entity, items: items, key: columnsKey, open: open)
                } else {
                    List(items) { it in
                        Button { open(it) } label: { ItemRow(model: model, entity: entity, item: it) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .background(Theme.bg)
            .paperHeaderTitle(place)
            .toolbar { PaperHeaderItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    /// The count and the entity's own noun: the views name no place for a point.
    private var place: String { "\(items.count) " + entity.title.text(in: model.lang) }
}

/// The search field (when the entity searches) and the layout switch (when it draws more than
/// one), in one row drawn by the screen itself: the launcher's stack draws its own top bar, and a
/// pushed screen's `.searchable` drawer never shows.
/// HMFoto has an entity switch above it, so another layout picker repeats the same choice.
private struct PhotoControls: View {
    let noun: String
    @Binding var query: String
    @Binding var favorite: Bool
    @Binding var headings: GalleryGrouping
    @Binding var selecting: Bool
    let canFavorite: Bool
    let canSelect: Bool
    var dateOrder: Binding<ListDateOrder>?
    var albumOpen = false
    @State private var searching = false
    @FocusState private var focused: Bool

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var headingSymbol: String {
        switch headings {
        case .day: "calendar.day.timeline.left"
        case .month: "calendar"
        case .none: "calendar.badge.minus"
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    searching.toggle(); focused = searching
                } label: {
                    icon(translated("Search"), "magnifyingglass", on: searching || hasQuery)
                        .overlay(alignment: .topTrailing) {
                            if hasQuery {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .padding(3)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .accessibilityValue(hasQuery ? "Filtered by \(query)" : searching ? "Expanded" : "")
                .accessibilityIdentifier("photo-search")
                if let dateOrder {
                    Button {
                        dateOrder.wrappedValue = dateOrder.wrappedValue == .newest ? .oldest : .newest
                    } label: { icon(translated("Date order"), dateOrder.wrappedValue == .newest ? "arrow.down" : "arrow.up", on: dateOrder.wrappedValue == .oldest) }
                        .disabled(albumOpen)
                        .accessibilityValue(dateOrder.wrappedValue == .newest ? "Newest first" : "Oldest first")
                        .accessibilityIdentifier("photo-date-order")
                }
                Button { favorite.toggle() } label: { icon(translated("Favorites"), Marks.toggleSymbol("favorite", on: favorite), on: favorite) }
                    .disabled(!canFavorite)
                    .accessibilityValue(favorite ? "On" : "Off")
                    .accessibilityIdentifier("photo-favorites")
                Menu {
                    Picker("Headings", selection: $headings) {
                        ForEach(GalleryGrouping.allCases) { Text($0.label).tag($0) }
                    }
                } label: { icon(translated("Headings"), headingSymbol, on: headings != .none) }
                    .accessibilityValue(headings.label).accessibilityIdentifier("photo-headings")
                Button { selecting.toggle() } label: { icon(selecting ? translated("Done selecting") : translated("Select"), selecting ? "checkmark.circle.fill" : "checkmark.circle", on: selecting) }
                    .disabled(!canSelect)
                    .accessibilityValue(selecting ? "Selecting" : "Off")
                    .accessibilityIdentifier("photo-select")
                Spacer(minLength: 0)
            }
            .buttonStyle(.plain)
            if searching {
                HStack(spacing: 4) {
                    TextField("Search \(AppLanguage.midSentence(noun))", text: $query).focused($focused)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                        .onSubmit { focused = false }.accessibilityIdentifier("photo-search-field")
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44) }
                        .accessibilityLabel("Clear search").accessibilityIdentifier("photo-search-clear")
                }
                .padding(.leading, 12).background(Theme.hover, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        // The feed scrolls under it, as the Places map does.
        .padding(.horizontal, 16).padding(.bottom, 4).background(.bar)
    }
    private func icon(_ label: String, _ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol).font(.system(size: 20))
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .background(on ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct TopBar: ViewModifier {
    let search: Bool
    @Binding var query: String
    let layouts: [ViewLayout]
    @Binding var layout: ViewLayout
    /// Select mode's switch (hmobile#76), nil where the layout or the entity has nothing to select.
    var select: Binding<Bool>?
    /// The entity's actions (1.15), behind a + (a menu when there are several).
    var create: [ViewAction] = []
    var lang = "en"
    var start: (ViewAction) -> Void = { _ in }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if search || layouts.count > 1 || select != nil || !create.isEmpty {
                HStack(spacing: 8) {
                    if search { field } else { Spacer(minLength: 0) }
                    if layouts.count > 1 {
                        Picker("Layout", selection: $layout) {
                            ForEach(layouts, id: \.self) { l in
                                Image(systemName: Self.symbol(l)).accessibilityLabel(l == EntityView.random ? "random" : EntityView.name(l)).tag(l)
                            }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    if let select {
                        Button { select.wrappedValue.toggle() } label: {
                            Group { if select.wrappedValue { Text("Done") } else { Label("Select", systemImage: "checkmark.circle").labelStyle(.iconOnly) } }
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                    }
                    if create.count == 1, let a = create.first {
                        Button { start(a) } label: { Label(a.label.text(in: lang), systemImage: "plus").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    } else if !create.isEmpty {
                        Menu {
                            ForEach(create) { a in Button(a.label.text(in: lang)) { start(a) } }
                        } label: { Label("New", systemImage: "plus").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .background(Theme.bg)
            }
        }
    }

    static func symbol(_ l: ViewLayout) -> String {
        switch l {
        case .list: "list.bullet"
        case .gallery: "square.grid.3x3"
        case .timeline: "calendar"
        case .map: "map"
        case EntityView.random: "dice"
        case .custom(let m): m == FamilyTree.module ? "tree" : m == Itinerary.module ? "list.bullet.below.rectangle"
            : m == Agenda.module ? "calendar" : m == CardScan.module ? "camera.viewfinder" : "sparkles"
        }
    }

    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(.secondary).accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// The list row: thumb, title, subtitle.
struct ItemRow: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let item: Item
    var hide: String? = nil

    /// A number alone says nothing: HMTree's people in a tree, HMNews's sources of a story (hmobile#499, #502).
    private var counted: String? {
        if model.product == "hmtree", entity.kind == "tree", let n = item["people"]?.int {
            return (n == 1 ? translated("1 person") : translated("\(String(n)) people")) + (item["archived"]?.bool == true ? ", " + translated("archived") : "")
        }
        if model.product == "hmnews", entity.kind == "topic", let sources = (item["line"]?.string?.split(separator: " · ").last).flatMap({ Int($0) }) {
            return translated("\(sources) sources")
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 12) {
            if let t = entity.field(.thumb) {
                AuthImage(client: model.client, rel: item[t.key]?.string, fill: true)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.contentTitle(in: entity))
                        .font(.body.weight(.medium)).lineLimit(2)
                    MarkIcons(entity: entity, item: item)
                }
                if model.product == "hmfin", entity.kind == "document" {
                    FinanceDocumentLine(item: item)
                } else if model.product == "hmfin", entity.kind == "watch" {
                    if let at = item["published"]?.string.flatMap(ItemDate.init) {
                        Text(ViewFormat.long(at)).font(.caption).foregroundStyle(.secondary)
                    }
                } else if let line = counted {
                    Text(line).font(.caption).foregroundStyle(.secondary)
                } else if let s = entity.field(.subtitle), s.key != hide, let v = item[s.key], v != .null {
                    Text(ViewFormat.text(v, s)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: values

/// Words for stored values that say nothing on their own (hmobile#496): HMTree keeps M, F and U.
enum ChoiceWords {
    static func of(_ value: String, key: String) -> String? {
        switch (key, value) {
        case ("sex", "M"): translated("Male")
        case ("sex", "F"): translated("Female")
        case ("sex", "U"): translated("Not known")
        case ("rel", "parent"): translated("Parent")
        case ("rel", "child"): translated("Child")
        case ("rel", "spouse"): translated("Partner")
        // HMTree's families and HMTrip's bookings.
        case ("kind", "marriage"): translated("Couple")
        case ("kind", "parents"): translated("Parents and children")
        case ("type", "transport"): translated("Journey")
        case ("type", "lodging"): translated("Place to stay")
        case ("type", "activity"): translated("Activity")
        case ("type", "wish"): translated("Wish")
        case ("type", "docref"): translated("Document")
        case ("travel_mode", "flight"): translated("Flight")
        case ("travel_mode", "train"): translated("Train")
        case ("travel_mode", "car"): translated("Car")
        case ("travel_mode", "bus"): translated("Bus")
        case ("travel_mode", "ferry"): translated("Ferry")
        case ("travel_mode", "other"): translated("Other")
        // HMBI's `repeat`, of an event and a task.
        case ("repeat", "never"): translated("Does not repeat")
        case ("repeat", "daily"): translated("Every day")
        case ("repeat", "weekly"): translated("Every week")
        case ("repeat", "biweekly"): translated("Every two weeks")
        case ("repeat", "monthly"): translated("Every month")
        case ("repeat", "yearly"): translated("Every year")
        case ("repeat", "custom"): translated("Custom")
        default: nil
        }
    }
}

enum ViewFormat {
    /// A value as one line of text, by its field's type.
    static func text(_ v: JSONValue, _ f: ViewField) -> String {
        switch v {
        case .null: return ""
        case .bool(let b): return b ? translated("Yes") : translated("No")
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : n.formatted()
        case .array(let a): return a.map { text($0, f) }.joined(separator: ", ")
        case .object: return Geo(v).map { String(format: "%.4f, %.4f", $0.lat, $0.lon) } ?? ""
        case .string(let s):
            if f.type == .date || f.type == .datetime, let d = ItemDate(s) { return long(d) }
            if f.type == .enum { return ChoiceWords.of(s, key: f.key) ?? s }
            return s
        }
    }

    /// An app's own line with its dates as the rest of the app writes them: `2026-12-27` is a machine's.
    static func worded(_ s: String) -> String {
        s.replacing(/\b\d{4}-\d{2}-\d{2}\b/) { m in ItemDate(String(m.output)).map(long) ?? String(m.output) }
    }

    static func long(_ d: ItemDate) -> String {
        switch d.precision {
        case .year: return String(d.year)
        case .month: return date(d).map { EuropeanFormat.string($0, .month) } ?? String(d.year)
        case .day: return date(d).map { EuropeanFormat.string($0, .longDate) } ?? String(d.year)
        case .time: return d.instant.map { EuropeanFormat.string($0, .longDateTime) } ?? String(d.year)
        }
    }

    /// The timeline's margin: the month is the section, so the day alone.
    static func short(_ d: ItemDate) -> String {
        switch d.precision {
        case .year, .month: return ""
        case .day, .time: return (d.instant ?? date(d)).map { EuropeanFormat.string($0, .day) } ?? ""
        }
    }

    private static func date(_ d: ItemDate) -> Date? {
        DateComponents(calendar: EuropeanFormat.calendar(), year: d.year, month: max(d.month, 1), day: max(d.day, 1)).date
    }
}

/// Decoded images kept in memory for the session, shared by the tiles, the detail and the
/// viewers so one picture is fetched once. `UIImage(data:)` applies the EXIF orientation.
/// A picture asked for at a size (`pixels` across, the longer side) is scaled down by ImageIO and
/// kept under its own key: a stream tile needs a screen's width, not a 12-megapixel original.
@MainActor final class ImageStore {
    private struct Decoded: @unchecked Sendable { let image: UIImage }
    private let requests = PriorityResources<Decoded>()
    private let cache = NSCache<NSString, UIImage>()
    init() { cache.totalCostLimit = 160 << 20 }
    func clear() { cache.removeAllObjects() }

    static func held(_ client: AppClient, _ rel: String, pixels: CGFloat? = nil) -> UIImage? {
        WarmCache.lease(for: client)?.images.cache.object(forKey: key(client, rel, pixels))
    }

    static func load(_ client: AppClient, _ rel: String, pixels: CGFloat? = nil,
                     priority: PriorityResources<Never>.Priority = .visible) async -> UIImage? {
        guard let lease = WarmCache.lease(for: client) else { return nil }
        if let held = held(client, rel, pixels: pixels) { return held }
        let cacheKey = key(client, rel, pixels) as String
        let result = await lease.images.requests.value(for: cacheKey, priority: priority == .visible ? .visible : .background) {
            await fetch(lease, client, rel, pixels, cacheKey)
        }
        guard !Task.isCancelled, WarmCache.current === lease else { return nil }
        return result?.image
    }

    private static func fetch(_ lease: WarmCache, _ client: AppClient, _ rel: String,
                              _ pixels: CGFloat?, _ cacheKey: String) async -> Decoded? {
        guard WarmCache.current === lease, !Task.isCancelled else { return nil }
        if let image = held(client, rel, pixels: pixels) { return Decoded(image: image) }
        let disk = client.carried == nil ? lease.namespace + "|" + client.base.absoluteString + rel : nil
        let scope = client.base.absoluteString, clears = lease.clears
        let data: Data
        if let disk, let kept = await ImageDisk.read(disk, app: scope) {
            data = kept
        } else {
            guard WarmCache.current === lease, !Task.isCancelled,
                  let bytes = await Perf.interval("image fetch", { @Sendable in try? await client.data(rel) }),
                  WarmCache.current === lease, !Task.isCancelled else { return nil }
            data = bytes
            if let disk, lease.clears == clears { ImageDisk.write(disk, app: scope, bytes) }
        }
        guard WarmCache.current === lease, !Task.isCancelled,
              let image = await Perf.interval("image decode", { @Sendable in await decode(data, pixels: pixels) }),
              WarmCache.current === lease, !Task.isCancelled else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count
        lease.images.cache.setObject(image, forKey: cacheKey as NSString, cost: cost)
        return Decoded(image: image)
    }

    /// Off the main thread, and decoded there too: an image from `UIImage(data:)` decodes on
    /// the main thread when first drawn, once per tile, which is the stutter a pinch over a
    /// grid of fresh thumbnails showed (hmobile#60). Large originals stay lazy (the detail).
    nonisolated private static func decode(_ data: Data, pixels: CGFloat?) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            if let pixels {
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceShouldCacheImmediately: true,
                                             kCGImageSourceThumbnailMaxPixelSize: Int(pixels)]
                guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                return UIImage(cgImage: cg)
            }
            guard let i = UIImage(data: data) else { return nil }
            return data.count < 1 << 20 ? (i.preparingForDisplay() ?? i) : i
        }.value
    }

    private static func key(_ client: AppClient, _ rel: String, _ pixels: CGFloat?) -> NSString {
        (client.base.absoluteString + rel + (pixels.map { " @\(Int($0))" } ?? "")) as NSString
    }
}

/// An image field: a path relative to the app's base, fetched with the person's token (§13), so
/// AsyncImage (no header) cannot load it. Filled (a square tile) or fit (its own shape, full
/// width); `onLoad` tells the owner which image arrived, for Share. A picture already in memory
/// is there on the first frame: a tile made again (a pinch, a scroll back) drew its placeholder
/// for a frame first, and a grid of them flickered.
struct AuthImage: View {
    @Environment(\.galleryVisible) private var visible
    let client: AppClient
    let rel: String?
    var fill = false
    /// No backdrop of its own: the owner draws what shows until the picture arrives.
    var bare = false
    var onLoad: ((UIImage) -> Void)?
    @State private var image: UIImage?
    @State private var failed = false

    init(client: AppClient, rel: String?, fill: Bool = false, bare: Bool = false, onLoad: ((UIImage) -> Void)? = nil) {
        (self.client, self.rel, self.fill, self.bare, self.onLoad) = (client, rel, fill, bare, onLoad)
        _image = State(initialValue: rel.flatMap { ImageStore.held(client, $0) })
    }

    var body: some View {
        ZStack {
            if !bare { Theme.hover }
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                // A fit image has no shape until it arrives; this holds a place for it.
                if !fill { Color.clear.aspectRatio(4 / 3, contentMode: .fit) }
                if failed || rel == nil { Image(systemName: "photo").foregroundStyle(Theme.faint) }
            }
        }
        .task(id: "\(rel ?? "") \(visible != false)") { if visible != false { await load() } }
    }

    private func load() async {
        guard let rel else { return }
        if let i = image, ImageStore.held(client, rel) === i { onLoad?(i); return }
        failed = false
        for attempt in 0..<2 {
            if let i = await ImageStore.load(client, rel), !Task.isCancelled {
                image = i
                onLoad?(i)
                return
            }
            guard !Task.isCancelled else { return }
            if attempt == 0 { try? await Task.sleep(for: .milliseconds(350)) }
        }
        if !Task.isCancelled { failed = true }
    }
}
