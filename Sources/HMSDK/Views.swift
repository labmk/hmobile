import Foundation

// Views (contract 1.17, spec §13): what an app's content looks like to a generic client, so one
// native list, detail and form draws any app. Built from the text spec, not from an app's code.

/// A text per language: `en` always, other keys two-letter codes.
public struct Localized: Sendable, Equatable, Codable {
    public let texts: [String: String]
    public init(_ texts: [String: String]) { self.texts = texts }
    public init(from d: Decoder) throws {
        texts = try d.singleValueContainer().decode([String: String].self)
        guard texts["en"] != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "no en"))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(texts)
    }

    /// The household language when the app has it, else `en`.
    public func text(in lang: String) -> String { texts[lang] ?? texts["en"] ?? "" }
}

public enum FieldType: Sendable, Equatable, Decodable {
    case text, number, bool, date, datetime, image, geo, ref, uri, `enum`
    /// A path relative to the base, fetched with the token; it answers `Range` (1.14).
    case video, file
    /// A word from a later minor: the field is dropped, the rest of the entity draws (1.14).
    case other(String)

    public init(from d: Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        switch s {
        case "text": self = .text
        case "number": self = .number
        case "bool": self = .bool
        case "date": self = .date
        case "datetime": self = .datetime
        case "image": self = .image
        case "geo": self = .geo
        case "ref": self = .ref
        case "uri": self = .uri
        case "enum": self = .enum
        case "video": self = .video
        case "file": self = .file
        default: self = .other(s)
        }
    }
}

public enum FieldRole: Sendable, Equatable, Decodable {
    case title, subtitle, thumb, date, geo
    case other(String)

    public init(from d: Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        switch s {
        case "title": self = .title
        case "subtitle": self = .subtitle
        case "thumb": self = .thumb
        case "date": self = .date
        case "geo": self = .geo
        default: self = .other(s)
        }
    }
}

public struct ViewField: Sendable, Equatable, Decodable {
    public let key: String
    public let type: FieldType
    public let role: FieldRole?
    public let label: Localized?
    /// A ref's kind.
    public let of: String?
    public let many: Bool?
    public let choices: [String]?

    /// Its label, else its key (§13), capitalised as a label is.
    public func title(in lang: String) -> String {
        label?.text(in: lang) ?? key.prefix(1).uppercased() + key.dropFirst().replacingOccurrences(of: "_", with: " ")
    }
    public var isMany: Bool { many ?? false }
}

/// A generic layout, or a bespoke one the app names (`custom:<app>.<module>`).
public enum ViewLayout: Sendable, Equatable, Hashable, Decodable {
    case list, gallery, timeline, map
    case custom(String)

    public init(from d: Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        switch s {
        case "list": self = .list
        case "gallery": self = .gallery
        case "timeline": self = .timeline
        case "map": self = .map
        default: self = .custom(s.hasPrefix("custom:") ? String(s.dropFirst(7)) : s)
        }
    }

    /// The role a generic layout needs on one of the entity's fields.
    var needs: FieldRole? {
        switch self {
        case .list: .title
        case .gallery: .thumb
        case .timeline: .date
        case .map: .geo
        case .custom: nil
        }
    }
}

public struct ViewAction: Sendable, Equatable, Decodable, Identifiable {
    public let id: String
    public let label: Localized
    public let method: String
    public let path: String
    /// hm-settings/1 fields without layer, group or ref (§13): one renderer for settings and
    /// content, so each decodes into a writable `Setting`.
    public let form: [Setting]
    /// Acts on several items at once (1.15): offered in select mode, sent with `ids`.
    public let many: Bool
    /// POST here for initial form values and separate proposals; never saves content (§13).
    public let prepare: String?
    public let when: [String: [String]]?

    public func offered(on item: Item) -> Bool {
        when?.allSatisfy { key, choices in item[key]?.string.map(choices.contains) ?? false } ?? true
    }

    public var isDelete: Bool { method == "DELETE" }
    public func requestsHMFotoDeviceDeletion(app: String) -> Bool {
        guard app == "hmfoto", isDelete, id == "delete_device", onItem else { return false }
        return URLComponents(string: path.replacingOccurrences(of: "{id}", with: "item"))?
            .queryItems?.contains(URLQueryItem(name: "device", value: "true")) == true
    }
    /// Names an item's `{id}`: offered on the item, and in select mode one call per pick.
    public var onItem: Bool { path.contains("{id}") }
    /// Names no `{id}` and is not `many` (1.15): it creates on the entity, offered beside the
    /// list and on its empty state.
    public var onEntity: Bool { !onItem && !many }

    init(id: String, label: Localized, method: String, path: String, form: [Setting]) {
        self.id = id; self.label = label; self.method = method; self.path = path
        self.form = form; many = false; prepare = nil; when = nil
    }
    static func choiceCreate(_ filter: ViewEntity.Filter) -> ViewAction? {
        guard let create = filter.create, let path = filter.path else { return nil }
        return ViewAction(id: "choice:" + filter.key, label: create.label, method: "POST", path: path, form: create.form)
    }

