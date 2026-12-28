import HMSDK
import SwiftUI
import UniformTypeIdentifiers

struct ContentInputs: Sendable {
    let app: String
    let client: AppClient
    let views: ViewsDocument
}

/// Provider URLs are temporary. Retain owned bytes before returning the selection to the form.
struct ContentFilePicker: View {
    let setting: Setting
    let source: ContentInputs
    @Binding var selected: [CarriedAttachment]
    @State private var importing = false
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { importing = true } label: { Label(setting.label, systemImage: "paperclip").frame(minHeight: 44) }
                .accessibilityIdentifier("hm.form.file." + setting.key)
                .disabled(busy || source.client.carried == nil)
            if source.client.carried == nil { Text("Wait for the first full sync before attaching a file.").font(.caption) }
            ForEach(selected) { file in
                HStack {
                    Text(file.name).lineLimit(nil)
                    Spacer()
                    Button("Remove", role: .destructive) {
                        selected.removeAll { $0.id == file.id }
                        Task { try? await source.client.carried?.outbox.releasePickedFile(file.id) }
                    }.frame(minHeight: 44)
                }
            }
            if busy { WorkProgress(translated("Keeping selected files on this device")) }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: acceptedTypes,
                      allowsMultipleSelection: setting.fileMany == true) { result in
            Task { await picked(result) }
        }
    }
    private var acceptedTypes: [UTType] {
        let values = (setting.fileAccepts ?? []).compactMap { mime -> UTType? in
            if mime == "image/*" { return .image }
            if mime == "video/*" { return .movie }
            if mime == "audio/*" { return .audio }
            return UTType(mimeType: mime)
        }
        return values.isEmpty ? [.item] : values
    }
    @MainActor private func picked(_ result: Result<[URL], Error>) async {
        busy = true; error = nil; defer { busy = false }
        var added: [CarriedAttachment] = []
        do {
            guard let outbox = source.client.carried?.outbox else { throw CarriedError.unavailable }
            for url in try result.get() {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
                let file = try await outbox.pickFile(url, filename: url.lastPathComponent,
                    mime: type?.preferredMIMEType ?? "application/octet-stream", setting: setting)
                added.append(file)
            }
            if setting.fileMany != true {
                for file in selected { try? await outbox.releasePickedFile(file.id) }
                selected = added
            } else { selected += added }
        } catch {
            for file in added { try? await source.client.carried?.outbox.releasePickedFile(file.id) }
            self.error = error.localizedDescription
        }
    }
}
private struct ContentInputsKey: EnvironmentKey { static let defaultValue: ContentInputs? = nil }
extension EnvironmentValues {
    var contentInputs: ContentInputs? {
        get { self[ContentInputsKey.self] }
        set { self[ContentInputsKey.self] = newValue }
    }
}

/// Uses the declared kind, including local creates. The selected id is never a guessed label.
struct ContentItemPicker: View {
    let setting: Setting
    let source: ContentInputs
    /// The item the form stands on: nobody is their own parent.
    var except: String? = nil
    @Binding var selected: String
    @State private var model = ContentChoices()
    private var selectedTitle: String {
        model.title(selected) ?? (selected.isEmpty ? translated("Choose") : "…")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            NavigationLink {
                ContentChoicePage(setting: setting, source: source, model: model, selected: $selected)
            } label: {
                LabeledContent(setting.label, value: selectedTitle)
            }
            .accessibilityIdentifier("hm.form.item." + setting.key)
            .accessibilityValue(selectedTitle)
        }
        .task(id: selected) { model.except = except; await model.name([selected], setting: setting, source: source) }
    }
}

/// The chooser's list, page by page as it is scrolled: HMTree offers every city there is, and
/// waiting for all of them showed an id instead of a name (hmobile#520). A name is asked for alone.
@Observable @MainActor private final class ContentChoices {
    var choices: [Choice] = []
    var error: String?
    var busy = false
    /// Never offered.
    var except: String?
    private var loadedQuery: String?
    private var next: String?
    private var seen: Set<String> = []
    private var titles: [String: String] = [:]
    var images: [String: String] = [:]
    private var loadID = UUID()
    func title(_ id: String) -> String? { titles[id] }

