import HMSDK
import SwiftUI
import UIKit

/// `custom:hmtree.canvas` (hmobile#7, M3; docs/architecture.md): the whole family, as hmtree's
/// web canvas draws it. The selected graph fixes membership and union ordering; native entity
/// details supply the cards. The web's pinned ELK layout runs off the UI thread and is cached
/// per selected tree, so centring on someone else only scrolls. `FamilyLayout` holds the geometry:
/// tinted cards by sex, marriage bonds, join dots and rounded orthogonal connectors, in a
/// `UIScrollView` for pan and pinch (as ZoomableImage: SwiftUI gestures do not zoom and pan
/// together on iOS 17). A tap opens that person's whole detail in a sheet over the canvas, its
/// edit form drawn in place with Save (the form alone was not the card);
/// a long press offers centring and the detail as a page.
/// Taps and presses are the scroll view's own recognizers, hit-tested against the layout: a
/// SwiftUI button on a card took the touch, and a pinch starting on cards neither zoomed nor
/// panned (simulator, 2026-10-24), which on a big tree is most pinches.
struct FamilyCanvas: View {
    @Environment(Session.self) private var session
    let model: AppViewsModel
    let entity: ViewEntity
    let focus: String
    /// Where to go when the focus is gone (404: deleted, or no longer the reader's): the list's first.
    let fallback: String?
    let treeID: String?
    let recenter: (String) -> Void
    let open: (ItemRoute) -> Void
    @State private var tree: FamilyTree?
    @State private var layout: FamilyLayout?
    /// The selected graph and all its native card details have loaded.
    @State private var whole = false
    @State private var graph: Data?
    @State private var layoutTask: Task<Void, Never>?
    @State private var reload = 0
    @State private var error: String?
    /// Something was added, changed or deleted here: the copy on this phone has the graph of its
    /// last sync, which does not know it yet.
    @State private var changedHere = false
    /// What is drawn, or could not be, came from a graph without the change: the next sync has it.
    @State private var behind = false
    @State private var editing: Picked?
    @State private var menu: Picked?
    @AppStorage(TreeShow.living) private var living = false

    private struct Picked: Identifiable {
        let id: String
        let item: Item
        let route: ItemRoute
    }

