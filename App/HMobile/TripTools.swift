import HMSDK
import SwiftUI

/// The tools above Search: what the trip's public data and actions can actually perform, then the
/// app's own (`more`). Files are in Documents, a warning's answers on the warning.
struct TripToolItems: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let trip: Item?
    var start: ViewAction?
    let add: (() -> Void)?
    let edit: (ViewAction, Item?) -> Void
    let archive: (ViewAction, Bool) -> Void
    let busy: Bool
    let more: AnyView

    private func action(_ id: String) -> ViewAction? { trip.flatMap { t in entity.itemActions(for: t).first { $0.id == id } } }

    var body: some View {
        Section {
            if let add {
                Button(action: add) { Label("Add a document", systemImage: "doc.badge.plus") }.accessibilityIdentifier("hm.trip.import")
            }
            if let ai = action("ai") {
                Button { edit(ai, trip) } label: { Label(ai.label.text(in: model.lang), systemImage: "sparkles") }.accessibilityIdentifier("hm.trip.ai")
            }
            if let trip {
                let booking = entity.itemActions(for: trip).filter { $0.id.hasPrefix("book-") }
                if !booking.isEmpty {
                    Menu {
                        ForEach(booking) { a in Button(a.label.text(in: model.lang)) { edit(a, trip) } }
                    } label: { Label("Add by hand", systemImage: "square.and.pencil") }.accessibilityIdentifier("hm.trip.manual")
                }
            }
            if let start {
                Button { edit(start, nil) } label: { Label(start.label.text(in: model.lang), systemImage: "plus") }.accessibilityIdentifier("hm.trip.add")
            }
        }
        if let rename = action("edit"), let trip {
            Section {
                Button { edit(rename, trip) } label: { Label("Rename", systemImage: "pencil") }.accessibilityIdentifier("hm.trip.rename")
                if rename.form.contains(where: { $0.key == "archived" }) {
                    let away = trip["archived"]?.bool == true
                    Button { archive(rename, !away) } label: { Label(away ? "Unarchive trip" : "Archive trip", systemImage: "archivebox") }
                        .disabled(busy).accessibilityIdentifier("hm.trip.archive")
                }
            }
        }
        Section { more }
    }
}

struct TripFileList: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let title: String
    let files: [FileResource]
    var body: some View {
        List {
            Section {
                ForEach(files) { file in
                    Button(file.name) { push(NativePage { DeclaredFileView(client: model.client, file: file).appTheme(model.all.theme) }) }.frame(minHeight: 44)
                }
            }
        }.paperPageTitle(title)
    }
}

struct TripActionSelection: Identifiable {
    let id = UUID()
    let action: ViewAction
    let item: Item?
}

struct TripActionForm: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let selection: TripActionSelection
    let saved: (Item?) -> Void
    var body: some View {
        NavigationStack {
            Group {
                if selection.action.prepare != nil, let item = selection.item {
                    PreparedItemForm(purpose: .init(selection.action, product: model.product, item: item, app: model.app),
                                     client: model.client, action: selection.action, item: item, save: save)
                } else {
                    SettingsForm(schema: selection.action.formSchema,
                                 config: selection.action.prefill(selection.item ?? Item(id: "", values: [:])), save: save)
                        .meant(for: .init(selection.action, product: model.product, item: selection.item, app: model.app))
                }
            }
            .environment(\.contentInputs, ContentInputs(app: model.app, client: model.client, views: model.all))
            .paperHeaderTitle(selection.action.label.text(in: model.lang))
            .toolbar { PaperHeaderItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } } }
        }
    }
    private func save(_ values: [String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig> {
        let fresh: Item?
        if let item = selection.item { fresh = try await model.client.perform(selection.action, item.id, values) }
        else { fresh = try await model.client.create(selection.action, values) }
        saved(fresh)
        return Partial(value: selection.action.prefill(fresh ?? Item(id: "", values: [:])))
    }
}
