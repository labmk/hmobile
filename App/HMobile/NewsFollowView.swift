import HMSDK
import SwiftUI

/// What the Follow section shows, and what its bars say.
@MainActor @Observable final class NewsFollowModel {
    /// The server's answer: feeds to choose from and what may be changed.
    var page: NewsFollow?
    var threads: [NewsThread] = []
    var rules: [NewsRule] = []
    var loaded = false
    /// An HMNews from before this section for apps: its own page stands here.
    var webOnly = false
    var error: String?
    let bars = FloatingState()

    var context: String {
        guard loaded else { return "" }
        guard page != nil else { return translated("Offline, what was here last") }
        var bits = [translated("\(threads.count) threads"),
                    translated("\(rules.count) rules")]
        if let page, page.admin { bits.append(NewsFollowList.feeds(page.feeds.count)) }
        return bits.joined(separator: ", ")
    }

    func load(_ model: AppViewsModel) async {
        // The read goes on trying while HMC does not answer; the person gets the copy meanwhile.
        let late = Task {
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            await showKept(model)
        }
        defer { late.cancel() }
        do throws(HMError) {
            let got = try await model.client.newsFollow()
            page = got; threads = got.threads; rules = got.rules; loaded = true; error = nil
        } catch .http(404, _) {
            webOnly = true
        } catch .unauthenticated {
            model.expired()
        } catch {
            guard !Task.isCancelled else { return }
            if await !showKept(model), !loaded { self.error = SignInView.message(error) }
        }
    }

    /// The carried copy, to read: without the server nothing can be changed.
    @discardableResult private func showKept(_ model: AppViewsModel) async -> Bool {
        let t = await Self.kept(NewsThread.self, "thread", model), r = await Self.kept(NewsRule.self, "rule", model)
        guard !Task.isCancelled else { return true }
        // What stands here already stays, but cannot be changed either.
        page = nil
        threads = t ?? threads.map(\.readOnly); rules = r ?? rules.map(\.readOnly)
        guard t != nil && r != nil || loaded else { return false }
        loaded = true; error = nil
        return true
    }

    private static func kept<T: Decodable>(_ type: T.Type, _ kind: String, _ model: AppViewsModel) async -> [T]? {
        guard let entity = model.all.entity(kind), let items = try? await model.client.allItems(entity) else { return nil }
        func place(_ item: Item) -> Double { if case .number(let n)? = item["order"] { n } else { 0 } }
        return items.sorted { place($0) < place($1) }.compactMap { $0.decoded(type) }
    }
}

/// A form of the section, and where it was opened from.
enum NewsForm: Identifiable {
    case thread(NewsThread), rule(NewsRule)
    /// Filled in from a topic: Follow, and Mute.
    case follow(topic: String), mute(topic: String)
    var id: String {
        switch self {
        case .thread(let t): "thread/" + t.id
        case .rule(let r): "rule/" + r.id
        case .follow(let t): "follow/" + t
        case .mute(let t): "mute/" + t
        }
    }
    var kind: String { switch self { case .thread, .follow: "thread"; case .rule, .mute: "rule" } }
    /// The web's page for it, where HMNews has no routes for apps.
    var web: String {
        switch self {
        case .thread(let t): t.id.isEmpty ? "threads/new" : "threads/\(t.id)/edit"
        case .rule(let r): r.id.isEmpty ? "rules/new" : "rules/" + r.id
        case .follow(let t): "threads/new?topic=" + t
        case .mute(let t): "rules/new?topic=" + t
        }
    }
}

/// Threads, rules and, for an administrator, the way to the feeds (hmkit design/maui.md; mock-up "HMNews Follow, native").
struct NewsFollowList: View {
    @Environment(Session.self) private var session
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let follow: NewsFollowModel
    @State private var removing: Removal?
    @State private var failed: String?

    struct Removal { let kind: String, id: String, name: String }

