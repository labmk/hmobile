import HMSDK
import SwiftUI

struct WidgetTap {
    let id = UUID()
    let link: WidgetLink
}

/// `resolved` is nil when HMC could not be reached: only a carried copy can then draw the item.
struct WidgetItem {
    let target: ItemURI
    let resolved: Resolved?
}

struct WidgetAppRoute: Hashable {
    let id: UUID
    let entry: AppEntry
    let link: WidgetLink

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The app a widget names, on screen at once like a manual open, with the item pushed over it
/// when HMC has confirmed it. The check runs beside the app's own load, never before it.
struct WidgetAppView: View {
    @Environment(Session.self) private var session
    let route: WidgetAppRoute
    /// Still the screen on top: not left, not refused by the live launcher, nothing opened in it.
    let onTop: () -> Bool
    let report: (String) -> Void
    @State private var item: WidgetItem?
    @State private var started = false

    var body: some View {
        AppHost(entry: route.entry, widgetItem: item, widgetItemMissing: { report(Self.unreachable) })
            .task {
                // Leaving the app cancels this; coming back must not push the item then.
                guard !started else { return }
                started = true
                await find()
            }
    }

    private static var unavailable: String { translated("The widget item is unavailable. Opened its app.") }
    private static var unreachable: String { translated("HMC could not be reached for this item. Opened its app.") }

    private func find() async {
        let link = route.link, client = session.client
        guard link.itemProof != nil, let account = WidgetAccount.current, account.id == link.scope else { return }
        func valid() -> Bool { !Task.isCancelled && onTop() && session.client === client && WidgetAccount.current == account }
        var target = account.rememberedItem(for: link)
        do throws(HMError) {
            if target == nil, !link.album {
                target = account.listedItem(for: link, in: try await client.widgets(surface: link.surface))
            }
            guard let target else {
                if valid() { report(Self.unavailable) }
                return
            }
            let found = try await client.widgetItem(target, in: route.entry)
            if valid() { item = WidgetItem(target: target, resolved: found) }
        } catch {
            guard valid() else { return }
            switch error {
            case .unauthenticated: session.expired()
            case .transport:
                if let target { item = WidgetItem(target: target, resolved: nil) } else { report(Self.unreachable) }
            default: report(Self.unavailable)
            }
        }
    }
}

struct WidgetWebItem: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let item: Resolved
    let appName: String

    var body: some View {
        WebAppView(title: item.label, url: resolve(item.url, against: session.origin),
                   backLabel: appName, onBack: { dismiss() }, reuseWebView: false)
    }
}
