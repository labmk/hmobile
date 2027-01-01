import CoreLocation
import HMSDK
import PhotosUI
import SwiftUI

/// HMCards (docs/architecture.md): the cards of the child that was open last, and the scans of the last day. The camera
/// stands in the corner of both.
struct CardHome: View {
    let model: AppViewsModel
    let scan: ViewEntity
    let cards: ViewEntity
    let filter: ViewEntity.Filter
    let account: () -> AnyView
    let tools: () -> AnyView
    @Environment(\.pushNativePage) private var push
    @State private var children: [Choice] = []
    @State private var known = false
    @State private var section = "cards"
    /// The child whose cards were open last, else the first; empty before there is one.
    @AppStorage private var selected: String
    @State private var added = 0
    @State private var searching = false

    init(model: AppViewsModel, scan: ViewEntity, cards: ViewEntity, filter: ViewEntity.Filter,
         account: @escaping () -> AnyView, tools: @escaping () -> AnyView) {
        (self.model, self.scan, self.cards, self.filter, self.account, self.tools) = (model, scan, cards, filter, account, tools)
        _selected = AppStorage(wrappedValue: "", "cards.child." + model.app)
    }

    var body: some View {
        var host = FloatingHost(title: "HMCards", sections: [
            .init(id: "cards", title: translated("Cards"), symbol: "rectangle.stack"),
            .init(id: "scans", title: translated("Scans"), symbol: "viewfinder"),
        ], section: $section, account: account, tools: tools, searching: $searching)
        let _ = host.corner = AnyView(CardCorner(model: model, entity: scan, tools: tools) { open($0) })
        let _ = section == "cards" && children.count > 1 ? (host.strip = AnyView(SubjectStrip(
            subjects: children.map { .init(id: $0.id, title: $0.title) },
            current: selected, label: "Children") { selected = $0 })) : ()
        Group {
            if section == "scans" {
                EntityView(model: model, entity: scan, floating: host, section: translated("Scans"))
            } else if known {
                EntityView(model: model, entity: cards, fixed: selected.isEmpty ? [:] : [filter.key: selected], floating: host,
                           section: children.first { $0.id == selected }?.title ?? translated("Cards")).id("\(selected) \(added)")
            } else {
                WorkProgress().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(FloatingBars(host: host, state: FloatingState(), subtitle: translated("Cards"), overPictures: false) {})
            }
        }
        .task(id: model.carriedRevision) { await load() }
    }

    private func open(_ it: Item) {
        push(NativePage {
            Group {
                if let photo = CardScan.photo(it) {
                    CardPhotoPage(model: model, entity: scan, photo: photo)
                } else {
                    ItemPager(model: model, route: ItemRoute(kind: scan.kind, id: it.id, title: it.contentTitle(in: scan)))
                }
            }
            .onDisappear { added += 1 }
        })
    }

    /// The tabs already on screen stay when the names cannot be read.
    private func load() async {
        do throws(HMError) {
            let found = try await model.client.choices(filter)
            guard !Task.isCancelled else { return }
            children = found
            if !found.contains(where: { $0.id == selected }) { selected = found.first?.id ?? "" }
        } catch .unauthenticated { model.expired() } catch {}
        known = true
    }
}

private struct CardCorner: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let tools: () -> AnyView
    let made: (Item) -> Void
    var body: some View { CardCapture(model: model, entity: entity, lead: nil, corner: tools, made: made) }
}

