import AVKit
import HMSDK
import ImageIO
import MapKit
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// The detail of an item and its neighbours (M3 parity, D): the list it was opened from, paged
/// left and right, loaded page by page as the person swipes. The title is the pager's, since
/// every page of a paged `TabView` would otherwise set the bar at once.
struct ItemPager: View {
    let model: AppViewsModel
    let route: ItemRoute
    @State private var selection: String
    @State private var titles: [String: String] = [:]

    init(model: AppViewsModel, route: ItemRoute) {
        self.model = model
        self.route = route
        _selection = State(initialValue: route.id)
    }

    /// A route from a ref, a search hit or the map's pin has no list: it is one page.
    private var ids: [String] { route.ids.contains(route.id) ? route.ids : [route.id] }

    var body: some View {
        if let trip = model.tripEntity, trip.kind == route.kind {
            TripPage(model: model, entity: trip, id: route.id, title: route.title)
        } else if let scan = model.scanEntity, scan.kind == route.kind {
            CardScanPage(model: model, entity: scan, id: route.id, title: route.title)
        } else if let entity = model.all.entity(route.kind) {
            Group {
                if ids.count == 1 {
                    page(entity, route.id)
                } else {
                    TabView(selection: $selection) {
                        ForEach(ids, id: \.self) { page(entity, $0).tag($0) }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .paperPageTitle(titles[selection] ?? (selection == route.id ? route.title : selection))
            // A pushed screen takes the stack's environment (HMC home's), not AppHost's.
            .appTheme(model.all.theme)
            .modifier(GalleryProbeViewer())
            .onAppear {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-hmCarriedProbe") {
                    NSLog("HM_CARRIED_ROUTE pager %@ %@", route.kind, route.id)
                }
                #endif
            }
        }
    }

    private func page(_ entity: ViewEntity, _ id: String) -> some View {
        ItemDetailView(model: model, entity: entity, id: id, title: id == route.id ? route.title : id) {
            titles[id] = $0
        }
    }
}

/// One item, native (M3, contract 1.13 §13): every field the detail carries, labelled in the
/// household language, and the entity's actions as a bar of buttons. A bool an action sets is a
/// one-tap toggle; a form action opens the settings form over the action's fields, prefilled
/// from the item; a DELETE asks first and takes no form. A 403 is how an action this person lacks
/// shows, since the views are the same for everyone. `inline` draws the entity's edit form in
/// the detail itself, with Save, instead of behind a button (the tree's card sheet, operator
/// 2026-10-24). Pulled down past its top, a detail closes (hmobile#55): the pull to refresh it
/// replaced reloaded a page that was loaded on open anyway.
struct ItemDetailView: View {
    @Environment(\.pushNativePage) private var push
    @Environment(\.appInk) private var ink
    @Environment(Session.self) private var session
    @Environment(Uploads.self) private var uploads
    @Environment(\.dismiss) private var dismiss
    @Environment(\.growSheet) private var growSheet
    let model: AppViewsModel
    let entity: ViewEntity
    let id: String
    let title: String
    var inline = false
    let onTitle: (String) -> Void
    @State private var item: Item?
    @State private var error: String?
    @State private var readAttempt = UUID()
    @State private var form: ViewAction?
    /// HMArchive's Move: folders to tap, not a path to type.
    @State private var moving: ArchiveMove?
    @State private var eventForm: LinkedEventForm?
    @State private var fieldForm: FieldEdit?
    @State private var deleting: Deletion?
    @State private var deletionStatus: String?
    @State private var refused: String?
    @State private var viewing: Viewed?
    @State private var keyboard = false
    @State private var pendingPerson: String?
    /// The largest image this page has drawn: what Share sends.
    @State private var largest: UIImage?
    /// A word for a moment after Save to Photos or an action ("Saved", "Done"); while a save
    /// runs, the bar's button is off.
    @State private var toast: String?
    @State private var toastID = UUID()
    @State private var saving = false
    /// One item mutation at a time. Declared actions can take up to a minute.
    @State private var running: String?
    /// Counts what was changed on an item this page names: the names are read again.
    @State private var refsRead = 0

    /// One field of a booking, edited alone (hmobile#442).
    private struct FieldEdit: Identifiable {
        let action: ViewAction
        let key: String
        let title: String
        var id: String { key }
    }

    private struct EventTarget {
        let entity: ViewEntity
        let id: String
        let series: Bool
        var task: Bool { entity.kind == "task" }
    }

    private struct LinkedEventForm: Identifiable {
        let target: EventTarget
        let event: Item
        let action: ViewAction
        let field: Setting
        /// The row's own words, which HMBI sends in the household's language; an input's are English only.
        let title: String
        var id: String { field.key }

        var allDayZone: TimeZone? {
            guard event["all_day"]?.bool == true, ["start", "end"].contains(field.key),
                  let start = event["start"]?.string else { return nil }
            if start.hasSuffix("Z") { return TimeZone(secondsFromGMT: 0) }
            let offset = String(start.suffix(6))
            guard offset.first == "+" || offset.first == "-", offset.dropFirst(3).first == ":",
                  let hours = Int(offset.dropFirst().prefix(2)), let minutes = Int(offset.suffix(2)) else { return nil }
            return TimeZone(secondsFromGMT: (hours * 60 + minutes) * 60 * (offset.first == "-" ? -1 : 1))
        }
    }

    struct EventRepeatForm: View {
        @Environment(Session.self) private var session
        let field: Setting
        let ruleField: Setting?
        let event: Item
        let series: Bool
        let save: ([String: JSONValue]) async throws(HMError) -> Void
        @State private var choice: String
        @State private var rule: String
        @State private var saving = false
        @State private var error: String?

        init(field: Setting, ruleField: Setting?, event: Item, series: Bool,
             save: @escaping ([String: JSONValue]) async throws(HMError) -> Void) {
            self.field = field; self.ruleField = ruleField; self.event = event
            self.series = series; self.save = save
            _choice = State(initialValue: event["repeat"]?.string ?? "never")
            _rule = State(initialValue: event["rule"]?.string ?? "")
        }

        static func title(_ choice: String) -> String { ChoiceWords.of(choice, key: "repeat") ?? choice }

        private var changes: [String: JSONValue] {
            var values: [String: JSONValue] = [:]
            if choice != (event["repeat"]?.string ?? "never") { values["repeat"] = .string(choice) }
            if choice == "custom", ruleField != nil {
                let cleaned = rule.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned != (event["rule"]?.string ?? "") { values["rule"] = .string(cleaned) }
            }
            return values
        }

        var body: some View {
            List {
                Section {
                    Picker("Repeats", selection: $choice) {
                        ForEach(field.choices ?? [], id: \.self) { Text(Self.title($0)).tag($0) }
                    }
                    .accessibilityIdentifier("hm.calendar.repeat.choice")
                    if choice == "custom", let ruleField {
                        TextField(ruleField.label, text: $rule)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("hm.calendar.repeat.rule")
                    }
                } footer: {
                    if series { Text("Changes apply to the entire series.") }
                    // Done moves a repeating task to its next date, which it has only with a first one.
                    if event.values.keys.contains("completed"), choice != "never", event["due"]?.string == nil {
                        Text("Add a due date too, so the task has a next one.")
                    }
                    if choice == "custom", let help = ruleField?.help { Text(help) }
                }
                if let error { Section { Text(error).foregroundStyle(Theme.danger) } }
            }
            .toolbar {
                PaperHeaderItem(placement: .confirmationAction) {
                    Button("Save") { Task { await submit() } }
                        .disabled(saving || changes.isEmpty ||
                                  (choice == "custom" && rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            .workIndicator(saving, translated("Saving"))
            .interactiveDismissDisabled(saving)
        }

        private func submit() async {
            let values = changes
            guard !saving, !values.isEmpty else { return }
            saving = true
            error = nil
            defer { saving = false }
            do throws(HMError) { try await save(values) }
            catch .unauthenticated { session.expired() }
            catch { self.error = SignInView.message(error) }
        }
    }

    private struct Deletion {
        let action: ViewAction
        var event: EventTarget?
        /// Leaves one date of the series out instead: the event's edit and what it sends.
        var skip: (action: ViewAction, values: [String: JSONValue])?

        func label(in language: String) -> String {
            if let event, !event.task { return event.series ? translated("Delete series") : translated("Delete event") }
            return action.label.text(in: language)
        }
    }

    private struct Viewed: Identifiable {
        let rel: String
        var id: String { rel }
    }

    private static var notYours: String { translated("Not allowed: this action is not yours to take on this item.") }

    /// An action that only sets one toggled bool: the toggle, not a button or a form.
    private func toggleOnly(_ a: ViewAction) -> Bool {
        a.form.count == 1 && Marks.toggles(entity).contains { $0.field.key == a.form[0].key }
    }

    /// The form drawn in place when `inline`: the first form action that is not a delete or a toggle.
    private var edit: ViewAction? {
        inline ? entity.itemActions(for: item ?? Item(id: id, values: [:])).first { !$0.isDelete && $0.prepare == nil && !$0.form.isEmpty && !toggleOnly($0) } : nil
    }

    private var financeMonth: Bool { model.product == "hmfin" && entity.kind == "month" }
    private var finance: Bool { model.product == "hmfin" }
    private var financeBooking: Bool { finance && entity.kind == "txn" }
    private var newsTopic: Bool { model.product == "hmnews" && entity.kind == "topic" }

    /// A booking has no Edit button: its fields are tapped, and its notes are a row of the page.
    private var booking: Bool { model.product == "hmtrip" && entity.kind == "record" }
    private func bookingEdit(_ item: Item) -> ViewAction? {
        booking ? entity.itemActions(for: item).first { $0.id.hasPrefix("edit") && $0.method == "PATCH" && !$0.form.isEmpty } : nil
    }
    private func bookingNote(_ item: Item) -> ViewAction? {
        booking ? entity.itemActions(for: item).first { $0.id == "note" && $0.method == "POST" && !$0.form.isEmpty } : nil
    }

    var body: some View {
        // A VStack, not `safeAreaInset`: a page of the pager's `TabView` never drew the inset.
        VStack(spacing: 0) {
            // No cards: pictures, videos and lines straight on the page, the pictures from edge
            // to edge ("less archaic, no rounded squares as background").
            details.listStyle(.plain)
            if let item, !financeMonth, !newsTopic, !finance || !entity.itemActions(for: item).isEmpty {
                actionFeedback
                // The keyboard's own bar lies over the last row of a wrapped one and takes its taps.
                if !keyboard { bar(item) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            // Only this page's own fields: redrawing it under an open form takes the form's focus away.
            if form == nil, fieldForm == nil, eventForm == nil { keyboard = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
        .background(Theme.bg)
        .fullScreenCover(item: $viewing, onDismiss: {
            if let id = pendingPerson { pendingPerson = nil; push(model.mediaPersonPage(id)) }
        }) { shown in
            ImageViewer(client: model.client, rel: shown.rel,
                        footer: item?["who"].flatMap { value in
                            model.mediaPeopleEntity == nil ? nil : AnyView(MediaPeopleChips(model: model, value: value, open: { id in
                                pendingPerson = id; viewing = nil
                            }).frame(maxWidth: .infinity, alignment: .leading).padding().background(Theme.bg))
                        })
        }
        .onChange(of: item) { _, it in
            // A story's page opens with its headline, so the bar says what kind of page it is.
            if let it { onTitle(newsTopic ? entity.title.text(in: model.lang) : it.contentTitle(in: entity)) }
        }
        .alert(deleting.map { $0.label(in: model.lang) + "?" } ?? "",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { deletion in
            Button("Cancel", role: .cancel) { deleting = nil }
            if let skip = deletion.skip, let event = deletion.event {
                Button("Only this date") { Task { await leaveOut(skip.action, skip.values, of: event) } }
            }
            Button(deletion.label(in: model.lang), role: .destructive) { Task { await delete(deletion) } }
        } message: { deletion in
            let name = item?.contentTitle(in: entity) ?? title
            let why = deletion.skip != nil ? translated("This event repeats. Skip only this date, or delete the whole series.")
                : deletion.event?.series == true ? translated("Every occurrence in this series will be deleted.")
                : translated("This cannot be undone here.")
            Text(verbatim: name.isEmpty ? why : name + "\n" + why)
        }
        .alert("HMFoto deletion", isPresented: Binding(get: { deletionStatus != nil }, set: { if !$0 { deletionStatus = nil } })) {
            Button("OK") { dismiss() }
        } message: { Text(deletionStatus ?? "") }
        .onChange(of: form != nil || fieldForm != nil || eventForm != nil) { _, open in if open { growSheet() } }
        .sheet(item: $form) { a in
            NavigationStack {
                Group {
                    if a.prepare != nil, let item {
                        PreparedItemForm(purpose: .init(a, product: model.product, item: item, app: model.app), client: model.client, action: a, item: item) { values throws(HMError) in
                            try await run(a, values)
                        }
                    } else if let item {
                        SettingsForm(schema: a.formSchema, config: a.opening(item, in: entity)) { values throws(HMError) in
                            try await run(a, values)
                        }
                        .meant(for: .init(a, product: model.product, item: item, app: model.app))
                    }
                }
                .paperHeaderTitle(a.label.text(in: model.lang))
                .toolbar {
                    PaperHeaderItem(placement: .topBarLeading) { Button("Cancel") { form = nil } }
                }
            }
        }
        .sheet(item: $moving) { ArchiveMoveSheet(model: model, move: $0) }
        .sheet(item: $fieldForm) { edit in
            NavigationStack {
                Group {
                    if let item {
                        SettingsForm(schema: edit.action.formSchema.filtering { $0.key == edit.key },
                                     config: edit.action.prefill(item)) { values throws(HMError) in
                            try await run(edit.action, values)
                        }
                        .meant(for: .init(edit.action, product: model.product, item: item, app: model.app))
                        .editingField(edit.key)
                    }
                }
                .paperHeaderTitle(edit.title)
                .toolbar { PaperHeaderItem(placement: .cancellationAction) { Button("Cancel") { fieldForm = nil } } }
            }
        }
        .sheet(item: $eventForm) { draft in
            NavigationStack {
                Group {
                    if draft.field.key == "repeat" {
                        EventRepeatForm(field: draft.field, ruleField: draft.action.form.first { $0.key == "rule" },
                                        event: draft.event, series: draft.target.series) { values throws(HMError) in
                            _ = try await saveEventField(draft, values)
                        }
                    } else if draft.field.key == "skipped" {
                        SkippedDaysForm(item: draft.event) { values throws(HMError) in
                            _ = try await saveEventField(draft, values)
                        }
                    } else {
                        SettingsForm(schema: draft.action.formSchema.filtering { $0.key == draft.field.key },
                                     config: draft.action.prefill(draft.event)) { values throws(HMError) in
                            try await saveEventField(draft, values)
                        } header: {
                            if draft.target.series {
                                Section { Text("Changes apply to the entire series.").foregroundStyle(.secondary) }
                            }
                        } footer: {
                            EmptyView()
                        }
                        .editingField(draft.field.key, dateOnlyIn: draft.allDayZone)
                    }
                }
                .paperHeaderTitle(translated("Edit \(draft.title)"))
                .toolbar { PaperHeaderItem(placement: .cancellationAction) { Button("Cancel") { eventForm = nil } } }
            }
        }
        .environment(\.contentInputs, ContentInputs(app: model.app, client: model.client, views: model.all))
        .environment(\.refsRead, refsRead)
        .task(id: readAttempt) { if item == nil { await load() } }
        // A change that waited was sent: what the server made of it (a new picture, hmobile#521) is read now.
        .onChange(of: model.carriedRevision) { if item?["_hm_pending"] != nil { Task { await load() } } }
        // A changed category moves a booking to another group: the month below it is read again.
        .onChange(of: model.financeMutation) { if financeMonth { Task { await load() } } }
    }

    @ViewBuilder private var details: some View {
        if let item, let a = edit {
            SettingsForm(schema: a.formSchema, config: a.prefill(item)) { values throws(HMError) in
                try await run(a, values)
            } header: {
                head(item)
            } footer: {
                let keys = Set(a.form.map(\.key))
                fields(item) { !keys.contains($0.key) }
            }
        } else {
            plain.modifier(PullToClose(enabled: !inline) { dismiss() })
        }
    }

    /// The fixed canvas card and navigation title both truncate long names.
    /// Use the detail's existing item so the full summary is also available offline.
    private func personSummary(_ item: Item) -> some View {
        let name = item.contentTitle(in: entity)
        let subtitle = entity.field(.subtitle).flatMap { field in item[field.key].map { ViewFormat.text($0, field) } }
        let dates = ["born", "died"].map { item[$0]?.string.flatMap(ItemDate.init).map { String($0.year) } }
        let life: String? = if let subtitle, !subtitle.isEmpty {
            subtitle
        } else if let birth = dates[0], let death = dates[1] {
            "\(birth)–\(death)"
        } else if let birth = dates[0] {
            translated("Born \(birth)")
        } else if let death = dates[1] {
            translated("Died \(death)")
        } else {
            nil
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("hm.tree.person-summary.name")
            if let life {
                Text(life).font(.body).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("hm.tree.person-summary.lifespan")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A video without a full image uses its poster and opens full screen on a tap.
    @ViewBuilder private func head(_ item: Item) -> some View {
        if model.product == "hmtree", entity.kind == "person" {
            Section { personSummary(item).listRowBackground(Color.clear) }
        }
        if let v = headerVideo(item) {
            Section {
                AuthVideo(client: model.client, rel: v.rel, poster: Marks.picture(entity, item)?.rel, header: true)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        } else if let pic = Marks.picture(entity, item) {
            Section {
                AuthImage(client: model.client, rel: pic.rel, onLoad: keep)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { viewing = Viewed(rel: pic.rel) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Open the picture")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
    }

    /// A booking's page: a tap on a field its edit takes opens that field alone. What the edit takes
    /// and the booking lacks follows, to be filled in.
    @ViewBuilder private func bookingFields(_ item: Item, _ edit: ViewAction?) -> some View {
        let keys = edit?.form.map(\.key) ?? []
        let filled = entity.fields.filter { shows($0, in: item) && !repeated($0, in: item) && item[$0.key]?.string != "" }
        let shown = Set(filled.map(\.key))
        let note = bookingNote(item)
        Section {
            ForEach(Self.ordered(filled.filter { $0.key != "notes" }), id: \.key) { f in
                let media = [.image, .video, .geo].contains(f.type)
                Group {
                    if let edit, keys.contains(f.key) {
                        bookingField(edit, f.key, value: ViewFormat.text(item[f.key]!, f))
                    } else {
                        FieldRow(model: model, field: f, value: item[f.key]!, edge: media, onLoad: keep)
                            .accessibilityIdentifier("hm.field." + f.key)
                    }
                }
                .listRowInsets(media ? EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0) : keys.contains(f.key) ? Self.tapped : nil)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let f = filled.first(where: { $0.key == "notes" }) {
                FieldRow(model: model, field: f, value: item[f.key]!)
                    .accessibilityIdentifier("hm.field.notes")
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let note {
                let title = entity.fields.first { $0.key == "notes" }?.title(in: model.lang) ?? note.label.text(in: model.lang)
                Button { act(note) } label: {
                    fieldLabel(shown.contains("notes") ? note.label.text(in: model.lang) : title, value: nil)
                }
                .buttonStyle(.plain).disabled(running != nil)
                .accessibilityIdentifier("hm.field.note.add")
                .listRowInsets(Self.tapped)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        let missing = keys.filter { !shown.contains($0) }
        if let edit, !missing.isEmpty {
            Section("Not filled in") {
                ForEach(missing, id: \.self) { key in
                    bookingField(edit, key, value: nil).listRowInsets(Self.tapped).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
        }
    }

    /// The button fills its row, so the row is as tall as the plain ones beside it.
    private static let tapped = EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)

    /// The page's own heading is the title, and HMTrip sends the start again as a day and a time.
    private func repeated(_ f: ViewField, in item: Item) -> Bool {
        switch f.key {
        case "title": true
        // The bot's short name for a booking stands on its card.
        case "ref": true
        case "day", "clock": item["starts"]?.string?.isEmpty == false
        default: false
        }
    }

    private func bookingField(_ edit: ViewAction, _ key: String, value: String?) -> some View {
        let title = entity.fields.first { $0.key == key }?.title(in: model.lang)
            ?? edit.form.first { $0.key == key }?.label ?? key
        return Button {
            guard running == nil else { return }
            refused = nil
            fieldForm = FieldEdit(action: edit, key: key, title: title)
        } label: { fieldLabel(title, value: value) }
            .buttonStyle(.plain).disabled(running != nil)
            // A tap edits, so a long press is how a door code or a reference is copied.
            .contextMenu { if let value { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = value } } }
            .accessibilityHint("Edits this field")
            .accessibilityIdentifier("hm.field." + key)
    }

    @ViewBuilder private func fieldLabel(_ title: String, value: String?) -> some View {
        Group {
            if let value, value.count > 40 {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Text(value)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LabeledContent(title) {
                    Text(value ?? translated("Add")).foregroundStyle(value == nil ? Theme.accentText : .secondary)
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(minHeight: 52).contentShape(Rectangle())
    }

    private func fields(_ item: Item, _ also: @escaping (ViewField) -> Bool = { _ in true }) -> some View {
        let target = eventTarget(item)
        // Done has its own button, and days are skipped only where something repeats.
        let editable = (target.flatMap { CalendarView.eventEdit($0.entity, item: item) }?.form ?? []).filter {
            $0.key != "completed" && ($0.key != "skipped" || target?.series == true || item["skipped"]?.string != nil)
        }
        let editsRepeat = editable.contains { $0.key == "repeat" }
        let hasRepeatsRow = entity.fields.contains { $0.key == "repeats" }
        func editKey(_ key: String) -> String { editsRepeat && key == "repeats" ? "repeat" : key }
        let visible = entity.fields.filter { field in
            if editsRepeat && (field.key == "rule" || field.key == "repeat" && hasRepeatsRow) { return false }
            return also(field) && (shows(field, in: item) || editable.contains { $0.key == editKey(field.key) })
        }
        return Section {
            ForEach(Self.ordered(visible), id: \.key) { f in
                let media = [.image, .video, .geo].contains(f.type)
                Group {
                    if let target, let setting = editable.first(where: { $0.key == editKey(f.key) }) {
                        let value: String? = if setting.key == "repeat", let repeatChoice = item["repeat"]?.string {
                            EventRepeatForm.title(repeatChoice)
                        } else if setting.key == "repeat", item["repeats"]?.bool == false {
                            EventRepeatForm.title("never")
                        } else if setting.key == "skipped" {
                            SkippedDays.summary(item)
                        } else if item["all_day"]?.bool == true, ["start", "end"].contains(f.key),
                                  let raw = item[f.key]?.string,
                                  let date = SettingsForm<EmptyView, EmptyView>.instant(String(raw.prefix(10))) {
                            EuropeanFormat.string(date, .longDate)
                        } else {
                            item[f.key].map { ViewFormat.text($0, f) }
                        }
                        eventField(setting, title: f.title(in: model.lang), value: value, target: target)
                    } else if finance, f.key == "amount", let amount = FinanceMonth.amount(item) {
                        LabeledContent(f.title(in: model.lang), value: amount).monospacedDigit()
                            .accessibilityIdentifier("hm.field.amount")
                    } else if finance, f.key == "topic", let uri = item[f.key]?.string, uri.hasPrefix("hm://") {
                        NavigationLink(value: SearchTarget(uri: uri, label: item.contentTitle(in: entity))) {
                            Label("Open the topic in HMNews", systemImage: "newspaper").frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("hm.field.topic")
                    } else if finance, f.type == .enum, let choice = item[f.key]?.string {
                        LabeledContent(f.title(in: model.lang), value: FilterChips.word(choice))
                            .accessibilityIdentifier("hm.field." + f.key)
                    } else if model.isMediaPeople(f) { MediaPeopleChips(model: model, value: item[f.key]!) }
                    else {
                        FieldRow(model: model, field: f, value: item[f.key]!, edge: media, onLoad: keep)
                            .accessibilityIdentifier("hm.field." + f.key)
                    }
                }
                .listRowInsets(media ? EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0) : nil)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if let target {
                ForEach(editable.filter { setting in
                    (!editsRepeat || setting.key != "rule") &&
                    !entity.fields.contains { editKey($0.key) == setting.key }
                }, id: \.key) { field in
                    eventField(field, title: target.entity.fields.first { $0.key == field.key }?.title(in: model.lang) ?? field.label, value: nil, target: target)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
    }

    private func eventField(_ field: Setting, title: String, value: String?, target: EventTarget) -> some View {
        Button { editEventField(field.key, title: title, target: target) } label: {
            LabeledContent(title) {
                if let value, !value.isEmpty { Text(value).foregroundStyle(.secondary) }
                else { Text("Add").foregroundStyle(Theme.accentText) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(running != nil)
        .accessibilityIdentifier("hm.calendar.edit." + field.key)
    }

    /// Images and videos go under the map: description, location, then the full photo and the
    /// video (operator, hmobile#268). Without a map the declared order holds.
    static func ordered(_ fields: [ViewField]) -> [ViewField] {
        guard let last = fields.lastIndex(where: { $0.type == .geo }) else { return fields }
        let media: (ViewField) -> Bool = { $0.type == .image || $0.type == .video }
        let before = fields[...last], after = fields[(last + 1)...]
        return before.filter { !media($0) } + before.filter(media) + after
    }

    /// The first video field with a value, when the item is a video by its own word (hmfoto's
    /// `video`; a live photo's motion is not) or has no image but its thumb.
    private func headerVideo(_ item: Item) -> (key: String, rel: String)? {
        if item["video"]?.bool == true { return video(item) }
        if let pic = Marks.picture(entity, item), pic.key != entity.field(.thumb)?.key { return nil }
        return video(item)
    }

    /// The first video field with a value, whatever the picture is.
    private func video(_ item: Item) -> (key: String, rel: String)? {
        for f in entity.fields where f.type == .video {
            if case .array(let a)? = item[f.key], let rel = a.compactMap(\.string).first { return (f.key, rel) }
            if let rel = item[f.key]?.string { return (f.key, rel) }
        }
        return nil
    }

    private var plain: some View {
        List {
            if let item {
                if financeMonth { FinanceMonth(model: model, entity: entity, month: item) }
                else if newsTopic { NewsTopic(model: model, entity: entity, topic: item) }
                else if booking { head(item); bookingFields(item, bookingEdit(item)) }
                else {
                    head(item)
                    // The amount is drawn in its currency, so the currency has no row of its own.
                    fields(item) { !finance || !(financeBooking && $0.key == "month") &&
                        !($0.key == "currency" && FinanceMonth.amount(item) != nil) }
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Cannot open \(title)", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { readAttempt = UUID() }.buttonStyle(AccentButtonStyle())
                }
            } else {
                HStack { Spacer(); WorkProgress(); Spacer() }
            }
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: bar

    @ViewBuilder private var actionFeedback: some View {
        if let refused {
            Label(refused, systemImage: "exclamationmark.circle")
                .font(.subheadline).foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("hm.viewer.action-error")
        } else if saving || running != nil {
            WorkProgress(saving ? translated("Saving to Photos") : translated("Updating item"))
                .padding(.horizontal, 12).padding(.vertical, 4)
                .accessibilityIdentifier("hm.viewer.action-progress")
        } else if let toast {
            Label(toast, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.good)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .accessibilityIdentifier("hm.viewer.action-success")
                .transition(.opacity)
        }
    }

    /// Keep every action reachable at phone widths. A crowded bar wraps without
    /// reducing the targets or hiding the common controls.
    private func bar(_ item: Item) -> some View {
        VStack(spacing: 0) {
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { actions(item) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) { actions(item) }
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .background(Theme.bg)
    }

    @ViewBuilder private func actions(_ item: Item) -> some View {
        let trees = model.product == "hmtree" && entity.kind == "tree"
        // Open to linking is in the tree's form and its row; a checked box here said nothing (hmobile#499).
        let toggles = trees ? [] : Marks.toggles(entity, item: item)
        let toggled = Set(toggles.map(\.field.key))
        let available = entity.itemActions(for: item)
        let event = eventTarget(item)
        let eventEdit = event.flatMap { CalendarView.eventEdit($0.entity, item: item)?.id }
        let onPage = Set([bookingEdit(item)?.id, bookingNote(item)?.id].compactMap { $0 })
        let newsRead = model.product == "hmnews" ? AppViewsModel.newsReadAction(in: entity)?.id : nil
        let others = available.filter { a in
            !a.isDelete && !(trees && a.id == (item["archived"]?.bool == true ? "archive" : "unarchive")) && !(a.form.count == 1 && toggled.contains(a.form[0].key)) &&
                a.id != edit?.id && a.id != eventEdit && a.id != newsRead && !onPage.contains(a.id)
        }
        if entity.drawable().contains(.gallery) {
            Button { reveal(item) } label: { actionLabel(translated("Show in gallery"), symbol: "square.grid.3x3") }
        }
        ForEach(toggles) { t in
            let on = item[t.field.key] == .bool(true)
            Button { Task { await toggle(t, on: on) } } label: {
                actionLabel(t.field.title(in: model.lang), symbol: Marks.toggleSymbol(t.field.key, on: on))
            }
            .disabled(running != nil)
            .tint(on ? ink : nil)
            .accessibilityValue(on ? "On" : "Off")
            .accessibilityAddTraits(on ? .isSelected : [])
        }
        // Finance records stay out of the share sheet (refs #430).
        if !finance { share(item) }
        saveButton(item)
        // An action without a symbol of its own is said in words; several share one menu (hmobile#492).
        let worded = others.filter { Self.symbol($0) == nil }
        ForEach(others) { action in
            if let symbol = Self.symbol(action) {
                Button { act(action) } label: {
                    if model.product == "hmbi", entity.kind == "event", action.id == "edit" {
                        Label(action.label.text(in: model.lang), systemImage: "pencil")
                            .labelStyle(.titleAndIcon).font(.body).frame(minHeight: 44)
                    } else {
                        actionLabel(action.label.text(in: model.lang), symbol: symbol)
                    }
                }
                .disabled(running != nil)
            } else if worded.count == 1 {
                Button { act(action) } label: {
                    Text(action.label.text(in: model.lang)).font(.body).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .disabled(running != nil)
            }
        }
        if worded.count > 1 {
            Menu {
                ForEach(worded) { action in Button(action.label.text(in: model.lang)) { act(action) } }
            } label: { actionLabel(translated("More actions"), symbol: "ellipsis.circle") }
                .menuOrder(.fixed)
                .disabled(running != nil)
                .accessibilityIdentifier("hm.detail.more")
        }
        let deletions = event?.entity.itemActions(for: item).filter(\.isDelete) ?? available.filter(\.isDelete)
        if deletions.count > 1 {
            Menu {
                ForEach(deletions) { action in
                    Button(action.label.text(in: model.lang), role: .destructive) {
                        refused = nil
                        confirmDeletion(action, event: event)
                    }
                }
            } label: {
                actionLabel(translated("Delete options"), symbol: "trash")
            }
            .disabled(running != nil)
            .tint(Theme.danger)
        } else if let action = deletions.first {
            Button(role: .destructive) { confirmDeletion(action, event: event) } label: {
                actionLabel(Deletion(action: action, event: event).label(in: model.lang), symbol: "trash")
            }
            .disabled(running != nil)
            .tint(Theme.danger)
            .accessibilityIdentifier("hm.detail.delete")
        }
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }

    /// The icon of an action by its id where one is known.
    private static func symbol(_ a: ViewAction) -> String? {
        switch a.id {
        case "edit": "pencil"
        case "archive": "archivebox"
        case "unarchive": "arrow.uturn.backward"
        case "category": "tag"
        case "describe": "sparkles"
        case "report": "exclamationmark.bubble"
        case "move": "folder"
        case "rename": "pencil"
        // HMTrip's remedies for a gap stand side by side in one bar.
        case "ignore": "eye.slash"
        case "connect": "point.topleft.down.to.point.bottomright.curvepath"
        case "stay": "bed.double"
        default: nil
        }
    }

    /// A form action opens its form; one without a form runs on the tap with `{}` (contract §13,
    /// hmkit 5.40.2), as entity and many actions already did. Before, it opened a form with no
    /// fields whose Save never enabled, so hmedia's Describe could not be sent (hmobile#78).
    private func act(_ a: ViewAction) {
        guard running == nil else { return }
        refused = nil
        if a.id == "move", model.product == "hmarchivist", !model.archive.webOnly, let item {
            moving = ArchiveMove(name: item.contentTitle(in: entity), document: id, sender: item["sender"]?.string, from: item["folder"]?.string,
                                 older: { model.archive.webOnly = true; form = a }) { to throws(HMError) in
                _ = try await run(a, ["folder": .string(to)])
                model.archive.changes += 1
            }
            return
        }
        guard a.form.isEmpty else { form = a; return }
        running = a.id
        Task {
            var outcome: Bool?
            do throws(HMError) {
                outcome = try await apply(a, [:])
            } catch .unauthenticated {
                session.expired()
            } catch .forbidden {
                refused = Self.notYours
            } catch {
                refused = SignInView.message(error)
            }
            running = nil
            if let outcome { await flash(outcome ? translated("Saved here · waiting to send") : translated("Done")) }
        }
    }

    private func flash(_ word: String) async {
        let id = UUID()
        toastID = id
        withAnimation { toast = word }
        try? await Task.sleep(for: .seconds(2))
        guard toastID == id else { return }
        withAnimation { toast = nil }
    }

    /// Back to the entity's screen, which shows this item in its gallery (`AppViewsModel.reveal`).
    private func reveal(_ item: Item) {
        let date = entity.field(.date).flatMap { item[$0.key]?.string }
        let month: String? = date.flatMap { d in
            let ym = d.prefix(7)
            if ym.count == 7, ym.dropFirst(4).first == "-" { return String(ym) }
            return d.count == 4 && Int(d) != nil ? d + "-12" : nil
        }
        model.reveal = .init(kind: entity.kind, id: id, month: month)
        dismiss()
    }

    /// The largest loaded image when there is one (the file, not a link to it), else the item's
    /// `hm://` address as text.
    @ViewBuilder private func share(_ item: Item) -> some View {
        let name = entity.field(.title).flatMap { item[$0.key]?.string } ?? title
        if let largest {
            ShareLink(item: SharedPhoto(image: largest), preview: SharePreview(name, image: Image(uiImage: largest))) {
                actionLabel(translated("Share"), symbol: "square.and.arrow.up")
            }
        } else {
            ShareLink(item: "hm://\(model.app)/\(entity.kind)/\(id)") {
                actionLabel(translated("Share"), symbol: "square.and.arrow.up")
            }
        }
    }

    /// One thing Save to Photos can store: a still, a video, or both as one Live Photo.
    private struct Saving: Identifiable {
        let label: String
        var still: String?
        var clip: String?
        var id: String { label }
    }

    /// What Save to Photos offers: a Live Photo when the item has its motion (the picture and the
    /// `motion` video, hmedia's keys, hmedia#186: the contract names no role for them), then each
    /// image and video field with a value but the thumb, in the entity's order, once per file.
    /// So a Live Photo's detail saves the original and the motion too (hmobile#77).
    private func saves(_ item: Item) -> [Saving] {
        var out: [Saving] = []
        var seen = Set<String>()
        let pic = Marks.picture(entity, item).flatMap { $0.key == entity.field(.thumb)?.key ? nil : $0.rel }
        if let pic, let motion = entity.fields.first(where: { $0.key == "motion" && $0.type == .video }),
           let clip = Self.rel(item[motion.key]) {
            out.append(Saving(label: translated("Save Live Photo"), still: pic, clip: clip))
        }
        for f in entity.fields where (f.type == .image || f.type == .video) && f.role != .thumb {
            guard let rel = Self.rel(item[f.key]), seen.insert(rel).inserted else { continue }
            let name = translated("Save \(AppLanguage.midSentence(f.title(in: model.lang)))")
            out.append(f.type == .image ? Saving(label: name, still: rel) : Saving(label: name, clip: rel))
        }
        // An item with no full picture still saves what it shows.
        if out.isEmpty, let t = Marks.picture(entity, item)?.rel { out.append(Saving(label: translated("Save picture"), still: t)) }
        return out
    }

    private static func rel(_ v: JSONValue?) -> String? {
        if case .array(let a)? = v { return a.compactMap(\.string).first }
        return v?.string
    }

    @ViewBuilder private func saveButton(_ item: Item) -> some View {
        let all = saves(item)
        if all.count > 1 {
            Menu {
                ForEach(all) { s in
                    Button(s.label, systemImage: s.still == nil ? "film" : s.clip == nil ? "photo" : "livephoto") {
                        Task { await store(s) }
                    }
                }
            } label: { actionLabel(translated("Save to Photos"), symbol: "square.and.arrow.down") }
            .disabled(saving)
        } else if let s = all.first {
            Button { Task { await store(s) } } label: {
                actionLabel(translated("Save to Photos"), symbol: "square.and.arrow.down")
            }
            .disabled(saving)
        }
    }

    /// Original-only downloads keep the server's bytes. A paired download rebuilds matching
    /// identifiers after server conversion; add-only access never reads the person's library.
    private func store(_ s: Saving) async {
        guard !saving else { return }
        saving = true
        refused = nil
        defer { saving = false }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            refused = translated("Photos access is off: allow adding to Photos in Settings to save.")
            return
        }
        do throws(HMError) {
            let photo: Data? = if let r = s.still { try await model.client.data(r) } else { nil }
            let video: Data? = if let r = s.clip { try await model.client.data(r) } else { nil }
            let mov = s.clip?.lowercased().hasSuffix(".mov") ?? false
            var word = translated("Saved")
            do throws(HMError) {
                try await Self.add(photo: photo, video: video, mov: mov)
            } catch _ where photo != nil && video != nil {
                try await Self.add(photo: photo, video: nil, mov: mov)
                try await Self.add(photo: nil, video: video, mov: mov)
                word = translated("Saved as photo and video")
            }
            saving = false
            await flash(word)
        } catch .unauthenticated {
            session.expired()
        } catch {
            refused = SignInView.message(error)
        }
    }

    /// Nonisolated on purpose, like FreeUpView.deleteAssets: PhotoKit runs the change block on its
    /// own queue and a block written in this MainActor view traps on the executor check.
    /// A video goes through a temp file, which PhotoKit moves into the library; with a photo it is
    /// the photo's paired video, which makes the asset a Live Photo.
    nonisolated private static func add(photo: Data?, video: Data?, mov: Bool) async throws(HMError) {
        do {
            let pair: LivePhotoSave.Pair?
            if let photo, let video { pair = try await LivePhotoSave.prepare(photo: photo, video: video) }
            else { pair = nil }
            defer { pair?.cleanup() }
            let still: URL? = try pair?.still ?? photo.map { bytes in
                let source = CGImageSourceCreateWithData(bytes as CFData, nil)
                let ext = source.flatMap(CGImageSourceGetType).flatMap { UTType($0 as String)?.preferredFilenameExtension } ?? "jpg"
                let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
                try bytes.write(to: path)
                return path
            }
            defer { if pair == nil, let still { try? FileManager.default.removeItem(at: still) } }
            let file: URL? = try pair?.motion ?? video.map { v in
                let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (mov ? ".mov" : ".mp4"))
                try v.write(to: f)
                return f
            }
            defer { if let file { try? FileManager.default.removeItem(at: file) } }
            try await PHPhotoLibrary.shared().performChanges {
                let r = PHAssetCreationRequest.forAsset()
                if let still {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true
                    r.addResource(with: .photo, fileURL: still, options: options)
                }
                if let file {
                    let o = PHAssetResourceCreationOptions()
                    o.shouldMoveFile = true
                    r.addResource(with: photo == nil ? .video : .pairedVideo, fileURL: file, options: o)
                }
            }
        } catch {
            throw .transport(translated("Could not save to Photos: \(error.localizedDescription)"))
        }
    }

    private func keep(_ i: UIImage) {
        if let l = largest, l.size.width * l.size.height >= i.size.width * i.size.height { return }
        largest = i
    }

    /// A key absent is not drawn; `null` is empty and not drawn either. The picture (or the video
    /// drawn in its place) is the header.
    private func shows(_ f: ViewField, in item: Item) -> Bool {
        guard let v = item[f.key], v != .null, f.role != .thumb, f.key != Marks.picture(entity, item)?.key,
              f.key != headerVideo(item)?.key else { return false }
        if case .array(let a) = v, a.isEmpty { return false }
        // An event's own series has its name, and a meme's file is the picture above.
        if f.key == "event", model.product == "hmbi", entity.kind == "occurrence" { return false }
        if f.key == "file", model.memes, f.type == .image, Marks.picture(entity, item) != nil { return false }
        return true
    }

    private func load() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-hmCarriedProbe") {
            NSLog("HM_CARRIED_ROUTE load %@ %@", entity.kind, id)
        }
        #endif
        let attempt = readAttempt
        error = nil
        do throws(HMError) {
            let detail: Item
            do throws(HMError) { detail = try await model.client.item(entity, id) }
            catch .http(404, _) where model.scanEntity != nil && model.client.carried != nil {
                detail = try await model.client.liveItem(entity, id)
            }
            guard !Task.isCancelled, readAttempt == attempt else { return }
            item = booking ? detail.withBookingTimes() : detail
        } catch {
            guard !Task.isCancelled, readAttempt == attempt else { return }
            switch error {
            case .unauthenticated: session.expired()
            case .transport: self.error = translated("Check your connection and try again.")
            default: self.error = SignInView.message(error)
            }
        }
    }

    private func eventTarget(_ item: Item) -> EventTarget? {
        guard model.product == "hmbi" else { return nil }
        let series = item["repeats"]?.bool == true
        if ["event", "task"].contains(entity.kind) { return EventTarget(entity: entity, id: id, series: series) }
        guard let (event, id) = CalendarView.eventReference(item, entity: entity, model: model) else { return nil }
        return EventTarget(entity: event, id: id, series: series)
    }

    private func editEventField(_ key: String, title: String, target: EventTarget) {
        guard running == nil else { return }
        running = "edit"
        refused = nil
        Task {
            defer { running = nil }
            do throws(HMError) {
                let event = try await model.client.item(target.entity, target.id)
                if let action = CalendarView.eventEdit(target.entity, item: event),
                   let field = action.form.first(where: { $0.key == key }) {
                    eventForm = LinkedEventForm(target: target, event: event, action: action, field: field, title: title)
                } else {
                    refused = Self.notYours
                }
            } catch .unauthenticated {
                session.expired()
            } catch {
                refused = SignInView.message(error)
            }
        }
    }

    private func saveEventField(_ draft: LinkedEventForm, _ values: [String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig> {
        let target = draft.target
        let fresh = try await model.client.perform(draft.action, target.id, values) ?? draft.event
        model.changed[AppViewsModel.key(target.entity.kind, target.id)] = fresh
        if !target.task { model.calendarMutation += 1 }
        if entity.kind == target.entity.kind {
            item = fresh
        } else if let item {
            // A series' start and end belong to its first occurrence.
            let updates = target.series ? fresh.values.filter { !["start", "end"].contains($0.key) } : fresh.values
            self.item = Item(id: item.id, values: item.values.merging(updates) { _, resolved in resolved })
            refsRead += 1
        }
        eventForm = nil
        Task { await flash(fresh["_hm_pending"] == nil ? translated("Saved") : translated("Queued on device")) }
        return Partial(value: draft.action.prefill(fresh))
    }

    private func confirmDeletion(_ action: ViewAction, event: EventTarget?) {
        guard running == nil else { return }
        refused = nil
        guard let event, entity.kind != event.entity.kind else {
            deleting = Deletion(action: action, event: event)
            return
        }
        running = action.id
        Task {
            defer { running = nil }
            do throws(HMError) {
                let linked = try await model.client.item(event.entity, event.id)
                guard event.entity.itemActions(for: linked).contains(action) else { refused = Self.notYours; return }
                let target = EventTarget(entity: event.entity, id: event.id, series: event.series || linked["repeats"]?.bool == true)
                var deletion = Deletion(action: action, event: target)
                if target.series, let day = item?["start"]?.string?.prefix(10), day.count == 10,
                   let edit = CalendarView.eventEdit(target.entity, item: linked), edit.form.contains(where: { $0.key == "skipped" }) {
                    deletion.skip = (edit, ["skipped": SkippedDays.with(String(day), linked)])
                }
                deleting = deletion
            } catch .unauthenticated {
                session.expired()
            } catch {
                refused = SignInView.message(error)
            }
        }
    }

    /// Sends `values` through `a` and shows the answer, here and in the list behind.
    @discardableResult
    private func apply(_ a: ViewAction, _ values: [String: JSONValue]) async throws(HMError) -> Bool {
        let fresh = try await model.client.perform(a, id, a.submission(values, from: item ?? Item(id: id, values: [:])))
        if let fresh, a.makesAnother(in: entity) {
            // The answer is the new item, not this one.
            model.changed[AppViewsModel.key(entity.kind, fresh.id)] = fresh
            await reread(queued: fresh["_hm_pending"] != nil)
        } else if let fresh {
            item = booking ? fresh.withBookingTimes() : fresh
            model.changed[AppViewsModel.key(entity.kind, id)] = fresh
            if model.product == "hmbi", entity.kind == "event" { model.calendarMutation += 1 }
            if financeBooking { model.financeMutation += 1 }
        } else {
            await reread(queued: false)
        }
        return fresh?["_hm_pending"] != nil
    }

    /// The item after a change the server made to it without answering with it. The carried copy still
    /// said the old: a person stood without the parent just added.
    private func reread(queued: Bool) async {
        guard !queued, let live = try? await model.client.liveItem(entity, id) else { await load(); return }
        item = booking ? live.withBookingTimes() : live
        model.changed[AppViewsModel.key(entity.kind, id)] = live
    }

    /// One tap flips the bool: only that key is sent, so nothing else on the item is rewritten.
    private func toggle(_ t: Marks.Toggle, on: Bool) async {
        guard running == nil else { return }
        running = t.action.id
        defer { running = nil }
        refused = nil
        do throws(HMError) {
            try await apply(t.action, [t.field.key: .bool(!on)])
        } catch .unauthenticated {
            session.expired()
        } catch .forbidden {
            refused = Self.notYours
        } catch {
            refused = SignInView.message(error)
        }
    }

    /// The form's save: the action's answer is the fresh item, shown here and in the list behind.
    private func run(_ a: ViewAction, _ values: [String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig> {
        refused = nil
        do {
            let pending = try await apply(a, values)
            form = nil
            fieldForm = nil
            Task { await flash(pending ? translated("Saved here · waiting to send") : translated("Saved")) }
            return Partial(value: a.prefill(item ?? Item(id: id, values: [:])))
        } catch .forbidden {
            throw .forbidden(Self.notYours)
        }
    }

    /// One date of a series goes, the series stays.
    private func leaveOut(_ action: ViewAction, _ values: [String: JSONValue], of target: EventTarget) async {
        guard running == nil else { return }
        running = action.id
        defer { running = nil }
        do throws(HMError) {
            if let fresh = try await model.client.perform(action, target.id, values) {
                model.changed[AppViewsModel.key(target.entity.kind, target.id)] = fresh
            }
            model.calendarMutation += 1
            dismiss()
        } catch .unauthenticated {
            session.expired()
        } catch .forbidden {
            refused = Self.notYours
        } catch {
            refused = SignInView.message(error)
        }
    }

    private func delete(_ deletion: Deletion) async {
        guard running == nil else { return }
        let a = deletion.action
        let target = deletion.event
        let targetID = target?.id ?? id
        do throws(HMError) {
            let device = a.requestsHMFotoDeviceDeletion(app: model.app)
            var client = model.client
            if device { client.carried = nil }
            running = a.id
            defer { running = nil }
            _ = try await client.perform(a, targetID)
            if device, let uri = ItemURI.make(app: model.app, kind: entity.kind, id: id),
               let status = await uploads.reviewSelectedDeviceDeletions([uri.raw], app: client.withoutReadRecovery()) {
                deletionStatus = status
            } else { dismiss() }
            model.removed.insert(AppViewsModel.key(target?.entity.kind ?? entity.kind, targetID))
            if target != nil { model.calendarMutation += 1 }
        } catch .unauthenticated {
            session.expired()
        } catch .forbidden {
            refused = Self.notYours
        } catch {
            refused = SignInView.message(error)
        }
    }
}

/// A sheet-owned task stops observing preparation when dismissed. Only SettingsForm's
/// explicit Save calls the saving action; loading, retry, errors and Cancel never do.
struct PreparedItemForm: View {
    @Environment(Session.self) private var session
    var purpose = FormPurpose()
    let client: AppClient
    let action: ViewAction
    let item: Item
    let save: ([String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig>
    @State private var prepared: PreparedForm?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let prepared {
                SettingsForm(schema: action.formSchema, config: action.prefill(item),
                             initialValues: prepared.values, proposals: prepared.proposals, save: save)
                    .meant(for: purpose)
                    .meant(for: purpose)
            } else if let failure, client.carried != nil {
                SettingsForm(schema: action.formSchema, config: action.prefill(item), save: save) {
                    Section {
                        Text("AI proposal unavailable. You can edit the carried values.")
                            .font(.footnote).foregroundStyle(Theme.muted)
                        Text(failure).font(.footnote).foregroundStyle(Theme.danger)
                    }
                } footer: { EmptyView() }
            } else if let failure {
                VStack(spacing: 16) {
                    Text(failure).foregroundStyle(Theme.danger)
                    Button("Retry") { attempt += 1 }
                }.padding()
            } else {
                WorkProgress(translated("Preparing proposal…"))
            }
        }
        .task(id: attempt) {
            failure = nil
            do throws(HMError) {
                let result = try await client.prepare(action, item.id)
                guard !Task.isCancelled else { return }
                prepared = result
            } catch {
                guard !Task.isCancelled else { return }
                if case .unauthenticated = error { session.expired() }
                else { failure = SignInView.message(error) }
            }
        }
    }
}

/// A photo for the share sheet, sent as the JPEG of what is on screen (orientation applied).
struct SharedPhoto: Transferable {
    let image: UIImage

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { p in
            guard let d = p.image.jpegData(compressionQuality: 0.92) else { throw CocoaError(.fileWriteUnknown) }
            return d
        }
    }
}

/// One field, by its type: text, a link, a small map, an image, a video, or refs to open.
struct FieldRow: View {
    @Environment(Session.self) private var session
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let field: ViewField
    let value: JSONValue
    /// Drawn from edge to edge of the screen: the captions keep the margin, the media do not.
    var edge = false
    var onLoad: ((UIImage) -> Void)?

    var body: some View {
        let label = field.title(in: model.lang)
        switch field.type {
        case .image:
            VStack(alignment: .leading, spacing: 6) {
                caption(label)
                ForEach(strings, id: \.self) { rel in
                    AuthImage(client: model.client, rel: rel, bare: edge, onLoad: onLoad).frame(maxWidth: .infinity)
                }
            }
        case .video:
            VStack(alignment: .leading, spacing: 6) {
                caption(label)
                ForEach(strings, id: \.self) { rel in AuthVideo(client: model.client, rel: rel, header: edge) }
            }
        case .file:
            ForEach(FileResource.values(value)) { file in
                if file.mime == "application/vnd.apple.pkpass" {
                    Button { push(NativePage { DeclaredFileView(client: model.client, file: file).appTheme(model.all.theme) }) } label: {
                        Label(file.name, systemImage: "wallet.pass").frame(minHeight: 44)
                    }
                } else {
                    DeclaredFileRow(client: model.client, file: file)
                }
            }
        case .geo:
            VStack(alignment: .leading, spacing: 6) {
                caption(label)
                ForEach(Array(geos.enumerated()), id: \.offset) { _, g in
                    let at = CLLocationCoordinate2D.pin(g.lat, g.lon)
                    Group {
                        if model.client.carried != nil {
                            CarriedMap(clusters: MapCluster.group([(id: "preview", geo: g)], cellLat: 1, cellLon: 1),
                                       region: MKCoordinateRegion(center: at, latitudinalMeters: 1_000_000, longitudinalMeters: 1_000_000),
                                       count: 1, title: { _ in label },
                                       pin: { _ in AnyView(Image(systemName: "mappin.circle.fill").font(.title).foregroundStyle(Theme.danger)) },
                                       changed: { _, _ in }, select: { _ in }, identifier: "hm.carried.map.preview", home: session.carried?.location)
                        } else {
                            let region = MKCoordinateRegion(center: at, latitudinalMeters: 20_000, longitudinalMeters: 20_000)
                            Map(initialPosition: .region(region)) {
                                Marker("", coordinate: at)
                                if let home = session.carried?.location?.inside(region), let coordinate = home.coordinate {
                                    MapCircle(center: coordinate, radius: home.radiusM ?? 0)
                                        .foregroundStyle(.orange.opacity(0.13)).stroke(.orange, lineWidth: 2)
                                    Annotation(translated("Home"), coordinate: coordinate) {
                                        Label("Home", systemImage: "house.fill").font(.caption).padding(6)
                                            .background(Theme.bg, in: Capsule()).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: edge ? 220 : 180)
                    .clipShape(RoundedRectangle(cornerRadius: edge ? 0 : 8))
                    .allowsHitTesting(false)
                    let text = String(format: "%.4f, %.4f", g.lat, g.lon)
                    // A card's place opens in Maps; nothing is sent before the person taps it.
                    if model.scanEntity != nil, let url = URL(string: "maps://?ll=\(g.lat),\(g.lon)&q=\(g.lat),\(g.lon)") {
                        Link(destination: url) { Label(text, systemImage: "map").font(.subheadline).foregroundStyle(Theme.accentText).frame(minHeight: 44) }
                            .accessibilityLabel(text)
                            .padding(.horizontal, edge ? 16 : 0)
                    } else { caption(text) }
                }
            }
        case .ref:
            ForEach(strings, id: \.self) { uri in
                RefRow(model: model, label: label, uri: uri)
            }
        case .uri:
            ForEach(strings, id: \.self) { s in
                if s.hasPrefix("hm://") {
                    NavigationLink(value: SearchTarget(uri: s, label: s)) { LabeledContent(label, value: s) }
                } else if let url = URL(string: s), ["http", "https"].contains(url.scheme) {
                    Link(destination: url) { LabeledContent(label) { Text(url.host() ?? s).foregroundStyle(Theme.accentText) } }
                } else {
                    LabeledContent(label, value: s)
                }
            }
        case .text where (value.string?.count ?? 0) > 40:
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value.string ?? "").textSelection(.enabled)
            }
        default:
            LabeledContent(label) {
                Text(ViewFormat.text(value, field))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).padding(.horizontal, edge ? 16 : 0)
    }

    private var values: [JSONValue] { if case .array(let a) = value { a } else { [value] } }
    private var strings: [String] { values.compactMap(\.string) }
    private var geos: [Geo] { values.compactMap { Geo($0) } }
}

/// A `ref`: a kind this app's views declare opens its own detail (titled by a fetch of it);
/// anything else goes through HMC's resolve, as search does (§13).
private struct RefRow: View {
    @Environment(\.refsByRoute) private var byRoute
    @Environment(\.refsRead) private var read
    let model: AppViewsModel
    let label: String
    let uri: String
    @State private var name: String?

    var body: some View {
        if let (kind, id) = local {
            // A value ItemRoute pushed above EntityView's item-bound ItemRoute
            // can restore that still-present parent binding above the new page.
            // References use the shared page route, like declared file details.
            let route = ItemRoute(kind: kind, id: id, title: name ?? id)
            Group {
                if byRoute {
                    NavigationLink(value: route) { LabeledContent(label, value: name ?? id) }
                } else {
                    NavigationLink(value: NativePage { ItemPager(model: model, route: route) }) { LabeledContent(label, value: name ?? id) }
                }
            }
            .task(id: read) {
                guard name == nil || read > 0, let e = model.all.entity(kind), let t = e.field(.title) else { return }
                name = (try? await model.client.item(e, id))?[t.key]?.string ?? name
            }
        } else {
            NavigationLink(value: SearchTarget(uri: uri, label: uri)) { LabeledContent(label, value: uri) }
        }
    }

    /// `hm://<this app>/<declared kind>/<id>`.
    private var local: (String, String)? {
        guard uri.hasPrefix("hm://") else { return nil }
        let parts = uri.dropFirst(5).split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == model.app, model.all.entity(parts[1]) != nil else { return nil }
        return (parts[1], parts[2])
    }
}

/// A `video` field (1.14): a poster with a play mark, played full screen on a tap (operator,
/// 2026-10-24: not in a second player inside the page). The poster is a frame of the video
/// itself, since hmfoto's thumbnail is 150 px; the thumbnail shows until the frame is in.
/// Nothing is streamed before the tap but the few ranges the frame needs.
struct AuthVideo: View {
    let client: AppClient
    let rel: String
    var poster: String?
    /// The detail's header: full width at the video's shape, no rounding.
    var header = false
    @State private var frame: UIImage?
    @State private var thumb: UIImage?
    @State private var failed = false
    @State private var playing = false

    var body: some View {
        Button { playing = true } label: {
            ZStack {
                Color.black
                if let still = frame ?? thumb {
                    Image(uiImage: still).resizable().scaledToFill()
                }
                Image(systemName: failed ? "exclamationmark.triangle" : "play.circle.fill")
                    .font(.system(size: 54)).foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 6)
            }
            .aspectRatio(shape, contentMode: .fit)
            .clipped()
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: header ? 0 : 8))
        .accessibilityLabel(failed ? "The video cannot be loaded" : "Play the video")
        .fullScreenCover(isPresented: $playing) { VideoViewer(client: client, rel: rel) }
        .task(id: rel) { await still() }
    }

    private var shape: CGFloat {
        guard let s = (frame ?? thumb)?.size, s.width > 0, s.height > 0 else { return 16 / 9 }
        return s.width / s.height
    }

    private func still() async {
        if let poster, frame == nil {
            if let t = ImageStore.held(client, poster) { thumb = t } else { thumb = await ImageStore.load(client, poster) }
        }
        if let held = Self.frames.object(forKey: rel as NSString) { frame = held; return }
        guard let (url, headers) = try? await client.stream(rel) else { failed = true; return }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers]))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1600, height: 1600)
        guard let cg = try? await gen.image(at: .zero).image else { return }
        let still = UIImage(cgImage: cg)
        Self.frames.setObject(still, forKey: rel as NSString)
        frame = still
    }

    /// Frames already pulled, so paging back does not fetch them again.
    private static let frames = NSCache<NSString, UIImage>()
}

/// The video full screen, over a transparent cover; closed by the cross or a drag down, as the
/// picture viewer is. The bearer token goes as a header, and AVPlayer asks with `Range` itself.
struct VideoViewer: View {
    @Environment(\.dismiss) private var dismiss
    let client: AppClient
    let rel: String
    @State private var player: AVPlayer?
    /// Nothing to show yet, or the next seconds are still on their way.
    @State private var waiting = true
    @State private var failed = false
    @State private var drag: CGFloat = 0

    var body: some View {
        let fade = min(max(drag, 0) / 300, 1)
        ZStack {
            Color.black.opacity(1 - fade * 0.7).ignoresSafeArea()
            if let player {
                VideoPlayer(player: player)
                    .offset(y: max(drag, 0))
                    .onReceive(player.publisher(for: \.timeControlStatus)) { waiting = $0 == .waitingToPlayAtSpecifiedRate }
                if let entry = player.currentItem {
                    Color.clear.allowsHitTesting(false)
                        .onReceive(entry.publisher(for: \.status)) { if $0 == .failed { failed = true; self.player = nil } }
                }
                if waiting {
                    WorkProgress().tint(.white).allowsHitTesting(false).accessibilityIdentifier("hm.video.waiting")
                }
            } else if failed {
                ContentUnavailableView("Cannot play", systemImage: "exclamationmark.triangle").foregroundStyle(.white)
            } else {
                WorkProgress().tint(.white)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { g in
                    if g.translation.height > abs(g.translation.width) { drag = g.translation.height }
                }
                .onEnded { g in
                    if g.translation.height > 120 { dismiss() } else { withAnimation(.spring(duration: 0.25)) { drag = 0 } }
                }
        )
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(.black.opacity(0.5), in: Circle())
            }
            .padding()
            .opacity(1 - fade)
            .accessibilityLabel("Close")
        }
        .presentationBackground(.clear)
        .task { await start() }
        .onDisappear { player?.pause() }
    }

    private func start() async {
        guard let (url, headers) = try? await client.stream(rel) else { failed = true; return }
        // Sound even with the ring switch off, as Photos plays.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let p = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])))
        player = p
        p.play()
    }
}

/// Pulled down past the top, the detail closes (hmobile#55). Only a pull that started at rest at
/// the top: a fling up the page bounces past it too. Closed during the pull, not on letting go:
/// a `List` reports its offset but no scroll phase (simulator, iOS 27), so the release is not
/// seen. iOS 18 reports the scroll; on 17 there is the back button only.
private struct PullToClose: ViewModifier {
    let enabled: Bool
    let close: () -> Void
    /// Per frame, so a class: nothing is redrawn for it.
    @State private var track = Track()

    private final class Track {
        var scrolled = Date.distantPast
        var fired = false
    }

    func body(content: Content) -> some View {
        if #available(iOS 18, *), enabled {
            content
                .onScrollGeometryChange(for: CGFloat.self) { g in
                    g.contentOffset.y + g.contentInsets.top
                } action: { _, y in
                    if y > 1 { track.scrolled = .now }
                    if y >= 0 { track.fired = false }
                    if y < -Self.distance, !track.fired, Date.now.timeIntervalSince(track.scrolled) > 0.4 {
                        track.fired = true
                        close()
                    }
                }
        } else {
            content
        }
    }

    private static let distance: CGFloat = 100
}
