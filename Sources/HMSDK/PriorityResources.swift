import Foundation

/// Coalesces readers without letting speculative resources delay the current viewport.
/// A cancelled reader releases its subscription; the transport is cancelled only when
/// nobody still needs it. Running cancellations retain their slot until they finish.
public actor PriorityResources<Value: Sendable> {
    public enum Priority: Int, Sendable { case background, visible }
    private struct Entry {
        var priority: Priority
        let order: Int
        let operation: @Sendable () async -> Value?
        var readers: [UUID: CheckedContinuation<Value?, Never>] = [:]
    }
    private struct Running {
        let token: UUID
        let task: Task<Void, Never>
        var priority: Priority
        var cancelling = false
    }
    private let limit: Int
    private let backgroundLimit: Int
    private var entries: [String: Entry] = [:]
    private var running: [String: Running] = [:]
    private var sequence = 0

    public init(limit: Int = 4, backgroundLimit: Int = 1) {
        self.limit = max(1, limit)
        self.backgroundLimit = max(1, min(backgroundLimit, limit))
    }

    public func value(for key: String, priority: Priority = .visible,
                      operation: @escaping @Sendable () async -> Value?) async -> Value? {
        let reader = UUID()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                if var entry = entries[key] {
                    entry.readers[reader] = continuation
                    if priority.rawValue > entry.priority.rawValue { entry.priority = priority }
                    entries[key] = entry
                    if priority == .visible { running[key]?.priority = .visible }
                } else {
                    sequence += 1
                    entries[key] = Entry(priority: priority, order: sequence, operation: operation,
                                         readers: [reader: continuation])
                }
                pump()
            }
        } onCancel: { Task { await self.cancel(key, reader) } }
    }

    private func cancel(_ key: String, _ reader: UUID) {
        guard let continuation = entries[key]?.readers.removeValue(forKey: reader) else { return }
        continuation.resume(returning: nil)
        if entries[key]?.readers.isEmpty == true {
            if running[key] != nil {
                running[key]?.cancelling = true
                running[key]?.task.cancel()
            } else { entries[key] = nil }
        }
        pump()
    }

    private func pump() {
        while running.count < limit {
            let backgrounds = running.values.filter { $0.priority == .background }.count
            let next = entries.filter { key, entry in
                running[key] == nil && !entry.readers.isEmpty &&
                    (entry.priority == .visible || backgrounds < backgroundLimit)
            }.min { a, b in
                a.value.priority == b.value.priority ? a.value.order < b.value.order :
                    a.value.priority.rawValue > b.value.priority.rawValue
            }
            guard let (key, entry) = next else { return }
            let token = UUID(), operation = entry.operation
            let task = Task {
                let value = await operation()
                self.finish(key, token, Task.isCancelled ? nil : value)
            }
            running[key] = Running(token: token, task: task, priority: entry.priority)
        }
    }

    private func finish(_ key: String, _ token: UUID, _ value: Value?) {
        guard let active = running[key], active.token == token else { return }
        running[key] = nil
        // A new consumer arriving while the old transport acknowledges cancellation
        // needs a fresh request; returning that cancelled request would poison its tile.
        if active.cancelling, entries[key]?.readers.isEmpty == false { pump(); return }
        let readers = entries.removeValue(forKey: key)?.readers.values
        readers?.forEach { $0.resume(returning: value) }
        pump()
    }
}