    var body: some View {
        Group {
            if let tree, let layout, layout.card(focus) != nil {
                PanZoom(size: layout.size, centre: layout.card(focus).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) },
                        key: "\(focus) \(whole)",
                        tap: { p in picked(at: p, tree, layout).map(tapped) },
                        press: { p in menu = picked(at: p, tree, layout) }) {
                    drawing(tree, layout)
                }
                .overlay(alignment: .bottom) {
                    if !whole {
                        Label("Loading the whole tree", systemImage: "arrow.triangle.branch")
                            .font(.footnote).padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.thinMaterial, in: Capsule()).padding()
                    }
                }
            } else if let error {
                ContentUnavailableView {
                    Label(behind ? "Not drawn yet" : "Cannot load", systemImage: behind ? "arrow.triangle.branch" : "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { invalidate() }.buttonStyle(AccentButtonStyle())
                }
            } else {
                WorkProgress().accessibilityIdentifier("hm.tree.canvas.loading")
            }
        }
        // Loading and error content have intrinsic sizes. Keep the same canvas viewport so
        // ancestors' navigation insets never collapse towards the middle while graph reads run.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("hm.tree.canvas.viewport")
        .task(id: "\(focus) \(reload)") { await load() }
        // An edit can change a card's width (a photograph) or a sibling's order (a birth date).
        .onChange(of: model.changed) { changedHere = true; invalidate() }
        .onChange(of: model.removed) { changedHere = true; invalidate() }
        .onChange(of: model.carriedRevision) { if behind || error != nil { invalidate() } }
        .onChange(of: living) { relayout() }
        .onDisappear { layoutTask?.cancel() }
        .confirmationDialog(menu.map { title($0.item) } ?? "",
                            isPresented: Binding(get: { menu != nil }, set: { if !$0 { menu = nil } }),
                            titleVisibility: .visible, presenting: menu) { m in
            if m.id != focus { Button("Centre here") { recenter(m.id) } }
            Button("Open details") { open(m.route) }
        }
        .sheet(item: $editing) { e in
            PersonSheet(model: model, entity: entity, id: e.id, title: title(e.item)) { editing = nil }
        }
    }

    /// The card under a point of the drawing.
    private func picked(at p: CGPoint, _ tree: FamilyTree, _ layout: FamilyLayout) -> Picked? {
        guard let c = layout.cards.first(where: { $0.frame.contains(p) }), let person = tree.people[c.id] else { return nil }
        return picked(c.id, current(person), layout)
    }

    private func picked(_ id: String, _ it: Item, _ layout: FamilyLayout) -> Picked {
        // The detail pages through the drawn family, top row first, left to right.
        let order = layout.cards.sorted { ($0.generation, $0.frame.minX) < ($1.generation, $1.frame.minX) }.map(\.id)
        return Picked(id: id, item: it, route: ItemRoute(kind: entity.kind, id: id, title: title(it), ids: order))
    }

    private func tapped(_ p: Picked) { editing = p }

    private func drawing(_ tree: FamilyTree, _ layout: FamilyLayout) -> some View {
        ZStack(alignment: .topLeading) {
            // Shapes, not a `Canvas`: inside the scroll view a Canvas rasterised only the part
            // on screen at first draw, and zooming out showed the rest of the lines missing.
            Path { p in for s in layout.links { Self.step(s, into: &p) } }
                .stroke(Self.edge, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            Path { p in for s in layout.bonds { p.move(to: s.from); p.addLine(to: s.to) } }
                .stroke(Self.bond, lineWidth: 2.2)
            Path { p in
                for d in layout.dots { p.addEllipse(in: CGRect(x: d.x - 6, y: d.y - 6, width: 12, height: 12)) }
            }
            .fill(Self.bond)
            ForEach(layout.cards) { c in
                if let p = tree.people[c.id] {
                    let it = current(p)
                    PersonCard(model: model, entity: entity, item: it, photo: photo(it), focus: c.id == focus)
                        .frame(width: c.frame.width, height: c.frame.height)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { tapped(picked(c.id, it, layout)) }
                        .accessibilityAction(named: "More") { menu = picked(c.id, it, layout) }
                        .offset(x: c.frame.minX, y: c.frame.minY)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .background(Theme.bg)
        .allowsHitTesting(false)
    }

    /// The item as last edited here (an edit in the detail shows on the card at once).
    private func current(_ p: FamilyPerson) -> Item {
        model.changed[AppViewsModel.key(entity.kind, p.id)] ?? p.item
    }

    private func photo(_ it: Item) -> String? { entity.field(.thumb).flatMap { it[$0.key]?.string } }
    private func title(_ it: Item) -> String { entity.field(.title).flatMap { it[$0.key]?.string } ?? it.id }

    private func load() async {
        error = nil
        if whole, tree?.people[focus] != nil {
            if layout == nil { relayout() }
            return
        }
        let cacheKey = "\(entity.kind).\(treeID ?? "all")"
        if let t = model.families[cacheKey], let g = model.familyGraphs[cacheKey], t.people[focus] != nil {
            (tree, whole) = (t, true)
            graph = g
            relayout()
            return
        }
        let client = model.client, entity = entity, app = model.app
        let fetch: @Sendable (String) async throws(HMError) -> Item = { id throws(HMError) in try await client.item(entity, id) }
        do throws(HMError) {
            var path = URLComponents()
            path.path = "api/graph"
            if let treeID { path.queryItems = [URLQueryItem(name: "tree", value: treeID)] }
            let rel = path.string ?? "api/graph"
            func holds(_ data: Data) throws(HMError) -> Bool {
                try WebFamilyLayout.graph(data).people.contains { String($0.id) == focus }
            }
            var (data, live) = try await read(rel, live: changedHere)
            // The focus is on the list and not in the copy's graph: added since the last sync.
            if !live, try !holds(data) { (data, live) = try await read(rel, live: true) }
            guard !Task.isCancelled else { return }
            behind = changedHere && !live
            let named = Set(try WebFamilyLayout.graph(data).people.map { String($0.id) })
            let removed = named.filter { model.removed.contains(AppViewsModel.key(entity.kind, $0)) }
            let all = try await WebFamilyLayout.people(data, focus: focus, app: app, kind: entity.kind, removed: removed, fetch: fetch)
            if Task.isCancelled { return }
            let gone = named.subtracting(all.people.keys)
            let kept = gone.isEmpty ? data : WebFamilyLayout.leaving(out: gone, of: data) ?? data
            guard all.people[focus] != nil else {
                let next = fallback.flatMap { all.people[$0] == nil ? nil : $0 }
                    ?? all.people.keys.min { (Int($0) ?? 0) < (Int($1) ?? 0) }
                if let next {
                    model.families[cacheKey] = all
                    model.familyGraphs[cacheKey] = kept
                    recenter(next)
                } else {
                    // Never a spinner without an end: nobody in this graph can be drawn.
                    behind = true
                    self.error = translated("The tree is drawn once the change has reached HMC.")
                }
                return
            }
            (tree, whole) = (all, true)
            graph = kept
            model.families[cacheKey] = all
            model.familyGraphs[cacheKey] = kept
            relayout()
        } catch {
            if case .unauthenticated = error { session.expired(); return }
            if case .http(404, _) = error, let fallback, fallback != focus { recenter(fallback); return }
            self.error = SignInView.message(error)
        }
    }

    /// The graph from HMC where `live` asks for it and the network may be used, else from the copy.
    private func read(_ rel: String, live: Bool) async throws(HMError) -> (Data, live: Bool) {
        let client = model.client
        guard let carried = client.carried else { return (try await client.get(rel), true) }
        if live, await carried.permitsNetwork() {
            var direct = client
            direct.carried = nil
            do throws(HMError) { return (try await direct.get(rel), true) }
            catch .transport { } // No answer: the copy's graph is what there is.
        }
        return (try await client.get(rel), false)
    }

    private func relayout() {
        guard var graph, let tree else { return }
        layoutTask?.cancel()
        if living {
            // Left out of the graph, not only undrawn: the layout has to close the gaps.
            let start = entity.field(.date)?.key, end = entity.spanEnd?.key
            let gone = Set(tree.people.values.filter { !TreeShow.isLiving($0.item, start: start, end: end) }.map(\.id))
            if gone.contains(focus) {
                if let next = tree.people.keys.filter({ !gone.contains($0) }).min(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) {
                    // Read again round the next person, who then draws it.
                    layout = nil; recenter(next); return
                }
            } else if let less = WebFamilyLayout.leaving(out: gone, of: graph) { graph = less }
        }
        let drawn = graph
        layoutTask = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<FamilyLayout, HMError> in
                do throws(HMError) { return .success(try WebFamilyLayout.layout(drawn)) }
                catch { return .failure(error) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value): layout = value
            case .failure(let failure): layout = nil; error = SignInView.message(failure)
            }
        }
    }

    private func invalidate() {
        let key = "\(entity.kind).\(treeID ?? "all")"
        model.families[key] = nil
        model.familyGraphs[key] = nil
        layoutTask?.cancel()
        whole = false
        layout = nil
        error = nil
        reload += 1
    }

    /// The web canvas' connector (hmtree edges.tsx): down, across, down, with corners rounded to
    /// at most 16 pt; straight down when the child is within 14 pt. It runs across on its
    /// family's lane (`bend`, hmobile#107), else at half height.
    static func step(_ s: FamilyLayout.Segment, into p: inout Path) {
        let (a, b) = (s.from, s.to)
        let dx = abs(b.x - a.x)
        p.move(to: a)
        guard dx >= 14 else { p.addLine(to: CGPoint(x: a.x, y: b.y)); return }
        let mid = s.bend ?? (a.y + b.y) / 2
        let r = max(2, min(16, dx / 2, mid - a.y, b.y - mid))
        p.addArc(tangent1End: CGPoint(x: a.x, y: mid), tangent2End: CGPoint(x: b.x, y: mid), radius: r)
        p.addArc(tangent1End: CGPoint(x: b.x, y: mid), tangent2End: b, radius: r)
        p.addLine(to: b)
    }

    // hmtree's drawing tokens (web/src/styles.css): `--edge` and `--edge-bond`, light and dark.
    static let edge = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: 0x6d7a82) : UIColor(rgb: 0x9fb0b8) })
    static let bond = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: 0x8c9aa3) : UIColor(rgb: 0x78909c) })
}