    var body: some View {
        List {
            if let error = follow.error {
                ContentUnavailableView("Follow is unavailable", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if !follow.loaded {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else {
                Section("Threads") {
                    if follow.threads.isEmpty { Text("A thread is a tab beside Now with the news you choose.").foregroundStyle(.secondary) }
                    ForEach(follow.threads) { t in
                        row(t.name, Self.summary(t), household: t.household, editable: t.editable, id: "thread." + t.id,
                            remove: .init(kind: "thread", id: t.id, name: t.name)) { model.newsForm = .thread(t) }
                    }
                }
                Section("Rules") {
                    if follow.rules.isEmpty { Text("A rule alerts you to a subject, or hides it from News.").foregroundStyle(.secondary) }
                    ForEach(follow.rules) { r in
                        row(r.name, Self.summary(r), household: r.household, editable: r.editable, id: "rule." + r.id,
                            remove: .init(kind: "rule", id: r.id, name: r.name)) { model.newsForm = .rule(r) }
                    }
                }
                if let page = follow.page, page.admin {
                    Section("Feeds") {
                        web("All feeds", Self.feeds(page), "feeds")
                        web("Send to apps", translated("Events, regulations and deals go to their app"), "rules/routes")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .modifier(TuckOnScroll(state: follow.bars))
        .refreshable { await follow.load(model) }
        .accessibilityIdentifier("hm.news.follow")
        .confirmationDialog(removing.map { translated("Remove \($0.name)?") } ?? "", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { r in
            Button(r.kind == "thread" ? "Remove thread" : "Remove rule", role: .destructive) { Task { await remove(r) } }
        } message: { r in Text(Self.removal(r.kind)) }
        .alert("Not removed", isPresented: .init(get: { failed != nil }, set: { if !$0 { failed = nil } })) { Button("OK") {} } message: { Text(failed ?? "") }
    }

    private func row(_ name: String, _ line: String, household: Bool, editable: Bool, id: String, remove: Removal, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary)
                    Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
                Spacer(minLength: 0)
                if household {
                    Text("Household").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.5)))
                }
                if editable { Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Not `disabled`: what cannot be changed is still there to be read.
        .allowsHitTesting(editable)
        .accessibilityRemoveTraits(editable ? [] : .isButton)
        .accessibilityIdentifier("hm.news." + id)
        .swipeActions { if editable { Button("Remove", role: .destructive) { removing = remove }.tint(.red) } }
    }

    private func web(_ title: LocalizedStringKey, _ line: String, _ path: String) -> some View {
        Button {
            push(NativePage { MountedWebPage(title: "HMNews", url: model.client.base.appendingPathComponent(path), reuseWebView: false) })
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(line).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func remove(_ r: Removal) async {
        do throws(HMError) {
            try await model.client.removeNews(r.kind, id: r.id)
            await follow.load(model)
        } catch .unauthenticated { session.expired() } catch { failed = SignInView.message(error) }
    }

    static func removal(_ kind: String) -> LocalizedStringKey {
        kind == "thread" ? "The tab and its feed address go. No article is removed." : "Its feed stops and its alerts go with it."
    }

    // MARK: a line for each

    static func summary(_ t: NewsThread) -> String {
        var bits: [String] = []
        if !t.any.isEmpty { bits.append(NewsWords.join(t.any)) }
        else if t.feeds.isEmpty { bits.append(translated("Every article")) }
        if !t.none.isEmpty { bits.append(translated("without \(NewsWords.join(t.none))")) }
        if !t.feeds.isEmpty { bits.append(t.feeds) }
        return (bits + [days(t.days)]).joined(separator: " · ")
    }

    static func summary(_ r: NewsRule) -> String {
        let does = [(r.alert, translated("Alert")), (r.mute, translated("Mute")), (r.feed, translated("Feed"))].filter(\.0).map(\.1)
        var bits = [does.joined(separator: ", ")]
        if !r.about.isEmpty { bits.append(translated("about \(r.about)")) }
        if !r.any.isEmpty { bits.append(NewsWords.join(r.any)) }
        if !r.all.isEmpty { bits.append(translated("all of \(NewsWords.join(r.all))")) }
        if !r.none.isEmpty { bits.append(translated("without \(NewsWords.join(r.none))")) }
        if !r.feeds.isEmpty { bits.append(r.feeds) }
        if r.heat > 0 { bits.append(translated("from heat \(NewsRule.number(r.heat))")) }
        if bits.count == 1 { bits.append(translated("every topic")) }
        return bits.joined(separator: " · ")
    }

    static func days(_ n: Int) -> String { n == 1 ? translated("24 hours") : translated("\(n) days") }

    static func feeds(_ n: Int) -> String { translated("\(n) feeds") }

    private static func feeds(_ page: NewsFollow) -> String {
        let bad = page.feeds.count { $0.trouble == true }
        return feeds(page.feeds.count) + (bad == 0 ? "" : ", " + translated("\(bad) without an answer"))
    }
}

/// The plus over Follow.
struct NewsFollowAdd: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let admin: Bool

    var body: some View {
        Menu {
            Section {
                Button { model.newsForm = .thread(.init()) } label: { Label("New thread", systemImage: "tag") }
                Button { model.newsForm = .rule(.init()) } label: { Label("New rule", systemImage: "bell") }
            }
            if admin {
                Section {
                    page(translated("Add a feed"), "dot.radiowaves.up.forward", "feeds/new")
                    page(translated("Import and export"), "arrow.up.arrow.down", "feeds/opml")
                }
            }
        } label: { FloatingIcon(label: "Add", symbol: "plus", size: 50) }
            .menuOrder(.fixed).tint(.primary).accessibilityIdentifier("photo-create")
    }

    private func page(_ title: String, _ symbol: String, _ path: String) -> some View {
        Button {
            push(NativePage { MountedWebPage(title: title, url: model.client.base.appendingPathComponent(path), reuseWebView: false) })
        } label: { Label(title, systemImage: symbol) }
    }
}

/// One form in a sheet. It brings what it needs, since a topic and the tools open it too.
struct NewsFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let form: NewsForm
    var known: NewsFollow?
    var saved: () -> Void = {}
    @State private var page: NewsFollow?
    @State private var thread: NewsThread?
    @State private var rule: NewsRule?
    @State private var webOnly = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if webOnly, let url = URL(string: model.client.base.absoluteString + (model.client.base.absoluteString.hasSuffix("/") ? "" : "/") + form.web) {
                    MountedWebPage(title: form.kind == "thread" ? translated("Thread") : translated("Rule"), url: url, reuseWebView: false)
                        .toolbar { PaperHeaderItem(placement: .topBarLeading) { Button("Close") { saved(); dismiss() } } }
                } else if let page, let thread {
                    NewsThreadForm(model: model, page: page, start: thread, done: done)
                } else if let page, let rule {
                    NewsRuleForm(model: model, page: page, start: rule, done: done)
                } else {
                    Group {
                        if let error { ContentUnavailableView("The form did not open", systemImage: "wifi.exclamationmark", description: Text(error)) }
                        else { ProgressView() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg)
                    .toolbar {
                        PaperHeaderItem(placement: .topBarLeading) {
                            Button { dismiss() } label: { Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("Cancel")
                        }
                    }
                }
            }
        }
        .task { await load() }
    }

    private func done() { saved(); dismiss() }

    private func load() async {
        guard page == nil else { return }
        do throws(HMError) {
            let got: NewsFollow = if let known { known } else { try await model.client.newsFollow() }
            switch form {
            case .thread(let t): thread = t
            case .rule(let r): rule = r
            case .follow(let topic): thread = try await model.client.newsForms(topic: topic).thread
            case .mute(let topic): rule = try await model.client.newsForms(topic: topic).rule
            }
            page = got
        } catch .http(404, _) { webOnly = true } catch .unauthenticated { model.expired() } catch { self.error = SignInView.message(error) }
    }
}

/// What both forms share: Cancel, Save, the matches at the lower edge and Remove.
private struct NewsFormFrame: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let model: AppViewsModel
    let kind: String, id: String, title: LocalizedStringKey
    let look: [String: JSONValue], body_: [String: JSONValue]
    let valid: Bool, changed: Bool
    @Binding var removing: Bool
    let done: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    /// The keyboard is up: with the largest text, titles would leave the form no room.
    @State private var keyboard = false
    @State private var tried: NewsTry?
    @State private var trouble: String?
    @State private var saving = false
    @State private var failed: String?
    @State private var leaving = false
    /// One save has one key: the same form sent again after a lost answer is answered, not repeated.
    @State private var attempt: (body: [String: JSONValue], key: String)?

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden).background(Theme.bg)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { tray }
            .paperHeaderTitle(title)
            .toolbar {
                PaperHeaderItem(placement: .topBarLeading) {
                    Button { if changed { leaving = true } else { dismiss() } } label: { Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44) }
                        .accessibilityLabel("Cancel")
                }
                PaperHeaderItem(placement: .topBarTrailing) {
                    Button("Save") { Task { await save() } }.buttonStyle(AccentButtonStyle()).disabled(!valid || saving)
                        .accessibilityIdentifier("hm.news.save")
                }
            }
            .interactiveDismissDisabled(changed)
            .confirmationDialog("Discard the changes?", isPresented: $leaving, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
            }
            .confirmationDialog(kind == "thread" ? "Remove this thread?" : "Remove this rule?", isPresented: $removing, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { Task { await remove() } }
            } message: { Text(NewsFollowList.removal(kind)) }
            .alert("Not saved", isPresented: .init(get: { failed != nil }, set: { if !$0 { failed = nil } })) { Button("OK") {} } message: { Text(failed ?? "") }
            .task(id: look) { await tryIt() }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(headline).font(.body.weight(.semibold)).accessibilityIdentifier("hm.news.matches")
                Spacer()
                if let left = tried?.left, left > 0, trouble == nil { Text("\(left) left out").foregroundStyle(.secondary) }
            }
            // Two lines whatever there is to say, so the form above does not jump while the person types.
            ForEach(0..<(keyboard && textSize.isAccessibilitySize ? 0 : 2), id: \.self) { i in
                Text(lines.indices.contains(i) ? lines[i] : " ").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background { Theme.bg.ignoresSafeArea(edges: .bottom).overlay(alignment: .top) { Divider() } }
        .accessibilityElement(children: .contain)
    }

