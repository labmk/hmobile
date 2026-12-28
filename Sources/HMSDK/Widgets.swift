import Foundation

public enum WidgetSurface: String, Sendable, Codable {
    case home, lock
}

public struct WidgetFeed: Sendable, Decodable {
    public struct AppStatus: Sendable, Decodable {
        public let app: String
        public let state: String
    }

    public enum Role: String, Sendable, Decodable { case agenda, trip, photo, news }

    public struct Place: Sendable, Decodable {
        public let name: String
        public let kind: String
        public let lat: Double
        public let lon: Double
        public let uri: String?
    }

    public struct Row: Sendable {
        public let index: Int
        public let text: String
        public let subtitle: String?
        public let at: Date?
    }

    public struct Card: Sendable, Decodable {
        public enum Template: String, Sendable, Decodable { case stat, list, image, progress, status }
        public let id: String
        public let app: String?
        public let title: Localized
        public let template: Template
        public let data: [String: JSONValue]
        public let uri: String?
        public let refresh: Int
        public let masked: Bool

        public let role: Role?
        public let starts: Date?
        public let places: [Place]

        enum CodingKeys: String, CodingKey {
            case id, app, title, template, data, uri, refresh, masked, sensitivity, role, starts, places
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            app = try c.decodeIfPresent(String.self, forKey: .app)
            title = try c.decode(Localized.self, forKey: .title)
            template = try c.decode(Template.self, forKey: .template)
            refresh = min(86400, max(900, try c.decode(Int.self, forKey: .refresh)))
            let sensitivity = try c.decode(String.self, forKey: .sensitivity)
            let surface = decoder.userInfo[.widgetSurface] as? WidgetSurface
            masked = try c.decodeIfPresent(Bool.self, forKey: .masked) == true
                || (surface == .lock && sensitivity != "room" && sensitivity != "personal")
            data = masked ? [:] : try c.decode([String: JSONValue].self, forKey: .data)
            uri = masked ? nil : try c.decodeIfPresent(String.self, forKey: .uri)
            role = try c.decodeIfPresent(String.self, forKey: .role).flatMap(Role.init)
            starts = masked ? nil : Self.instant(try c.decodeIfPresent(String.self, forKey: .starts))
            places = masked ? [] : Array((try c.decodeIfPresent([Place].self, forKey: .places) ?? []).prefix(30))
        }

        fileprivate static func instant(_ raw: String?) -> Date? {
            guard let raw else { return nil }
            return try? Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains(".")).parse(raw)
        }

        public var rows: [Row] {
            guard template == .list, case .array(let rows) = data["rows"] else { return [] }
            return rows.prefix(5).enumerated().compactMap { index, row in
                guard let text = row["text"]?.string, !text.isEmpty else { return nil }
                return Row(index: index, text: text, subtitle: row["sub"]?.string, at: Self.instant(row["at"]?.string))
            }
        }

        public func target(row: Int? = nil) -> ItemURI? {
            guard !masked, let app else { return nil }
            let raw: String?
            if let row {
                guard template == .list, (0..<5).contains(row), case .array(let rows) = data["rows"],
                      rows.indices.contains(row), case .object(let entry) = rows[row] else { return nil }
                raw = entry["uri"]?.string
            } else {
                raw = uri
            }
            guard let item = raw.flatMap(ItemURI.init), item.app == app else { return nil }
            return item
        }
    }

    public let surface: WidgetSurface
    public let cards: [Card]
    public let apps: [AppStatus]

    public func card(for link: WidgetLink) -> Card? {
        guard surface == link.surface else { return nil }
        return cards.first { $0.id == link.card && $0.app == link.app }
    }
}

private extension CodingUserInfoKey {
    static let widgetSurface = CodingUserInfoKey(rawValue: "widgetSurface")!
}

/// The system link identifies a card, never a private value, an HMC item or an external URL.
public struct WidgetLink: Sendable, Hashable {
    public let surface: WidgetSurface
    public let app: String?
    public let card: String
    public let row: Int?
    public let scope: UUID?
    public let itemProof: String?
    public let album: Bool

