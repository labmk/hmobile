import HMSDK
import SwiftUI

/// HMArchive's Review: one card for each document without a folder, and for the text of each new folder.
struct ArchiveReviewView: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let host: FloatingHost
    @State private var moving: ArchiveMove?
    @State private var busy: String?
    @State private var notes: [String: String] = [:]
    @State private var texts: [String: String] = [:]
    @FocusState private var writing: String?

    private var desk: ArchiveDesk { model.archive }
    private var context: String {
        if desk.offline { return translated("Offline") }
        return desk.asks == 0 ? desk.reviewed ? translated("Nothing to answer") : translated("Review") : translated("\(desk.asks) to answer")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if desk.offline {
                    ContentUnavailableView("Review waits for the connection", systemImage: "wifi.exclamationmark",
                                           description: Text("An answer moves the document at once, so it needs HMC. Nothing is lost meanwhile."))
                } else if let error = desk.reviewError, desk.cards.isEmpty {
                    ContentUnavailableView("Review is unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if !desk.reviewed {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    if desk.cards.isEmpty {
                        ContentUnavailableView("Nothing to answer", systemImage: "checkmark.circle", description: Text("Everything found its folder."))
                    }
                    ForEach(desk.cards) { card in
                        if let answer = card.answer { done(card, answer) } else { question(card) }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 24)
            .animation(.snappy(duration: 0.25), value: desk.cards.map(\.answer))
        }
        .modifier(TuckOnScroll(state: desk.reviewBars))
        .background(Theme.bg.ignoresSafeArea())
        .refreshable { await desk.readReview(model, fresh: true) }
        .accessibilityIdentifier("hm.archive.review")
        .modifier(FloatingBars(host: host, state: desk.reviewBars, subtitle: context, overPictures: false, ruled: true,
                               searchElsewhere: { host.searching?.wrappedValue = true; host.section.wrappedValue = "folders" }, corner: desk.offline ? nil : host.corner) {})
        .task { await desk.readReview(model) }
        .onAppear { desk.place = nil }
        .sheet(item: $moving) { ArchiveMoveSheet(model: model, move: $0).appTheme(model.all.theme) }
    }

    // MARK: a question

    @ViewBuilder private func question(_ card: ArchiveDesk.Card) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch card.ask {
            case .document(let d):
                Button { open(d) } label: {
                    HStack(spacing: 12) {
                        thumb(d)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.title).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(3)
                            Text(d.unread ? d.problem.flatMap { $0.isEmpty ? nil : $0 } ?? translated("It could not be read")
                                 : d.sender.flatMap { $0.isEmpty ? nil : $0 } ?? translated("Sender not found"))
                                .font(.subheadline).foregroundStyle(Theme.muted).lineLimit(3)
                            if let day = ArchiveRow.day(d) { Text(day).font(.subheadline).foregroundStyle(Theme.muted) }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true)
                    }
                    .multilineTextAlignment(.leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("hm.archive.ask." + d.id)
                buttons {
                    if d.unread {
                        main("Read again", "again." + d.id) { again(card, d) }
                        other("Open", "open." + d.id) { open(d) }
                    } else if let near = d.likely {
                        main("Into \(ArchivePath.words(near))", "into." + d.id) { answer(card, d, near) }
                        other("Other folder", "other." + d.id) { choose(card, d) }
                    } else {
                        main("Choose a folder", "other." + d.id) { choose(card, d) }
                    }
                }
            case .folder(let f):
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.title2).foregroundStyle(Theme.muted).frame(width: 44).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("New folder: \(ArchivePath.words(f.path))").font(.body.weight(.semibold))
                        Text("Which documents belong there?").font(.subheadline).foregroundStyle(Theme.muted)
                    }
                }
                .accessibilityElement(children: .combine)
                TextField("For example: plants, tools and garden bills", text: .init(get: { texts[f.path] ?? f.text }, set: { texts[f.path] = $0 }), axis: .vertical)
                    .lineLimit(2...6).focused($writing, equals: f.path)
                    .padding(10).background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.faint.opacity(0.6)))
                    .accessibilityLabel(Text("Which documents belong in \(ArchivePath.words(f.path))"))
                    .accessibilityIdentifier("hm.archive.text." + f.path)
                buttons {
                    main("Use this text", "use." + f.path) { use(card, f) }
                        .disabled((texts[f.path] ?? f.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let note = notes[card.id] { Text(note).font(.footnote).foregroundStyle(Theme.danger).accessibilityIdentifier("hm.archive.note") }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
        .disabled(busy != nil).opacity(busy == card.id ? 0.5 : 1)
    }

    /// Side by side where both words fit, else one under the other.
    private func buttons<B: View>(@ViewBuilder _ b: @escaping () -> B) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { b() }
            VStack(alignment: .leading, spacing: 10) { b() }
        }
    }
    private func main(_ title: LocalizedStringKey, _ id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).lineLimit(2).padding(.vertical, 5) }.buttonStyle(AccentButtonStyle()).frame(minHeight: 44)
            .accessibilityIdentifier("hm.archive." + id)
    }
    private func other(_ title: LocalizedStringKey, _ id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.body.weight(.medium)).lineLimit(2).padding(.horizontal, 14).padding(.vertical, 11)
                .background(Theme.hover, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).frame(minHeight: 44).accessibilityIdentifier("hm.archive." + id)
    }

    @ViewBuilder private func thumb(_ d: ArchiveDocument) -> some View {
        Group {
            if let rel = d.picture { AuthImage(client: model.client, rel: rel + "?size=200", fill: true) }
            else { Image(systemName: "doc").font(.title3).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.hover) }
        }
        .frame(width: 52, height: 68).clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.faint.opacity(0.4), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    // MARK: an answer

    private func done(_ card: ArchiveDesk.Card, _ answer: ArchiveDesk.Card.Answer) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.muted).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                switch card.ask {
                case .document(let d):
                    Text(d.title).font(.body.weight(.semibold)).lineLimit(2)
                    if case .moved(let to, let rule) = answer {
                        Text(rule ? translated("Now in \(ArchivePath.words(to)). The next one from \(d.sender ?? "") goes there by itself.") : translated("Now in \(ArchivePath.words(to))."))
                            .font(.subheadline).foregroundStyle(Theme.muted)
                    } else { Text("Is being read again.").font(.subheadline).foregroundStyle(Theme.muted) }
                case .folder(let f):
                    Text(ArchivePath.words(f.path)).font(.body.weight(.semibold))
                    Text("Documents that fit the text go there from now on.").font(.subheadline).foregroundStyle(Theme.muted)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hm.archive.done." + card.id)
            Spacer(minLength: 0)
            if case .document(let d) = card.ask, case .moved = answer {
                Button { choose(card, d) } label: { Text("Change").font(.body.weight(.medium)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    .foregroundStyle(Theme.accentText).padding(.vertical, -8)
                    .accessibilityIdentifier("hm.archive.change." + d.id)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.faint.opacity(0.5)))
    }

    private func open(_ d: ArchiveDocument) {
        let all: [ArchiveDocument] = desk.cards.compactMap { if case .document(let d) = $0.ask { d } else { nil } }
        push(ArchiveRow.page(model, d, in: all))
    }

    private func choose(_ card: ArchiveDesk.Card, _ d: ArchiveDocument) {
        var from: String?
        if case .moved(let to, _)? = card.answer { from = to }
        moving = ArchiveMove(name: d.title, document: d.id, sender: d.sender, from: from) { to throws(HMError) in try await move(card, d, to) }
    }

    private func answer(_ card: ArchiveDesk.Card, _ d: ArchiveDocument, _ to: String) {
        run(card) { () throws(HMError) in try await move(card, d, to) }
    }

    private func move(_ card: ArchiveDesk.Card, _ d: ArchiveDocument, _ to: String) async throws(HMError) {
        let out = try await desk.once("move \(d.id) \(to)") { key throws(HMError) in try await model.client.archiveMove([d.id], to: to, key: key) }
        if let left = out.refused.first { throw .http(409, left.message ?? translated("The document was not moved.")) }
        notes[card.id] = nil
        desk.answered(card.id, .moved(to, rule: d.sender.map { out.rule?.contains($0) == true } ?? false), asks: out.asks)
    }

    private func again(_ card: ArchiveDesk.Card, _ d: ArchiveDocument) {
        run(card) { () throws(HMError) in
            try await desk.once("again " + d.id) { key throws(HMError) in try await model.client.archiveReadAgain(d.id, key: key) }
            desk.answered(card.id, .again)
            await desk.readReview(model)
        }
    }

    private func use(_ card: ArchiveDesk.Card, _ f: ArchiveReview.NewFolder) {
        writing = nil
        let text = (texts[f.path] ?? f.text).trimmingCharacters(in: .whitespacesAndNewlines)
        run(card) { () throws(HMError) in
            try await desk.once("about \(f.path) \(text)") { key throws(HMError) in try await model.client.archiveAbout(f.path, text: text, key: key) }
            desk.answered(card.id, .text)
            await desk.readReview(model)
        }
    }

    private func run(_ card: ArchiveDesk.Card, _ work: @escaping () async throws(HMError) -> Void) {
        guard busy == nil else { return }
        busy = card.id; notes[card.id] = nil
        Task {
            defer { busy = nil }
            do throws(HMError) { try await work() } catch .unauthenticated { model.expired() } catch { notes[card.id] = ArchiveRow.refusal(error) }
        }
    }
}

