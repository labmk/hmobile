import HMSDK
import SwiftUI

/// What HMArchive's Folders and Review share: what waits for an answer, how folders are shown, and what changed.
@MainActor @Observable final class ArchiveDesk {
    /// An HMArchive from before these screens for apps: its own pages stand in both sections.
    var webOnly = false
    var asks = 0
    var look = ArchiveLook()
    /// Goes up with every change, so each folder page that is open reads itself again.
    var changes = 0
    /// The path of the unsorted folder, while something is in it.
    var lost: String?
    /// It keeps one folder a year, which nobody chose either.
    func unsorted(_ path: String) -> Bool { lost.map { path == $0 || path.hasPrefix($0 + "/") } ?? false }
    /// The folder on the screen, where the tools make a new one; nil in the other sections.
    var place: String?
    /// The folder a new one is being named in, on a page and in the sheet over it.
    var naming: String?
    var namingInSheet: String?
    var cards: [Card] = []
    var reviewed = false
    var reviewError: String?
    var offline = false
    let reviewBars = FloatingState()

    /// One question of Review, and what became of it.
    struct Card: Identifiable {
        enum Ask { case document(ArchiveDocument), folder(ArchiveReview.NewFolder) }
        enum Answer: Equatable { case moved(String, rule: Bool), again, text }
        let ask: Ask
        var answer: Answer?
        var id: String { switch ask { case .document(let d): "d" + d.id; case .folder(let f): "f" + f.path } }
    }

    /// A new read of what waits. Answered cards keep their line until the person asks for a fresh page.
    func readReview(_ model: AppViewsModel, fresh: Bool = false) async {
        // The read goes on trying while HMC does not answer; the person is told meanwhile.
        let late = Task {
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            offline = true
        }
        defer { late.cancel() }
        do throws(HMError) {
            let got = try await model.client.archiveReview()
            let now = got.documents.map { Card(ask: .document($0)) } + got.folders.map { Card(ask: .folder($0)) }
            let answered = fresh ? [] : cards.filter { $0.answer != nil }
            let kept = Set(answered.map(\.id))
            var next = now.filter { !kept.contains($0.id) }
            for (i, c) in cards.enumerated() where c.answer != nil && !fresh { next.insert(c, at: min(i, next.count)) }
            cards = next; asks = got.count; reviewed = true; reviewError = nil; offline = false
        } catch .http(404, _) {
            webOnly = true
        } catch .unauthenticated {
            model.expired()
        } catch {
            guard !Task.isCancelled else { return }
            // Questions without a server cannot be answered: the page says so, whatever it showed before.
            if case .transport = error { offline = true } else { offline = false }
            reviewError = SignInView.message(error)
        }
    }

    func answered(_ id: String, _ answer: Card.Answer, asks: Int? = nil) {
        if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].answer = answer }
        if let asks { self.asks = asks }
        changes += 1
    }

    /// The same change tried again has the same key, so a lost answer does not do it twice.
    @ObservationIgnored private var keys: [String: String] = [:]
    func once<T>(_ what: String, _ run: (String) async throws(HMError) -> T) async throws(HMError) -> T {
        let key = keys[what] ?? UUID().uuidString
        keys[what] = key
        do throws(HMError) {
            let out = try await run(key)
            keys[what] = nil
            return out
        } catch {
            // A refusal is an answer. Only a silence is asked again under the same key.
            if case .transport = error {} else { keys[what] = nil }
            throw error
        }
    }
}

/// The Folders section, and with a path one folder of it on a page of its own (hmkit design/maui.md; mock-up
/// "HMArchive Folders and Review, native").
struct ArchiveFolderView: View {
    @Environment(Session.self) private var session
    @Environment(\.pushNativePage) private var push
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let host: FloatingHost
    let path: String
    @State private var bars = FloatingState()
    @State private var folder: ArchiveFolder?
    /// Read without the server: what was here last.
    @State private var old = false
    @State private var error: String?
    @State private var more = false
    @State private var query = ""
    @State private var found: ArchiveFound?
    @State private var findError: String?
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var note: String?
    @State private var working = false
    @State private var deleting = false
    @State private var moving: ArchiveMove?
    @AppStorage("archive.byDate") private var byDate = false