    enum CodingKeys: String, CodingKey { case id, label, method, path, form, many, prepare, when }
    struct Input: Decodable, Sendable {
        let key: String, type: SettingType, choices: [String]?, label: String, help: String?
        let defaultValue: JSONValue?
        let of: String?
        let accepts: [String]?
        let maxBytes: Int?
        let max: Int?
        let many: Bool?
        let labels: Localized?
        let helps: Localized?
        let choiceTexts: [String: Localized]?
        enum CodingKeys: String, CodingKey {
            case key, type, choices, label, help, of, accepts, many, max, labels, helps
            case maxBytes = "max_bytes", defaultValue = "default", choiceTexts = "choices_texts"
        }
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(Localized.self, forKey: .label)
        method = try c.decode(String.self, forKey: .method)
        path = try c.decode(String.self, forKey: .path)
        many = try c.decodeIfPresent(Bool.self, forKey: .many) ?? false
        form = try Self.inputs(c.decodeIfPresent([Input].self, forKey: .form) ?? [])
        prepare = try c.decodeIfPresent(String.self, forKey: .prepare)
        when = try c.decodeIfPresent([String: [String]].self, forKey: .when)
        if let prepare {
            guard onItem, !many, !isDelete, !form.isEmpty,
                  prepare.components(separatedBy: "{id}").count == 2,
                  !prepare.hasPrefix("/"), !prepare.contains(":"),
                  !prepare.contains("?"), !prepare.contains("#"),
                  !prepare.contains("%"), !prepare.contains("\\"),
                  !prepare.components(separatedBy: "/").contains(".."),
                  !prepare.contains(where: { $0.isWhitespace }) else {
                throw DecodingError.dataCorruptedError(forKey: .prepare, in: c,
                    debugDescription: "prepare must be a relative item path on a non-delete form action")
            }
        }
    }

    static func inputs(_ inputs: [Input]) throws -> [Setting] {
        try inputs.map { input in
            if (input.labels != nil && input.labels?.texts["en"] != input.label)
                || (input.helps != nil && input.helps?.texts["en"] != input.help) {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "English text must match the plain input text"))
            }
            if let texts = input.choiceTexts {
                guard input.type == .enum, Set(texts.keys).isSubset(of: Set(input.choices ?? [])) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Localized choices must name enum choices"))
                }
            }
            return Setting(key: input.key, layer: "instance", type: input.type, choices: input.choices,
                           defaultValue: input.defaultValue, ref: nil, label: input.label, help: input.help,
                           group: nil, itemKind: input.of, fileAccepts: input.accepts, fileMaxBytes: input.maxBytes,
                           fileMany: input.many, contentLineLimit: input.max, inputLabels: input.labels,
                           inputHelps: input.helps, inputChoiceTexts: input.choiceTexts)
        }
    }
}

public enum ListDateOrder: String, Sendable { case newest, oldest }

public struct ViewEntity: Sendable, Equatable, Decodable, Identifiable {
    /// Whether reaching the next page needs an explicit More action.
    public func stopsAutomaticPaging(after item: Item?, order: ListDateOrder = .newest, now: Date = Date()) -> Bool {
        guard let days = list.window, days > 0, let key = field(.date)?.key else { return false }
        guard order == .newest, let value = item?[key]?.string else { return true }
        return !OfflineWindow.includes(value, days: days, now: now)
    }