    private var headline: String {
        if trouble != nil { return translated("Matches are unavailable") }
        guard let tried else { return translated("Looking for matches") }
        if tried.waiting == true { return translated("The sentence cannot be judged now") }
        if kind == "rule" { return translated("\(tried.count) matches in 24 hours") }
        return translated("\(tried.count) matches now")
    }

    private var lines: [String] {
        if let trouble { return [trouble] }
        guard let tried else { return [] }
        if tried.waiting == true { return [translated("The rule can be saved and starts when the model answers.")] }
        return tried.matches.isEmpty ? [translated("Nothing of this time matches.")] : tried.matches.prefix(2).map(\.title)
    }

    private func tryIt() async {
        // A person who types is not asked for after every letter.
        if tried != nil || trouble != nil { guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return } }
        do throws(HMError) {
            let got = try await model.client.tryNews(kind, look)
            guard !Task.isCancelled else { return }
            tried = got; trouble = nil
        } catch .unauthenticated { model.expired() } catch {
            guard !Task.isCancelled else { return }
            if case .transport = error { trouble = translated("No connection. The form can be saved when it is back.") } else { trouble = SignInView.message(error) }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        if attempt?.body != body_ { attempt = (body_, UUID().uuidString.lowercased()) }
        do throws(HMError) {
            try await model.client.saveNews(kind, id: id, body_, key: attempt!.key)
            done()
        } catch .unauthenticated { model.expired() } catch .transport {
            failed = translated("There is no connection. The form stays open, so you can save it later.")
        } catch { failed = SignInView.message(error) }
    }