// MARK: choosing a folder

/// What is being moved, and how.
struct ArchiveMove: Identifiable {
    let id = UUID()
    let name: String
    /// One document, whose sender has a likeliest folder.
    var document: String?
    var sender: String?
    /// Where it stands, which is no place to move it to.
    var from: String?
    /// An HMArchive without folders for apps: its form takes a path.
    var older: (() -> Void)?
    let run: (String) async throws(HMError) -> Void
}

/// Every folder to tap through, instead of a path to type: the likely one and those used last stand first.
struct ArchiveMoveSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let move: ArchiveMove
    @State private var choices: ArchiveChoices?
    @State private var error: String?
    @State private var path = ""
    @State private var query = ""
    @State private var note: String?
    @State private var working = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { dismiss() } label: { FloatingIcon(label: "Cancel", symbol: "xmark") }.buttonStyle(.plain).accessibilityIdentifier("hm.archive.move.cancel")
                VStack(alignment: .leading, spacing: 0) {
                    Text("Move to").font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(move.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
                        TextField("Find a folder", text: $query).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                            .accessibilityIdentifier("hm.archive.find")
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted).frame(width: 44, height: 44).contentShape(Rectangle()) }
                                .padding(.trailing, -12).accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 14).frame(minHeight: 46).background(Theme.raised, in: Capsule())
                    if let choices { list(choices) }
                    else if let error { ContentUnavailableView("The folders cannot be read", systemImage: "wifi.exclamationmark", description: Text(error)) }
                    else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
            .animation(nil, value: path)
        }
        .background(Theme.bg.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let note { Text(note).font(.footnote).foregroundStyle(Theme.danger).accessibilityIdentifier("hm.archive.move.note") }
                Button { Task { await go() } } label: {
                    Text(target.map { translated("Move to \(ArchivePath.words($0))") } ?? (path.isEmpty ? translated("Choose a folder") : translated("It is in this folder")))
                        .lineLimit(2).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(AccentButtonStyle()).disabled(target == nil || working)
                .accessibilityIdentifier("hm.archive.move.go")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background { Theme.bg.ignoresSafeArea().overlay(alignment: .top) { Divider() } }
        }
        .interactiveDismissDisabled(working)
        .task { await load() }
        .modifier(ArchiveNaming(model: model, path: path, asked: \.namingInSheet) { shelf in
            choices?.folders.append(shelf)
            pick(shelf.path)
        })
    }

    private var target: String? { path.isEmpty || path == move.from ? nil : path }
    private var words: String { query.trimmingCharacters(in: .whitespaces) }

    @ViewBuilder private func list(_ c: ArchiveChoices) -> some View {
        if !words.isEmpty {
            let hits = c.named(words)
            if hits.isEmpty { Text("No folder has this name.").foregroundStyle(Theme.muted) }
            else { ArchiveCard { ForEach(hits.prefix(60)) { row($0.path) } } }
        } else if path.isEmpty {
            if let near = c.likely {
                ArchiveCard(title: "Likely") {
                    row(near, line: [ArchivePath.words(ArchivePath.parent(near)), move.sender.map { translated("like others from \($0)") } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            }
            let recent = c.recent.filter { $0 != c.likely && $0 != move.from }
            if !recent.isEmpty { ArchiveCard(title: "Used last") { ForEach(recent, id: \.self) { row($0) } } }
            ArchiveCard(title: "All folders") { ForEach(c.inside("")) { shelf($0) } }
            create("New folder")
        } else {
            Button { pick(ArchivePath.parent(path)) } label: {
                Label(path.contains("/") ? ArchivePath.words(ArchivePath.parent(path)) : translated("All folders"), systemImage: "chevron.backward")
                    .font(.body.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.accentText).accessibilityIdentifier("hm.archive.move.up")
            let inside = c.inside(path)
            if inside.isEmpty { Text("No folders inside.").foregroundStyle(Theme.muted) }
            else { ArchiveCard { ForEach(inside) { shelf($0) } } }
            create("New folder here")
        }
    }

    private func shelf(_ f: ArchiveShelf) -> some View {
        ArchiveRow(symbol: "folder", title: f.name, line: ArchiveRow.count(f.total), id: "to." + f.path) { pick(f.path) }
    }
    private func row(_ p: String, line: String? = nil) -> some View {
        let above = ArchivePath.words(ArchivePath.parent(p))
        return ArchiveRow(symbol: "folder", title: ArchivePath.name(p), line: line ?? (above.isEmpty ? translated("Top folder") : above), leads: false, id: "to." + p) { pick(p) }
    }
    private func create(_ title: LocalizedStringKey) -> some View {
        Button { model.archive.namingInSheet = path } label: { Label(title, systemImage: "folder.badge.plus").font(.body.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Theme.accentText).accessibilityIdentifier("hm.archive.move.new")
    }

    private func pick(_ p: String) { path = p; query = ""; note = nil }

    private func load() async {
        do throws(HMError) {
            var got = try await model.client.archiveChoices(document: move.document)
            // What is unsorted is moved out of its folder, not into it.
            got.folders.removeAll { model.archive.unsorted($0.path) }
            choices = got
        }
        catch .http(404, _) where move.older != nil { dismiss(); move.older?() }
        catch .unauthenticated { model.expired() } catch { self.error = ArchiveRow.refusal(error) }
    }

    private func go() async {
        guard let target, !working else { return }
        working = true; note = nil
        defer { working = false }
        do throws(HMError) { try await move.run(target); dismiss() }
        catch .unauthenticated { dismiss(); model.expired() } catch { note = ArchiveRow.refusal(error) }
    }
}
