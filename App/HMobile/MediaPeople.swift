import HMSDK
import SwiftUI

extension AppViewsModel {
    var mediaPeopleEntity: ViewEntity? {
        guard app == "hmfoto", let people = all.entity("person"), people.field(.thumb) != nil,
              mediaPhotographs != nil else { return nil }
        return people
    }
    var mediaPhotographs: ViewEntity? {
        guard app == "hmfoto" else { return nil }
        return entities.first { e in
            e.fields.contains { $0.key == "who" && $0.type == .ref && $0.many == true && $0.of == "person" }
                && e.filters.contains { $0.id == "who" }
        }
    }
    func isMediaPeople(_ field: ViewField) -> Bool {
        mediaPeopleEntity != nil && field.key == "who" && field.type == .ref && field.many == true && field.of == "person"
    }
    var currentMediaPeople: [Item] { current("person", mediaPeople ?? []) }
    /// A person's name as typed, for comparing: trimmed, case and accents ignored.
    nonisolated static func nameKey(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
    /// People whose name contains `query`, all of them for an empty one (hmobile#268).
    nonisolated static func matching(_ people: [Item], key: String, query: String) -> [Item] {
        let q = nameKey(query)
        guard !q.isEmpty else { return people }
        return people.filter { nameKey($0[key]?.string ?? "").contains(q) }
    }
    /// Other named people a typed name may mean, the exact one first, at most five (hmobile#268).
    nonisolated static func suggestions(_ people: [Item], key: String, for draft: String, except id: String) -> [Item] {
        let q = nameKey(draft)
        guard !q.isEmpty else { return [] }
        let named = people.filter { $0.id != id && !nameKey($0[key]?.string ?? "").isEmpty }
        let hits = named.filter { nameKey($0[key]?.string ?? "").contains(q) }
        return Array((hits.filter { nameKey($0[key]?.string ?? "") == q } + hits.filter { nameKey($0[key]?.string ?? "") != q }).prefix(5))
    }
    func mediaPersonName(_ id: String) -> String {
        guard let entity = mediaPeopleEntity, let key = entity.field(.title)?.key,
              let name = currentMediaPeople.first(where: { $0.id == id })?[key]?.string, !name.isEmpty else {
            return translated("Unnamed person")
        }
        return name
    }
    func mediaPersonPage(_ id: String) -> NativePage {
        NativePage {
            if let photo = self.mediaPhotographs {
                EntityView(model: self, entity: photo, fixed: ["who": id], heading: self.mediaPersonName(id))
                    .appTheme(self.all.theme)
            }
        }
    }
    func loadMediaPeople(force: Bool = false) async {
        guard let entity = mediaPeopleEntity, !mediaPeopleLoading, force || mediaPeople == nil else { return }
        mediaPeopleLoading = true; mediaPeopleError = nil
        let priorEdits = changed.filter { $0.key.hasPrefix("person/") }
        defer { mediaPeopleLoading = false }
        do throws(HMError) {
            var result: [Item] = [], next: String?, seen: Set<String> = []
            repeat {
                let page = try await client.items(entity, after: next)
                if Task.isCancelled { return }
                result += page.items
                next = page.next
                if let next, !seen.insert(next).inserted { throw HMError.decoding("Repeated People page") }
            } while next != nil
            mediaPeople = result
            // This read supersedes edits that preceded it, while retaining any
            // newer edit accepted during the suspended request.
            for (key, value) in priorEdits where changed[key] == value { changed.removeValue(forKey: key) }
        } catch .unauthenticated {
            expired()
        } catch {
            if !Task.isCancelled { mediaPeopleError = SignInView.message(error) }
        }
    }
}

struct MediaPeopleView: View {
    let model: AppViewsModel
    @Environment(\.pushNativePage) private var push
    @ScaledMetric(relativeTo: .body) private var cardMinimum: CGFloat = 112
    /// The floating bar's search and its scroll; without them the page has a field of its own.
    var search: Binding<String>?
    var bars: FloatingState?
    @State private var typed = ""
    private var query: String { search?.wrappedValue ?? typed }