private extension UIColor {
    convenience init(rgb v: UInt32) {
        self.init(red: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}

/// A tapped person's detail over the canvas, edited in place; a save shows on the card behind at
/// once (`AppViewsModel.changed`). Its own stack, so a parent or child opens inside the sheet,
/// edited in place as well.
private struct PersonSheet: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: AppViewsModel
    let entity: ViewEntity
    let id: String
    let title: String
    let close: () -> Void
    @State private var height = PresentationDetent.medium
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            PersonPage(model: model, entity: entity, id: id, title: title, sheetRoot: true)
                .toolbar {
                    PaperHeaderItem(placement: .topBarLeading) { Button("Close") { close() } }
                }
                .navigationDestination(for: ItemRoute.self) { r in
                    if r.kind == entity.kind {
                        PersonPage(model: model, entity: entity, id: r.id, title: r.title)
                    } else {
                        ItemPager(model: model, route: r)
                    }
                }
                // A person's relatives open as people here, in place; a family, a place or a tree as its own page.
                .navigationDestination(for: NativePage.self) { $0.content() }
                .navigationDestination(for: SearchTarget.self) { ResolvedItemView(target: $0) }
        }
        .environment(\.pushNativePage, SteadyAction { path.append($0) })
        .environment(\.refsByRoute, true)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large], selection: $height)
        // Over a half-high sheet the system builds an open form anew on its first touch: the
        // keyboard, a menu or the page just pushed is lost.
        .environment(\.growSheet, GrowSheet { height = .large })
    }
}

