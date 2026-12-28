import HMSDK
import SwiftUI

/// One search box over every app (docs/architecture.md, spec §4 `GET search`). HMC asks each app
/// live and orders the apps, never the rows, so the answer is shown grouped by app in HMC's order.
/// An app past HMC's deadline is flagged, never waited on.
@MainActor @Observable
final class SearchModel {
    var query = ""
    private(set) var answer: SearchAnswer?
    private(set) var error: String?
    private(set) var busy = false

    /// Called on every keystroke; a newer query cancels the older one before it is sent.
    func run(_ client: HMCClient, expired: @escaping () -> Void) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { answer = nil; error = nil; return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        busy = true
        defer { busy = false }
        do {
            let a = try await client.search(q)
            guard !Task.isCancelled else { return }
            answer = a
            error = nil
        } catch .unauthenticated {
            expired()
        } catch {
            guard !Task.isCancelled else { return }
            self.error = SignInView.message(error)
        }
    }
}

/// A row's item on the navigation stack: resolved only when tapped, as the person (spec §11).
struct SearchTarget: Hashable {
    let uri: String
    let label: String
}

/// What a search result is, once HMC has said where it opens on the web.
struct FoundItem {
    let uri: ItemURI
    let title: String
    let url: URL
}

extension EnvironmentValues {
    /// The apps on Home, for a page that opens an item of one of them.
    @Entry var homeApps: [AppEntry] = []
}

struct SearchResults: View {
    let model: SearchModel

    var body: some View {
        if let error = model.error {
            Section { Text(error).foregroundStyle(.red) }
        }
        if let a = model.answer {
            // An app that has what was typed in a name comes before one that has it in a text (hmobile#517).
            let answered = a.apps.filter { !$0.rows.isEmpty }
            let named = answered.filter { app in app.rows.contains { $0.from.label.localizedStandardContains(a.q) } }
            let found = named + answered.filter { app in !named.contains { $0.app == app.app } }
            if found.isEmpty && a.apps.allSatisfy(\.answered) {
                Text(translated("Nothing matches \u{201C}\(a.q)\u{201D}.")).foregroundStyle(.secondary)
            }
            ForEach(found, id: \.app) { app in
                Section {
                    ForEach(Array(app.rows.enumerated()), id: \.offset) { _, row in
                        NavigationLink(value: SearchTarget(uri: row.from.uri, label: row.from.label)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ViewFormat.worded(row.from.label))
                                if let s = row.snippet, !s.isEmpty {
                                    Text(ViewFormat.worded(s)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            .frame(minHeight: 44, alignment: .leading)
                        }
                    }
                } header: {
                    Text(app.partial ? "\(app.label) (incomplete)" : app.label)
                }
            }
            let missing = a.apps.filter { !$0.answered }
            if !missing.isEmpty {
                Section {
                    ForEach(missing, id: \.app) { app in
                        Label(app.status == "late" ? "\(app.label) answered too late" : "\(app.label): \(app.status)",
                              systemImage: "clock.badge.exclamationmark")
                            .foregroundStyle(.secondary)
                    }
                } header: { Text("Not searched") }
            }
        } else if model.busy {
            HStack { Spacer(); WorkProgress(); Spacer() }
        }
    }
}

/// One app's own search, drawn over its page while its search field has words (hmobile#479).
struct MountedSearchResults: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let path: String
    let query: String
    @State private var answer: AppSearchAnswer?
    @State private var error: String?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            if !term.isEmpty {
                if let error {
                    Text(error).foregroundStyle(Theme.danger)
                } else if let answer {
                    ForEach(answer.rows.filter { $0.from.app == model.app }, id: \.from.uri) { row in
                        Button { open(row.from) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ViewFormat.worded(row.from.label))
                                if let snippet = row.snippet, !snippet.isEmpty {
                                    Text(ViewFormat.worded(snippet)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Theme.raised)
                    }
                    if answer.partial {
                        Text("Results are incomplete").foregroundStyle(.secondary)
                    } else if !answer.rows.contains(where: { $0.from.app == model.app }) {
                        Text("No results").foregroundStyle(.secondary)
                    }
                } else {
                    WorkProgress(translated("Searching"))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("hm.app.search.results")
        .task(id: term) { await search(term) }
    }

    private func search(_ term: String) async {
        answer = nil
        error = nil
        guard !term.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(350))
            let result = try await model.client.search(term, at: path)
            guard !Task.isCancelled else { return }
            answer = result
        } catch {
            guard !Task.isCancelled else { return }
            if let problem = error as? HMError {
                if case .unauthenticated = problem { model.expired() }
                self.error = SignInView.message(problem)
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    private func open(_ item: ItemRef) {
        // A keyboard that comes back with the page covers the field: nothing is told to make room.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if let uri = ItemURI(item.uri), uri.app == model.app, model.all.entity(uri.kind)?.detail != nil {
            let route = ItemRoute(kind: uri.kind, id: uri.id, title: item.label)
            push(NativePage { ItemPager(model: model, route: route).appTheme(model.all.theme) })
        } else {
            push(NativePage { ResolvedItemView(target: SearchTarget(uri: item.uri, label: item.label)) })
        }
    }
}

/// Resolves the tapped item, then opens it in its app: the app's own page where it has one, else the web's.
struct ResolvedItemView: View {
    @Environment(Session.self) private var session
    @Environment(\.homeApps) private var apps
    @Environment(\.dismiss) private var dismiss
    let target: SearchTarget
    var receipt: Receipt? = nil
    @State private var item: Resolved?
    @State private var error: String?

    var body: some View {
        Group {
            if let item {
                if receipt != nil {
                    WebAppView(title: item.label, url: resolve(item.url, against: session.origin),
                               backLabel: translated("Receipts"), onBack: { dismiss() })
                } else if let uri = ItemURI(target.uri), let entry = apps.first(where: { $0.app == uri.app }) {
                    AppHost(entry: entry, showing: FoundItem(uri: uri, title: item.label, url: resolve(item.url, against: session.origin)))
                } else {
                    MountedWebPage(title: item.label, url: resolve(item.url, against: session.origin), reuseWebView: false)
                }
            } else if let error {
                if let receipt {
                    ReceiptDetails(receipt: receipt, itemProblem: error)
                } else {
                    ContentUnavailableView("Cannot open \(target.label)", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                        .paperPageTitle(target.label)
                }
            } else {
                WorkProgress().paperPageTitle(target.label)
            }
        }
        .task {
            guard item == nil else { return }
            do throws(HMError) {
                item = try await session.client.resolve(uri: target.uri)
            } catch .unauthenticated {
                session.expired()
            } catch .http(404, _) where receipt != nil {
                error = translated("This item is no longer available in the destination app.")
            } catch {
                self.error = SignInView.message(error)
            }
        }
    }
}