    var body: some View {
        ScrollView {
            // An inline field: `.searchable` never shows on a screen pushed in HomeView's stack.
            if search == nil, (model.mediaPeople?.count ?? 0) > 1 {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search people", text: $typed)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("hm.people.search")
                    if !query.isEmpty {
                        Button { typed = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .accessibilityLabel("Clear search")
                    }
                }
                .padding(10).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 16).padding(.top, 8)
            }
            if model.mediaPeopleLoading { WorkProgress().padding() }
            if let error = model.mediaPeopleError {
                VStack { Text(error).foregroundStyle(Theme.danger); Button("Retry") { Task { await model.loadMediaPeople(force: true) } } }.padding()
            }
            if let entity = model.mediaPeopleEntity {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cardMinimum), spacing: 16)], spacing: 20) {
                    ForEach(AppViewsModel.matching(model.currentMediaPeople, key: entity.field(.title)?.key ?? "name", query: query)) { person in
                        MediaPersonCard(model: model, entity: entity, item: person) { push(model.mediaPersonPage(person.id)) }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 14)
                if model.mediaPeople?.isEmpty == true {
                    ContentUnavailableView("No people yet", systemImage: "person.2.fill")
                } else if !query.isEmpty, AppViewsModel.matching(model.currentMediaPeople, key: entity.field(.title)?.key ?? "name", query: query).isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .modifier(TuckOnScroll(state: bars))
        .background(Theme.bg)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("hm.people.grid")
        .task { await model.loadMediaPeople() }
        .refreshable { await model.loadMediaPeople(force: true) }
    }
}