/// Makes the half-high sheet this page is in full height; does nothing elsewhere.
struct GrowSheet {
    var action: @MainActor () -> Void = {}
    @MainActor func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var growSheet = GrowSheet()
    /// This stack opens an item of the app itself (`ItemRoute`): a relative stays a person of the sheet.
    @Entry var refsByRoute = false
    /// Goes up when a page changed an item its rows name.
    @Entry var refsRead = 0
}

private struct PersonPage: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let id: String
    @State var title: String
    var sheetRoot = false

    var body: some View {
        let detail = ItemDetailView(model: model, entity: entity, id: id, title: title, inline: true) { title = $0 }
        if sheetRoot { detail.paperHeaderTitle(title) }
        else { detail.paperPageTitle(title) }
    }
}

/// hmtree's person card (web PersonNode.tsx): given name, surname on its own line, life span; the
/// photograph on the right only when there is one; tinted by sex (`.pcard.m/.f/.u`), with the
/// thick left border. The focus is outlined in the accent.
struct PersonCard: View {
    @Environment(\.appAccent) private var accent
    let model: AppViewsModel
    let entity: ViewEntity
    let item: Item
    let photo: String?
    let focus: Bool
    @AppStorage(TreeShow.photos) private var photos = true
    @AppStorage(TreeShow.dates) private var dates = true

