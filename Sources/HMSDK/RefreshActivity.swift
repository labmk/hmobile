import Foundation
import os

/// Keeps the system's activity open for an async refresh. Expiry cancels the HTTP task and
/// releases the file lock before the callback returns, even if URLSession takes longer to unwind.
final class RefreshActivity: Sendable {
    typealias Perform = @Sendable (@escaping @Sendable (_ expired: Bool) -> Void) -> Void
    private typealias Reply = CheckedContinuation<Result<SignIn, HMError>, Never>

    private struct State: Sendable {
        var ended = false
        var reply: Reply?
        var task: Task<Void, Never>?
        var fd: Int32?
    }

    private static let cancelled = HMError.transport("session refresh cancelled")
    private static let expired = HMError.transport("session refresh background time expired")
    private let file: FileLock
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let done = DispatchSemaphore(value: 0)

    init(file: FileLock) { self.file = file }

    static func perform(_ work: @escaping @Sendable (Bool) -> Void) {
        #if os(iOS)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Refresh HMC session", using: work)
        #else
        DispatchQueue.global().async { work(false) }
        #endif
    }

    func run(using perform: Perform, operation: @escaping @Sendable () async -> Result<SignIn, HMError>) async -> Result<SignIn, HMError> {
        await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                let registered = state.withLock { state in
                    guard !state.ended else { return false }
                    state.reply = reply
                    return true
                }
                guard registered else { reply.resume(returning: .failure(Self.cancelled)); return }
                perform { expired in
                    if expired {
                        self.finish(.failure(Self.expired), cancel: true)
                        return
                    }
                    let started = self.state.withLock { state in
                        guard !state.ended, state.task == nil else { return false }
                        state.task = Task { self.finish(await operation()) }
                        return true
                    }
                    // A second invocation of this block delivers expiry while this one waits.
                    if started { self.done.wait() }
                }
            }
        } onCancel: {
            self.finish(.failure(Self.cancelled), cancel: true)
        }
    }

    func acquire() async throws(HMError) {
        do {
            while true {
                let acquired = try state.withLock { state in
                    guard !state.ended else { throw Self.cancelled }
                    state.fd = try file.tryAcquire()
                    return state.fd != nil
                }
                if acquired { return }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            throw error as? HMError ?? (Task.isCancelled ? Self.cancelled : .transport("refresh.lock: \(error)"))
        }
    }

    /// Serialize synchronous credential access with expiry. A late HTTP reply cannot overwrite
    /// the credentials of a process that acquired the file lock after we expired.
    func whileHeld<T>(_ operation: () throws(HMError) -> T) throws(HMError) -> T {
        let result: Result<T, HMError> = state.withLockUnchecked { state in
            guard state.fd != nil else { return .failure(Self.cancelled) }
            return Result(catching: operation)
        }
        return try result.get()
    }

    private func finish(_ result: Result<SignIn, HMError>, cancel: Bool = false) {
        let reply = state.withLock { state -> Reply? in
            guard !state.ended else { return nil }
            state.ended = true
            if cancel { state.task?.cancel() }
            state.task = nil
            if let fd = state.fd { file.release(fd); state.fd = nil }
            defer { state.reply = nil }
            return state.reply
        }
        guard let reply else { return }
        done.signal()
        reply.resume(returning: result)
    }
}
