import HMSDK
import SwiftUI

/// HMNews, HMCards, HMFin, HMArchive and HMTree under the same bars as HMFoto, HMBI and HMTrip (hmkit design/maui.md).
/// A section with a native page draws it; one that is the web's own page stays that page (`WebSection`).
struct AppHome: View {
    let model: AppViewsModel
    let account: () -> AnyView
    let tools: () -> AnyView

    var body: some View {
        switch model.product ?? model.app {
        case "hmnews": NewsHome(model: model, account: account, tools: tools)
        case "hmcards": CardHome(model: model, scan: model.scanEntity!, cards: CardScan.children(model.entities)!.cards,
                                 filter: CardScan.children(model.entities)!.filter, account: account, tools: tools)
        case "hmfin": FinanceHome(model: model, account: account, tools: tools)
        case "hmarchivist": ArchiveHome(model: model, account: account, tools: tools)
        default: TreeHome(model: model, entity: model.treeEntity!, account: account, tools: tools)
        }
    }
}

/// News, and what the person follows: threads, rules and feeds on the web's own page.
private struct NewsHome: View {
    let model: AppViewsModel
    let account: () -> AnyView
    let tools: () -> AnyView
    @State private var section = "topic"

    var body: some View {
        let host = FloatingHost(title: "HMNews", sections: [
            .init(id: "topic", title: translated("News"), symbol: "newspaper"),
            .init(id: "follow", title: translated("Follow"), symbol: "tag"),
        ], section: $section, account: account, tools: tools)
        if let topic = model.entities.first(where: { $0.kind == "topic" }) {
            NewsFeed(model: model, entity: topic, filter: topic.choices.first { $0.key == "thread" }, host: host)
        }
    }
}

/// Folders and Review, and what came in last. An HMArchive from before its routes for apps shows its own two pages
/// instead, and is searched in Newest.
private struct ArchiveHome: View {
    let model: AppViewsModel
    let account: () -> AnyView
    let tools: () -> AnyView
    @State private var section = "folders"
    @State private var searching = false

    var body: some View {
        let desk = model.archive, native = !desk.webOnly
        var host = FloatingHost(title: "HMArchive", sections: [
            .init(id: "folders", title: translated("Folders"), symbol: "folder"),
            .init(id: "newest", title: translated("Newest"), symbol: "clock"),
            .init(id: "review", title: translated("Review") + (native && desk.asks > 0 ? " \(desk.asks)" : ""), symbol: "tray"),
        ], section: $section, account: account, tools: tools, searching: $searching)
        let _ = host.corner = AnyView(ToolsCorner(host: host))
        Group {
            if section == "newest", let item = model.entities.first(where: { $0.kind == "item" }) {
                EntityView(model: model, entity: item, floating: host, section: translated("Newest"))
            } else if native, section == "review" {
                ArchiveReviewView(model: model, host: host)
            } else if native {
                ArchiveFolderView(model: model, host: host, path: "")
            } else {
                WebSection(host: host, url: section == "review" ? model.client.base.appendingPathComponent("review") : model.client.base,
                           title: section == "review" ? translated("Review") : translated("Folders"),
                           search: { searching = true; section = "newest" })
            }
        }
        .id(section)
        .onChange(of: section) { _, s in if s == "newest" { desk.place = nil } }
    }
}

/// What the tree leaves off, kept on this device.
enum TreeShow {
    static let living = "tree.living", photos = "tree.photos", dates = "tree.dates"

    /// No death recorded, and not older than anybody gets: as HMTree's own page counts them.
    static func isLiving(_ it: Item, start: String?, end: String?, year: Int = Calendar.current.component(.year, from: Date())) -> Bool {
        if let end, let v = it[end], v != .null { return false }
        guard let start, let born = it[start]?.string.flatMap(ItemDate.init)?.year else { return true }
        return year - born <= 110
    }
}

private struct TreeHome: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let account: () -> AnyView
    let tools: () -> AnyView
    @State private var section = "tree"
    @AppStorage(TreeShow.living) private var living = false
    @AppStorage(TreeShow.photos) private var photos = true
    @AppStorage(TreeShow.dates) private var dates = true

    private static let all: [(String, ViewLayout)] = [("tree", .custom(FamilyTree.module)), ("map", .map), ("timeline", .timeline)]

    var body: some View {
        let titles = ["tree": translated("Tree"), "map": translated("Map"), "timeline": translated("Timeline")]
        let symbols = ["tree": "tree", "map": "map", "timeline": "calendar"]
        let layouts = Self.all.filter { model.treeLayouts.contains($0.1) }
        var host = FloatingHost(title: "HMTree", sections: layouts.map { .init(id: $0.0, title: titles[$0.0]!, symbol: symbols[$0.0]!) },
                                section: $section, account: account, tools: tools)
        let _ = host.corner = AnyView(ToolsCorner(host: host))
        let _ = host.filtered = living || !photos || !dates
        let _ = host.options = AnyView(Group {
            Picker("Show", selection: $living) { Text("Everyone").tag(false); Text("Living only").tag(true) }.pickerStyle(.inline).labelsHidden()
            Section { Toggle("Photos on cards", isOn: $photos); Toggle("Dates on cards", isOn: $dates) }
        })
        // One view for all three: the search, the tree picked and the people read stay across them.
        EntityView(model: model, entity: entity, preferredLayout: Self.all.first { $0.0 == section }?.1, floating: host)
    }
}
