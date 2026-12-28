import Foundation

/// When a carried app's tile carries its "Sync needs attention" mark (hmobile#252).
///
/// the mark appears only after the app has been unavailable for 3 minutes.
/// A sync that fails once after a wake and recovers on the next walk is not a fault the person
/// needs to see. The clock starts at the first failure and stops at the first success; a failure
/// while one is already running does not restart it. The app's own status band still shows the
/// cause at once.
public struct FailureMarks: Sendable {
    public static let delay: TimeInterval = 180
    private var since: [String: Date] = [:]

    public init() {}

    public mutating func failed(_ key: String, at now: Date = Date()) {
        if since[key] == nil { since[key] = now }
    }

    public mutating func recovered(_ key: String) { since[key] = nil }

    public mutating func removeAll() { since = [:] }

    /// The apps failing for at least `delay`.
    public func marked(at now: Date = Date(), delay: TimeInterval = FailureMarks.delay) -> Set<String> {
        Set(since.filter { now.timeIntervalSince($0.value) >= delay }.keys)
    }

    /// When the next not-yet-marked failure reaches `delay`; nil when none is pending.
    public func nextMark(after now: Date = Date(), delay: TimeInterval = FailureMarks.delay) -> Date? {
        since.values.map { $0.addingTimeInterval(delay) }.filter { $0 > now }.min()
    }
}
