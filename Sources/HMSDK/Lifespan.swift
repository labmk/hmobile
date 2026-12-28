import Foundation

/// One person's life on a year axis (hmobile#80): hmtree's web Timeline "shows lifespans", a bar
/// from birth to death, where the generic timeline lists people by birth date. The entity says
/// which dates: its `date` field is the start and a second field of type `date` the end
/// (hmtree's `born` and `died`). A `datetime` is never an end: hmedia's `added` is when a photo
/// arrived, not when it stopped.
public struct Lifespan: Sendable, Equatable {
    public enum End: Sendable, Equatable {
        /// Both dates known.
        case died
        /// No death recorded and born recently enough to be alive: the bar runs to today.
        case living
        /// No death recorded, born too long ago to be alive: the end is not known.
        case unknown
        /// Only the death is known: a mark at it.
        case deathOnly
    }

    /// Fractional years: 1894.5 is the middle of 1894.
    public let from: Double
    public let to: Double
    public let end: End

    /// Older than this with no death recorded is not taken as living.
    public static let oldest = 110.0

    public init(from: Double, to: Double, end: End) { (self.from, self.to, self.end) = (from, to, end) }

    /// Nil when neither date is known.
    public static func make(born: ItemDate?, died: ItemDate?, now: Double) -> Lifespan? {
        switch (born?.fractionalYear, died?.fractionalYear) {
        case let (b?, d?): return Lifespan(from: b, to: max(b, d), end: .died)
        case let (b?, nil): return now - b < oldest ? Lifespan(from: b, to: now, end: .living) : Lifespan(from: b, to: b, end: .unknown)
        case let (nil, d?): return Lifespan(from: d, to: d, end: .deathOnly)
        default: return nil
        }
    }

    /// The years the axis shows: every span inside, widened to whole decades.
    public static func axis(_ spans: [Lifespan], now: Double) -> ClosedRange<Int> {
        guard let lo = spans.map(\.from).min() else { let y = Int(now); return (y - 10)...y }
        let hi = max(spans.map(\.to).max() ?? lo, lo + 1)
        let a = Int((lo / 10).rounded(.down)) * 10
        let b = Int((hi / 10).rounded(.up)) * 10
        return a...max(b, a + 10)
    }

    /// The tick years for an axis `width` points wide: every 10, 25, 50 or 100 years, whichever
    /// first leaves at least `room` points between labels.
    public static func ticks(_ axis: ClosedRange<Int>, width: Double, room: Double = 40) -> [Int] {
        let span = Double(axis.upperBound - axis.lowerBound)
        let step = [10, 25, 50, 100].first { width / span * Double($0) >= room } ?? 100
        let first = Int((Double(axis.lowerBound) / Double(step)).rounded(.up)) * step
        return Array(stride(from: first, through: axis.upperBound, by: step))
    }
}

extension ViewEntity {
    /// The field ending a life when the timeline draws lifespans: the first `date` field after
    /// the entity's `date` one, which must itself be a `date`.
    public var spanEnd: ViewField? {
        guard let start = field(.date), start.type == .date,
              let i = fields.firstIndex(where: { $0.key == start.key }) else { return nil }
        return fields[(i + 1)...].first { $0.type == .date && $0.role == nil }
    }
}

extension ItemDate {
    /// The year with the month and day as a fraction; a year alone is its middle.
    public var fractionalYear: Double {
        switch precision {
        case .year: Double(year) + 0.5
        case .month: Double(year) + (Double(month) - 0.5) / 12
        default: Double(year) + (Double(max(month, 1) - 1) + Double(max(day, 1)) / 31) / 12
        }
    }
}