    private func remove() async {
        do throws(HMError) {
            try await model.client.removeNews(kind, id: id)
            done()
        } catch .unauthenticated { model.expired() } catch { failed = SignInView.message(error) }
    }
}

/// What stands in the word fields and was not confirmed: it counts all the same, so Save right after it loses nothing.
private struct NewsTyping { var any = "", all = "", none = "" }

private struct NewsThreadForm: View {
    let model: AppViewsModel
    let page: NewsFollow
    let start: NewsThread
    let done: () -> Void
    @State private var draft: NewsThread
    @State private var typing = NewsTyping()
    @State private var removing = false

    init(model: AppViewsModel, page: NewsFollow, start: NewsThread, done: @escaping () -> Void) {
        self.model = model; self.page = page; self.start = start; self.done = done
        _draft = State(initialValue: start)
    }

    private var whole: NewsThread {
        var d = draft
        d.any = NewsWords.adding(typing.any, to: d.any); d.none = NewsWords.adding(typing.none, to: d.none)
        return d
    }

    var body: some View {
        Form {
            Section { TextField("Name", text: $draft.name).accessibilityIdentifier("hm.news.name") }
            Section("Any of these words") { NewsWordsField(words: $draft.any, typed: $typing.any, id: "any") }
            Section("None of these words") { NewsWordsField(words: $draft.none, typed: $typing.none, id: "none") }
            Section("Looks back") {
                Picker("Looks back", selection: $draft.days) { ForEach(page.days, id: \.self) { Text(NewsFollowList.days($0)).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
                    .listRowInsets(.init()).listRowBackground(Color.clear)
            }
            Section {
                NewsFeedsRow(feeds: page.feeds, chosen: $draft.feedIDs)
                if page.admin { Toggle("For the household", isOn: $draft.household) }
            } footer: { if page.admin { Text("Everyone gets the tab; only admins change it.") } }
            if !start.id.isEmpty { Section { Button("Remove thread", role: .destructive) { removing = true } } }
        }
        .modifier(NewsFormFrame(model: model, kind: "thread", id: start.id, title: start.id.isEmpty ? "New thread" : "Edit thread", look: whole.look,
                                body_: whole.body, valid: whole.valid, changed: whole != start, removing: $removing, done: done))
    }
}

private struct NewsRuleForm: View {
    let model: AppViewsModel
    let page: NewsFollow
    let start: NewsRule
    let done: () -> Void
    @State private var draft: NewsRule
    @State private var typing = NewsTyping()
    @State private var removing = false

    init(model: AppViewsModel, page: NewsFollow, start: NewsRule, done: @escaping () -> Void) {
        self.model = model; self.page = page; self.start = start; self.done = done
        _draft = State(initialValue: start)
    }

    private var whole: NewsRule {
        var d = draft
        d.any = NewsWords.adding(typing.any, to: d.any); d.all = NewsWords.adding(typing.all, to: d.all); d.none = NewsWords.adding(typing.none, to: d.none)
        return d
    }

    var body: some View {
        Form {
            Section { TextField("Name", text: $draft.name).accessibilityIdentifier("hm.news.name") }
            Section("What it does") {
                does("Alert", "A badge in HMC when a match burns", $draft.alert)
                does("Mute", "Matches leave News", $draft.mute)
                does("Feed", "Its own RSS address, at home only", $draft.feed)
            }
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("About")
                    TextField("One sentence about the subject", text: $draft.about, axis: .vertical).font(.subheadline).lineLimit(1...4)
                        .accessibilityIdentifier("hm.news.about")
                        .onChange(of: draft.about) { _, s in if s.count > 300 { draft.about = String(s.prefix(300)) } }
                }
                NavigationLink { words } label: { LabeledContent("Words", value: wordCount) }
                NewsFeedsRow(feeds: page.feeds, chosen: $draft.feedIDs)
                Stepper(value: $draft.heat, in: 0...100, step: 0.5) { LabeledContent("From heat", value: NewsRule.number(draft.heat)) }
            } header: { Text("What it matches") } footer: { Text("With several of these, a topic has to fit them all.") }
            if page.admin { Section { Toggle("For the household", isOn: $draft.household) } footer: { Text("Everyone gets its feed, alerts and mute; only admins change it.") } }
            if !start.id.isEmpty { Section { Button("Remove rule", role: .destructive) { removing = true } } }
        }
        .modifier(NewsFormFrame(model: model, kind: "rule", id: start.id, title: !start.id.isEmpty ? "Edit rule" : start.mute ? "Mute" : "New rule", look: whole.look,
                                body_: whole.body, valid: whole.valid, changed: whole != start, removing: $removing, done: done))
    }