    public struct List: Sendable, Equatable, Decodable {
        public let path: String
        /// `cursor` (the default) or `none`.
        public let page: String?
        public let search: Bool?
        /// `order=random` over the whole list (1.14).
        public let random: Bool?
        /// `histogram=month` and `until=` (1.14).
        public let histogram: Bool?
        /// Date direction is declared separately from random ordering (1.46).
        public let order: Bool?
        public struct Range: Sendable, Equatable, Decodable {
            public let end: String
            public let days: Int
        }
        public let range: Range?
        public let window: Int?
        /// Choices and chips that narrow the list (1.15, 1.16); see `ViewEntity.filters`, `choices`.
        public let filters: [Filter]?
        /// `match=picture`, the opt-in search by picture (1.16, needs `search`).
        public let picture: Bool?
        public var pages: Bool { page != "none" }
        public var searchable: Bool { search ?? false }
        public var byPicture: Bool { searchable && (picture ?? false) }
        public var randomizes: Bool { random ?? false }
        public var hasHistogram: Bool { histogram ?? false }
    }
    /// `{key, label?, path?, create?}` (1.15, 1.16). With `path`, a choice list drawn as tabs with
    /// All first, sent as `?<key>=<id>`; without, a `bool`, `enum` or `ref` field the list narrows
    /// by, sent as `?<key>=<value>`.
    public struct Filter: Sendable, Equatable, Decodable, Identifiable {
        public let key: String
        public var id: String { key }
        public let label: Localized?
        public let path: String?
        /// The carried kind whose items have these choice ids (1.33).
        public let of: String?
        /// A choice filter's create (1.16): `POST path` with the form answers 201 `{id, title}`.
        public let create: Create?
        public let defaultLabel: Localized?
        public let seen: String?
        public var isChoice: Bool { path != nil }
        public struct Create: Sendable, Equatable, Decodable {
            public let label: Localized
            public let form: [Setting]
            enum CodingKeys: String, CodingKey { case label, form }
            public init(from d: Decoder) throws {
                let c = try d.container(keyedBy: CodingKeys.self)
                label = try c.decode(Localized.self, forKey: .label)
                form = try ViewAction.inputs(c.decodeIfPresent([ViewAction.Input].self, forKey: .form) ?? [])
            }
            public var formSchema: SettingsSchema { SettingsSchema(schema: "hm-settings/1", settings: form) }
            /// The form starts empty, as an entity action's.
            public var blank: SettingsConfig { SettingsConfig(values: [:]) }
        }
        enum CodingKeys: String, CodingKey {
            case key, label, path, of, create, seen
            case defaultLabel = "default_label"
        }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            // A label in a shape this client does not read falls back to the field's.
            label = (try? c.decodeIfPresent(Localized.self, forKey: .label)) ?? nil
            path = try c.decodeIfPresent(String.self, forKey: .path)
            of = try c.decodeIfPresent(String.self, forKey: .of)
            defaultLabel = (try? c.decodeIfPresent(Localized.self, forKey: .defaultLabel)) ?? nil
            let seenRoute = try? c.decodeIfPresent(String.self, forKey: .seen)
            if let seenRoute, path != nil, !seenRoute.isEmpty, !seenRoute.hasPrefix("/"),
               !seenRoute.contains(where: { $0.isWhitespace || ":?#%\\".contains($0) }),
               !seenRoute.split(separator: "/").contains("..") {
                seen = seenRoute
            } else {
                seen = nil
            }
            // A create this client cannot read leaves the choices, not the filter.
            create = path == nil ? nil : ((try? c.decodeIfPresent(Create.self, forKey: .create)) ?? nil)
        }
    }
    public struct Detail: Sendable, Equatable, Decodable { public let path: String }
    /// How a gallery draws this entity (proposed 1.15, hmkit#241): `square` a contact sheet,
    /// `whole` a stream; `columns` the counts offered on a phone, the first the default.
    public struct Gallery: Sendable, Equatable, Decodable {
        public let tile: String?
        public let columns: [Int]?
        public init(tile: String?, columns: [Int]?) { self.tile = tile; self.columns = columns }
        public var crops: Bool { tile == "square" }
        /// 1 to 6, as the spec bounds them; none valid is the default `[1, 2]`.
        public var counts: [Int] {
            let c = (columns ?? []).filter { (1...6).contains($0) }
            return c.isEmpty ? [1, 2] : c
        }
        public var range: ClosedRange<Int> { counts.min()!...counts.max()! }
        public var start: Int { counts[0] }
    }

    public let kind: String
    public let title: Localized
    public let icon: String?
    public let list: List
    public let detail: Detail
    public let fields: [ViewField]
    public fileprivate(set) var layouts: [ViewLayout]
    public let actions: [ViewAction]
    /// The actions on one item; entity and `many` actions (1.15) are offered on the list.
    public var itemActions: [ViewAction] { actions.filter(\.onItem) }
    public func itemActions(for item: Item) -> [ViewAction] { itemActions.filter { $0.offered(on: item) } }
    public var entityActions: [ViewAction] { actions.filter(\.onEntity) }
    public var manyActions: [ViewAction] { actions.filter { $0.many && !$0.onItem } }
    /// Absent from an app before 1.15.
    public let gallery: Gallery?
    /// The map index (1.61): every placed item in one answer with an ETag. Absent: page the list.
    public let map: MapIndexPath?

    public var id: String { kind }

    enum CodingKeys: String, CodingKey { case kind, title, icon, list, detail, fields, layouts, actions, gallery, map }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        title = try c.decode(Localized.self, forKey: .title)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        list = try c.decode(List.self, forKey: .list)
        detail = try c.decode(Detail.self, forKey: .detail)
        // A field of a type this client does not know is dropped, not the entity (1.14).
        fields = try c.decode([ViewField].self, forKey: .fields).filter {
            if case .other = $0.type { return false }
            return true
        }
        let words = try c.decode([String].self, forKey: .layouts)
        let decoded = try c.decode([ViewLayout].self, forKey: .layouts)
        layouts = zip(words, decoded).compactMap { word, layout in
            if case .custom = layout, !word.hasPrefix("custom:") { return nil }
            return layout
        }
        let availableFields = fields
        actions = (try c.decodeIfPresent([ViewAction].self, forKey: .actions) ?? []).filter { action in
            guard let when = action.when else { return true }
            return action.onItem && !action.many && !when.isEmpty && when.allSatisfy { key, choices in
                guard let field = availableFields.first(where: { $0.key == key }), field.type == .enum, !field.isMany,
                      let allowed = field.choices else { return false }
                return !choices.isEmpty && choices.allSatisfy(allowed.contains)
            }
        }
        // A malformed gallery hint is no reason to lose the entity.
        gallery = (try? c.decodeIfPresent(Gallery.self, forKey: .gallery)) ?? nil
        // Only with the map layout and a geo field, as the spec requires; a malformed one is ignored.
        let m = (try? c.decodeIfPresent(MapIndexPath.self, forKey: .map)) ?? nil
        map = layouts.contains(.map) && fields.contains { $0.role == .geo } ? m : nil
    }

    public func field(_ role: FieldRole) -> ViewField? { fields.first { $0.role == role } }

    /// The choice filters (1.15): tabs above every layout, All first.
    public var choices: [Filter] { (list.filters ?? []).filter(\.isChoice) }

    /// The field filters this client can offer, each with its field: a `bool`, an `enum` with
    /// choices, or a `ref`, never `many` (1.16). One naming another field is dropped, not the list.
    public var filters: [OfferedFilter] {
        (list.filters ?? []).compactMap { f in
            guard !f.isChoice, let fd = fields.first(where: { $0.key == f.key }),
                  !fd.isMany || fd.type == .ref else { return nil }
            switch fd.type {
            case .bool, .ref: return OfferedFilter(filter: f, field: fd)
            case .enum: return (fd.choices ?? []).isEmpty ? nil : OfferedFilter(filter: f, field: fd)
            default: return nil
            }
        }
    }

    /// False when a field carries a role this client does not know, or the required title is
    /// missing (a title of an unknown type was dropped with its field). Roles are still closed.
    public var isDrawable: Bool {
        guard field(.title) != nil else { return false }
        return !fields.contains {
            if case .other = $0.role { return true }
            return false
        }
    }

    /// The custom modules this client has for this entity, each when the entity carries what
    /// it reads: `hmtree.canvas` (FamilyTree.fits), `hmtrip.itinerary` (Itinerary.fits),
    /// `hmbi.calendar` (Agenda.fits), `hmcards.scan` (CardScan.fits).
    public var modules: Set<String> {
        var m: Set<String> = []
        if FamilyTree.fits(self) { m.insert(FamilyTree.module) }
        if Itinerary.fits(self) { m.insert(Itinerary.module) }
        if Agenda.fits(self) { m.insert(Agenda.module) }
        if CardScan.fits(self) { m.insert(CardScan.module) }
        return m
    }

    /// Every layout of the app's this client draws, in the app's order: a generic one whose role
    /// is present, or a custom module it has (`modules`, else this client's own). Empty when none
    /// is: the app's web view.
    public func drawable(modules: Set<String>? = nil) -> [ViewLayout] {
        guard isDrawable else { return [] }
        let have = modules ?? self.modules
        return layouts.filter {
            if case .custom(let m) = $0 { return have.contains(m) }
            return $0.needs.map { field($0) != nil } ?? false
        }
    }

    /// The first layout this client draws, the one an entity opens in (§13). The others stay
    /// a tap away: every real app lists `list` first, so the first alone hid gallery,
    /// timeline and map (operator on mkphone, 2026-10-23).
    public func layout(modules: Set<String>? = nil) -> ViewLayout? { drawable(modules: modules).first }
}