/// `custom:hmcards.scan` (docs/architecture.md): HMCards opens on a photo of one card, with the scans
/// of the last day below it. A new scan and an older one open the same page.
struct CardScanView: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let scans: [Item]
    /// Why the last scans could not be read; the photo buttons stay either way.
    let failure: String?
    let open: (ItemRoute) -> Void
    let reload: () -> Void
    @Environment(\.pushNativePage) private var push
    @State private var away = false
    private let lang = AppLanguage.code

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // The camera stands in the corner; the first scan is asked for in words.
                if scans.isEmpty {
                    CardCapture(model: model, entity: entity, lead: .lead, squares: true) { scan in
                        if let photo = CardScan.photo(scan) {
                            away = true
                            push(NativePage { CardPhotoPage(model: model, entity: entity, photo: photo) })
                        } else { show(scan) }
                    }
                }
                if let failure { Text(failure).foregroundStyle(Theme.danger) }
                if !scans.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CardScan.Word.recent.text(in: lang)).font(.headline)
                        Text(CardScan.Word.recentNote.text(in: lang)).font(.footnote).foregroundStyle(Theme.muted)
                    }
                    ForEach(scans) { scan in
                        CardRow(client: model.client, card: scan,
                                lines: [scan["message"]?.string, CardScan.step(scan) == .result ? scan["value"]?.string : nil]) { show(scan) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        // A page may have made, confirmed or ended a scan; the list says so on the way back.
        .onAppear { if away { away = false; reload() } }
    }

    private func show(_ scan: Item) {
        away = true
        open(ItemRoute(kind: entity.kind, id: scan.id, title: scan.contentTitle(in: entity)))
    }
}

/// Every card of one photo: name and value, a tap away from its own page. Back from there leads here again.
struct CardPhotoPage: View {
    @Environment(\.pushNativePage) private var push
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let entity: ViewEntity
    /// What the scans of the photo share (`CardScan.photo`).
    let photo: String
    @State private var scans: [Item]?
    @State private var error: String?
    @State private var attempt = 0
    private let lang = AppLanguage.code

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let error {
                    Text(error).foregroundStyle(Theme.danger)
                    Button(CardScan.Word.retry.text(in: lang)) { attempt += 1 }.buttonStyle(.bordered)
                }
                ForEach(scans ?? []) { scan in
                    CardRow(client: model.client, card: scan, lines: CardScan.brief(scan, in: lang), width: 56) { show(scan) }
                        .accessibilityIdentifier("hm.cards.photo.row")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .overlay { if scans == nil && error == nil { WorkProgress() } }
        .background(Theme.bg)
        .paperPageTitle(scans.map { CardScan.count($0.count, in: lang) } ?? "")
        .appTheme(model.all.theme)
        // Runs again on the way back from a card, which may have been chosen, collected or ended there.
        .task(id: attempt) { await load() }
    }

    private func show(_ scan: Item) {
        push(NativePage { ItemPager(model: model, route: ItemRoute(kind: entity.kind, id: scan.id, title: scan.contentTitle(in: entity))) })
    }