    private var wordCount: String {
        let n = whole.any.count + whole.all.count + whole.none.count
        return n == 0 ? translated("None") : String(n)
    }

    private func does(_ title: LocalizedStringKey, _ line: LocalizedStringKey, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 1) { Text(title); Text(line).font(.subheadline).foregroundStyle(.secondary) }
        }
    }

    private var words: some View {
        Form {
            Section("Any of these words") { NewsWordsField(words: $draft.any, typed: $typing.any, id: "any") }
            Section("All of these words") { NewsWordsField(words: $draft.all, typed: $typing.all, id: "all") }
            Section("None of these words") { NewsWordsField(words: $draft.none, typed: $typing.none, id: "none") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .paperHeaderTitle(translated("Words"))
    }
}

/// Which feeds count: none chosen is every feed.
private struct NewsFeedsRow: View {
    let feeds: [NewsFollow.Feed]
    @Binding var chosen: [String]

    var body: some View {
        NavigationLink {
            List {
                Section {
                    line("Every feed", chosen.isEmpty) { chosen = [] }
                }
                Section {
                    ForEach(feeds) { f in
                        line(LocalizedStringKey(stringLiteral: f.title), chosen.contains(f.id)) {
                            // By number, as the server answers it: put back as it was is no change.
                            if let at = chosen.firstIndex(of: f.id) { chosen.remove(at: at) }
                            else { chosen = (chosen + [f.id]).sorted { (Int($0) ?? 0) < (Int($1) ?? 0) } }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .paperHeaderTitle(translated("Feeds"))
        } label: {
            LabeledContent("Feeds", value: chosen.isEmpty ? translated("Every feed") : translated("\(chosen.count) chosen"))
        }
        .accessibilityIdentifier("hm.news.feeds")
    }

    private func line(_ title: LocalizedStringKey, _ on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Theme.accentText) }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Words one by one: a tap takes one away, Return or a comma adds the one being typed.
private struct NewsWordsField: View {
    @Binding var words: [String]
    @Binding var typed: String
    let id: String
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !words.isEmpty {
                FlowRow(spacing: 8) {
                    ForEach(words, id: \.self) { w in
                        Button { words.removeAll { $0 == w } } label: {
                            HStack(spacing: 8) {
                                Text(w).fontWeight(.medium).lineLimit(1)
                                Image(systemName: "xmark").font(.footnote).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).frame(minHeight: 44)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(w)")
                    }
                }
            }
            TextField("Add a word", text: $typed)
                .frame(minHeight: 44)
                .focused($focused).submitLabel(.done).autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityIdentifier("hm.news.words." + id)
                .onSubmit { if add() { focused = true } }
                .onChange(of: typed) { _, s in if s.contains(",") { add() } }
                .onChange(of: focused) { _, on in if !on { add() } }
        }
        .padding(.vertical, 4)
    }

    @discardableResult private func add() -> Bool {
        let any = !typed.trimmingCharacters(in: .whitespaces).isEmpty
        words = NewsWords.adding(typed, to: words)
        typed = ""
        return any
    }
}

/// Side by side, and on the next line where the room ends.
private struct FlowRow: Layout {
    var spacing: CGFloat = 8

    private func place(_ width: CGFloat, _ subviews: Subviews) -> (CGSize, [CGRect]) {
        var at = CGPoint.zero, line: CGFloat = 0, frames: [CGRect] = []
        for v in subviews {
            var size = v.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if at.x > 0, at.x + size.width > width { at = CGPoint(x: 0, y: at.y + line + spacing); line = 0 }
            frames.append(CGRect(origin: at, size: size))
            at.x += size.width + spacing; line = max(line, size.height)
        }
        return (CGSize(width: width, height: at.y + line), frames)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(proposal.width ?? 320, subviews).0 }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, f) in zip(subviews, place(bounds.width, subviews).1) {
            v.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: .init(f.size))
        }
    }
}
