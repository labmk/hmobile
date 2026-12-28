import Foundation

/// HMC's search over its own menu and every app's settings: names and addresses, never a value.
/// HMC answers it from what it already holds, so one read serves the whole search.
public struct SettingsIndex: Sendable, Equatable, Decodable {
    public let entries: [Entry]

    public struct Entry: Sendable, Equatable, Decodable, Identifiable {
        public let label: String
        /// The way to it, "Settings › Notifications".
        public let path: String
        public let href: String
        public let hint: String?
        public var id: String { href + "|" + label }
        /// The first step of the way, the title of the page it opens.
        public var section: String { path.components(separatedBy: " › ").first.flatMap { $0.isEmpty ? nil : $0 } ?? label }

        public init(label: String, path: String, href: String, hint: String? = nil) {
            self.label = label; self.path = path; self.href = href; self.hint = hint
        }

        /// The page opens signed in, so only on HMC's own origin.
        public func url(in origin: URL) -> URL? { HMCClient.page(href, in: origin) }
    }

    /// Every word somewhere in the name, the way or the hint; a name that holds them all first.
    public static func matching(_ query: String, in entries: [Entry]) -> [Entry] {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        func holds(_ text: String) -> Bool { let text = normalized(text); return words.allSatisfy { text.contains($0) } }
        let found = entries.filter { holds([$0.label, $0.path, $0.hint ?? ""].joined(separator: " ")) }
        return found.filter { holds($0.label) } + found.filter { !holds($0.label) }
    }
    private static func normalized(_ s: String) -> String {
        s.precomposedStringWithCompatibilityMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

extension HMCClient {
    /// `GET /_hmc/search/index`, the one the web menu's own search reads. Administrators only.
    public func settingsIndex() async throws(HMError) -> SettingsIndex {
        let request = URLRequest(url: origin.appendingPathComponent("_hmc/search/index"))
        return try HTTP.decode(SettingsIndex.self, try await HTTP.authorized(request, auth: self, http: http))
    }

    /// A declared page may receive the native access cookie only on the exact HMC origin.
    static func page(_ href: String, in origin: URL) -> URL? {
        guard !href.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: href, relativeTo: origin)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              scheme == origin.scheme?.lowercased(),
              url.host?.lowercased() == origin.host?.lowercased(),
              (url.port ?? (scheme == "https" ? 443 : 80)) == (origin.port ?? (scheme == "https" ? 443 : 80)),
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}
