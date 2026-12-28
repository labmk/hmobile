import HMSDK
import SwiftUI
import WebKit

/// The bottom bar: the HMC mark frozen at the left goes home, the apps
/// slide past it in HMC's home order. A swipe only scrolls the bar and a tap opens the app, so no
/// app loses a sideways gesture of its own (hmedia's drag-select, hmtree's canvas, maps).
struct AppBar: View {
    let apps: [AppEntry]
    let current: String?
    let icon: (AppEntry) -> URL?
    let home: () -> Void
    let open: (AppEntry) -> Void
    @State private var scrolled: String?
    /// App settings' switch for the bar; off by default.
    static let setting = "showAppBar"

    var body: some View {
        HStack(spacing: 0) {
            Button(action: home) {
                HMCMark(size: 34)
                    .frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: 12).fill(current == nil ? Theme.accentQuiet : .clear))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Home")
            .padding(.leading, 12).padding(.trailing, 8)
            Rectangle().fill(Theme.border).frame(width: 1, height: 36)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 4) {
                    ForEach(apps, id: \.app) { entry in
                        Button { open(entry) } label: { item(entry) }
                            .buttonStyle(.plain)
                            .id(entry.app)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $scrolled, anchor: .center)
        }
        .frame(height: 68)
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        .sensoryFeedback(.selection, trigger: current)
        // The open app stays in view: opened from the launcher it may be past the bar's edge.
        .onChange(of: current, initial: true) { _, app in
            guard let app else { return }
            withAnimation(.snappy) { scrolled = app }
        }
    }

    private func item(_ entry: AppEntry) -> some View {
        let name = entry.name ?? entry.app
        let on = entry.app == current
        return VStack(spacing: 3) {
            TileIconView(url: icon(entry), name: name)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            Text(name).font(.caption2.weight(on ? .bold : .medium)).lineLimit(1)
                .foregroundStyle(on ? Theme.accentText : Theme.muted)
        }
        .frame(width: 64, height: 56)
        .background(RoundedRectangle(cornerRadius: 12).fill(on ? Theme.accentQuiet : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// An action handed down the environment that its readers keep across the setter's redraws.
/// SwiftUI compares an environment value with the last one, and a fresh closure never equals
/// it: each Home redraw (an upload's progress, a carried sync) redrew every reader, AppHost and
/// the whole Places gallery and map under it ("scrolling is not smooth at
/// all"). The action runs against @State, which outlives a redraw, so the first one stays right.
/// The same rule means a screen below cannot replace the action of one above: hand it a closure
/// (`WebAppView.onBack`), as Attention's web pages do.
struct SteadyAction<Input>: Equatable, @unchecked Sendable {
    let run: @MainActor (Input) -> Void
    init(_ run: @escaping @MainActor (Input) -> Void) { self.run = run }
    @MainActor func callAsFunction(_ input: Input) { run(input) }
    static func == (_: Self, _: Self) -> Bool { true }
}

extension SteadyAction where Input == Void {
    @MainActor func callAsFunction() { run(()) }
}

extension EnvironmentValues {
    /// Back to the launcher: the HMC mark top left on every web page calls it.
    @Entry var goHome = SteadyAction<Void> { _ in }
}

/// The last few apps' web views, kept alive so switching in the bar shows the page as it was
/// instead of loading it again. Each one holds a whole page, so only `size` stay.
@MainActor
enum WebPool {
    static let size = 3
    private static var views: [(url: URL, view: WKWebView)] = []

    static func take(_ url: URL) -> WKWebView? {
        guard let i = views.firstIndex(where: { $0.url == url }) else { return nil }
        let hit = views.remove(at: i)
        views.append(hit)
        // A page's own Back can end on HMC's web launcher. Kept there, System would open as Home
        // under the title System until the app restarts, so it starts again at its own address.
        // The same for the sign-in form: the view was kept while the app is signed in (hmobile#514).
        if isLauncher(hit.view.url) && !isLauncher(url) || SignInForm.isForm(hit.view.url) { hit.view.load(URLRequest(url: url)) }
        return hit.view
    }

    static func isLauncher(_ url: URL?) -> Bool {
        guard let url else { return false }
        return ["", "/", "/_hmc", "/_hmc/"].contains(url.path(percentEncoded: false))
    }

    static func keep(_ view: WKWebView, for url: URL) {
        views.removeAll { $0.url == url }
        views.append((url, view))
        if views.count > size { views.removeFirst(views.count - size) }
    }

    /// Sign out: no page of the last person stays in memory.
    static func clear() { views.removeAll() }
}
