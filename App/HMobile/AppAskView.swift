import HMSDK
import SwiftUI

/// An app's Ask (views `ask`, 1.16, hmobile#75): a question about the app's own data in the
/// household language, the answer as plain text, and the items it is drawn from as rows that
/// open like a `ref`. Pushed in AppHost's stack, so the rows use the screen's own destinations.
struct AppAskView: View {
    struct Route: Hashable { let app: String }
    @Environment(Session.self) private var session
    @Environment(\.appAccent) private var accent
    let model: AppViewsModel
    let ask: ViewsDocument.Ask
    @State private var question = ""
    @State private var asked: String?
    @State private var answer: ViewsDocument.Answer?
    @State private var asking = false
    @State private var error: String?
    @FocusState private var typing: Bool

    var body: some View {
        List {
            Section {
                TextField("Ask a question", text: $question, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($typing)
                    .submitLabel(.send)
                    .onSubmit { send() }
                Button(action: send) {
                    HStack {
                        Label("Ask", systemImage: "sparkles")
                        if asking { Spacer(); WorkProgress() }
                    }
                }
                .disabled(asking || trimmed.isEmpty)
            }
            if let error {
                Section { Text(error).foregroundStyle(Theme.danger) }
            }
            if let answer, let asked {
                Section(asked) {
                    Text(answer.answer).textSelection(.enabled)
                }
                if !answer.refs.isEmpty {
                    Section("From") {
                        ForEach(answer.refs, id: \.self) { AskRefRow(model: model, uri: $0) }
                    }
                }
            }
        }
        .paperPageTitle(translated("Ask"))
        .tint(accent)
        .onAppear { if answer == nil { typing = true } }
    }

    private var trimmed: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        let q = trimmed
        guard !q.isEmpty, !asking else { return }
        typing = false
        asking = true
        error = nil
        Task {
            defer { asking = false }
            do throws(HMError) {
                answer = try await model.client.ask(ask, q, lang: model.lang)
                asked = q
                // Return in a multi-line field may leave its newline behind.
                if question.trimmingCharacters(in: .whitespacesAndNewlines) == q { question = q }
            } catch .unauthenticated {
                session.expired()
            } catch .http(503, _) {
                error = translated("The app's model is not running. Try again later.")
            } catch {
                self.error = SignInView.message(error)
            }
        }
    }
}

/// One item an answer is drawn from: a kind this app's views declare is fetched and drawn as
/// its list row and opens its detail; anything else goes through HMC's resolve, as search does.
private struct AskRefRow: View {
    let model: AppViewsModel
    let uri: String
    @State private var item: Item?

    var body: some View {
        if let (entity, id) = local {
            NavigationLink(value: ItemRoute(kind: entity.kind, id: id, title: title(entity) ?? id)) {
                if let item { ItemRow(model: model, entity: entity, item: item) } else { Text(id) }
            }
            .task {
                guard item == nil, let it = try? await model.client.item(entity, id) else { return }
                await model.prefetch(entity, [it])
                item = it
            }
        } else {
            NavigationLink(value: SearchTarget(uri: uri, label: uri)) { Text(uri) }
        }
    }

    private func title(_ e: ViewEntity) -> String? {
        guard let item, let t = e.field(.title) else { return nil }
        return item[t.key]?.string
    }

    /// `hm://<this app>/<declared kind>/<id>`.
    private var local: (ViewEntity, String)? {
        guard uri.hasPrefix("hm://") else { return nil }
        let parts = uri.dropFirst(5).split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == model.app, let e = model.all.entity(parts[1]) else { return nil }
        return (e, parts[2])
    }
}