    var body: some View {
        let (tint, tone) = Self.colours(item["sex"]?.string)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, s in
                    Text(s)
                        .font(.system(size: i == 0 ? 13 : 12, weight: i == 0 ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                if dates, let life = subtitle {
                    Text(life).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .padding(.leading, 10).padding(.trailing, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            if photos, let photo {
                AuthImage(client: model.client, rel: photo, fill: true)
                    .frame(width: FamilyLayout.cardH, height: FamilyLayout.cardH)
                    .clipped()
            }
        }
        .foregroundStyle(.primary)
        .background(tint)
        .overlay(alignment: .leading) { tone.frame(width: 5) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(tone, lineWidth: 1))
        .overlay {
            if focus { RoundedRectangle(cornerRadius: 8).strokeBorder(accent, lineWidth: 3).padding(-3) }
        }
        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Given name and surname on their own lines (the detail carries both); else the title.
    private var lines: [String] {
        let given = item["given"]?.string ?? "", surname = item["surname"]?.string ?? ""
        if !given.isEmpty || !surname.isEmpty { return [given.isEmpty ? "—" : given] + (surname.isEmpty ? [] : [surname]) }
        return [entity.field(.title).flatMap { item[$0.key]?.string } ?? item.id]
    }

    private var subtitle: String? {
        guard let f = entity.field(.subtitle), let v = item[f.key], v != .null else { return nil }
        let s = ViewFormat.text(v, f)
        return s.isEmpty ? nil : s
    }

    // hmtree tokens: male `--tint-a`/`--tone-a` (blue), female `--tint-d`/`--tone-d` (green),
    // unknown the neutral surface and border.
    static func colours(_ sex: String?) -> (Color, Color) {
        switch sex {
        case "M": (pair(0xe6effa, 0x16263a), pair(0x1a5fb4, 0x7fb0f0))
        case "F": (pair(0xe6f4ee, 0x122a20), pair(0x337a5b, 0x7fceaa))
        default: (Theme.raised, Theme.borderStrong)
        }
    }

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }
}

/// A SwiftUI drawing of a fixed size in a `UIScrollView`: pan, pinch (from fitting the whole
/// drawing up to 2.5x), double tap to fit or back to 1x. Opens at 1x centred on `centre`, and
/// again whenever `key` changes (a new focus). A single tap and a long press report their point
/// in the drawing's coordinates.
struct PanZoom<Content: View>: UIViewRepresentable {
    let size: CGSize
    let centre: CGPoint?
    let key: String
    var tap: (CGPoint) -> Void = { _ in }
    var press: (CGPoint) -> Void = { _ in }
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PanZoomView {
        let v = PanZoomView()
        v.delegate = context.coordinator
        v.maximumZoomScale = 2.5
        v.showsHorizontalScrollIndicator = false
        v.showsVerticalScrollIndicator = false
        v.contentInsetAdjustmentBehavior = .never
        v.backgroundColor = .clear
        v.host.safeAreaRegions = []
        v.host.view.backgroundColor = .clear
        v.addSubview(v.host.view)
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap))
        double.numberOfTapsRequired = 2
        v.addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        v.addGestureRecognizer(single)
        v.addGestureRecognizer(UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.longPress)))
        return v
    }

    func updateUIView(_ v: PanZoomView, context: Context) {
        (context.coordinator.tap, context.coordinator.press) = (tap, press)
        v.host.rootView = AnyView(content())
        if v.drawing != size {
            v.drawing = size
            v.setZoomScale(1, animated: false)
            v.host.view.frame = CGRect(origin: .zero, size: size)
            v.contentSize = size
        }
        if context.coordinator.key != key {
            context.coordinator.key = key
            v.pending = centre
            v.setNeedsLayout()
        }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        var key: String?
        var tap: (CGPoint) -> Void = { _ in }
        var press: (CGPoint) -> Void = { _ in }

        func viewForZooming(in v: UIScrollView) -> UIView? { (v as? PanZoomView)?.host.view }
        func scrollViewDidZoom(_ v: UIScrollView) { (v as? PanZoomView)?.inset() }

        @objc func singleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? PanZoomView else { return }
            tap(g.location(in: v.host.view))
        }

        @objc func longPress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let v = g.view as? PanZoomView else { return }
            press(g.location(in: v.host.view))
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? PanZoomView else { return }
            if abs(v.zoomScale - v.minimumZoomScale) < 0.01 {
                let p = g.location(in: v.host.view)
                let size = v.bounds.size
                v.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                       animated: true)
            } else {
                v.setZoomScale(v.minimumZoomScale, animated: true)
            }
        }
    }
}

final class PanZoomView: UIScrollView {
    let host = UIHostingController(rootView: AnyView(EmptyView()))
    var drawing: CGSize = .zero
    /// A point of the drawing to centre on once the view has its size.
    var pending: CGPoint?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, drawing.width > 0 else { return }
        let fit = min(1, bounds.width / drawing.width, bounds.height / drawing.height)
        if minimumZoomScale != fit {
            minimumZoomScale = fit
            if zoomScale < fit { zoomScale = fit }
        }
        inset()
        if let p = pending {
            pending = nil
            setZoomScale(1, animated: false)
            inset()
            func axis(_ c: CGFloat, _ view: CGFloat, _ content: CGFloat, _ inset: CGFloat) -> CGFloat {
                content <= view ? -inset : min(max(c - view / 2, 0), content - view)
            }
            contentOffset = CGPoint(x: axis(p.x, bounds.width, contentSize.width, contentInset.left),
                                    y: axis(p.y, bounds.height, contentSize.height, contentInset.top))
        }
    }

    /// A drawing smaller than the screen sits in its middle.
    func inset() {
        let w = contentSize.width, h = contentSize.height
        let dx = max(0, (bounds.width - w) / 2), dy = max(0, (bounds.height - h) / 2)
        let e = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        if contentInset != e { contentInset = e }
    }
}