    private var desk: ArchiveDesk { model.archive }
    private var top: Bool { path.isEmpty }
    private var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var look: ArchiveLook { var l = desk.look; l.byDate = byDate; return l }
    private struct Ask: Hashable { let look: ArchiveLook, changes: Int }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !words.isEmpty { results } else { page }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(TuckOnScroll(state: bars))
        .background(Theme.bg.ignoresSafeArea())
        .refreshable { await load() }
        .accessibilityIdentifier("hm.archive.folder")
        .modifier(FloatingBars(host: host, state: bars, subtitle: context, overPictures: false, ruled: true,
                               canSelect: !top && !old && folder?.documents.isEmpty == false && words.isEmpty,
                               selection: selection, query: old ? nil : $query, noun: translated("archive"),
                               corner: old ? nil : host.corner, hasOptions: folder != nil && !old,
                               filtered: look.narrowed, back: top ? nil : { dismiss() }) { options })
        .task(id: Ask(look: look, changes: desk.changes)) { await load() }
        .task(id: words) { await find() }
        .onAppear { desk.place = path }
        .onChange(of: selecting) { _, on in if !on { picked = []; note = nil } }
        .modifier(ArchiveNaming(model: model, path: path) { shelf in open(shelf.path, shelf.name) })
        .confirmationDialog(picked.count == 1 ? translated("Delete this document?") : translated("Delete \(picked.count) documents?"),
                            isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await trash() } }
        } message: { Text("It stays in the archive's trash for 30 days.") }
        .sheet(item: $moving) { ArchiveMoveSheet(model: model, move: $0).appTheme(model.all.theme) }
    }

    private var context: String {
        if old { return translated("Offline, what was here last") }
        guard let folder else { return top ? translated("All folders") : ArchivePath.words(ArchivePath.parent(path)) }
        if top { return translated("All folders") }
        let above = ArchivePath.words(ArchivePath.parent(path))
        // The number first: beside Select there is not always room for both.
        return ArchiveRow.count(folder.total) + (above.isEmpty ? "" : " · " + above)
    }

    @ViewBuilder private var page: some View {
        if let folder {
            if let about = folder.about, !about.isEmpty { Text(about).font(.subheadline).foregroundStyle(Theme.muted) }
            if !folder.folders.isEmpty, !selecting {
                ArchiveCard { ForEach(folder.folders) { f in row(f) } }
            }
            if !folder.documents.isEmpty {
                ArchiveCard(title: folder.folders.isEmpty || selecting ? nil : "In this folder") {
                    ForEach(folder.documents) { d in row(d, in: folder.documents) }
                    if folder.next != nil {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                            .task(id: folder.next) { await loadMore() }
                    }
                }
            } else if look.narrowed, !top {
                Text("Nothing here fits the options.").foregroundStyle(Theme.muted)
            } else if folder.folders.isEmpty, !top {
                Text("Nothing in this folder yet.").foregroundStyle(Theme.muted)
            }
            if top, let lost = folder.lost {
                ArchiveCard(title: "Not in a folder") {
                    ArchiveRow(symbol: "folder", title: translated("Unsorted"), line: ArchiveRow.count(lost.total) + (lost.asks ?? 0 > 0 ? ", " + translated("answer them in Review") : ""),
                               id: "lost") { lost.asks ?? 0 > 0 ? host.section.wrappedValue = "review" : open(lost.path, translated("Unsorted")) }
                }
            }
            if top, folder.folders.isEmpty, folder.lost == nil, folder.documents.isEmpty {
                ContentUnavailableView("No folders yet", systemImage: "folder", description: Text("Upload a document, or make the first folder from the tools."))
            }
        } else if let error {
            ContentUnavailableView("This folder cannot be read", systemImage: "wifi.exclamationmark", description: Text(error))
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private func row(_ f: ArchiveShelf) -> some View {
        ArchiveRow(symbol: "folder", title: f.name, line: ArchiveRow.count(f.total), id: "folder." + f.path) { open(f.path, f.name) }
    }

    private func row(_ d: ArchiveDocument, in all: [ArchiveDocument], line: String? = nil) -> some View {
        ArchiveRow(symbol: "doc.text", title: d.title, line: line ?? ArchiveRow.line(d), picked: selecting ? picked.contains(d.id) : nil, id: "document." + d.id) {
            if selecting { picked.formSymmetricDifference([d.id]); note = nil }
            else { push(ArchiveRow.page(model, d, in: all)) }
        }
    }

    private func open(_ path: String, _ name: String) {
        var inner = FloatingHost(title: name, sections: [], section: host.section, account: host.account, tools: host.tools)
        inner.corner = AnyView(ToolsCorner(host: inner))
        push(NativePage { ArchiveFolderView(model: model, host: inner, path: path).appTheme(model.all.theme) })
    }

    // MARK: options

    @ViewBuilder private var options: some View {
        Picker("Order", selection: $byDate) {
            Text("By name").tag(false)
            Text("By date").tag(true)
        }
        .pickerStyle(.inline).labelsHidden()
        if let folder {
            narrow("Person", all: "Any person", folder.persons, \.person)
            narrow("Kind", all: "Any kind", folder.kinds, \.kind)
        }
    }

    @ViewBuilder private func narrow(_ title: LocalizedStringKey, all: LocalizedStringKey, _ choices: [String], _ key: WritableKeyPath<ArchiveLook, String>) -> some View {
        if !choices.isEmpty {
            Picker(title, selection: Binding(get: { desk.look[keyPath: key] }, set: { desk.look[keyPath: key] = $0 })) {
                Text(all).tag("")
                ForEach(choices, id: \.self) { Text($0.prefix(1).uppercased() + $0.dropFirst()).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
    }

    // MARK: reading

    private var key: String { model.client.base.absoluteString + "|" + model.app + "|folder|" + path }

    private func load() async {
        // The read goes on trying while HMC does not answer; the person gets the copy meanwhile.
        let late = Task {
            guard folder == nil, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            await showKept()
        }
        defer { late.cancel() }
        do throws(HMError) {
            var got = try await model.client.archiveFolder(path, look: look)
            // As far down as the person had read, so a change does not throw them back to the first page.
            while let next = got.next, got.documents.count < (folder?.documents.count ?? 0) {
                let rest = try await model.client.archiveFolder(path, look: look, after: next)
                got.documents += rest.documents; got.next = rest.next
            }
            folder = got; old = false; error = nil; desk.asks = got.asks
            if top { desk.lost = got.lost?.path ?? desk.lost }
            picked.formIntersection(got.documents.map(\.id))
            if !look.narrowed, let item = Item.keeping(got) { model.warm?.lists.put(key, items: [item], next: nil) }
        } catch .http(404, _) where top {
            desk.webOnly = true
        } catch .http(404, _) {
            folder = nil; error = translated("The folder is not there any more.")
        } catch .unauthenticated {
            model.expired()
        } catch {
            guard !Task.isCancelled else { return }
            if await !showKept() { self.error = SignInView.message(error) }
        }
    }

    @discardableResult private func showKept() async -> Bool {
        if folder == nil { folder = await model.warm?.lists.get(key)?.items.first?.decoded(ArchiveFolder.self) }
        guard !Task.isCancelled, folder != nil else { return Task.isCancelled }
        folder?.next = nil
        old = true; selecting = false; query = ""; error = nil
        return true
    }

    private func loadMore() async {
        guard !more, let next = folder?.next else { return }
        more = true
        defer { more = false }
        guard let rest = try? await model.client.archiveFolder(path, look: look, after: next), folder?.next == next else { return }
        folder?.documents += rest.documents
        folder?.next = rest.next
    }

    // MARK: search

    @ViewBuilder private var results: some View {
        if let findError {
            Text(findError).foregroundStyle(Theme.muted)
        } else if let found {
            if found.isEmpty { ContentUnavailableView.search(text: words) }
            if !found.folders.isEmpty {
                ArchiveCard(title: "Folders") {
                    ForEach(found.folders) { f in
                        let above = ArchivePath.words(ArchivePath.parent(f.path))
                        ArchiveRow(symbol: "folder", title: f.name, line: (above.isEmpty ? "" : above + " · ") + ArchiveRow.count(f.total), id: "folder." + f.path) { open(f.path, f.name) }
                    }
                }
            }
            if !found.names.isEmpty {
                ArchiveCard(title: "Names and senders") { ForEach(found.names) { d in row(d, in: found.names, line: ArchiveRow.placed(d, unsorted: desk.unsorted(d.folder ?? ""))) } }
            }
            if !found.texts.isEmpty {
                ArchiveCard(title: "In the text") { ForEach(found.texts) { d in row(d, in: found.texts, line: d.snippet) } }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private func find() async {
        guard !words.isEmpty else { found = nil; findError = nil; return }
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
        do throws(HMError) {
            let got = try await model.client.archiveFind(words)
            guard !Task.isCancelled else { return }
            found = got; findError = nil
        } catch .unauthenticated { model.expired() } catch {
            guard !Task.isCancelled else { return }
            if case .transport = error { findError = translated("The search waits for the connection.") } else { findError = SignInView.message(error) }
        }
    }

    // MARK: several at once

    private var selection: FloatingSelection? {
        guard let folder else { return nil }
        let all = !folder.documents.isEmpty && picked.count == folder.documents.count
        return FloatingSelection(on: $selecting, count: picked.count, all: all, toggleAll: {
            picked = all ? [] : Set(folder.documents.map(\.id)); note = nil
        }, actions: AnyView(actions(folder)))
    }

    private func actions(_ folder: ArchiveFolder) -> some View {
        VStack(spacing: 8) {
            if let note {
                Text(note).font(.footnote).foregroundStyle(Theme.danger).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityIdentifier("hm.archive.note")
            }
            HStack(spacing: 10) {
                Button { move(folder) } label: { FloatingText(text: translated("Move")) }.accessibilityIdentifier("hm.archive.move")
                if folder.send, picked.count == 1, let id = picked.first {
                    Button { send(id) } label: { FloatingText(text: translated("Send to")) }.accessibilityIdentifier("hm.archive.send")
                }
                Spacer(minLength: 0)
                Button { note = nil; deleting = true } label: { FloatingIcon(label: "Delete", symbol: "trash", size: 50) }.accessibilityIdentifier("hm.archive.delete")
            }
            .frame(height: 50)
            .disabled(picked.isEmpty || working).opacity(picked.isEmpty || working ? 0.5 : 1)
        }
    }

    private func move(_ folder: ArchiveFolder) {
        note = nil
        let docs = folder.documents.filter { picked.contains($0.id) }
        guard let first = docs.first else { return }
        let name = docs.count == 1 ? first.title : ArchiveRow.count(docs.count)
        moving = ArchiveMove(name: name, document: docs.count == 1 ? first.id : nil, sender: first.sender, from: path) { to throws(HMError) in
            let ids = docs.map(\.id)
            let out = try await desk.once("move " + ids.joined(separator: ",") + to) { key throws(HMError) in try await model.client.archiveMove(ids, to: to, key: key) }
            settle(out)
        }
    }

    private func trash() async {
        working = true
        defer { working = false }
        let ids = picked.sorted()
        do throws(HMError) {
            settle(try await desk.once("trash " + ids.joined(separator: ",")) { key throws(HMError) in try await model.client.archiveTrash(ids, key: key) })
        } catch .unauthenticated { session.expired() } catch { note = ArchiveRow.refusal(error) }
    }

    /// What was refused stays picked, with the reason.
    private func settle(_ out: ArchiveOutcome) {
        picked.subtract(out.done)
        folder?.documents.removeAll { out.done.contains($0.id) }
        for id in out.done { model.removed.insert(AppViewsModel.key("item", id)) }
        desk.asks = out.asks
        desk.changes += 1
        if out.refused.isEmpty { selecting = false } else {
            note = translated("\(out.refused.count) not done.") + (out.refused.first?.message.map { " " + $0 } ?? "")
        }
    }

    private func send(_ id: String) {
        guard let uri = ItemURI.make(app: model.app, kind: "item", id: id)?.raw,
              var url = URLComponents(url: model.client.base, resolvingAgainstBaseURL: true) else { return }
        url.path = "/_hmc/send/new"
        url.queryItems = [URLQueryItem(name: "uri", value: uri)]
        if let url = url.url { push(NativePage { MountedWebPage(title: translated("Send to"), url: url, reuseWebView: false) }) }
    }
}

// MARK: rows

/// Rows on paper, under a heading where one is needed.
struct ArchiveCard<Rows: View>: View {
    var title: LocalizedStringKey?
    @ViewBuilder let rows: () -> Rows
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader) }
            // The last row's line falls outside.
            LazyVStack(spacing: 0) { rows() }.padding(.bottom, -1)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
                .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }
}

struct ArchiveRow: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.appInk) private var ink
    let symbol: String, title: String, line: String
    /// Whether it is picked, while documents are being picked.
    var picked: Bool?
    var leads = true
    let id: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                if let picked {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(picked ? ink : Theme.muted).accessibilityHidden(true)
                }
                Image(systemName: symbol).font(.body).foregroundStyle(ink).frame(width: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary).lineLimit(2)
                    if !line.isEmpty { Text(line).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2) }
                }
                Spacer(minLength: 0)
                if picked == nil, leads { Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true) }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Divider().padding(.leading, 52) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked == true ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("hm.archive." + id)
    }

    static func count(_ n: Int) -> String { n == 1 ? translated("1 document") : translated("\(n) documents") }

    static func day(_ d: ArchiveDocument) -> String? {
        guard let s = d.date, let on = ItemDate(s), on.month > 0, on.day > 0 else { return d.date }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: on.year, month: on.month, day: on.day)).map { EuropeanFormat.string($0, .dayMonthYear) }
    }
    static func line(_ d: ArchiveDocument) -> String { [d.sender, day(d)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
    static func placed(_ d: ArchiveDocument, unsorted: Bool) -> String { [d.sender, unsorted ? translated("Unsorted") : d.folder.map(ArchivePath.words)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }

    /// A document's own page, which pages through the list it was opened from.
    static func page(_ model: AppViewsModel, _ d: ArchiveDocument, in all: [ArchiveDocument]) -> NativePage {
        NativePage {
            ItemPager(model: model, route: ItemRoute(kind: "item", id: d.id, title: d.title, ids: all.map(\.id)))
                .environment(\.contentInputs, ContentInputs(app: model.app, client: model.client, views: model.all))
        }
    }

    /// Nothing here waits in an outbox, so a missing connection says so in plain words.
    static func refusal(_ e: HMError) -> String {
        if case .transport = e { return translated("HMC does not answer. This needs the connection; nothing is kept to be sent later.") }
        return SignInView.message(e)
    }
}

/// The name of a new folder, asked by the page it will stand on.
struct ArchiveNaming: ViewModifier {
    let model: AppViewsModel
    let path: String
    var asked: ReferenceWritableKeyPath<ArchiveDesk, String?> = \.naming
    let made: (ArchiveShelf) -> Void
    @State private var name = ""
    @State private var failed: String?

    func body(content: Content) -> some View {
        content
            .alert(path.isEmpty ? translated("New folder") : translated("New folder in \(ArchivePath.words(path))"),
                   isPresented: .init(get: { model.archive[keyPath: asked] == path }, set: { if !$0, model.archive[keyPath: asked] == path { model.archive[keyPath: asked] = nil } })) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) { name = "" }
                Button("Make") { let n = name; name = ""; Task { await make(n) } }
            }
            .alert("The folder was not made", isPresented: .init(get: { failed != nil }, set: { if !$0 { failed = nil } })) { Button("OK") {} } message: { Text(failed ?? "") }
    }

    private func make(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do throws(HMError) {
            let shelf = try await model.archive.once("folder \(path)/\(name)") { key throws(HMError) in try await model.client.archiveNewFolder(in: path, name: name, key: key) }
            model.archive.changes += 1
            made(shelf)
        } catch .unauthenticated { model.expired() } catch { failed = ArchiveRow.refusal(error) }
    }
}
