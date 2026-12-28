import HMSDK
import SafariServices
import SwiftUI

struct NewsTopic: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    let model: AppViewsModel
    let entity: ViewEntity
    let topic: Item
    @State private var form: NewsForm?

    var body: some View {
        Section {
            Text(topic.contentTitle(in: entity))
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }

        if let digest = topic["summary"]?.string, !digest.isEmpty {
            let label = entity.fields.first { $0.key == "summary" }?.title(in: model.lang)
            Section(label ?? translated("Digest (machine-written)")) {
                Text(digest).textSelection(.enabled).accessibilityIdentifier("hm.news.digest")
            }
        }

        if let articles = model.all.entity("article"), articles.filters.contains(where: { $0.filter.key == "topic" }) {
            RelatedItems(model: model, entity: articles, filters: ["topic": topic.id], empty: translated("No articles"),
                         limit: 5, title: articles.title.text(in: model.lang)) { article in
                articleRow(article, in: articles)
            }
        } else {
            Section("Sources") {
                if let url = Self.publisherURL(topic["source"]) {
                    Button { openSource(url) } label: { Label("Open first source", systemImage: "arrow.up.right") }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("hm.news.first-source")
                }
            }
        }

        if session.carried?.networkAvailable != false {
            Section {
                Button { form = .follow(topic: topic.id) } label: { Label("Follow", systemImage: "tag").frame(minHeight: 44) }
                    .accessibilityHint("Opens a thread filled in from this topic")
                    .accessibilityIdentifier("hm.news.follow-topic")
                    // On one row: a section hands it to each of its rows, and then none shows it.
                    .sheet(item: $form) { NewsFormSheet(model: model, form: $0) }
                Button { form = .mute(topic: topic.id) } label: { Label("Mute", systemImage: "bell.slash").frame(minHeight: 44) }
                    .accessibilityHint("Opens a rule that hides this subject")
                    .accessibilityIdentifier("hm.news.mute-topic")
            }
            Section {
                let url = model.client.base.appendingPathComponent("topics").appendingPathComponent(topic.id)
                NavigationLink(value: NativePage { MountedWebPage(title: translated("Topic"), url: url, reuseWebView: false) }) {
                    Text("Open topic on the web").frame(minHeight: 44)
                }
                .accessibilityHint("Includes Not this topic for eligible articles")
                .accessibilityIdentifier("hm.news.mounted-topic")
            }
        }
    }

    @ViewBuilder private func articleRow(_ article: Item, in articles: ViewEntity) -> some View {
        if let url = Self.publisherURL(article["url"]) {
            Button { openSource(url) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    articleLabel(article, in: articles)
                    Image(systemName: "arrow.up.right").font(.footnote)
                        .foregroundStyle(Theme.accentText).accessibilityHidden(true)
                }
            }
            .accessibilityHint("Opens at the publisher")
            .accessibilityIdentifier("hm.news.article." + article.id)
        } else {
            articleLabel(article, in: articles)
        }
    }

    private func openSource(_ url: URL) {
        openURL(url)
        Task { await model.markNewsRead(topic, in: entity) }
    }

    private func articleLabel(_ article: Item, in articles: ViewEntity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(article.contentTitle(in: articles)).font(.body.weight(.medium)).foregroundStyle(.primary)
            if let publisher = article["publisher"]?.string, !publisher.isEmpty {
                Text(publisher).foregroundStyle(.secondary).font(.subheadline)
            }
            if let date = article["published"]?.string.flatMap(ItemDate.init) {
                Text(ViewFormat.long(date)).foregroundStyle(.secondary).font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    static func publisherURL(_ value: JSONValue?) -> URL? {
        guard let address = value?.string, let parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}

extension AppViewsModel {
    static func newsReadAction(in entity: ViewEntity) -> ViewAction? {
        guard entity.kind == "topic" else { return nil }
        return entity.actions.first { $0.id == "read" && $0.onItem && $0.method == "POST" && !$0.many && $0.form.isEmpty }
    }

    func markNewsRead(_ topic: Item, in entity: ViewEntity) async {
        guard product == "hmnews", topic["read"]?.bool != true,
              let action = Self.newsReadAction(in: entity), action.offered(on: topic) else { return }
        do throws(HMError) {
            var writer = client
            if let reader = writer.carried, try await reader.metadata() == nil {
                // A first visit can open a live article before the first carried copy exists.
                writer.carried = nil
            }
            // perform queues with a durable identity when the app has a carried copy.
            _ = try await writer.perform(action, topic.id)
        } catch .unauthenticated {
            expired()
        } catch {
            // A read mark should never interrupt opening a publisher or the offline digest.
        }
    }
}

/// The feed stays mounted under Safari's isolated publisher view, including its scroll position.
struct NewsPublisher: Identifiable, UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    nonisolated var id: URL { url }

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .close
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let dismiss: DismissAction

        init(dismiss: DismissAction) { self.dismiss = dismiss }

        nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            Task { @MainActor in dismiss() }
        }
    }
}
