import CryptoKit
import Foundation
import Testing
@testable import HMSDK

@Suite(.serialized) struct UploadRecoveryTests {
    final class Faults: UploadTransport, @unchecked Sendable {
        let inner = URLSessionTransport(identifier: nil)
        let lock = NSLock()
        let failures: Int, status: Int, retryAfter: TimeInterval?
        var notBefore: [Date?] = []
        var loseAnswer: Bool
        var starts: [Date] = []
        var bodies: [Data] = []
        var accepted: Data?
        let events: AsyncStream<UploadEvent>
        let continuation: AsyncStream<UploadEvent>.Continuation
        var relay: Task<Void, Never>?
        init(failures: Int = 0, status: Int = 503, retryAfter: TimeInterval? = nil, loseAnswer: Bool = false) {
            self.failures = failures; self.status = status; self.retryAfter = retryAfter; self.loseAnswer = loseAnswer
            (events, continuation) = AsyncStream.makeStream(of: UploadEvent.self)
            relay = Task { [weak self, stream = inner.events] in
                for await event in stream {
                    guard let self else { return }
                    if case .finished(let key, let status, let body, _, _) = event,
                       status.map({ (200..<300).contains($0) }) == true,
                       lock.withLock({ if self.loseAnswer { self.loseAnswer = false; accepted = body; return true }; return false }) {
                        continuation.yield(.finished(key: key, status: nil, body: Data(), error: "Invented connection reset after acceptance"))
                    } else { continuation.yield(event) }
                }
            }
        }
        func start(_ request: URLRequest, body: URL, key: String) {
            let n = lock.withLock { starts.append(Date()); bodies.append((try? Data(contentsOf: body)) ?? Data()); return starts.count }
            if n <= failures { continuation.yield(.finished(key: key, status: status, body: Data(), error: nil, retryAfter: retryAfter)) }
            else { inner.start(request, body: body, key: key) }
        }
        func start(_ request: URLRequest, body: URL, key: String, notBefore: Date?) {
            lock.withLock { self.notBefore.append(notBefore) }
            start(request, body: body, key: key)
        }
        var begins: [Date?] { lock.withLock { notBefore } }
        func inFlight() async -> Set<String> { await inner.inFlight() }
        var dates: [Date] { lock.withLock { starts } }
        var payloads: [Data] { lock.withLock { bodies } }
        var acceptedBody: Data? { lock.withLock { accepted } }
        func stop() { relay?.cancel(); continuation.finish() }
    }