/// One of a choice filter's choices (1.15): a tree of hmtree, an album.
public struct Choice: Sendable, Equatable, Decodable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let unread: Int?
    public init(id: String, title: String, unread: Int? = nil) {
        self.id = id; self.title = title; self.unread = unread
    }

    private enum CodingKeys: CodingKey { case id, title, unread }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        unread = c.unreadCount(forKey: .unread)
    }
}

/// A live choice feed or the choices held by a carried copy. Unread counts are live data.
public struct ChoicePage: Sendable, Decodable {
    public let items: [Choice]
    public let unread: Int?
    public let isCarried: Bool

    init(items: [Choice], isCarried: Bool) {
        self.items = items; unread = nil; self.isCarried = isCarried
    }

    private enum CodingKeys: CodingKey { case items, unread }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([Choice].self, forKey: .items)
        unread = c.unreadCount(forKey: .unread)
        isCarried = false
    }
}

private extension KeyedDecodingContainer {
    func unreadCount(forKey key: Key) -> Int? {
        guard let value = try? decode(Int.self, forKey: key), value >= 0 else { return nil }
        return value
    }
}

/// A declared field filter with the field it narrows by.
public struct OfferedFilter: Sendable, Equatable, Identifiable {
    public let filter: ViewEntity.Filter
    public let field: ViewField
    public var id: String { filter.key }
    /// Its label, else its field's.
    public func title(in lang: String) -> String { filter.label?.text(in: lang) ?? field.title(in: lang) }
}

public struct ViewsDocument: Sendable, Equatable, Decodable {
    public let schema: String
    /// The entities that decoded; one that does not is left out, the rest still draw.
    public private(set) var entities: [ViewEntity]
    /// The app's help, plain paragraphs separated by a blank line, shown from its menu (1.16).
    public let help: Localized?
    /// The deployment's look (1.16); absent, the client follows the system and its own accent.
    public let theme: Theme?
    /// Where questions about the app's data are asked (1.16).
    public let ask: Ask?

    public struct Ask: Sendable, Equatable, Decodable {
        public let path: String
        public init(path: String) { self.path = path }
    }

    /// An `ask` answer: plain text in the person's language, and the `hm://` items it is drawn from.
    public struct Answer: Sendable, Equatable, Decodable {
        public let answer: String
        public let refs: [String]
        enum CodingKeys: String, CodingKey { case answer, refs }
        public init(answer: String, refs: [String] = []) { (self.answer, self.refs) = (answer, refs) }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            answer = try c.decode(String.self, forKey: .answer)
            // A ref that is not a string is left out; the answer still shows.
            refs = ((try? c.decodeIfPresent([JSONValue].self, forKey: .refs)) ?? nil)?.compactMap(\.string) ?? []
        }
    }

    public struct Theme: Sendable, Equatable, Decodable {
        public enum Scheme: String, Sendable, Decodable { case light, dark }
        public let scheme: Scheme?
        /// `#rrggbb` as 0xRRGGBB.
        public let accent: UInt32?

        enum CodingKeys: String, CodingKey { case scheme, accent }
        public init(scheme: Scheme? = nil, accent: UInt32? = nil) { (self.scheme, self.accent) = (scheme, accent) }
        /// Each key on its own: a scheme from a later minor or a malformed accent drops that key.
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            scheme = try? c.decodeIfPresent(Scheme.self, forKey: .scheme)
            accent = (try? c.decodeIfPresent(String.self, forKey: .accent)).flatMap { $0 }.flatMap(Self.hex)
        }
        static func hex(_ s: String) -> UInt32? {
            guard s.count == 7, s.first == "#", s.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
            return UInt32(s.dropFirst(), radix: 16)
        }
    }

    enum CodingKeys: String, CodingKey { case schema, entities, help, theme, ask }
    private struct Lenient: Decodable {
        let entity: ViewEntity?
        init(from d: Decoder) throws { entity = try? ViewEntity(from: d) }
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        schema = try c.decode(String.self, forKey: .schema)
        guard schema == "hm-views/1" else {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: c, debugDescription: "not hm-views/1")
        }
        entities = try c.decode([Lenient].self, forKey: .entities).compactMap(\.entity)
        // Optional keys of the app as a whole: a bad one is left out, the views still draw.
        help = (try? c.decodeIfPresent(Localized.self, forKey: .help)).flatMap { $0 }
        theme = (try? c.decodeIfPresent(Theme.self, forKey: .theme)).flatMap { $0 }
        ask = (try? c.decodeIfPresent(Ask.self, forKey: .ask)).flatMap { $0 }
    }

    /// A declaration must use the known format and have at least one usable entity.
    public static func parse(_ data: Data) throws(HMError) -> ViewsDocument {
        guard let document = try? JSONDecoder().decode(ViewsDocument.self, from: data),
              document.entities.contains(where: \.isDrawable) else { throw .contract(["Invalid views declaration"]) }
        return document
    }

    /// Resolve a named install's layouts for presentation using its launcher product.
    /// The decoded declaration, resource paths, and mount identity are preserved.
    public func resolvingCustomLayouts(for entry: AppEntry) -> Self {
        guard let product = entry.product, product != entry.app else { return self }
        let prefix = entry.app + "."
        var result = self
        for index in result.entities.indices {
            result.entities[index].layouts = result.entities[index].layouts.map { layout in
                guard case .custom(let name) = layout, name.hasPrefix(prefix) else { return layout }
                return .custom(product + "." + name.dropFirst(prefix.count))
            }
        }
        return result
    }

    /// The help's paragraphs in `lang`, else `en`.
    public func helpParagraphs(in lang: String) -> [String] {
        guard let help else { return [] }
        return help.text(in: lang).components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public func entity(_ kind: String) -> ViewEntity? { entities.first { $0.kind == kind } }
}