    /// HMTree's people stand in trees: the open tree's come first, the others say which is theirs (hmobile#498).
    private(set) var tree: Choice?
    private var trees: [String: String] = [:]
    /// The first run of pages is the open tree alone, the second everybody else.
    private var inTree = false
    private(set) var others: Set<String> = []
    private(set) var notes: [String: String] = [:]

    private func readTrees(_ entity: ViewEntity, _ source: ContentInputs) async {
        guard trees.isEmpty, entity.kind == "person", let filter = entity.choices.first(where: { $0.key == "tree" }),
              let all = try? await source.client.choices(filter) else { return }
        trees = Dictionary(all.map { ($0.id, $0.title) }) { first, _ in first }
        let open = UserDefaults.standard.string(forKey: "choice.\(source.app).person.tree")
        tree = all.first { $0.id == open }
    }

    /// What tells two people of one name apart: the years, and the tree when it is not the open one.
    private func note(_ item: Item, _ entity: ViewEntity, app: String) -> (text: String, elsewhere: Bool) {
        let own = FamilyTree.ids(item["tree"], app: app, kind: "tree")
        let elsewhere = tree.map { !own.contains($0.id) } ?? false
        let names = tree == nil || elsewhere ? own.compactMap { trees[$0] } : []
        let life = entity.field(.subtitle).flatMap { f in item[f.key].map { ViewFormat.text($0, f) } }
        return (([life].compactMap(\.self) + names).filter { !$0.isEmpty }.joined(separator: ", "), elsewhere)
    }

    /// The names of what is chosen already, each read by its id.
    func name(_ ids: [String], setting: Setting, source: ContentInputs) async {
        guard let entity = setting.itemKind.flatMap({ source.views.entity($0) }), entity.detail != nil else { return }
        for id in ids where !id.isEmpty && titles[id] == nil {
            guard let item = try? await source.client.item(entity, id), !Task.isCancelled else { continue }
            keep([item], entity)
        }
    }

    func load(setting: Setting, source: ContentInputs, query: String = "", force: Bool = false) async {
        if loadedQuery == query && !force { return }
        let id = UUID(); loadID = id
        next = nil; seen = []; others = []
        if let entity = setting.itemKind.flatMap({ source.views.entity($0) }) { await readTrees(entity, source) }
        guard loadID == id else { return }
        inTree = tree != nil
        await read(setting, source, query: query, after: nil, id: id)
    }

    func more(after choice: Choice, setting: Setting, source: ContentInputs) async {
        guard !busy, choice.id == choices.last?.id, let loadedQuery else { return }
        if let next { await read(setting, source, query: loadedQuery, after: next, id: loadID) }
    }

    private func read(_ setting: Setting, _ source: ContentInputs, query: String, after: String?, id: UUID) async {
        busy = true; error = nil
        defer { if loadID == id { busy = false } }
        do {
            guard let kind = setting.itemKind, let entity = source.views.entity(kind) else { throw HMError.contract(["Item input has no declared entity"]) }
            let page = try await source.client.items(entity, after: after, q: query.isEmpty ? nil : query, filters: inTree ? ["tree": tree!.id] : [:])
            guard !Task.isCancelled, loadID == id else { return }
            if let at = page.next, !seen.insert(at).inserted { throw HMError.decoding("Item choices repeated a cursor") }
            var found = page.items.map { Choice(id: $0.id, title: $0.contentTitle(in: entity)) }
            found.removeAll { $0.id == except }
            let start = after == nil && (tree == nil || inTree)
            if !trees.isEmpty {
                for item in page.items {
                    let line = note(item, entity, app: source.app)
                    notes[item.id] = line.text
                    if line.elsewhere { others.insert(item.id) }
                }
                if !inTree, !start { let had = Set(choices.map(\.id)); found.removeAll { had.contains($0.id) } }
            }
            choices = start ? found : choices + found
            next = page.next; loadedQuery = query
            keep(page.items, entity)
            // The open tree is through, or a page brought nobody new: go on, for no row would ask.
            if inTree, next == nil { inTree = false; seen = []; await read(setting, source, query: query, after: nil, id: id) }
            else if found.isEmpty, let next { await read(setting, source, query: query, after: next, id: id) }
        } catch {
            guard !Task.isCancelled, loadID == id else { return }
            self.error = String(describing: error)
        }
    }

