import HMSDK
import SwiftUI

/// A scoped, read-only list that keeps its pages in the current navigation stack.
struct RelatedItems<Row: View>: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let filters: [String: String]
    let empty: String
    var limit = 25
    var title: String? = nil
    @ViewBuilder let row: (Item) -> Row

    @State private var paging = EntityPaging()
    @State private var loaded = false
    @State private var error: String?
    @State private var request = UUID()
    @State private var completed: UUID?

    var body: some View {
        Section {
            ForEach(paging.items, content: row)
            if let error {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error).font(.subheadline)
                    Button("Retry") { request = UUID() }
                        .frame(minHeight: 44)
                }
            } else if !loaded || paging.loadingMore {
                WorkProgress()
            } else if paging.items.isEmpty {
                Text(empty).foregroundStyle(.secondary)
            } else if paging.next != nil {
                Button("More") { request = UUID() }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("hm.related.more")
            }
        } header: {
            if let title { Text(title).accessibilityAddTraits(.isHeader) }
        }
        .task(id: request) {
            let attempt = request
            if completed != attempt { await read(attempt) }
            while entity.list.window != nil, paging.next != nil, error == nil,
                  !entity.stopsAutomaticPaging(after: paging.items.last),
                  !Task.isCancelled, request == attempt {
                await read(attempt)
            }
        }
    }

    private func read(_ attempt: UUID) async {
        let cursor = paging.claimNext()
        let generation = cursor == nil ? paging.begin() : paging.generation
        error = nil
        defer { paging.finishNext(generation: generation) }

        do throws(HMError) {
            let page = try await model.client.items(entity, after: cursor, filters: filters, limit: limit)
            guard !Task.isCancelled, request == attempt, paging.generation == generation else { return }
            completed = attempt
            if let cursor {
                if !paging.receiveNext(page.items, after: cursor, next: page.next) {
                    error = translated("The server returned a repeated page.")
                }
            } else {
                paging.receiveFirst(page.items, next: page.next)
            }
            loaded = true
        } catch {
            guard !Task.isCancelled, request == attempt, paging.generation == generation else { return }
            completed = attempt
            if case .unauthenticated = error { model.expired() }
            else { self.error = translated("Could not load \(AppLanguage.midSentence(entity.title.text(in: model.lang))).") }
        }
    }
}