/// `{id, <field key>: value, ...}`: a key absent is not drawn, `null` is empty.
public struct Item: Sendable, Equatable, Codable, Identifiable, Hashable {
    public let id: String
    public let values: [String: JSONValue]

    public init(id: String, values: [String: JSONValue]) { self.id = id; self.values = values }
    public init(from d: Decoder) throws {
        var all = try d.singleValueContainer().decode([String: JSONValue].self)
        guard let id = all.removeValue(forKey: "id")?.string else {
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "item without id"))
        }
        self.id = id
        values = all
    }

    public func encode(to encoder: Encoder) throws {
        var all = values; all["id"] = .string(id)
        var container = encoder.singleValueContainer(); try container.encode(all)
    }
    public subscript(key: String) -> JSONValue? { values[key] }
    public func hash(into h: inout Hasher) { h.combine(id) }
}

extension Item {
    /// An HMTrip booking whose ticket names no zone comes with its day and clock ("11:45 – 14:50+1")
    /// as text and without `starts` and `ends`, so its page had nothing to edit. They are read as
    /// this phone's own time, which is also how HMTrip keeps what the phone sends for such a booking.
    public func withBookingTimes(in zone: TimeZone = .current) -> Item {
        guard (values["starts"]?.string ?? "").isEmpty, let day = values["day"]?.string,
              let clock = values["clock"]?.string else { return self }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = day.split(separator: "-").compactMap { Int($0) }
        guard date.count == 3 else { return self }
        let format = ISO8601DateFormatter()
        format.timeZone = zone
        func moment(_ part: Substring) -> String? {
            let pieces = part.split(separator: "+")
            let time = (pieces.first ?? "").trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Int($0) }
            guard time.count == 2, let at = calendar.date(from: DateComponents(
                year: date[0], month: date[1], day: date[2] + (pieces.count > 1 ? Int(pieces[1]) ?? 0 : 0),
                hour: time[0], minute: time[1])) else { return nil }
            return format.string(from: at)
        }
        let span = clock.split(separator: "–")
        guard let first = span.first, let starts = moment(first) else { return self }
        var next = values
        next["starts"] = .string(starts)
        if (values["ends"]?.string ?? "").isEmpty, span.count == 2, let ends = moment(span[1]) { next["ends"] = .string(ends) }
        return Item(id: id, values: next)
    }
}

public struct ItemPage: Sendable, Equatable, Decodable {
    public let items: [Item]
    public let next: String?
    public let isCarried: Bool

    init(items: [Item], next: String?, isCarried: Bool = false) {
        self.items = items
        self.next = next
        self.isCarried = isCarried
    }

    private enum CodingKeys: String, CodingKey { case items, next }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(items: try c.decode([Item].self, forKey: .items), next: try c.decodeIfPresent(String.self, forKey: .next))
    }
}

/// One month of `list.histogram` (1.14): `key` is `YYYY-MM`.
public struct MonthBucket: Sendable, Equatable, Decodable {
    public let key: String
    public let count: Int
    public init(key: String, count: Int) { self.key = key; self.count = count }
    public var year: String { String(key.prefix(4)) }
}

/// A `date` (`YYYY`, `YYYY-MM`, `YYYY-MM-DD`: a family tree knows a year more often than a day)
/// or a `datetime` (RFC 3339 with an offset), sortable whatever its precision.
public struct ItemDate: Sendable, Comparable {
    public enum Precision: Sendable { case year, month, day, time }
    public let year: Int
    public let month: Int
    public let day: Int
    public let precision: Precision
    /// For a datetime only.
    public let instant: Date?

    public init?(_ s: String) {
        let parts = s.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
        guard let y = parts.first.flatMap({ Int($0) }), parts[0].count == 4 else { return nil }
        if s.count > 10 {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var d = f.date(from: s)
            if d == nil { f.formatOptions = [.withInternetDateTime]; d = f.date(from: s) }
            guard let d, parts.count == 3, let m = Int(parts[1]), let dd = Int(parts[2]) else { return nil }
            (year, month, day, precision, instant) = (y, m, dd, .time, d)
            return
        }
        switch parts.count {
        case 1: (year, month, day, precision) = (y, 0, 0, .year)
        case 2:
            guard let m = Int(parts[1]), (1...12).contains(m), parts[1].count == 2 else { return nil }
            (year, month, day, precision) = (y, m, 0, .month)
        case 3:
            guard let m = Int(parts[1]), let dd = Int(parts[2]), (1...12).contains(m), (1...31).contains(dd),
                  parts[1].count == 2, parts[2].count == 2 else { return nil }
            (year, month, day, precision) = (y, m, dd, .day)
        default: return nil
        }
        instant = nil
    }

    public static func < (a: ItemDate, b: ItemDate) -> Bool {
        if (a.year, a.month, a.day) != (b.year, b.month, b.day) { return (a.year, a.month, a.day) < (b.year, b.month, b.day) }
        return (a.instant ?? .distantPast) < (b.instant ?? .distantPast)
    }
    public static func == (a: ItemDate, b: ItemDate) -> Bool { !(a < b) && !(b < a) }
}