private struct MediaPersonCard: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let item: Item
    let open: () -> Void
    @State private var draft = ""
    @State private var saving = false
    @State private var error: String?
    @State private var initialized = false
    @FocusState private var editing: Bool
    @State private var renaming = false
    /// The person a saved name already belongs to: the merge question (the web's people.merge_q).
    @State private var sameAs: Item?
    private var key: String { entity.field(.title)?.key ?? "name" }
    private var name: String { item[key]?.string ?? "" }
    private var rename: ViewAction? {
        entity.itemActions(for: item).first { $0.id == "rename" && $0.method == "PATCH" && $0.form.map(\.key) == [key] }
    }
    /// hmedia's `merge` (hmedia#272): `into`, a person. Without it a name is only a rename.
    private var merge: ViewAction? {
        entity.itemActions(for: item).first { $0.id == "merge" && $0.method == "POST" && $0.form.map(\.key) == ["into"] }
    }
    private var suggested: [Item] {
        guard merge != nil, editing, draft != name else { return [] }
        return AppViewsModel.suggestions(model.currentMediaPeople, key: key, for: draft, except: item.id)
    }
    var body: some View {
        VStack(spacing: 8) {
            Button(action: open) {
                AuthImage(client: model.client, rel: entity.field(.thumb).flatMap { item[$0.key]?.string }, fill: true)
                    .aspectRatio(1, contentMode: .fit).clipShape(Circle())
            }
            .buttonStyle(.plain).accessibilityLabel(model.mediaPersonName(item.id))
            .accessibilityIdentifier("hm.person.open." + item.id)
            if rename != nil, !name.isEmpty, !renaming {
                // A name is text: a stray tap in the grid started to rename someone (hmobile#511).
                Button { renaming = true; editing = true } label: {
                    HStack(spacing: 4) {
                        Text(name).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "pencil").font(.footnote).foregroundStyle(Theme.muted)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(saving)
                .accessibilityLabel(translated("Rename \(name)"))
                .accessibilityIdentifier("hm.person.rename." + item.id)
            } else if rename != nil {
                TextField("Add a name", text: $draft)
                    .multilineTextAlignment(.center).disabled(saving)
                    .focused($editing).submitLabel(.done)
                    .accessibilityLabel(name.isEmpty ? translated("Name of this person") : translated("Name of \(name)"))
                    .accessibilityIdentifier("hm.person.name." + item.id)
                    .onSubmit { editing = false }
                ForEach(suggested) { other in
                    Button {
                        draft = other[key]?.string ?? draft
                        editing = false
                        Task { await save() }
                    } label: {
                        Label(other[key]?.string ?? "", systemImage: "person.crop.circle").font(.footnote).lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("hm.person.suggest." + item.id + "." + other.id)
                }
                if draft != name {
                    Button("Save name") { Task { await save() } }
                        .frame(minHeight: 44).disabled(saving)
                        .accessibilityIdentifier("hm.person.save." + item.id)
                }
            } else { Text(name.isEmpty ? translated("Unnamed person") : name).fixedSize(horizontal: false, vertical: true) }
            if let count = entity.field(.subtitle).flatMap({ item[$0.key]?.int }) {
                Text("\(count) photos").font(.caption).foregroundStyle(.secondary)
            }
            if saving { WorkProgress() }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true) }
        }
        .confirmationDialog(sameAs.map { translated("Somebody else is already called \($0[key]?.string ?? "")") } ?? "",
                            isPresented: Binding(get: { sameAs != nil }, set: { if !$0 { sameAs = nil } }), titleVisibility: .visible) {
            if let other = sameAs {
                Button("Make them one person") { Task { await join(other) } }
                    .accessibilityIdentifier("hm.person.merge." + item.id)
                Button("Keep two people", role: .cancel) { sameAs = nil; Task { await model.loadMediaPeople(force: true) } }
            }
        }
        .onAppear { if !initialized { draft = name; initialized = true } }
        .onChange(of: name) { old, new in if draft == old { draft = new } }
    }
    private func save() async {
        guard !saving, draft != name, let rename else { return }
        saving = true; error = nil
        defer { saving = false }
        do throws(HMError) {
            var updated = try await model.client.perform(rename, item.id, [key: .string(draft)])
            if updated == nil { updated = try await model.client.item(entity, item.id) }
            if let updated { model.changed[AppViewsModel.key(entity.kind, item.id)] = updated }
            // As the web: the name is saved, then a person already called so offers a merge.
            let other = merge == nil ? nil : AppViewsModel.suggestions(model.currentMediaPeople, key: key, for: draft, except: item.id)
                .first { AppViewsModel.nameKey($0[key]?.string ?? "") == AppViewsModel.nameKey(draft) }
            if let other { sameAs = other } else { await model.loadMediaPeople(force: true) }
        } catch .unauthenticated { model.expired() }
        catch { self.error = SignInView.message(error) }
    }
    private func join(_ other: Item) async {
        sameAs = nil
        guard let merge, !saving else { return }
        saving = true; error = nil
        defer { saving = false }
        do throws(HMError) {
            _ = try await model.client.perform(merge, item.id, ["into": .string(other.id)])
            model.removed.insert(AppViewsModel.key(entity.kind, item.id))
            await model.loadMediaPeople(force: true)
        } catch .unauthenticated { model.expired() }
        catch { self.error = SignInView.message(error) }
    }
}

struct MediaPeopleChips: View {
    let model: AppViewsModel
    let value: JSONValue
    var open: ((String) -> Void)?
    @Environment(\.pushNativePage) private var push
    @Environment(\.dynamicTypeSize) private var textSize
    private var ids: [String] {
        let values: [JSONValue] = if case .array(let items) = value { items } else { [value] }
        let prefix = "hm://\(model.app)/person/"
        var seen: Set<String> = []
        return values.compactMap { entry in
            guard let uri = entry.string, uri.hasPrefix(prefix),
                  let id = String(uri.dropFirst(prefix.count)).removingPercentEncoding, !id.isEmpty,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }
    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading) { chips(idealWidth: false) }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { chips(idealWidth: true) }
                    VStack(alignment: .leading) { chips(idealWidth: false) }
                }
            }
        }
        .task { await model.loadMediaPeople() }
    }
    @ViewBuilder private func chips(idealWidth: Bool) -> some View {
        ForEach(ids, id: \.self) { id in
            Button { if let open { open(id) } else { push(model.mediaPersonPage(id)) } } label: {
                // Not a Label: in a list its words give way to the row's icon column, one letter a line.
                HStack(spacing: 8) { Image(systemName: "person.fill"); Text(model.mediaPersonName(id)) }
                    .fixedSize(horizontal: idealWidth, vertical: true).padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(minHeight: 44).background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("hm.person.chip." + id)
        }
    }
}