    /// The values of a photo's last cards may come after its answer, so the list is read until they are there.
    private func load() async {
        error = nil
        for _ in 0..<15 {
            do throws(HMError) {
                let found = CardScan.together(try await model.client.items(entity).items, photo)
                guard !Task.isCancelled else { return }
                if found.isEmpty, scans != nil { dismiss(); return }
                scans = found
                guard found.contains(where: CardScan.late) else { return }
            } catch {
                if Task.isCancelled { return }
                if case .unauthenticated = error { model.expired() } else { self.error = SignInView.message(error) }
                return
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
}

/// One scan from its photo to its collection: again, which card, language and variant, the result.
struct CardScanPage: View {
    @Environment(Session.self) private var session
    @Environment(\.pushNativePage) private var push
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let entity: ViewEntity
    let title: String
    /// Replaced when the person takes the photo again: the page stays, the scan is a new one.
    @State private var id: String
    @State private var scan: Item?
    @State private var matches: [Item] = []
    @State private var chosen: Item?
    @State private var query = ""
    @State private var collections: [Choice]?
    @State private var busy = false
    @State private var error: String?
    @State private var attempt = 0
    /// The chosen card is not the right one: its other matches are on screen.
    @State private var picking = false
    @State private var aboutOpen = false
    private let lang = AppLanguage.code

    init(model: AppViewsModel, entity: ViewEntity, id: String, title: String) {
        (self.model, self.entity, self.title) = (model, entity, title)
        _id = State(initialValue: id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if busy { WorkProgress() }
                if let error {
                    Text(error).foregroundStyle(Theme.danger)
                    if scan == nil { Button(CardScan.Word.retry.text(in: lang)) { attempt += 1 }.buttonStyle(.bordered) }
                }
                if let scan { content(scan).disabled(busy) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .overlay { if scan == nil && error == nil { WorkProgress() } }
        .background(Theme.bg)
        .paperPageTitle(scan?.contentTitle(in: entity) ?? title)
        .appTheme(model.all.theme)
        .task(id: "\(id) \(attempt)") { await load() }
    }

    @ViewBuilder private func content(_ scan: Item) -> some View {
        switch CardScan.step(scan) {
        case .again:
            Text(scan["message"]?.string ?? "")
            CardCapture(model: model, entity: entity, lead: nil, made: replace)
            end(scan)
        case .pick: choose(scan)
        case .result:
            if picking { choose(scan) } else { result(scan) }
        case .message:
            Text(scan["message"]?.string ?? "")
            end(scan)
        }
    }

    // MARK: which card

    @ViewBuilder private func choose(_ scan: Item) -> some View {
        if let chosen {
            CardConfirm(model: model, card: chosen, action: action("match", "confirm"), lang: lang,
                        back: { self.chosen = nil }) { language, variant in
                Task { await confirm(chosen, ["language": .string(language), "variant": .string(variant)]) }
            }
            .id(chosen.id)
        } else {
            pick(scan)
        }
    }

    @ViewBuilder private func pick(_ scan: Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text((matches.isEmpty ? CardScan.Word.none : .which).text(in: lang)).font(.headline)
            if !picking, let message = scan["message"]?.string { Text(message).foregroundStyle(Theme.muted) }
        }
        ForEach(matches) { m in
            CardRow(client: model.client, card: m, lines: [m["line"]?.string, m["alongside"]?.string]) {
                if change == nil { chosen = m } else { Task { await confirm(m, [:]) } }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(CardScan.Word.searchLead.text(in: lang))
            HStack {
                TextField(CardScan.Word.searchHint.text(in: lang), text: $query)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().submitLabel(.search)
                    .onSubmit { Task { await find() } }
                Button(CardScan.Word.search.text(in: lang)) { Task { await find() } }.buttonStyle(.bordered)
            }
        }
        CardCapture(model: model, entity: entity, lead: .again, made: replace)
        if picking { Button(CardScan.Word.back.text(in: lang)) { picking = false }.buttonStyle(.bordered) } else { end(scan) }
    }

    // MARK: the confirmed card

    @ViewBuilder private func result(_ scan: Item) -> some View {
        let changing = scan["state"]?.string == "confirmed" ? change : nil
        CardPicture(client: model.client, card: scan)
        VStack(alignment: .leading, spacing: 4) {
            Text(scan["title"]?.string ?? "").font(.title2.weight(.semibold))
            Text([scan["set"]?.string, scan["number"]?.string,
                  changing == nil ? scan["language"]?.string.map { CardScan.language($0, in: lang) } : nil,
                  changing == nil ? scan["variant"]?.string.map { CardScan.variant($0, in: lang) } : nil].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(Theme.muted)
            ForEach(["alongside", "shown_as"], id: \.self) { key in
                if let line = scan[key]?.string { Text(line).foregroundStyle(Theme.muted) }
            }
        }
        if let changing {
            ActionRows {
                menu("language", scan, changing.form.first { $0.key == "language" }?.choices ?? [], changing) { CardScan.language($0, in: lang) }
                menu("variant", scan, CardScan.variants(scan, changing), changing) { CardScan.variant($0, in: lang) }
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            if let value = scan["value"]?.string { Text(value).font(.headline) }
            if let note = scan["value_note"]?.string { Text(note).font(.footnote).foregroundStyle(Theme.muted) }
        }
        if CardScan.folded(scan) {
            fold(.about, $aboutOpen) { facts(scan) }
        } else {
            facts(scan)
        }
        if let saved = scan["card"]?.string.flatMap(ItemURI.init) {
            Button { show(saved) } label: { Label(CardScan.Word.open.text(in: lang), systemImage: "archivebox") }
                .buttonStyle(AccentButtonStyle())
        } else if scan["state"]?.string == "confirmed", let collect = action(entity.kind, "collect") {
            collection(collect)
        }
        if let place = scan["place"], Geo(place) != nil, let field = entity.fields.first(where: { $0.key == "place" && $0.type == .geo }) {
            FieldRow(model: model, field: field, value: place)
        }
        if changing != nil {
            Button(CardScan.Word.other.text(in: lang)) { Task { await others() } }.buttonStyle(.bordered)
        }
        end(scan)
    }

    /// What the app took, with what else it could be behind it. The price follows the choice.
    private func menu(_ key: String, _ scan: Item, _ words: [String], _ change: ViewAction, shown: @escaping (String) -> String) -> some View {
        let now = scan[key]?.string ?? "", name = entity.fields.first { $0.key == key }?.title(in: lang) ?? key
        return Menu {
            Picker(name, selection: Binding(get: { now }, set: { word in if word != now { Task { await alter(change, scan, key, word) } } })) {
                ForEach(words, id: \.self) { Text(shown($0)).tag($0) }
            }
        } label: {
            HStack(spacing: 6) { Text(shown(now)); Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true) }
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(name).accessibilityValue(shown(now)).accessibilityIdentifier("hm.cards.\(key)")
    }

    private func fold(_ title: CardScan.Word, _ open: Binding<Bool>, @ViewBuilder _ content: @escaping () -> some View) -> some View {
        DisclosureGroup(isExpanded: open) {
            content().frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } label: {
            Text(title.text(in: lang)).font(.headline).foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .accessibilityIdentifier("hm.cards.fold.\(title)")
    }

    private func facts(_ scan: Item) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let text = scan["description"]?.string { Text(text) }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(["types", "height", "weight", "evolution"], id: \.self) { key in
                    if let word = scan[key]?.string {
                        Text((entity.fields.first { $0.key == key }?.title(in: lang) ?? key) + ": " + word)
                    }
                }
            }
        }
    }

    @ViewBuilder private func collection(_ collect: ViewAction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let collections, let own = collections.first, collections.count == 1 {
                // One child to choose from is no question, for a parent and a child alike.
                Button(CardScan.Word.mine.text(in: lang)) { Task { await add(collect, to: own.id) } }.buttonStyle(AccentButtonStyle())
            } else if let collections {
                Text(collect.label.text(in: lang)).font(.headline)
                if collections.isEmpty { Text(CardScan.Word.nobody.text(in: lang)).foregroundStyle(Theme.muted) }
                ActionRows {
                    ForEach(collections) { child in
                        Button(child.title) { Task { await add(collect, to: child.id) } }.buttonStyle(.bordered)
                    }
                }
            } else {
                Button(collect.label.text(in: lang)) { Task { await readCollections() } }.buttonStyle(AccentButtonStyle())
            }
        }
    }

    /// A saved scan has nothing left to end; its card stays in the collection either way.
    @ViewBuilder private func end(_ scan: Item) -> some View {
        if scan["state"]?.string != "saved", let delete = action(entity.kind, "delete") {
            Button(delete.label.text(in: lang), role: .destructive) { Task { await finish(delete, scan) } }.buttonStyle(.bordered)
        }
    }

    // MARK: requests

    private func action(_ kind: String, _ id: String) -> ViewAction? {
        model.all.entity(kind)?.actions.first { $0.id == id }
    }

    private var change: ViewAction? { CardScan.change(entity) }

    private var childFilter: ViewEntity.Filter? { CardScan.children(model.all.entities)?.filter }

    private func show(_ uri: ItemURI) {
        push(NativePage { ItemPager(model: model, route: ItemRoute(kind: uri.kind, id: uri.id, title: scan?["title"]?.string ?? "")) })
    }

    private func replace(_ fresh: Item) {
        if let photo = CardScan.photo(fresh) {
            push(NativePage { CardPhotoPage(model: model, entity: entity, photo: photo) })
            return
        }
        (matches, chosen, collections, query, error) = ([], nil, nil, "", nil)
        (picking, aboutOpen) = (false, false)
        scan = nil
        id = fresh.id
    }

    private func load() async {
        error = nil
        let wanted = id
        do throws(HMError) {
            let fresh = try await model.client.item(entity, wanted)
            let found = CardScan.hasMatches(fresh) ? try await guesses(wanted, nil) : []
            let rows = fresh["state"]?.string == "confirmed" ? await children() : nil
            guard !Task.isCancelled, wanted == id else { return }
            (scan, matches, collections) = (fresh, found, rows)
        } catch { if wanted == id { fail(error) } }
    }

    private func guesses(_ scan: String, _ q: String?) async throws(HMError) -> [Item] {
        guard let match = model.all.entity("match") else { return [] }
        return try await model.client.items(match, q: q, filters: ["scan": scan]).items
    }

    private func find() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        await run { () async throws(HMError) in matches = try await guesses(id, q.isEmpty ? nil : q) }
    }

    private func others() async {
        await run { () async throws(HMError) in
            matches = try await guesses(id, nil)
            (query, picking) = ("", true)
        }
    }

    private func alter(_ change: ViewAction, _ scan: Item, _ key: String, _ word: String) async {
        await run { () async throws(HMError) in
            let fresh = try await model.client.perform(change, scan.id, [key: .string(word)])
            self.scan = if let fresh { fresh } else { try await model.client.item(entity, id) }
        }
    }

    /// `values`: language and variant where HMCards asks for them; without them it takes the likely ones.
    private func confirm(_ match: Item, _ values: [String: JSONValue]) async {
        guard let confirm = action("match", "confirm") else { return }
        await run { () async throws(HMError) in
            _ = try await model.client.perform(confirm, match.id, values)
            let rows = await children()
            scan = try await model.client.item(entity, id)
            (chosen, collections, picking) = (nil, rows, false)
        }
    }

    /// Read with the confirmed card, so its button already says whose collection it is. Without an
    /// answer the button reads them when pressed.
    private func children() async -> [Choice]? {
        guard let filter = childFilter else { return nil }
        return try? await model.client.choices(filter)
    }

    private func readCollections() async {
        guard let filter = childFilter else { return }
        await run { () async throws(HMError) in collections = try await model.client.choices(filter) }
    }

    private func add(_ collect: ViewAction, to child: String) async {
        await run { () async throws(HMError) in try await save(collect, child) }
    }

    private func save(_ collect: ViewAction, _ child: String) async throws(HMError) {
        _ = try await model.client.perform(collect, id, ["child": .string(child)])
        // The new card reaches the child's tab with this sync.
        session.carried?.requestSync(app: model.app)
        scan = try await model.client.item(entity, id)
    }

    private func finish(_ delete: ViewAction, _ scan: Item) async {
        await run { () async throws(HMError) in
            _ = try await model.client.perform(delete, scan.id)
            model.removed.insert(AppViewsModel.key(entity.kind, scan.id))
            dismiss()
        }
    }

    /// One request at a time: a second tap would confirm or collect the card twice.
    private func run(_ work: () async throws(HMError) -> Void) async {
        guard !busy else { return }
        (busy, error) = (true, nil)
        defer { busy = false }
        do throws(HMError) { try await work() } catch { fail(error) }
    }

    private func fail(_ e: HMError) {
        if case .unauthenticated = e { model.expired(); return }
        if !Task.isCancelled { error = SignInView.message(e) }
    }
}

/// Take a photo with the camera, or choose one the phone holds. `made` gets the scan either made.
private struct CardCapture: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let lead: CardScan.Word?
    var squares = false
    /// Drawn as the round button over Search, with the app's tools below its own two rows.
    var corner: (() -> AnyView)?
    let made: (Item) -> Void
    @State private var choosing = false
    @Environment(\.appAccent) private var accent
    @Environment(\.onAccent) private var onAccent
    @State private var here = CardPlace()
    @State private var camera = false
    /// Read with `.current`: the file as it is stored, with the place the phone noted in it.
    @State private var pick: PhotosPickerItem?
    @State private var busy = false
    @State private var error: String?
    private let lang = AppLanguage.code

    var body: some View {
        Group { if let corner { button(corner) } else { rows } }
        .fullScreenCover(isPresented: $camera) {
            CardCamera { photo in
                camera = false
                if let photo { Task { await taken(photo) } } else { here.stop() }
            }
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $choosing, selection: $pick, matching: .images, preferredItemEncoding: .current)
        .onChange(of: pick) { _, item in
            guard let item else { return }
            pick = nil
            Task { await picked(item) }
        }
    }

    private func button(_ tools: @escaping () -> AnyView) -> some View {
        Menu {
            Section {
                if Self.hasCamera { Button(action: shoot) { Label(CardScan.Word.photo.text(in: lang), systemImage: "camera") } }
                Button { choosing = true } label: { Label(CardScan.Word.library.text(in: lang), systemImage: "photo.on.rectangle") }
            }
            tools()
        } label: {
            if busy { ProgressView().frame(width: 50, height: 50).background(.regularMaterial, in: Circle()) }
            else { FloatingIcon(label: "Scan a card", symbol: "camera", size: 50) }
        }
        .menuOrder(.fixed).tint(.primary).disabled(busy).accessibilityIdentifier("hm.cards.camera")
        .alert("Cannot read the photo", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {} message: { Text(error ?? "") }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let lead { Text(lead.text(in: lang)) }
            Group {
                if squares {
                    HStack(spacing: 12) {
                        Button(action: shoot) { CardSquare(text: CardScan.Word.photo.text(in: lang), symbol: "camera", fill: accent, ink: onAccent) }
                            .disabled(!Self.hasCamera)
                            .opacity(Self.hasCamera ? 1 : 0.4)
                        PhotosPicker(selection: $pick, matching: .images, preferredItemEncoding: .current) {
                            CardSquare(text: CardScan.Word.library.text(in: lang), symbol: "photo.on.rectangle", fill: Theme.hover, ink: .primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                } else {
                    ActionRows {
                        if Self.hasCamera {
                            Button(action: shoot) { Label(CardScan.Word.photo.text(in: lang), systemImage: "camera") }
                                .buttonStyle(AccentButtonStyle())
                        }
                        PhotosPicker(selection: $pick, matching: .images, preferredItemEncoding: .current) { Label(CardScan.Word.library.text(in: lang), systemImage: "photo.on.rectangle") }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .disabled(busy)
            if busy { WorkProgress(CardScan.Word.reading.text(in: lang)) }
            if let error { Text(error).foregroundStyle(Theme.danger) }
        }
    }

    private static var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    /// The place is looked for while the person aims, so the photo rarely waits for it.
    private func shoot() {
        if CardScan.create(entity)?.action.form.contains(where: { $0.key == "place" }) == true { here.start() }
        camera = true
    }

    private func taken(_ photo: UIImage) async {
        busy = true
        defer { busy = false }
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("photo.jpg")
        let written = await Task.detached { () -> Bool in
            guard let bytes = photo.jpegData(compressionQuality: 0.95) else { return false }
            return (try? bytes.write(to: file, options: .completeFileProtection)) != nil
        }.value
        let place = await here.found()
        guard written else { error = CardScan.Word.unreadable.text(in: lang); return }
        await send(file, place: place, in: folder)
    }

    private func picked(_ item: PhotosPickerItem) async {
        busy = true
        defer { busy = false }
        guard let file = try? await item.loadTransferable(type: PickedPicture.self) else {
            error = CardScan.Word.unreadable.text(in: lang); return
        }
        let folder = file.url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Where the picture was taken, never where the phone is now.
        await send(file.url, place: CardScan.place(of: file.url), in: folder)
    }

    private func send(_ photo: URL, place: String?, in folder: URL) async {
        error = nil
        let ready = folder.appendingPathComponent("card-\(UUID().uuidString).jpg")
        guard await Task.detached(operation: { CardScan.prepare(photo, to: ready) }).value else {
            error = CardScan.Word.unreadable.text(in: lang); return
        }
        do throws(HMError) { made(try await CardScan.send(ready, place: place, entity: entity, using: model.client)) }
        catch .unauthenticated { model.expired() }
        catch { self.error = SignInView.message(error) }
    }

    private static func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// The picture of a library photo, as it is stored. Asked for any file, the library hands a Live Photo
/// over as a bundle of picture and film, which no image reader opens.
private struct PickedPicture: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { PickedPicture(url: try PickedFile.copy($0.file)) }
    }
}

private struct CardSquare: View {
    let text: String
    let symbol: String
    let fill: Color
    let ink: Color

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 52)).accessibilityHidden(true)
            Text(text).font(.headline).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(8)
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .background(fill, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

/// Where the phone is while a card is photographed. It never holds a scan up: a refused permission or
/// no fix within two seconds sends the photo without a place.
@MainActor private final class CardPlace: NSObject, @preconcurrency CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var last: CLLocation?
    /// Permission may be given after the camera was closed; then nothing is looked for.
    private var looking = false

    func start() {
        (last, looking) = (nil, true)
        let manager = manager ?? CLLocationManager()
        self.manager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.startUpdatingLocation()
        default: break
        }
    }

    func stop() { looking = false; manager?.stopUpdatingLocation() }

    func found() async -> String? {
        defer { stop() }
        let end = ContinuousClock.now + .seconds(2)
        while last == nil, let manager, [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus), ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return last.flatMap { CardScan.place($0.coordinate.latitude, $0.coordinate.longitude) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if looking, [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) { manager.startUpdatingLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // The first answer can be an old one, from where the phone was before.
        if let fix = locations.last, fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSinceNow) < 120 { last = fix }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}

/// Nothing has a value until the person says which card, language and variant it is.
private struct CardConfirm: View {
    let model: AppViewsModel
    let card: Item
    let action: ViewAction?
    let lang: String
    let back: () -> Void
    let confirm: (String, String) -> Void
    @State private var language: String?
    @State private var variant: String?

    init(model: AppViewsModel, card: Item, action: ViewAction?, lang: String, back: @escaping () -> Void,
         confirm: @escaping (String, String) -> Void) {
        (self.model, self.card, self.action, self.lang, self.back, self.confirm) = (model, card, action, lang, back, confirm)
        _language = State(initialValue: card["language"]?.string)
    }

    var body: some View {
        CardPicture(client: model.client, card: card)
        VStack(alignment: .leading, spacing: 4) {
            Text(card["title"]?.string ?? "").font(.title2.weight(.semibold))
            ForEach(["line", "alongside"], id: \.self) { key in
                if let line = card[key]?.string { Text(line).foregroundStyle(Theme.muted) }
            }
        }
        choice("language", $language) { CardScan.language($0, in: lang) }
        VStack(alignment: .leading, spacing: 8) {
            choice("variant", $variant) { CardScan.variant($0, in: lang) }
            Text(CardScan.Word.variantHelp.text(in: lang)).font(.footnote).foregroundStyle(Theme.muted)
        }
        HStack {
            Button(action?.label.text(in: lang) ?? "") {
                if let language, let variant { confirm(language, variant) }
            }
            .buttonStyle(AccentButtonStyle())
            .disabled(action == nil || language == nil || variant == nil)
            Button(CardScan.Word.back.text(in: lang), action: back).buttonStyle(.bordered)
        }
    }

    private func choice(_ key: String, _ selected: Binding<String?>, shown: @escaping (String) -> String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.scanEntity?.fields.first { $0.key == key }?.title(in: lang) ?? key).foregroundStyle(Theme.muted)
            ActionRows {
                ForEach(action?.form.first { $0.key == key }?.choices ?? [], id: \.self) { word in
                    let on = selected.wrappedValue == word
                    Button { selected.wrappedValue = word } label: {
                        Label(shown(word), systemImage: on ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

private struct CardPicture: View {
    let client: AppClient
    let card: Item

    var body: some View {
        if let rel = card["picture"]?.string ?? card["thumb"]?.string {
            AuthImage(client: client, rel: rel, bare: true)
                .id(rel)
                .frame(maxWidth: 320)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(card["title"]?.string ?? "")
        }
    }
}

private struct CardRow: View {
    let client: AppClient
    let card: Item
    let lines: [String?]
    var width: CGFloat = 80
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Group {
                    if let rel = card["thumb"]?.string {
                        AuthImage(client: client, rel: rel, bare: true).id(rel)
                    } else {
                        Image(systemName: "photo").foregroundStyle(Theme.faint)
                    }
                }
                .frame(width: width)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(card["title"]?.string ?? "")
                    ForEach(lines.compactMap { $0 }.filter { !$0.isEmpty }, id: \.self) { line in
                        Text(line).font(.subheadline).foregroundStyle(Theme.muted)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.faint)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The plain camera: the document scanner crops to a page's edge, and a card's own frame looks like one.
private struct CardCamera: UIViewControllerRepresentable {
    let finished: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finished: (UIImage?) -> Void

        init(finished: @escaping (UIImage?) -> Void) { self.finished = finished }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finished(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finished(nil) }
    }
}
