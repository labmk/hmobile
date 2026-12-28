import Foundation

public struct OfflineStorageClass: Sendable, Equatable, Codable, Identifiable {
    public enum Mode: String, CaseIterable, Sendable, Codable { case carry, cache }

    public struct Preference: Sendable, Equatable, Codable {
        public var mode: Mode
        public var days: Int?
        public var bytes: Int?

        public init(mode: Mode, days: Int?, bytes: Int?) {
            self.mode = mode
            self.days = days
            self.bytes = bytes
        }
    }

    public struct Limit: Sendable, Equatable, Codable {
        public let days: Int?
        public let bytes: Int?
    }

    public let id: String
    public let label: Localized
    public let limits: Limit
    public let mode: Mode

    enum CodingKeys: String, CodingKey { case id, label; case limits = "default", mode = "mode_default" }

    public var preference: Preference {
        Preference(mode: mode, days: limits.days, bytes: limits.bytes)
    }
}

public enum OfflineWindow {
    static func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains(".")).parse(raw)
    }

    static func cutoff(_ days: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    static func includes(_ value: String?, days: Int, now: Date) -> Bool {
        guard let value else { return true }
        let date = date(value) ?? ItemDate(value).flatMap {
            Calendar(identifier: .iso8601).date(from: DateComponents(timeZone: .gmt,
                year: $0.year, month: max(1, $0.month), day: max(1, $0.day)))
        }
        return date.map { $0 >= cutoff(days, now: now) } ?? true
    }
}

struct OnlineResourceAge: Comparable {
    private let date: Date

    init(_ resource: SyncResource) {
        date = OfflineWindow.date(resource.at) ?? .distantPast
    }

    func fits(_ preference: OfflineStorageClass.Preference, now: Date) -> Bool {
        guard preference.bytes != 0 else { return false }
        return preference.days.map { date >= OfflineWindow.cutoff($0, now: now) } ?? true
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.date < rhs.date }
}