/// `{lat, lon}` in degrees.
public struct Geo: Sendable, Equatable {
    public let lat: Double
    public let lon: Double
    public init?(_ v: JSONValue?) {
        guard case .object(let o)? = v, case .number(let la)? = o["lat"], case .number(let lo)? = o["lon"],
              (-90...90).contains(la), (-180...180).contains(lo) else { return nil }
        (lat, lon) = (la, lo)
    }
}

// MARK: calls

extension AppClient {
    /// Albums retain their own order; histogram jumps retain a newest-first window.
    public static func dateOrder(_ requested: ListDateOrder, entity: ViewEntity,
                                 until: String? = nil, filters: [String: String] = [:]) -> ListDateOrder {
        guard entity.list.order == true, entity.field(.date) != nil, until == nil,
              !entity.choices.contains(where: { filters[$0.key] != nil }) else { return .newest }
        return requested
    }
    /// The app's hm-views/1 at `rel` (its `views`), with the person's token.
    public func views(at rel: String) async throws(HMError) -> ViewsDocument {
        if let metadata = try await carried?.metadata() { return try ViewsDocument.parse(metadata.views) }
        return try ViewsDocument.parse(try await get(rel))
    }

    /// One page of `entity`'s list: `after` the previous page's `next`; `q` sent only when the
    /// entity is searchable (an app that declares no search drops it anyway).
    /// `until` (`YYYY-MM`, with `histogram`) restarts the list at that month, newest first (1.14).
    /// `filters` is key to value (`true`, a choice, a ref's item id), sent as `f.<key>` and only
    /// for a key the entity declares (proposed 1.15).
    public func items(_ entity: ViewEntity, after: String? = nil, q: String? = nil,
                      until: String? = nil, filters: [String: String] = [:], limit: Int = 50,
                      order: ListDateOrder = .newest, carriedSearchFields: [String]? = nil) async throws(HMError) -> ItemPage {
        let declared = Set((entity.list.filters ?? []).map(\.key))
        guard declared.isSuperset(of: filters.keys) else { throw .contract(["Undeclared list filter"]) }
        let direction = Self.dateOrder(order, entity: entity, until: until, filters: filters)
        // Windowed lists keep their server cursor online so More can reach older rows.
        // A local cursor stays local for that walk. Always verify that the copy is authorized.
        let windowed = entity.list.window != nil
        _ = try await carried?.metadata()
        if let carried {
            let fromCarried = (!windowed && carriedSearchFields == nil) || after?.hasPrefix("carried:") == true
            let offlineFirst = if windowed && after == nil { !(await carried.permitsNetwork()) } else { false }
            if fromCarried || offlineFirst,
               let page = try await carried.items(entity, after: after, q: q, until: until, filters: filters, limit: limit,
                                                  order: direction, searchFields: carriedSearchFields) { return page }
        }
        var query = Self.filterQuery(entity, filters)
        if direction == .oldest { query["order"] = "oldest" }
        if entity.list.pages {
            query["limit"] = String(limit)
            if let after { query["after"] = after }
        }
        if let q, !q.isEmpty, entity.list.searchable { query["q"] = q }
        if let until, entity.list.hasHistogram { query["until"] = until }
        do throws(HMError) {
            return try HTTP.decode(ItemPage.self, try await send("GET", entity.list.path, query: query).1)
        } catch .transport(let cause) where (windowed || carriedSearchFields != nil) && after == nil {
            if let page = try await carried?.items(entity, after: nil, q: q, until: until, filters: filters, limit: limit,
                                                  order: direction, searchFields: carriedSearchFields) {
                return page
            }
            throw .transport(cause)
        }
    }

    /// One inclusive day range using the app's date-overlap declaration.
    public func itemsOverlapping(_ entity: ViewEntity, from: String, to: String) async throws(HMError) -> [Item] {
        guard entity.list.range != nil else { throw .contract(["Date overlap is not declared"]) }
        var query = ["from": from, "to": to]
        if entity.list.pages { query["limit"] = "100" }
        var items: [Item] = []
        var cursors: Set<String> = []
        for _ in 0..<10_000 {
            let page = try HTTP.decode(ItemPage.self, try await send("GET", entity.list.path, query: query).1)
            items += page.items
            guard let next = page.next else { return items }
            guard entity.list.pages, cursors.insert(next).inserted else { throw .contract(["Invalid date overlap cursor"]) }
            query["after"] = next
        }
        throw .contract(["Date overlap exceeded its page limit"])
    }

    /// Walks a cursor list once. A repeated cursor is a protocol error, even after usable pages.
    public func allItems(_ entity: ViewEntity, q: String? = nil, until: String? = nil, filters: [String: String] = [:],
                         limit: Int = 50, order: ListDateOrder = .newest) async throws(HMError) -> [Item] {
        var results: [Item] = [], after: String?
        var cursors = Set<String>()
        for _ in 0..<10_000 {
            let page = try await items(entity, after: after, q: q, until: until, filters: filters, limit: limit, order: order)
            results += page.items
            guard let next = page.next else { return results }
            guard entity.list.pages, cursors.insert(next).inserted else { throw .contract(["Invalid list cursor"]) }
            after = next
        }
        throw .contract(["Views list exceeded its page limit"])
    }

    /// Up to `limit` items drawn at random over the whole list (`list.random`, 1.14); asking
    /// again draws again.
    public func random(_ entity: ViewEntity, filters: [String: String] = [:], limit: Int = 20) async throws(HMError) -> [Item] {
        var query = Self.filterQuery(entity, filters)
        query["order"] = "random"
        query["limit"] = String(limit)
        return try HTTP.decode(ItemPage.self, try await send("GET", entity.list.path, query: query).1).items
    }

