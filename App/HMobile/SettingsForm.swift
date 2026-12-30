import HMSDK
import SwiftUI

/// What the action asks beyond its declared fields.
struct FormPurpose {
    /// A stay ends the next morning, not an hour later.
    var overnight = false
    /// Nothing typed is an answer too: the app names it itself.
    var savesEmpty = false
    /// HMTree's Remove a relation: the person's own relatives, by relation.
    var relatives: [String: [String]]?
    /// HMTree's Attach an existing …: the person themselves is not offered.
    var except: String?

    init() {}
    init(_ action: ViewAction, product: String, item: Item?, app: String) {
        overnight = product == "hmtrip" && action.id.hasSuffix("-lodging")
        savesEmpty = product == "hmtrip" && ["start", "connect", "stay"].contains(action.id)
        if product == "hmtree", action.id == "detach", let item {
            relatives = ["parent": "parents", "child": "children", "spouse": "partners"]
                .mapValues { FamilyTree.ids(item[$0], app: app, kind: "person") }
        }
        if product == "hmtree", action.id.hasPrefix("attach_") { except = item?.id }
    }
}

/// A form over an app's declared action (spec §6, `hm-settings/1`): add, edit, share. HMC's own
/// settings and every app's are HMC's web pages (docs/architecture.md). Sections by `group`,
/// one control per `type`; a `deploy` setting is shown, not editable. Only changed keys are saved,
/// all or nothing (§6: one bad key is a 400 and nothing is written), and what comes back replaces
/// the form's state. A secret is never shown: the form says whether one is held (with its
/// fingerprint) and offers a field to replace it; what is typed there lives in memory until the
/// save, and is neither logged nor kept after it. `header` and `footer` are sections of the same
/// list around the form: an item's detail edited in place draws its picture and its other fields.
struct SettingsForm<Header: View, Footer: View>: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.pushNativePage) private var push
    @Environment(\.contentInputs) private var contentInputs
    @Environment(\.locale) private var locale
    @FocusState private var focusedField: String?
    let schema: SettingsSchema
    let config: SettingsConfig
    let save: ([String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig>
    /// One form over many items (select mode): the config holds nothing to compare with, so a key
    /// the person touched is sent as set, even to the value a single item's form would call unchanged.
    var bulk = false
    /// Separate model text is never applied until the person chooses it.
    let proposals: [String: String]
    private var editedField: String?
    private var dateOnlyZone: TimeZone?
    private var purpose = FormPurpose()
    let header: Header
    let footer: Footer

    @State private var current: SettingsConfig
    /// What the person typed or chose, by key; absent while untouched.
    @State private var text: [String: String] = [:]
    @State private var flags: [String: Bool] = [:]
    @State private var selections: [String: [String]] = [:]
    @State private var files: [String: [CarriedAttachment]] = [:]
    @State private var busy = false
    @State private var error: String?
    @State private var refused: String?
    @State private var saved = false
    @State private var proposalField: String?
    @State private var proposalTask: Task<Void, Never>?
    @State private var proposalMessages: [String: ProposalMessage] = [:]

    private struct ProposalMessage {
        let text: String
        let isError: Bool
    }

    init(schema: SettingsSchema, config: SettingsConfig, bulk: Bool = false,
         initialValues: [String: JSONValue] = [:], proposals: [String: String] = [:],
         save: @escaping ([String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig>,
         @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.schema = schema
        self.config = config
        self.bulk = bulk
        self.proposals = proposals
        self.save = save
        self.header = header()
        self.footer = footer()
        _current = State(initialValue: config)
        _text = State(initialValue: initialValues.filter { $0.value.bool == nil }.mapValues(Self.plain))
        _selections = State(initialValue: initialValues.compactMapValues { value in
            if case .array(let entries) = value { return entries.compactMap(\.string) }; return nil
        })
        _flags = State(initialValue: initialValues.compactMapValues(\.bool))
    }

    func meant(for purpose: FormPurpose) -> Self {
        var form = self
        form.purpose = purpose
        return form
    }

    func editingField(_ key: String, dateOnlyIn zone: TimeZone? = nil) -> Self {
        var form = self
        form.editedField = key
        form.dateOnlyZone = zone
        return form
    }

    var body: some View {
        let pending = changes()
        List { rows }.accessibilityIdentifier("hm.form.fields")
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .workIndicator(busy, translated("Saving"))
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    focusedField = nil
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                } label: { Text("Done").frame(minHeight: 44) }
                    .accessibilityIdentifier("hm.form.keyboard.done")
            }
            PaperHeaderItem(placement: .topBarTrailing) {
                Button("Save") { Task { await commit(pending.values) } }
                    .disabled(busy || proposalTask != nil || pending.values.isEmpty && !purpose.savesEmpty || !pending.invalid.isEmpty || !relationChosen || lacksItems)
            }
        }
        // A fresh read from the screen above replaces what was typed.
        .onChange(of: config) { _, c in reset(to: c) }
        .task(id: editedField) {
            guard let editedField else { return }
            focusedField = editedField
        }
        .onDisappear { releaseFiles(); stopProposal() }
    }

    @ViewBuilder private var rows: some View {
        let pending = changes()

        header
        if let error {
            Section { Text(error).foregroundStyle(Theme.danger) }
        }
        ForEach(groups, id: \.id) { g in
            Section {
                ForEach(g.settings.filter(asked), id: \.key) { row($0) }
            } header: {
                if !g.id.isEmpty { Text(Self.title(g.id)) }
            }
        }
        if !pending.invalid.isEmpty {
            Section {} footer: {
                Text(translated("Check: \(pending.invalid.joined(separator: ", "))")).foregroundStyle(Theme.danger)
            }
        }
        if lacksItems { Section {} footer: { Text("Choose at least one photo.").foregroundStyle(.secondary) } }
        if let refused {
            Section {} footer: { Text(refused).foregroundStyle(Theme.danger) }
        }
        if saved {
            Section {} footer: { Text(savedNote).foregroundStyle(.secondary) }
        }
        footer
    }

    // MARK: cards

    // MARK: sections

    private struct Group: Identifiable {
        let id: String
        var settings: [Setting]
    }

    private var inputLanguage: String { locale.language.languageCode?.identifier ?? "en" }

    /// In the schema's order; a setting without a `group` comes first, without a header.
    private var groups: [Group] {
        var out: [Group] = []
        for field in schema.settings {
            let s = field.localizedInput(in: inputLanguage)
            let id = s.group ?? ""
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].settings.append(s) } else { out.append(Group(id: id, settings: [s])) }
        }
        return out.sorted { $0.id.isEmpty && !$1.id.isEmpty }
    }

    private static func title(_ id: String) -> String {
        id.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized
    }

    /// HMBI's custom rule is a question only where Custom is chosen (hmobile#502).
    private func asked(_ s: Setting) -> Bool {
        guard s.key == "rule", let parent = schema.settings.first(where: { $0.key == "repeat" && $0.type == .enum }) else { return true }
        return draftText(parent) == "custom"
    }

    /// An album is made of photos: without one HMFoto refuses it (hmobile#509).
    private var lacksItems: Bool {
        !bulk && contentInputs != nil && schema.settings.contains { s in
            s.key == "items" && s.type == .other("items") && s.isWritable && (selections[s.key] ?? arrayValue(s)).isEmpty
        }
    }

    // MARK: rows

    @ViewBuilder private func row(_ s: Setting) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let disabled = dependencyMissing(s)
            if isFixed(s) {
                LabeledContent(s.label) { Text(shown(s)).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            } else {
                input(s).disabled(disabled || busy)
                proposalRows(s, disabled: disabled)
            }
            if let help = s.help, !help.isEmpty {
                Text(help).font(.caption).foregroundStyle(.secondary)
            }
            modelProposal(s)
            if let source = current.values[s.key]?.source {
                Text(Self.source(source)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44)
        .help(s.help ?? "")
        .id("field:" + s.key)
        .accessibilityIdentifier("admin-field-" + s.key)
    }

    /// Shown, not editable: HMC's deployment sets it, or a household value stands here.
    private func isFixed(_ s: Setting) -> Bool {
        !s.isWritable
    }
    @ViewBuilder private func proposalRows(_ s: Setting, disabled: Bool) -> some View {
        if let action = s.action, [.string, .int, .url].contains(s.type) {
            Button(action.label) { requestProposal(s) }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .disabled(disabled || busy || proposalTask != nil)
                .accessibilityIdentifier("hm.setting.propose." + s.key)
            if proposalField == s.key {
                WorkProgress(translated("Requesting proposal"))
            }
            if let message = proposalMessages[s.key] {
                Text(message.text).font(.footnote)
                    .foregroundStyle(message.isError ? Theme.danger : Theme.muted)
            }
        }
    }
    @ViewBuilder private func modelProposal(_ s: Setting) -> some View {
        if let proposal = proposals[s.key], s.type == .string,
           proposal != (text[s.key] ?? value(s)?.string ?? "") {
            Text("Model proposal").font(.caption).foregroundStyle(.secondary)
            Text(verbatim: proposal).textSelection(.enabled)
            Button("Use proposal") { text[s.key] = proposal; saved = false }
                .buttonStyle(.borderless)
        }
    }

    /// Both halves of "their parent, this person" have to be said, and to belong together.
    private var relationChosen: Bool {
        guard let relatives = purpose.relatives else { return true }
        return relatives[text["rel"] ?? ""]?.contains(text["person"] ?? "") == true
    }

    @ViewBuilder private func input(_ s: Setting) -> some View {
        if let relatives = purpose.relatives, s.key == "person", let source = contentInputs {
            RelativePicker(setting: s, source: source, ids: relatives[text["rel"] ?? ""], selected: Binding(
                get: { text[s.key] ?? "" }, set: { text[s.key] = $0; saved = false }))
        } else {
            control(s)
        }
    }

    @ViewBuilder private func control(_ s: Setting) -> some View {
        switch s.type {
        case .bool:
            Toggle(s.label, isOn: Binding(get: { flags[s.key] ?? (value(s)?.bool ?? false) },
                                          set: { flags[s.key] = $0; saved = false }))
        case .enum:
            if s.choiceLabels != nil { declaredChoice(s) } else { picker(s) }
        case .int:
            field(s, keyboard: .numberPad)
        case .url:
            field(s, keyboard: .URL)
        case .secret:
            secret(s)
        case .string:
            if s.choicesURL != nil {
                declaredChoice(s)
            } else { field(s, keyboard: .default) }
        case .date, .datetime:
            date(s)
        case .other, .purpose:
            if contentInputs != nil && s.type == .other("lines") {
                lineList(s)
            } else if s.type == .other("file"), let source = contentInputs {
                ContentFilePicker(setting: s, source: source, selected: Binding(
                    get: { files[s.key] ?? [] }, set: { files[s.key] = $0; saved = false }))
            } else if s.type == .other("items"), let source = contentInputs, s.itemKind != nil {
                ContentItemsPicker(setting: s, source: source, selected: Binding(
                    get: { selections[s.key] ?? arrayValue(s) },
                    set: { selections[s.key] = $0; saved = false }))
            } else if s.type == .other("item"), let source = contentInputs, s.itemKind != nil {
                ContentItemPicker(setting: s, source: source, except: purpose.except, selected: Binding(
                    get: {
                        let raw = text[s.key] ?? value(s)?.string ?? ""
                        if let uri = ItemURI(raw), uri.app == source.app, uri.kind == s.itemKind { return uri.id }
                        return raw
                    },
                    set: { text[s.key] = $0; saved = false }))
            } else {
                LabeledContent(s.label) { Text(shown(s)).foregroundStyle(.secondary) }
            }
        }
    }

    private func arrayValue(_ s: Setting) -> [String] {
        if case .array(let values) = value(s) { return values.compactMap(\.string) }
        return []
    }

    private func lineList(_ s: Setting) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.label).font(.subheadline)
            TextEditor(text: Binding(get: { text[s.key] ?? arrayValue(s).joined(separator: "\n") },
                                    set: { text[s.key] = $0; saved = false }))
                .font(.system(.body, design: .monospaced)).frame(height: 132)
                .focused($focusedField, equals: s.key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityLabel(s.label).accessibilityIdentifier("menu-lines-" + s.key)
            if let max = s.contentLineLimit { Text("One per line, up to \(max).").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func field(_ s: Setting, keyboard: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.label).font(.subheadline)
            TextField(s.defaultValue.map(Self.plain) ?? "", text: Binding(get: { text[s.key] ?? value(s).map(Self.plain) ?? "" },
                                                                         set: { typed($0, s) }),
                      axis: s.type == .string ? .vertical : .horizontal)
                .keyboardType(keyboard)
                .accessibilityLabel(s.label)
                .focused($focusedField, equals: s.key)
                .submitLabel(.done).onSubmit { focusedField = nil }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    /// A title is one line that wraps: the Done key ends it, and put a line break into it before (hmobile#502).
    private func typed(_ new: String, _ s: Setting) {
        guard ["title", "name", "given", "surname", "location", "place"].contains(s.key), new.contains("\n") else { setDraft(new, for: s); return }
        // One break is the key; several come with a paste and become spaces.
        if new.count == draftText(s).count + 1 { focusedField = nil; return }
        setDraft(new.split(separator: "\n").joined(separator: " "), for: s)
    }

    private func picker(_ s: Setting) -> some View {
        let chosen = text[s.key] ?? value(s)?.string ?? ""
        let choices = s.choices ?? []
            .filter { choice in s.key != "rel" || purpose.relatives.map { $0[choice]?.isEmpty == false } ?? true }
        // A stored value the choices do not list (or none yet) still needs a tag to show.
        let options = choices.contains(chosen) ? choices : [chosen] + choices
        return Picker(s.label, selection: Binding(get: { chosen }, set: {
            if s.key == "rel", purpose.relatives != nil { text["person"] = nil }
            setDraft($0, for: s)
        })) {
            ForEach(options, id: \.self) { Text(choiceTitle($0, of: s)).tag($0) }
        }
    }
    private func choiceTitle(_ choice: String, of s: Setting) -> String {
        if choice.isEmpty {
            return s.key == "routing_default_app" ? translated("First app that accepts the type") : translated("Not set")
        }
        if s.inputChoiceTexts != nil { return s.choiceLabel(choice, in: inputLanguage) }
        return ChoiceWords.of(choice, key: s.key) ?? choice
    }

    private func draftText(_ field: Setting) -> String {
        text[field.key] ?? value(field).map(Self.plain) ?? ""
    }

    private func dependencyMissing(_ field: Setting) -> Bool {
        var visited = Set([field.key])
        var parentKey = field.dependsOn
        while let key = parentKey {
            guard visited.insert(key).inserted,
                  let parent = schema.settings.first(where: { $0.key == key }),
                  !draftText(parent).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return true }
            parentKey = parent.dependsOn
        }
        return false
    }

    private func setDraft(_ newValue: String, for field: Setting) {
        let changedPlace = ["location_country", "location_city"].contains(field.key) && newValue != draftText(field)
        text[field.key] = newValue
        saved = false
        if changedPlace || newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var cleared: Set<String> = [field.key]
            var queue = [field.key]
            while let parent = queue.popLast() {
                for child in schema.settings where child.isWritable && child.dependsOn == parent {
                    if cleared.insert(child.key).inserted {
                        text[child.key] = ""
                        queue.append(child.key)
                    }
                }
            }
        }
    }

    private func controlValues() -> [String: JSONValue] {
        Dictionary(schema.settings.filter { $0.type != .secret }.map { field in
            let result: JSONValue
            switch field.type {
            case .bool: result = flags[field.key].map(JSONValue.bool) ?? value(field) ?? .null
            case .int: result = Int(draftText(field)).map { .number(Double($0)) } ?? .null
            case .string, .enum, .url, .date, .datetime: result = .string(draftText(field))
            default: result = value(field) ?? .null
            }
            return (field.key, result)
        }, uniquingKeysWith: { first, _ in first })
    }

    private func declaredChoice(_ field: Setting) -> some View {
        let currentValue = draftText(field)
        let currentLabel = field.choiceLabels?[currentValue] ?? currentValue
        let inputs = controlValues()
        let page = NativePage {
            SettingChoicesPage(field: field, selected: currentValue) { () throws(HMError) in
                if field.choicesURL != nil {
                    return try await session.client.settingChoices(field, schema: schema, values: inputs)
                }
                return (field.choices ?? []).map { SettingChoice(value: $0) }
            } pick: { choice in
                guard !dependencyMissing(field) else { return }
                setDraft(choice.value, for: field)
                for destination in schema.settings where destination.isWritable && !dependencyMissing(destination) {
                    guard [.string, .enum, .int, .url].contains(destination.type),
                          let fill = choice.fills?[destination.key],
                          let value = fill.string ?? fill.int.map(String.init)
                    else { continue }
                    setDraft(value, for: destination)
                }
            }
        }
        return Button { push(page) } label: {
            HStack {
                Text(field.label)
                Spacer()
                Text(currentLabel.isEmpty ? translated("Not set") : currentLabel).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.borderless)
    }

    private func requestProposal(_ field: Setting) {
        guard proposalTask == nil, let action = field.action else { return }
        focusedField = nil
        let inputs = controlValues()
        let observed = Set(action.sends + [field.key])
        proposalMessages[field.key] = nil
        proposalField = field.key
        proposalTask = Task {
            defer {
                if !Task.isCancelled { proposalTask = nil; proposalField = nil }
            }
            do throws(HMError) {
                let result = try await session.client.settingProposal(field, schema: schema, values: inputs)
                let current = controlValues()
                guard !Task.isCancelled, observed.allSatisfy({ current[$0] == inputs[$0] }) else { return }
                setDraft(Self.plain(result.value), for: field)
                proposalMessages[field.key] = result.note.map { ProposalMessage(text: $0, isError: false) }
            } catch {
                guard !Task.isCancelled else { return }
                if case .unauthenticated = error { session.expired(); return }
                proposalMessages[field.key] = ProposalMessage(text: SignInView.message(error), isError: true)
            }
        }
    }

    private func stopProposal() {
        proposalTask?.cancel()
        proposalTask = nil
        proposalField = nil
    }

    /// An action form's `date` or `datetime` (1.16): a picker, sent as `YYYY-MM-DD` or RFC 3339
    /// with the device's offset. Unset, a Set button rather than a picker, which would show today
    /// as if it were the value.
    @ViewBuilder private func date(_ s: Setting) -> some View {
        let time = s.type == .datetime
        if time, let zone = dateOnlyZone, s.key == editedField {
            calendarDay(s, zone: zone)
        } else if let raw = text[s.key] ?? value(s)?.string, let d = Self.instant(raw) {
            let picker = DatePicker(s.label, selection: Binding(get: { d }, set: { text[s.key] = Self.stamp($0, time: time); saved = false }),
                                    displayedComponents: time ? [.date, .hourAndMinute] : [.date])
            if editedField == s.key { picker.datePickerStyle(.wheel) }
            else { picker }
            clearing(s)
        } else {
            LabeledContent(s.label) {
                Button("Set") { text[s.key] = Self.stamp(proposal(s, time: time), time: time); saved = false }
            }
        }
    }

    /// An end follows the start of the same form by an hour, or falls on its day; without a start,
    /// and for every other date, the next full hour or today.
    private func proposal(_ s: Setting, time: Bool) -> Date {
        // The start is read from the record: a page that edits one field at a time shows only the end.
        if let start = ["end": "start", "ends": "starts"][s.key],
           let raw = text[start] ?? current.values[start]?.value?.string, let from = Self.instant(raw) {
            if purpose.overnight, time {
                let calendar = EuropeanFormat.calendar()
                return calendar.date(byAdding: .day, value: 1, to: from)
                    .flatMap { calendar.date(bySettingHour: 11, minute: 0, second: 0, of: $0) } ?? from.addingTimeInterval(86400)
            }
            return time ? from.addingTimeInterval(3600) : from
        }
        return time ? Self.ahead(of: Date()) : Date()
    }

    /// A time to start from: the next full hour, at least half an hour away. The current minute
    /// made a new task overdue as it was saved.
    static func ahead(of now: Date) -> Date {
        let calendar = EuropeanFormat.calendar()
        let soon = now.addingTimeInterval(30 * 60)
        return calendar.nextDate(after: soon, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? soon
    }

    /// Back to no date. A start is what a record hangs on (HMBI refuses to clear it), and HMTrip
    /// reads an empty time as unchanged: those take another time, not none.
    @ViewBuilder private func clearing(_ s: Setting) -> some View {
        let held = value(s)?.string?.isEmpty == false
        if !held || !["start", "starts", "ends"].contains(s.key) {
            Button("Remove the date") { text[s.key] = held ? "" : nil; saved = false }
                .buttonStyle(.borderless).foregroundStyle(Theme.danger)
                .frame(minHeight: 44)
                .accessibilityIdentifier("hm.form.clear." + s.key)
        }
    }

    private func calendarDay(_ field: Setting, zone: TimeZone) -> some View {
        var calendar = EuropeanFormat.calendar()
        calendar.timeZone = zone
        let raw = text[field.key] ?? value(field)?.string
        let local = raw.flatMap(ItemDate.init).flatMap {
            calendar.date(from: DateComponents(year: $0.year, month: $0.month, day: $0.day, hour: 12))
        }
        let format = ISO8601DateFormatter()
        format.timeZone = zone
        return DatePicker(field.label, selection: Binding(get: { local ?? Date() }, set: { chosen in
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: chosen) ?? chosen
            let savedTime = field.key == "start" ? value(field)?.string.flatMap(Self.instant) : nil
            let clock = savedTime.map { calendar.dateComponents([.hour, .minute, .second], from: $0) }
            let adjusted = clock.flatMap {
                calendar.date(bySettingHour: $0.hour ?? 12, minute: $0.minute ?? 0, second: $0.second ?? 0, of: noon)
            }
            text[field.key] = format.string(from: adjusted ?? noon)
            saved = false
        }), displayedComponents: .date)
        .environment(\.timeZone, zone)
        .datePickerStyle(.wheel)
    }

    /// A date or datetime value as the picker's instant; a date is midday local, clear of DST edges.
    static func instant(_ raw: String) -> Date? {
        guard let d = ItemDate(raw) else { return nil }
        if let i = d.instant { return i }
        return EuropeanFormat.calendar().date(from: DateComponents(year: d.year, month: max(d.month, 1), day: max(d.day, 1), hour: 12))
    }

    static func stamp(_ d: Date, time: Bool) -> String {
        if time {
            let f = ISO8601DateFormatter()
            f.timeZone = .current
            f.formatOptions = [.withInternetDateTime]
            return f.string(from: d)
        }
        let c = EuropeanFormat.calendar().dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 1, c.day ?? 1)
    }

    private func secret(_ s: Setting) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.label).font(.subheadline)
            secretField(s)
        }
    }
    private func secretField(_ s: Setting) -> some View {
        SecureField(current.values[s.key]?.set == true ? "Token set · leave empty to keep" : "Not set", text: Binding(get: { text[s.key] ?? "" },
                                                                            set: { text[s.key] = $0; saved = false }))
            .accessibilityLabel(s.label)
            .focused($focusedField, equals: s.key)
            .submitLabel(.done).onSubmit { focusedField = nil }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    // MARK: values

    /// What the config holds, else the schema's default. A secret has neither.
    private func value(_ s: Setting) -> JSONValue? {
        if case .some(.null) = current.values[s.key]?.value { return s.defaultValue }
        return current.values[s.key]?.value ?? s.defaultValue
    }

    private func shown(_ s: Setting) -> String {
        if s.type == .secret { return current.values[s.key]?.set == true ? translated("Saved") : translated("Not set") }
        if s.type == .other("location") { return HomeLocation.from(value(s))?.summary ?? translated("Not set") }
        return value(s).map(Self.plain) ?? translated("Not set")
    }

    private static func plain(_ v: JSONValue) -> String {
        switch v {
        case .string(let s): return s
        case .number(let n): return v.int.map(String.init) ?? String(n)
        case .bool(let b): return b ? translated("Yes") : translated("No")
        case .null: return ""
        case .array(let entries): return entries.compactMap(\.string).joined(separator: "\n")
        case .object: return "…"
        }
    }

    private static func source(_ s: String) -> String {
        switch s {
        case "page": return translated("Set here")
        case "env": return translated("From HMC's environment")
        case "default": return translated("Default")
        default: return s
        }
    }

    private var savedNote: String {
        contentInputs?.client.carried != nil ? translated("Queued on this device. Check Pending changes for delivery.") : translated("Saved.")
    }

    // MARK: save

    /// The changed keys only, and the labels of those that cannot be sent as typed.
    private func changes() -> (values: [String: JSONValue], invalid: [String]) {
        var out: [String: JSONValue] = [:]
        var invalid: [String] = []
        for s in schema.settings where s.isWritable {
            let held = bulk ? nil : value(s)
            switch s.type {
            case .bool:
                if let f = flags[s.key], bulk || held?.bool != f { out[s.key] = .bool(f) }
            case .int:
                guard let t = text[s.key]?.trimmingCharacters(in: .whitespaces) else { continue }
                if t.isEmpty { if held != nil { invalid.append(s.label(in: inputLanguage)) } }
                else if let n = Int(t) { if held?.int != n { out[s.key] = .number(Double(n)) } }
                else { invalid.append(s.label(in: inputLanguage)) }
            case .secret:
                if let t = text[s.key], !t.isEmpty { out[s.key] = .string(t) }
            case .date, .datetime:
                // An empty text is no date; `null` is how one is cleared.
                guard let t = text[s.key], bulk || .string(t) != (held ?? .string("")) else { continue }
                out[s.key] = t.isEmpty ? .null : .string(t)
            case .string, .url, .enum:
                if let t = text[s.key], bulk || .string(t) != (held ?? .string("")) {
                    out[s.key] = .string(t)
                }
            case .other, .purpose:
                if contentInputs != nil && s.type == .other("lines"), let raw = text[s.key] {
                    let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    let next = JSONValue.array(lines.map(JSONValue.string))
                    if bulk || next != held { out[s.key] = next }
                    if let max = s.contentLineLimit, lines.count > max { invalid.append(s.label(in: inputLanguage)) }
                } else if s.type == .other("items"), s.itemKind != nil, contentInputs != nil,
                          let selected = selections[s.key] {
                    if selected.isEmpty || Set(selected).count != selected.count { invalid.append(s.label(in: inputLanguage)) }
                    else {
                        let next = JSONValue.array(selected.map(JSONValue.string))
                        if bulk || next != held { out[s.key] = next }
                    }
                } else if s.type == .other("file"), let picked = files[s.key], !picked.isEmpty {
                    out[s.key] = s.fileMany == true ? .array(picked.map(\.selection)) : picked[0].selection
                } else if s.type == .other("item"), s.itemKind != nil, contentInputs != nil,
                   let selected = text[s.key], .string(selected) != held {
                    if selected.isEmpty { invalid.append(s.label(in: inputLanguage)) }
                    else { out[s.key] = .string(selected) }
                }
            }
        }
        return (out, invalid)
    }

    private func commit(_ values: [String: JSONValue]) async {
        busy = true
        defer { busy = false }
        do {
            let r = try await save(values)
            reset(to: r.value)
            refused = r.refused
            error = nil
            saved = true
        } catch {
            saved = false
            if case .unauthenticated = error { session.expired(); return }
            self.error = SignInView.message(error)
        }
    }

    private func reset(to c: SettingsConfig) {
        releaseFiles()
        stopProposal()
        proposalMessages = [:]
        current = c
        text = [:]
        flags = [:]
        selections = [:]
        files = [:]
    }
    private func releaseFiles() {
        let held = files.values.flatMap { $0 }, outbox = contentInputs?.client.carried?.outbox
        Task { for file in held { try? await outbox?.releasePickedFile(file.id) } }
    }
}

extension SettingsForm where Header == EmptyView, Footer == EmptyView {
    init(schema: SettingsSchema, config: SettingsConfig, bulk: Bool = false,
         initialValues: [String: JSONValue] = [:], proposals: [String: String] = [:],
         save: @escaping ([String: JSONValue]) async throws(HMError) -> Partial<SettingsConfig>) {
        self.init(schema: schema, config: config, bulk: bulk, initialValues: initialValues,
                  proposals: proposals, save: save, header: { EmptyView() }, footer: { EmptyView() })
    }
}
