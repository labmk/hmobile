import HMSDK
import SwiftUI

struct CarriedChangesView: View {
    let reader: CarriedReader
    let library: CarriedLibrary
    let client: AppClient
    @State private var operations: [CarriedOperation] = []
    @State private var error: String?
    @State private var views: ViewsDocument?
    @State private var editing: DraftForm?
    private struct DraftForm: Identifiable {
        let operation: CarriedOperation
        let action: ViewAction
        var id: String { operation.id + "/" + action.id }
    }
    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(Theme.danger) }
            if operations.isEmpty { Text("No pending changes").foregroundStyle(Theme.muted) }
            ForEach(operations) { operation in
                Section {
                    Text(operation.kind + " · " + operation.state.rawValue).font(.headline)
                    if let target = operation.target { Text(target).font(.caption).foregroundStyle(Theme.muted) }
                    Text("Your draft").font(.subheadline)
                    Text(Self.text(operation.form)).font(.body).textSelection(.enabled)
                    ForEach(operation.files ?? []) { file in
                        NavigationLink(file.name) {
                            if let descriptor = FileResource.values(.object(["path": .string("_hm_pending/" + file.id),
                                "name": .string(file.name), "mime": .string(file.mime), "bytes": .number(Double(file.bytes))])).first {
                                DeclaredFileView(client: client.carrying(reader), file: descriptor)
                            }
                        }
                    }
                    if let current = operation.answer?.current {
                        Text("Current server values").font(.subheadline)
                        Text(Self.text(current.values)).font(.body).textSelection(.enabled)
                    }
                    if operation.answer?.tombstone != nil { Text("The server item was deleted. Your draft is retained.") }
                    if let message = operation.message { Text(message).foregroundStyle(Theme.danger) }
                    if operation.uncertain { Text("The send may have reached the server. Retry reconciles the same operation.").foregroundStyle(Theme.muted) }
                    if operation.removable { Text("The server may have saved this change already. Removing it here does not undo it there.").foregroundStyle(Theme.muted) }
                    if [.failed, .conflict].contains(operation.state), !operation.uncertain, let entity = views?.entity(operation.kind) {
                        if operation.answer?.status == 410, let old = try? JSONDecoder().decode(ViewAction.self, from: operation.action), !old.isDelete {
                            ForEach(entity.entityActions.filter { $0.method == "POST" }) { action in
                                Button(translated("Recreate · \(action.label.text(in: AppLanguage.code))")) { editing = DraftForm(operation: operation, action: action) }
                            }
                        } else if let old = try? JSONDecoder().decode(ViewAction.self, from: operation.action), !old.isDelete,
                                  let action = entity.actions.first(where: { $0.id == old.id && $0.path == old.path && $0.method == old.method }) {
                            Button("Edit draft") { editing = DraftForm(operation: operation, action: action) }
                        }
                    }
                    HStack {
                        if [.retry, .authentication].contains(operation.state) {
                            Button("Retry") { run { try await reader.outbox.retry(operation.id) } }
                        }
                        if !operation.uncertain {
                            Button("Discard draft", role: .destructive) { run { try await reader.outbox.discard(operation.id) } }
                        }
                        if operation.removable {
                            Button("Remove from list", role: .destructive) { run { try await reader.outbox.discard(operation.id) } }
                        }
                    }.buttonStyle(.bordered)
                }
            }
        }
        .paperPageTitle(translated("Pending changes"))
        .sheet(item: $editing) { draft in
            NavigationStack {
                let allowed = Set(draft.action.form.map(\.key))
                let initial = draft.operation.form.filter { allowed.contains($0.key) }
                SettingsForm(schema: draft.action.formSchema,
                             config: draft.action.prefill(draft.operation.answer?.current ?? Item(id: "", values: [:])),
                             initialValues: initial) { changed throws(HMError) in
                    do {
                        let values = initial.merging(changed) { _, edited in edited }
                        _ = try await reader.outbox.replaceDraft(draft.operation.id, action: draft.action, form: values)
                        library.requestSync(app: reader.store.identity.app); editing = nil; await load()
                        return Partial(value: draft.action.prefill(Item(id: "", values: values)))
                    } catch { throw .transport(error.localizedDescription) }
                }
                .environment(\.contentInputs, views.map { ContentInputs(app: reader.store.identity.app, client: client, views: $0) })
                .paperHeaderTitle(draft.operation.answer?.status == 410 ? translated("Recreate item") : translated("Edit draft"))
                .toolbar { PaperHeaderItem(placement: .topBarLeading) { Button("Cancel") { editing = nil } } }
            }
        }
        .task {
            while !Task.isCancelled { await load(); try? await Task.sleep(for: .seconds(1)) }
        }
        .appTheme(views?.theme)
    }
    private func load() async {
        do {
            operations = try await reader.outbox.operations().filter { ![.sent, .discarded].contains($0.state) }
            if views == nil, let metadata = try await reader.metadata() { views = try JSONDecoder().decode(ViewsDocument.self, from: metadata.views) }
        }
        catch { self.error = String(describing: error) }
    }
    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action(); error = nil; library.requestSync(app: reader.store.identity.app); await load() }
            catch { self.error = String(describing: error) }
        }
    }
    private static func text(_ form: [String: JSONValue]) -> String {
        form.sorted { $0.key < $1.key }.map { key, value in
            let data = (try? JSONEncoder().encode(value)) ?? Data()
            return key + ": " + (value.string ?? String(data: data, encoding: .utf8) ?? "")
        }.joined(separator: "\n")
    }
}