    /// The items whose picture looks most like `q`, best first (`list.picture`, 1.16): one page,
    /// no cursor, no filters. Offered when a text search found nothing.
    public func picture(_ entity: ViewEntity, q: String, limit: Int = 50) async throws(HMError) -> [Item] {
        let query = ["q": q, "match": "picture", "limit": String(limit)]
        return try HTTP.decode(ItemPage.self, try await send("GET", entity.list.path, query: query).1).items
    }

    /// Asks the app about its own data (`ask`, 1.16) in `lang`. 503 is `.http(503, why)`: the
    /// model is not running.
    public func ask(_ a: ViewsDocument.Ask, _ q: String, lang: String) async throws(HMError) -> ViewsDocument.Answer {
        let body: [String: JSONValue] = ["q": .string(q), "lang": .string(lang)]
        return try HTTP.decode(ViewsDocument.Answer.self, try await send("POST", a.path, body: body).1)
    }

    /// Items per month over the whole list, newest first (`list.histogram`, 1.14), for the same
    /// `q` the list answers.
    public func histogram(_ entity: ViewEntity, q: String? = nil,
                          filters: [String: String] = [:]) async throws(HMError) -> [MonthBucket] {
        struct Body: Decodable { let buckets: [MonthBucket] }
        var query = Self.filterQuery(entity, filters)
        query["histogram"] = "month"
        if let q, !q.isEmpty, entity.list.searchable { query["q"] = q }
        return try HTTP.decode(Body.self, try await send("GET", entity.list.path, query: query).1).buckets
    }

    /// A `video` field's URL and the header that authorises it, for a player that streams with
    /// `Range` itself (1.14). The token is fresh now; a player outliving it gets a 401.
    public func stream(_ rel: String) async throws(HMError) -> (URL, [String: String]) {
        let url = resolve(rel, against: base)
        guard let auth else { return (url, [:]) }
        return (url, ["Authorization": "Bearer " + (try await auth.accessToken())])
    }

    /// One item; 404 when the person cannot see it.
    public func item(_ entity: ViewEntity, _ id: String) async throws(HMError) -> Item {
        if let item = try await carried?.item(entity, id: id) { return item }
        return try await liveItem(entity, id)
    }

    /// One item from the server, past the carried copy: a card a scan just added is there before
    /// the next sync brings it to the phone.
    public func liveItem(_ entity: ViewEntity, _ id: String) async throws(HMError) -> Item {
        try HTTP.decode(Item.self, try await send("GET", Self.path(entity.detail.path, id)).1)
    }

    /// Runs `action` on item `id` with the form's values: the fresh item, nil for 204 (a DELETE).
    /// 400 is `.http(400, why)`, 403 `.forbidden`: the views are the same for everyone, so a 403
    /// is how an action this person lacks shows (§13).
    public func perform(_ action: ViewAction, _ id: String,
                        _ values: [String: JSONValue] = [:]) async throws(HMError) -> Item? {
        if let result = try await carried?.write(action, id: id, values: values, using: self), result.handled { return result.item }
        let (st, body) = try await send(action.method, Self.path(action.path, id),
                                        body: action.isDelete ? nil : values)
        if st == 204 || body.isEmpty { return nil }
        return try HTTP.decode(Item.self, body)
    }

    /// Runs an entity action (1.15): its 201 is the new item, which the client opens; nil when
    /// it answered without a body.
    public func create(_ action: ViewAction, _ values: [String: JSONValue] = [:], filters: [String: String] = [:]) async throws(HMError) -> Item? {
        guard action.onEntity else { throw .contract(["The action requires an item selection"]) }
        if let result = try await carried?.write(action, id: nil, values: values, filters: filters, using: self), result.handled { return result.item }
        let (st, body) = try await send(action.method, action.path, query: filters, body: values)
        if st == 204 || body.isEmpty { return nil }
        return try HTTP.decode(Item.self, body)
    }

    /// Runs a `many` action (1.15) with the form's values and `ids` added: the fresh items of a
    /// 200 `{items}`, empty for a 204.
    public func performMany(_ action: ViewAction, _ ids: [String],
                            _ values: [String: JSONValue] = [:]) async throws(HMError) -> [Item] {
        var b = values
        b["ids"] = .array(ids.map { .string($0) })
        let (st, body) = try await send(action.method, action.path, body: b)
        if st == 204 || body.isEmpty { return [] }
        struct Many: Decodable { let items: [Item] }
        return try HTTP.decode(Many.self, body).items
    }

    /// An image field's bytes (a path relative to the base, same token).
    public func data(_ rel: String) async throws(HMError) -> Data {
        try await get(rel)
    }

    /// `<key>=<value>` for each filter the entity offers, choice or field (1.16); an undeclared
    /// key would be a 400.
    static func filterQuery(_ entity: ViewEntity, _ filters: [String: String]) -> [String: String] {
        let known = Set(entity.filters.map(\.filter.key) + entity.choices.map(\.key))
        var q: [String: String] = [:]
        for (k, v) in filters where known.contains(k) && !v.isEmpty { q[k] = v }
        return q
    }

    /// A choice filter's choices (1.15): `GET path` → `{items: [{id, title}]}`, in the app's order.
    public func choices(_ filter: ViewEntity.Filter) async throws(HMError) -> [Choice] {
        if let metadata = try await carried?.metadata() {
            let doc = try HTTP.decode(ViewsDocument.self, metadata.views)
            if let entity = doc.entities.first(where: { $0.choices.contains(filter) }),
               let choices = try await carried?.choices(filter, in: entity) { return choices }
        }
        return try await choicePage(filter).items
    }

