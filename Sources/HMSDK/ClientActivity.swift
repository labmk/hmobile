import Foundation

/// Session-scoped invalidation signals, without carrying content or credentials.
/// Every observer refetches the authoritative read rather than adjusting counts.
public actor ClientActivity {
    public enum Change: Sendable { case write, recoveredRead, receiptRecovery }
    private var observers: [UUID: AsyncStream<Change>.Continuation] = [:]
    private(set) var revision: UInt64 = 0
    public init() {}
    /// A trusted native adapter observed a successful write outside the SDK transport.
    public func noteSuccessfulWrite() { record(.write) }
    public func updates() -> AsyncStream<Change> {
        let id = UUID(), (stream, continuation) = AsyncStream.makeStream(of: Change.self, bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.onTermination = { @Sendable [weak self] _ in Task { await self?.remove(id) } }
        return stream
    }
    private func remove(_ id: UUID) { observers[id] = nil }
    func record(_ change: Change) {
        revision &+= 1
        for observer in observers.values { observer.yield(change) }
    }
}