    @Test func acceptedLostAnswerSurvivesPauseColdRestartAndReturnsDuplicate() async throws {
        let mock = try await MockHMC.start(), client = try await UploadQueueAgainstMockHMC.client(mock)
        let root = UploadQueueAgainstMockHMC.dir()
        let file = try UploadQueueAgainstMockHMC.files(1, tag: "recovery-lost")[0]
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: file) }
        let original = try Data(contentsOf: file), first = Faults(loseAnswer: true)
        defer { first.stop() }
        let queue = try UploadQueue(directory: root, client: client, transport: first, retryDelays: [1])
        let entry = try #require(try await queue.enqueue(file: file, filename: "invented.txt", mime: "text/plain", source: "invented-source"))
        await queue.start()
        try await queue.setUserPaused(true)
        try await UploadQueueAgainstMockHMC.until(queue) { $0.entries.first?.retryAt != nil }
        let waiting = try #require(await queue.snapshot.entries.first)
        #expect(waiting.state == .queued && waiting.transientFailures == 1)
        let deadline = try #require(waiting.retryAt)
        let firstReceipts = try HMCClient.ingestAnswer(status: 200, body: #require(first.acceptedBody))
        #expect(firstReceipts.first?.result == .delivered)
        await queue.shutdown()

        let next = Faults(); defer { next.stop() }
        let cold = try UploadQueue(directory: root, client: client, transport: next, retryDelays: [1])
        await cold.start()
        let paused = await cold.snapshot
        #expect(next.dates.isEmpty && paused.paused)
        #expect(await cold.snapshot.entries.first?.retryAt == deadline)
        try await cold.setUserPaused(false)
        try await UploadQueueAgainstMockHMC.until(cold) { $0.entries.first?.state == .duplicate }
        let final = try #require(await cold.snapshot.entries.first)
        #expect(final.id == entry.id && final.sha256 == entry.sha256 && final.source == "invented-source")
        #expect(final.sha256 == SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined())
        #expect(next.dates.count == 1 && next.dates[0] >= deadline.addingTimeInterval(-0.025))
        #expect((first.payloads + next.payloads).allSatisfy { $0.range(of: original) != nil })
        #expect(await cold.knows(source: "invented-source"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("files/" + entry.id).path))
        await cold.shutdown()
    }

    @Test func transientOutageOutlivesOldBudgetWithoutTightLoopOrPermanentFailure() async throws {
        let mock = try await MockHMC.start(), client = try await UploadQueueAgainstMockHMC.client(mock)
        let root = UploadQueueAgainstMockHMC.dir()
        let file = try UploadQueueAgainstMockHMC.files(1, tag: "recovery-burst")[0]
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: file) }
        let transport = Faults(failures: 6); defer { transport.stop() }
        let queue = try UploadQueue(directory: root, client: client, transport: transport, maxAttempts: 1, retryDelays: [0.04])
        try await queue.enqueue(file: file, filename: "invented.txt", mime: "text/plain")
        await queue.start()
        try await UploadQueueAgainstMockHMC.until(queue) { $0.entries.first?.state == .sent }
        let final = try #require(await queue.snapshot.entries.first)
        #expect(final.attempts == 6 && final.transientFailures == 6 && final.retryAt == nil)
        let dates = transport.dates
        #expect(dates.count == 7)
        #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 0.02 })
        await queue.shutdown()
    }

    /// Cloudflare's own errors are outages: they wait and never use up the attempts.
    @Test(arguments: [524, 530]) func edgeOutageWaitsAndIsNeverGivenUpOn(status: Int) async throws {
        let mock = try await MockHMC.start(), client = try await UploadQueueAgainstMockHMC.client(mock)
        let root = UploadQueueAgainstMockHMC.dir()
        let file = try UploadQueueAgainstMockHMC.files(1, tag: "recovery-edge-\(status)")[0]
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: file) }
        let transport = Faults(failures: 3, status: status); defer { transport.stop() }
        let queue = try UploadQueue(directory: root, client: client, transport: transport, maxAttempts: 1, retryDelays: [0.04])
        try await queue.enqueue(file: file, filename: "invented.txt", mime: "text/plain")
        await queue.start()
        try await UploadQueueAgainstMockHMC.until(queue) { $0.entries.first?.state == .sent }
        #expect(await queue.snapshot.entries.first?.transientFailures == 3)
        #expect(zip(transport.dates, transport.dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 0.02 })
        await queue.shutdown()
    }

    /// `Retry-After` sets the wait. Leaving the screen hands the waiting retry to iOS with its
    /// time, because a suspended app has no timer of its own.
    @Test func retryAfterIsKeptAndHandedOverWithItsTime() async throws {
        let mock = try await MockHMC.start(), client = try await UploadQueueAgainstMockHMC.client(mock)
        let root = UploadQueueAgainstMockHMC.dir()
        let file = try UploadQueueAgainstMockHMC.files(1, tag: "recovery-after")[0]
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: file) }
        let transport = Faults(failures: 1, status: 524, retryAfter: 120); defer { transport.stop() }
        let queue = try UploadQueue(directory: root, client: client, transport: transport, retryDelays: [0.04])
        try await queue.enqueue(file: file, filename: "invented.txt", mime: "text/plain")
        let before = Date()
        await queue.start()
        try await UploadQueueAgainstMockHMC.until(queue) { $0.entries.first?.retryAt != nil }
        let due = try #require(await queue.snapshot.entries.first?.retryAt)
        #expect(due >= before.addingTimeInterval(120))
        await queue.handOff()
        #expect(transport.dates.count == 1)
        await queue.handOff(ahead: UploadQueue.longestRetryAfter)
        #expect(transport.dates.count == 2)
        #expect(transport.begins.last == .some(due))
        await queue.shutdown()
    }
}