    private func keep(_ items: [Item], _ entity: ViewEntity) {
        for item in items {
            titles[item.id] = item.contentTitle(in: entity)
            if let picture = Marks.picture(entity, item) { images[item.id] = picture.rel }
        }
    }
}

/// One of a person's relatives: the few there are, not everybody (hmobile#519).
struct RelativePicker: View {
    let setting: Setting
    let source: ContentInputs
    /// Nil until the relation is chosen.
    let ids: [String]?
    @Binding var selected: String
    @State private var model = ContentChoices()

    var body: some View {
        Group {
            if let ids {
                Picker(setting.label, selection: $selected) {
                    if !ids.contains(selected) { Text("Choose").tag(selected) }
                    ForEach(ids, id: \.self) { Text(model.title($0) ?? "…").tag($0) }
                }
            } else {
                LabeledContent(setting.label) { Text("Choose the relation first").foregroundStyle(.secondary) }
            }
        }
        .accessibilityIdentifier("hm.form.relative")
        .task(id: ids) { await model.name(ids ?? [], setting: setting, source: source) }
    }
}

private struct ContentChoicePage: View {
    @Environment(\.dismiss) private var dismiss
    let setting: Setting
    let source: ContentInputs
    let model: ContentChoices
    @Binding var selected: String
    @State private var search = ""
    @State private var searching = false
    @State private var leaving: Task<Void, Never>?
    @State private var attempt = 0
    private var searchable: Bool { setting.itemKind.flatMap { source.views.entity($0)?.list.search } == true }
    /// A search still open here stayed behind on the form, in place of its title and Save (hmobile#520).
    private func choose(_ id: String) {
        selected = id
        guard searching else { dismiss(); return }
        searching = false
        // The page cannot go while the search is still leaving, and a slow phone takes longer for that:
        // asked once after 350 ms, it stayed open. Ask until it is gone.
        leaving = Task {
            var wait = 400
            while true {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                dismiss()
                wait = 900   // longer than the page takes to go
            }
        }
    }
    var body: some View {
        Group {
            if searchable {
                content.searchable(text: $search, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            } else { content }
        }
        .paperPageTitle(setting.label)
        .onDisappear { leaving?.cancel() }
        .task(id: String(attempt) + "\0" + search) {
            await model.load(setting: setting, source: source, query: searchable ? search : "", force: attempt > 0)
        }
    }
    private var content: some View {
        List {
            if model.busy { WorkProgress(translated("Loading choices")) }
            if let error = model.error {
                Text(error).foregroundStyle(Theme.danger)
                Button("Retry") { attempt += 1 }
            }
            if !selected.isEmpty { Button("Clear selection") { choose("") }.frame(minHeight: 44) }
            if let tree = model.tree {
                let near = model.choices.filter { !model.others.contains($0.id) }, far = model.choices.filter { model.others.contains($0.id) }
                if !near.isEmpty { Section(tree.title) { rows(near) } }
                if !far.isEmpty { Section("Other trees") { rows(far) } }
            } else { rows(model.choices) }
            if model.choices.isEmpty && !model.busy && model.error == nil {
                Text(search.isEmpty ? "No items" : "No matches").foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
    }

    private func rows(_ shown: [Choice]) -> some View {
        ForEach(shown) { choice in
            Button {
                choose(choice.id)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.title).fixedSize(horizontal: false, vertical: true)
                        if let note = model.notes[choice.id], !note.isEmpty {
                            Text(note).font(.footnote).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    if selected == choice.id { Image(systemName: "checkmark") }
                }.frame(minHeight: 44)
            }
            .accessibilityIdentifier("hm.choice." + choice.id)
            .task { await model.more(after: choice, setting: setting, source: source) }
        }
    }
}

/// Ordered multiple selection. Search never changes the selected order or drops hidden picks.
struct ContentItemsPicker: View {
    let setting: Setting
    let source: ContentInputs
    @Binding var selected: [String]
    @State private var model = ContentChoices()
    var body: some View {
        NavigationLink {
            ContentItemsPage(setting: setting, source: source, model: model, selected: $selected)
        } label: {
            LabeledContent(setting.label, value: selected.isEmpty ? translated("Choose") : translated("\(selected.count) selected"))
        }
        .accessibilityIdentifier("hm.form.items." + setting.key)
    }
}

private struct ContentItemsPage: View {
    let setting: Setting
    let source: ContentInputs
    let model: ContentChoices
    @Binding var selected: [String]
    @State private var search = ""
    @State private var attempt = 0
    private var searchable: Bool { setting.itemKind.flatMap { source.views.entity($0)?.list.search } == true }
    var body: some View {
        Group {
            if searchable { content.searchable(text: $search, prompt: "Search") }
            else { content }
        }
        .paperPageTitle(setting.label)
        .task(id: String(attempt) + "\0" + search) {
            await model.load(setting: setting, source: source, query: searchable ? search : "", force: attempt > 0)
        }
        .task(id: selected) { await model.name(selected, setting: setting, source: source) }
    }
    private var content: some View {
        List {
            Section("Selected order") {
                if selected.isEmpty { Text("Choose items below").foregroundStyle(.secondary) }
                ForEach(Array(selected.enumerated()), id: \.element) { index, id in
                    VStack(alignment: .leading) {
                        HStack {
                            if let rel = model.images[id] { AuthImage(client: source.client, rel: rel, fill: true).frame(width: 56, height: 56).clipped().accessibilityHidden(true) }
                            Text(model.title(id) ?? id).fixedSize(horizontal: false, vertical: true)
                        }
                        ActionRows {
                            Button { selected.swapAt(index, index - 1) } label: { Text("Move up").frame(minHeight: 44).contentShape(Rectangle()) }
                                .disabled(index == 0).accessibilityIdentifier("hm.items.up." + id)
                            Button { selected.swapAt(index, index + 1) } label: { Text("Move down").frame(minHeight: 44).contentShape(Rectangle()) }
                                .disabled(index == selected.count - 1).accessibilityIdentifier("hm.items.down." + id)
                            Button(role: .destructive) { selected.removeAll { $0 == id } } label: { Text("Remove").frame(minHeight: 44).contentShape(Rectangle()) }
                                .accessibilityIdentifier("hm.items.remove." + id)
                        }.buttonStyle(.borderless).frame(minHeight: 44)
                    }
                }
            }
            Section("Available items") {
                if model.busy { WorkProgress(translated("Loading choices")) }
                if let error = model.error {
                    Text(error).foregroundStyle(Theme.danger)
                    Button("Retry") { attempt += 1 }
                }
                ForEach(model.choices.filter { !selected.contains($0.id) }) { choice in
                    Button { selected.append(choice.id) } label: {
                        HStack {
                            if let rel = model.images[choice.id] { AuthImage(client: source.client, rel: rel, fill: true).frame(width: 56, height: 56).clipped().accessibilityHidden(true) }
                            Label(choice.title, systemImage: "plus").fixedSize(horizontal: false, vertical: true)
                        }.frame(minHeight: 44)
                    }.accessibilityIdentifier("hm.items.add." + choice.id)
                        .task { await model.more(after: choice, setting: setting, source: source) }
                }
                if model.choices.isEmpty && !model.busy && model.error == nil { Text("No items").foregroundStyle(.secondary) }
            }
        }.accessibilityIdentifier("hm.items.list").scrollContentBackground(.hidden).background(Theme.bg)
    }
}