    public init?(surface: WidgetSurface, app: String?, card: String, row: Int? = nil,
                 scope: UUID? = nil, itemProof: String? = nil, album: Bool = false) {
        guard !album || (app != nil && row == nil && surface == .home),
              card.wholeMatch(of: /[A-Za-z0-9._:-]{1,128}/) != nil,
              app.map({ $0.wholeMatch(of: /[a-z][a-z0-9_-]{0,63}/) != nil }) ?? true,
              row.map({ surface == .home && (0..<5).contains($0) }) ?? true,
              itemProof.map({ $0.wholeMatch(of: /[a-f0-9]{64}/) != nil }) ?? true else { return nil }
        self.surface = surface; self.app = app; self.card = card; self.row = row
        self.scope = scope; self.itemProof = itemProof; self.album = album
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = "hmobile"; components.host = "widget"
        var fields = [URLQueryItem(name: "surface", value: surface.rawValue), URLQueryItem(name: "card", value: card)]
        if let app { fields.append(.init(name: "app", value: app)) }
        if let row { fields.append(.init(name: "row", value: String(row))) }
        if let scope { fields.append(.init(name: "scope", value: scope.uuidString)) }
        if let itemProof { fields.append(.init(name: "proof", value: itemProof)) }
        if album { fields.append(.init(name: "album", value: "1")) }
        components.queryItems = fields
        return components.url!
    }

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "hmobile", components.host == "widget", components.path.isEmpty,
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil, let fields = components.queryItems else { return nil }
        var values: [String: String] = [:]
        for field in fields {
            guard ["surface", "app", "card", "row", "scope", "proof", "album"].contains(field.name), let value = field.value,
                  values.updateValue(value, forKey: field.name) == nil else { return nil }
        }
        guard let surface = values["surface"].flatMap(WidgetSurface.init),
              let card = values["card"], values["row"].map({ Int($0) != nil }) ?? true,
              values["album"].map({ $0 == "1" }) ?? true,
              values["scope"].map({ UUID(uuidString: $0) != nil }) ?? true else { return nil }
        self.init(surface: surface, app: values["app"], card: card, row: values["row"].flatMap(Int.init),
                  scope: values["scope"].flatMap(UUID.init(uuidString:)), itemProof: values["proof"], album: values["album"] == "1")
    }
}

public struct WallpaperSource: Decodable, Sendable {
    public let app: String
    public let id: String
    public let title: Localized
}

extension HMCClient {
    public func widgets(surface: WidgetSurface) async throws(HMError) -> WidgetFeed {
        var url = URLComponents(url: api("widgets"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "surface", value: surface.rawValue)]
        let data = try await HTTP.authorized(URLRequest(url: url.url!), auth: self, http: http)
        let decoder = JSONDecoder()
        decoder.userInfo[.widgetSurface] = surface
        let feed: WidgetFeed
        do { feed = try decoder.decode(WidgetFeed.self, from: data) }
        catch { throw .decoding("Invalid widget feed") }
        guard feed.surface == surface else { throw .contract(["Widget surface mismatch"]) }
        return feed
    }

    public func widgetImage(_ path: String, in entry: AppEntry) async throws(HMError) -> Data {
        guard let parts = URLComponents(string: path), !parts.path.isEmpty, !parts.path.hasPrefix("/"),
              !parts.path.contains("\\"), parts.scheme == nil, parts.host == nil,
              parts.fragment == nil, !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw .contract(["Invalid widget image path"]) }
        return try await app(entry).get(path)
    }

    public func wallpaperSources() async throws(HMError) -> [WallpaperSource] {
        struct Sources: Decodable { let sources: [WallpaperSource] }
        let bytes = try await HTTP.authorized(URLRequest(url: api("wallpaper/sources"), timeoutInterval: 8),
                                              auth: self, http: http)
        return try HTTP.decode(Sources.self, bytes).sources
    }

    public func wallpaper(width: Int? = nil, height: Int? = nil) async throws(HMError) -> Data {
        try await wallpaperRead(width: width, height: height)
    }

    public func widgetWallpaper(_ source: WidgetLink, width: Int, height: Int)
        async throws(HMError) -> (data: Data, item: ItemURI?) {
        guard source.album, let app = source.app else { throw .contract(["Invalid widget album"]) }
        let capture = ResponseCapture()
        let bytes = try await wallpaperRead(width: width, height: height, source: app + "/" + source.card, capture: capture)
        let target = capture.value?.value(forHTTPHeaderField: "X-HM-Uri").flatMap(ItemURI.init)
        return (bytes, target?.app == app ? target : nil)
    }

    private func wallpaperRead(width: Int?, height: Int?, source: String? = nil,
                               capture: ResponseCapture? = nil) async throws(HMError) -> Data {
        var url = URLComponents(url: api("wallpaper"), resolvingAgainstBaseURL: false)!
        url.queryItems = [
            width.map { URLQueryItem(name: "w", value: String($0)) },
            height.map { URLQueryItem(name: "h", value: String($0)) },
            source.map { URLQueryItem(name: "source", value: $0) },
        ].compactMap { $0 }
        let request = URLRequest(url: url.url!, timeoutInterval: source == nil ? 60 : 12)
        return try await HTTP.authorized(request, auth: self, http: http, capture: capture)
    }

    public func widgetItem(_ target: ItemURI, in entry: AppEntry) async throws(HMError) -> Resolved {
        guard target.app == entry.app else { throw .contract(["The item belongs to another app"]) }
        // The app is already on screen: an item that arrives much later would push itself over it.
        let result = try await resolve(uri: target.raw, timeout: 8)
        guard result.uri == target.raw, result.app == entry.app, result.kind == target.kind,
              result.url.hasPrefix(entry.basePath + "/"), let parts = URLComponents(string: result.url),
              parts.scheme == nil, parts.host == nil,
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw .contract(["The widget item does not match the mounted app"])
        }
        return result
    }
}