    /// Read live unread counts. A carried fallback keeps the names and order without badges.
    public func choicePage(_ filter: ViewEntity.Filter, in entity: ViewEntity? = nil) async throws(HMError) -> ChoicePage {
        guard let path = filter.path else { return ChoicePage(items: [], isCarried: false) }
        if let entity, let reader = carried, !(await reader.permitsNetwork()),
           let choices = try await reader.choices(filter, in: entity) {
            return ChoicePage(items: choices, isCarried: true)
        }
        do throws(HMError) {
            return try HTTP.decode(ChoicePage.self, try await send("GET", path).1)
        } catch .transport(let reason) {
            if let entity, let choices = try await carried?.choices(filter, in: entity) {
                return ChoicePage(items: choices, isCarried: true)
            }
            throw .transport(reason)
        }
    }

    /// Mark a choice as seen. This live-only signal never goes through the outbox.
    @discardableResult
    public func markChoiceSeen(_ filter: ViewEntity.Filter, id: String?) async throws(HMError) -> Bool {
        guard let path = filter.seen else { throw .contract(["Choice filter does not declare seen"]) }
        if let carried, !(await carried.permitsNetwork()) { return false }
        let query = id.map { [filter.key: $0] } ?? [:]
        let (status, _) = try await send("POST", path, query: query)
        guard status == 204 else { throw .contract(["Mark choice seen must answer 204"]) }
        return true
    }

    /// Creates a choice (1.16): `POST path` with the form answers 201 `{id, title}`.
    public func createChoice(_ filter: ViewEntity.Filter, _ values: [String: JSONValue]) async throws(HMError) -> Choice {
        if let result = try await carried?.createChoice(filter, values: values, using: self) { return result }
        guard let p = filter.path else { throw .contract(["filter \(filter.key) has no path"]) }
        return try HTTP.decode(Choice.self, try await send("POST", p, body: values).1)
    }

    /// `{id}` substituted once, escaped as one path segment.
    static func path(_ template: String, _ id: String) -> String {
        let seg = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(.init(charactersIn: "/"))) ?? id
        guard let r = template.range(of: "{id}") else { return template }
        return template.replacingCharacters(in: r, with: seg)
    }

    /// Any method on a contract-relative route, with the bearer token and the one renewal on
    /// 401. Any 2xx comes back with its status; everything else throws.
    func send(_ method: String, _ rel: String, query: [String: String] = [:],
              body: [String: JSONValue]? = nil, headers: [String: String] = [:]) async throws(HMError) -> (Int, Data) {
        var url = resolve(rel, against: base)
        if !query.isEmpty, var u = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // As HMCClient.call: URLQueryItem leaves `+` and `&` in a value alone.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            u.percentEncodedQuery = query.sorted { $0.key < $1.key }.map {
                $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
            }.joined(separator: "&")
            url = u.url ?? url
        }
        var r = URLRequest(url: url)
        r.httpMethod = method
        // An action may wait on a model: hmedia's Describe is a vision call of up to 60 s, which
        // the default 60 s request timeout cut off right at its end.
        if method != "GET" { r.timeoutInterval = 120 }
        for (name, value) in headers { r.setValue(value, forHTTPHeaderField: name) }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONEncoder().encode(body)
        }
        guard let auth else {
            let (st, data) = try await http.send(r)
            guard (200..<300).contains(st) else { throw HTTP.error(st, data) }
            return (st, data)
        }
        let (st, data) = try await HTTP.authorizedWithStatus(r, auth: auth, http: http)
        // 502 is an answer only on HMC's person API; from an app it is a failure.
        if st == 502 { throw HTTP.error(st, data) }
        return (st, data)
    }
}

// MARK: action forms

extension ViewAction {
    /// The action's form as an hm-settings/1 schema, for the one form renderer (§13).
    public var formSchema: SettingsSchema { SettingsSchema(schema: "hm-settings/1", settings: form) }

    /// PUT replaces the declared form; PATCH sends only edited fields.
    public func submission(_ edited: [String: JSONValue], from item: Item) -> [String: JSONValue] {
        guard method == "PUT" else { return edited }
        return prefill(item).values.compactMapValues(\.value).merging(edited) { _, new in new }
    }

    /// An item's action that makes another of its kind (HMTree's Add a child): it asks for what the
    /// entity's own create asks for.
    public func makesAnother(in entity: ViewEntity) -> Bool {
        onItem && method == "POST" && !form.isEmpty
            && entity.entityActions.contains { $0.method == "POST" && $0.form.map(\.key) == form.map(\.key) }
    }

    /// What the form opens with: the item's own values, or nothing where it makes another one.
    /// For: only changed values are sent, so a parent's surname shown for the child was not saved.
    public func opening(_ item: Item, in entity: ViewEntity) -> SettingsConfig {
        prefill(makesAnother(in: entity) ? Item(id: "", values: [:]) : item)
    }

    /// The form prefilled from the item's fields of the same keys (§13). A secret is never
    /// prefilled: the form offers a field to set one.
    public func prefill(_ item: Item) -> SettingsConfig {
        var values: [String: SettingValue] = [:]
        for s in form {
            if s.type == .secret || s.type == .other("file") {
                values[s.key] = SettingValue(value: nil, set: false, fp: nil, owner: "app", ref: nil, source: nil)
            } else if let v = item[s.key], v != .null {
                let converted: JSONValue
                if s.type == .other("items"), case .array(let entries) = v {
                    converted = .array(entries.map { entry in
                        guard let raw = entry.string, let uri = ItemURI(raw), uri.kind == s.itemKind else { return entry }
                        return .string(uri.id)
                    })
                } else if s.type == .other("item"), let raw = v.string, let uri = ItemURI(raw), uri.kind == s.itemKind {
                    converted = .string(uri.id)
                } else { converted = v }
                values[s.key] = SettingValue(value: converted, set: nil, fp: nil, owner: "app", ref: nil, source: nil)
            }
        }
        return SettingsConfig(values: values)
    }
}
