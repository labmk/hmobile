import Foundation

/// Opt-in foreground read recovery, owned by one authenticated client generation.
/// Writes and token rotation never use this policy. The HTTP whole-body deadline
/// includes retry waits; suspension does not grant a request an unlimited lifetime.
public actor ReadRecovery {
    private var active: Bool
    private var invalid = false
    private let delays: [TimeInterval]
    private var pending: Set<UUID> = []
    private var observers: [UUID: AsyncStream<Int>.Continuation] = [:]

    public init(active: Bool = true, delays: [TimeInterval] = [1, 2, 5, 10, 30]) {
        self.active = active
        self.delays = delays.isEmpty ? [1] : delays.map { $0.isFinite ? max(0.01, $0) : 30 }
    }

    public var recoveringCount: Int { pending.count }
    var foreground: Bool { active }
    public func setActive(_ value: Bool) { active = value }
    public func invalidate() {
        invalid = true
        pending.removeAll()
        publish()
        for c in observers.values { c.finish() }
        observers.removeAll()
    }

    public func updates() -> AsyncStream<Int> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        if invalid { continuation.yield(0); continuation.finish(); return stream }
        observers[id] = continuation
        continuation.yield(pending.count)
        continuation.onTermination = { @Sendable [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }
    private func removeObserver(_ id: UUID) { observers[id] = nil }
    private func publish() { for c in observers.values { c.yield(pending.count) } }

    func check() throws {
        try Task.checkCancellation()
        if invalid { throw CancellationError() }
    }
    func wait(attempt: Int) async throws {
        try check()
        if attempt > 0 {
            let deadline = ContinuousClock.now.advanced(by: .seconds(delays[min(attempt - 1, delays.count - 1)]))
            while ContinuousClock.now < deadline {
                try check()
                try await Task.sleep(for: min(.milliseconds(100), ContinuousClock.now.duration(to: deadline)))
            }
        }
        while !active { try check(); try await Task.sleep(for: .milliseconds(100)) }
        try check()
    }
    func failed(_ id: UUID) throws {
        try check()
        if pending.insert(id).inserted { publish() }
    }
    func finished(_ id: UUID) {
        if pending.remove(id) != nil { publish() }
    }

    static func transient(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable].contains(error.code)
    }
}
