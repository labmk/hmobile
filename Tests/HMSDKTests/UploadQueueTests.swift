import Foundation
import Testing
@testable import HMSDK

/// The upload engine against mock-hmc over a foreground URLSession: the same queue and delegate
/// code the app runs on a background session, minus iOS holding the tasks.
@Suite(.serialized) struct UploadQueueAgainstMockHMC {
    static func dir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("hm-queue-\(UUID().uuidString)")
    }

    static func files(_ n: Int, tag: String) throws -> [URL] {
        try (0..<n).map { i in
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("hm-q-\(tag)-\(i).txt")
            try Data("\(tag) file \(i) \(UUID().uuidString)".utf8).write(to: u)
            return u
        }
    }

    static func until(_ q: UploadQueue, seconds: Double = 20, _ done: @escaping (UploadQueue.Snapshot) -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done(await q.snapshot) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out: \(await q.snapshot.entries.map(\.state))")
    }

    /// Counts uploads running at once, to hold the queue to its three slots.
    final class Counting: UploadTransport, @unchecked Sendable {
        let inner = URLSessionTransport(identifier: nil)
        let lock = NSLock()
        var running = 0, most = 0, started = 0
        var forge401First = false
        let events: AsyncStream<UploadEvent>

        init() {
            let (s, c) = AsyncStream.makeStream(of: UploadEvent.self)
            events = s
            let src = inner.events
            Task { [lock] in
                for await e in src {
                    if case .finished = e { lock.withLock { self.running -= 1 } }
                    c.yield(e)
                }
                c.finish()
            }
        }

        func start(_ request: URLRequest, body: URL, key: String) {
            var r = request
            lock.withLock {
                running += 1; started += 1; most = max(most, running)
                if forge401First && started == 1 { r.setValue("Bearer not-a-token", forHTTPHeaderField: "Authorization") }
            }
            inner.start(r, body: body, key: key)
        }

        func inFlight() async -> Set<String> { await inner.inFlight() }
    }

    /// Staging still uses the real client. Control completion here so the exact start
    /// counts test scheduling independently of connection-loss retries.
    final class ScheduledUploads: UploadTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var starts: [String] = []
        private var pending: [String] = []
        private var releasing = false
        let events: AsyncStream<UploadEvent>
        private let continuation: AsyncStream<UploadEvent>.Continuation

        init() {
            (events, continuation) = AsyncStream.makeStream(of: UploadEvent.self)
        }

        var started: [String] { lock.withLock { starts } }

        func start(_ request: URLRequest, body: URL, key: String) {
            lock.withLock {
                starts.append(key)
                if releasing { finish(key, receipt: starts.count) }
                else { pending.append(key) }
            }
        }

        func inFlight() async -> Set<String> { lock.withLock { Set(pending) } }

        func release() {
            lock.withLock {
                for (index, key) in pending.enumerated() {
                    finish(key, receipt: index + 1)
                }
                pending.removeAll()
                releasing = true
            }
        }

        private func finish(_ key: String, receipt: Int) {
            let body = Data(#"{"receipts":[{"id":\#(receipt),"app":"demo","uri":"hm://demo/note/\#(receipt)","at":1,"via":"upload","filename":"Test.txt","result":"delivered","detail":""}]}"#.utf8)
            continuation.yield(.finished(key: key, status: 200, body: body, error: nil))
        }
    }

    static func client(_ m: MockHMC) async throws -> HMCClient {
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        try await c.login(user: "alice", passphrase: "alice-pass")
        return c
    }

    @Test func userPauseSurvivesCompletionHandOffAuthenticationAndColdRestart() async throws {
        final class Held: UploadTransport, @unchecked Sendable {
            let inner = URLSessionTransport(identifier: nil)
            let lock = NSLock()
            var pending: [(URLRequest, URL, String)] = []
            var starts = 0
            var events: AsyncStream<UploadEvent> { inner.events }
            func start(_ request: URLRequest, body: URL, key: String) {
                lock.withLock { starts += 1; pending.append((request, body, key)) }
            }
            func inFlight() async -> Set<String> {
                let held = lock.withLock { Set(pending.map { $0.2 }) }
                return held.union(await inner.inFlight())
            }
            func release() {
                let all = lock.withLock { let all = pending; pending = []; return all }
                for (request, body, key) in all { inner.start(request, body: body, key: key) }
            }
            var count: Int { lock.withLock { starts } }
        }
        let m = try await MockHMC.start(), c = try await Self.client(m)
        let directory = Self.dir(), first = Held()
        let q = try UploadQueue(directory: directory, client: c, transport: first, parallel: 1)
        for (i, file) in try Self.files(3, tag: "pause").enumerated() {
            try await q.enqueue(file: file, filename: "pause-\(i).txt", mime: "text/plain", source: "invented-\(i)")
        }
        await q.start(); #expect(first.count == 1)
        try await q.setUserPaused(true)
        first.release()
        try await Self.until(q) { $0.entries.filter { $0.state == .sent }.count == 1 }
        await q.handOff(); await q.resume(); await q.pump()
        let pausedSnapshot = await q.snapshot
        #expect(first.count == 1 && pausedSnapshot.paused)
        await q.shutdown()
        let next = Counting()
        let reopened = try UploadQueue(directory: directory, client: c, transport: next)
        #expect(await reopened.snapshot.paused)
        await reopened.start(); await reopened.handOff(); await reopened.resume()
        #expect(next.lock.withLock { next.started } == 0)
        try await reopened.setUserPaused(false)
        try await Self.until(reopened) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect(next.lock.withLock { next.started } == 2)
        #expect(try await c.receipts().count == 3)
        #expect(await reopened.knows(source: "invented-0"))
        let other = try UploadQueue(directory: Self.dir(), client: c, transport: Counting())
        #expect(await other.snapshot.paused == false)
    }

    @Test func pausedShareIsDurableWithoutStartingItsTransport() async throws {
        let m = try await MockHMC.start(), c = try await Self.client(m)
        let directory = Self.dir(), transport = Counting()
        let q = try UploadQueue(directory: directory, client: c, transport: transport)
        try await q.setUserPaused(true)
        let shared = try await ShareInbox(directory: directory).send(file: try Self.files(1, tag: "paused-share")[0], filename: "invented-share.txt", mime: "text/plain", client: c, transport: transport)
        #expect(shared.state == .queued && shared.task == nil)
        #expect(transport.lock.withLock { transport.started } == 0)
        await q.start(); await q.handOff()
        #expect(await q.snapshot.entries.map(\.id) == [shared.id])
        #expect(transport.lock.withLock { transport.started } == 0)
        try await q.setUserPaused(false)
        try await Self.until(q) { $0.entries.first?.state == .sent }
        #expect(transport.lock.withLock { transport.started } == 1)
        #expect(try await c.receipts().count == 1)
    }

    /// 20 files, three at a time, every one sent to the app HMC chose, staged copies removed.
    @Test func twentyFilesThreeAtATime() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let t = Counting()
        let d = Self.dir()
        let q = try UploadQueue(directory: d, client: c, transport: t)
        for (i, f) in try Self.files(20, tag: "twenty").enumerated() {
            try await q.enqueue(file: f, filename: "f\(i).txt", mime: "text/plain")
        }
        await q.start()
        try await Self.until(q) { $0.entries.allSatisfy { $0.state == .sent } }

        let s = await q.snapshot
        #expect(s.entries.count == 20 && s.waiting == 0 && s.entries.allSatisfy { $0.app == "demo" && $0.receipts.count == 1 })
        #expect(t.lock.withLock { t.most } <= 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.appendingPathComponent("files").path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.appendingPathComponent("bodies").path).isEmpty)
        let delivered = try await c.receipts().filter { $0.result == .delivered && $0.filename.hasPrefix("f") }
        #expect(delivered.count >= 20)
    }

    /// Leaving the screen hands iOS more than the three slots at once, up to the bound, and the
    /// rest still finishes afterwards three at a time.
    @Test func handOffStartsPastTheThreeSlots() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let t = ScheduledUploads()
        let lines = NSLock(), log = LogLines()
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: t,
                                log: { l in lines.withLock { log.all.append(l) } })
        for (i, f) in try Self.files(12, tag: "handoff").enumerated() {
            try await q.enqueue(file: f, filename: "h\(i).txt", mime: "text/plain")
        }
        await q.handOff(10)
        #expect(t.started.count == 10)
        #expect(await q.snapshot.entries.filter { $0.state == .uploading }.count == 10)
        await q.start()
        t.release()
        try await Self.until(q) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect(t.started.count == 12, Comment(rawValue: lines.withLock { log.all.joined(separator: "\n") }))
    }

    /// Files from `largeFrom` up go on the large session and nothing else does; answers from both
    /// sessions reach the ledger, and the log names the large ones.
    @Test func largeFilesOnTheirOwnSession() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let small = Counting(), big = Counting()
        let lines = NSLock(), log = LogLines()
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: small, large: big, largeFrom: 1000,
                                log: { l in lines.withLock { log.all.append(l) } })
        for (i, f) in try Self.files(4, tag: "small").enumerated() {
            try await q.enqueue(file: f, filename: "s\(i).txt", mime: "text/plain")
        }
        for i in 0..<2 {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("hm-q-large-\(i).txt")
            try Data("large \(i) \(UUID().uuidString) \(String(repeating: "x", count: 2000))".utf8).write(to: f)
            try await q.enqueue(file: f, filename: "l\(i).txt", mime: "text/plain")
        }
        await q.start()
        try await Self.until(q) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect(small.lock.withLock { small.started } == 4)
        #expect(big.lock.withLock { big.started } == 2)
        #expect(lines.withLock { log.all.filter { $0.hasPrefix("start") && $0.hasSuffix(" large") }.count } == 2)
    }

    final class LogLines: @unchecked Sendable { var all: [String] = [] }

    /// A file over the connection's limit is never started: it waits and says why, the others go,
    /// and a larger limit (home Wi-Fi, no edge) sends it. The trace carries file names and timings.
    @Test func overTheLimitWaitsForALargerOne() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let t = Counting()
        let lines = NSLock(), log = LogLines()
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: t,
                                trace: { l in lines.withLock { log.all.append(l) } })
        await q.setLimit(1000)
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("hm-q-over.txt")
        try Data("over \(UUID().uuidString) \(String(repeating: "x", count: 2000))".utf8).write(to: f)
        let big = try #require(try await q.enqueue(file: f, filename: "big.txt", mime: "text/plain"))
        for (i, f) in try Self.files(2, tag: "under").enumerated() {
            try await q.enqueue(file: f, filename: "u\(i).txt", mime: "text/plain")
        }
        await q.start()
        try await Self.until(q) { $0.entries.filter { $0.state == .sent }.count == 2 }
        let held = try #require(await q.snapshot.entries.first { $0.id == big.id })
        #expect(held.state == .queued && held.detail.hasPrefix("Waits for"))
        #expect(t.lock.withLock { t.started } == 2)

        await q.setLimit(1 << 20)
        try await Self.until(q) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect(lines.withLock { log.all.contains { $0.contains("big.txt") && $0.contains("token left") } })
        #expect(lines.withLock { log.all.contains { $0.hasPrefix("answer \(big.id)") && $0.contains("after") } })
    }

    /// A hand-off while pump runs: each file goes up once, none is taken by both.
    @Test func concurrentFillsStartEachOnce() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let t = ScheduledUploads()
        let lines = NSLock(), log = LogLines()
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: t,
                                log: { l in lines.withLock { log.all.append(l) } })
        for (i, f) in try Self.files(8, tag: "race").enumerated() {
            try await q.enqueue(file: f, filename: "c\(i).txt", mime: "text/plain")
        }
        async let a: Void = q.pump()
        async let b: Void = q.handOff(8)
        _ = await (a, b)
        await q.start()
        t.release()
        try await Self.until(q) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect(t.started.count == 8, Comment(rawValue: lines.withLock { log.all.joined(separator: "\n") }))
        #expect(Set(t.started.map { $0.prefix { $0 != "." } }).count == 8)
        // Taken twice shows as a start dropped: the second taker replaced the first one's key.
        #expect(lines.withLock { log.all.filter { $0.contains("dropped") } }.isEmpty)
    }

    /// A body file that is gone is an answer, not a task: a background session throws an
    /// Objective-C exception on it (the phone's crash, 2026-10-21).
    @Test func missingBodyIsAnAnswerNotACrash() async throws {
        let t = URLSessionTransport(identifier: nil)
        let gone = Self.dir().appendingPathComponent("gone.multipart")
        t.start(URLRequest(url: URL(string: "http://127.0.0.1:9/")!), body: gone, key: "x.1")
        for await ev in t.events {
            #expect(ev == .finished(key: "x.1", status: nil, body: Data(), error: "body file missing"))
            break
        }
    }

    /// iOS holds the first three tasks and never begins them (phone log, 2026-10-21): the first
    /// reclaim only notes them, the second cancels and resends them, and everything is sent.
    @Test func reclaimResendsTasksNeverBegun() async throws {
        final class Stalling: UploadTransport, @unchecked Sendable {
            let inner = URLSessionTransport(identifier: nil)
            let lock = NSLock()
            var held: Set<String> = [], started = 0
            let events: AsyncStream<UploadEvent>
            private let c: AsyncStream<UploadEvent>.Continuation
            init() {
                (events, c) = AsyncStream.makeStream(of: UploadEvent.self)
                let src = inner.events, c = c
                Task { for await e in src { c.yield(e) } }
            }
            func start(_ request: URLRequest, body: URL, key: String) {
                let hold = lock.withLock { started += 1; if started <= 3 { held.insert(key) }; return started <= 3 }
                if !hold { inner.start(request, body: body, key: key) }
            }
            func inFlight() async -> Set<String> { lock.withLock { held }.union(await inner.inFlight()) }
            func unstarted() async -> Set<String> { lock.withLock { held } }
            func cancel(_ keys: Set<String>) {
                let gone = lock.withLock { let g = held.intersection(keys); held.subtract(g); return g }
                for k in gone { c.yield(.finished(key: k, status: nil, body: Data(), error: "cancelled")) }
            }
        }
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let t = Stalling()
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: t)
        for (i, f) in try Self.files(5, tag: "reclaim").enumerated() {
            try await q.enqueue(file: f, filename: "r\(i).txt", mime: "text/plain")
        }
        await q.start()
        await q.reclaim()
        #expect(await q.snapshot.entries.filter { $0.state == .uploading }.count == 3)
        await q.reclaim()
        try await Self.until(q) { $0.entries.allSatisfy { $0.state == .sent } }
        #expect(await q.snapshot.entries.allSatisfy { $0.attempts == 0 })
    }

    /// The app is killed mid-way: the session dies with uploads running, the ledger stays. A new
    /// queue on the same directory requeues what was in flight and finishes; anything the server
    /// already took comes back `duplicate`, nothing is lost and nothing stays queued.
    @Test func killedMidwayFinishesOnRelaunch() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let d = Self.dir()
        let first = URLSessionTransport(identifier: nil)
        let q1 = try UploadQueue(directory: d, client: c, transport: first)
        for (i, f) in try Self.files(20, tag: "kill").enumerated() {
            try await q1.enqueue(file: f, filename: "k\(i).txt", mime: "text/plain")
        }
        await q1.start()
        try await Self.until(q1) { $0.entries.filter { $0.state == .sent }.count >= 4 }
        await q1.shutdown()
        first.invalidate()
        let atKill = await q1.snapshot.entries.filter { $0.state == .sent }.count
        #expect(atKill < 20)

        let q2 = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        #expect(await q2.snapshot.entries.count == 20)
        await q2.start()
        try await Self.until(q2) { $0.entries.allSatisfy { $0.state == .sent || $0.state == .duplicate } }
        let mine = Set(await q2.snapshot.entries.map(\.sha256))
        let got = try await c.receipts().filter { mine.contains($0.sha256 ?? "") && $0.result == .delivered }
        #expect(Set(got.compactMap(\.sha256)) == mine)
    }

    /// A 401 renews the token once and the entry goes again.
    @Test func a401RenewsAndRequeues() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let t = Counting()
        t.forge401First = true
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: t)
        try await q.enqueue(file: try Self.files(1, tag: "auth")[0], filename: "a.txt", mime: "text/plain")
        await q.start()
        try await Self.until(q) { $0.entries.first?.state == .sent }
        #expect(await q.snapshot.entries[0].attempts == 1)
        #expect(t.lock.withLock { t.started } == 2)
    }

    /// No app takes it: failed at once with HMC's reason, kept for a retry, never retried alone.
    @Test func refusedIsFailedNotRetried() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: URLSessionTransport(identifier: nil))
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("hm-q-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        let e = try await q.enqueue(file: pdf, filename: "x.pdf", mime: "application/pdf")!
        await q.start()
        try await Self.until(q) { $0.entries.first?.state == .failed }
        let f = await q.snapshot.entries[0]
        #expect(f.attempts == 0 && f.detail == "HTTP 400: no app takes application/pdf")
        #expect(f.permanentFormatRefusal)
        await q.retry(e.id)
        #expect(await q.snapshot.entries == [f])
        #expect(await q.resendFailed([f]) { _ in nil }.isEmpty)
        #expect(await q.snapshot.entries == [f])
    }

    @Test func resendReplacesOnlyFailuresWhoseOriginalCanBeRecovered() async throws {
        final class Refuser: UploadTransport {
            let events: AsyncStream<UploadEvent>
            let continuation: AsyncStream<UploadEvent>.Continuation
            init() { (events, continuation) = AsyncStream.makeStream(of: UploadEvent.self) }
            func start(_ request: URLRequest, body: URL, key: String) {
                continuation.yield(.finished(key: key, status: 403, body: Data(), error: nil))
            }
            func inFlight() async -> Set<String> { [] }
        }
        let mock = try await MockHMC.start()
        let client = try await Self.client(mock)
        let dir = Self.dir()
        let queue = try UploadQueue(directory: dir, client: client, transport: Refuser())
        let files = try Self.files(2, tag: "resend")
        let restored = files[0]
        let kept = try #require(try await queue.enqueue(file: files[0], filename: "Recoverable.pdf",
            mime: "application/pdf", source: "photos:retained"))
        let gone = try #require(try await queue.enqueue(file: files[1], filename: "Missing.pdf",
            mime: "application/pdf", source: "shared:temporary"))
        await queue.start()
        try await Self.until(queue) { $0.entries.allSatisfy { $0.state == .failed } }
        try await queue.setUserPaused(true)
        for id in [kept.id, gone.id] { try FileManager.default.removeItem(at: dir.appendingPathComponent("files/" + id)) }
        let failed = await queue.snapshot.entries
        try await queue.reviewFailures(dismiss: [kept.id])
        #expect(await queue.snapshot.entries.first { $0.id == kept.id }?.dismissed == true)
        #expect(await queue.resendFailed([kept]) { _ in restored }.isEmpty)
        try await queue.reviewFailures(restore: [kept.id])
        let missing = await queue.resendFailed(failed) { $0.id == kept.id ? restored : nil }
        #expect(missing == ["Missing.pdf"])
        #expect(await queue.resendFailed([kept]) { _ in nil }.isEmpty)
        await queue.shutdown()
        let reopened = try UploadQueue(directory: dir, client: client, transport: URLSessionTransport(identifier: nil))
        let snapshot = await reopened.snapshot
        #expect(snapshot.paused)
        #expect(snapshot.entries.first { $0.id == gone.id }?.state == .failed)
        let resent = try #require(snapshot.entries.first { $0.source == kept.source })
        #expect(resent.id != kept.id && resent.state == .queued && resent.receipts.isEmpty)
        #expect(try UploadQueue.sha256(dir.appendingPathComponent("files/" + resent.id)) == kept.sha256)
    }

    @Test func compatibleCopyKeepsOriginalIdentityAndOnlyResolvesAfterDelivery() async throws {
        final class RefusalThenDelivery: UploadTransport {
            let events: AsyncStream<UploadEvent>
            let continuation: AsyncStream<UploadEvent>.Continuation
            init() { (events, continuation) = AsyncStream.makeStream(of: UploadEvent.self) }
            func start(_ request: URLRequest, body: URL, key: String) {
                let multipart = (try? Data(contentsOf: body)) ?? Data()
                if multipart.range(of: Data("image/jpeg".utf8)) == nil {
                    continuation.yield(.finished(key: key, status: 415, body: Data(), error: nil))
                } else {
                    continuation.yield(.finished(key: key, status: 200, body: Data(#"{"receipts":[{"id":21,"app":"hmfoto","uri":"hm://hmfoto/photograph/42","at":1,"via":"upload","filename":"Copy.jpg","result":"delivered","detail":""}]}"#.utf8), error: nil))
                }
            }
            func inFlight() async -> Set<String> { [] }
        }
        let mock = try await MockHMC.start()
        let files = try Self.files(2, tag: "compatible-copy")
        let queue = try UploadQueue(directory: Self.dir(), client: try await Self.client(mock), transport: RefusalThenDelivery())
        let source = try #require(try await queue.enqueue(file: files[0], filename: "Original.heic", mime: "image/heic",
            source: "photos:invented", remote: "ios-local:invented"))
        await queue.start()
        try await Self.until(queue) { $0.entries.first?.state == .failed }
        try await queue.setUserPaused(true)
        try await queue.sendCompatibleCopy(of: source.id, file: files[1], filename: "Copy.jpg", mime: "image/jpeg")
        do {
            try await queue.sendCompatibleCopy(of: source.id, file: files[1], filename: "Copy.jpg", mime: "image/jpeg")
            Issue.record("A second compatible copy was queued for the same failure")
        } catch {
            #expect(error == .transport("This upload already has a compatible copy"))
        }
        let queued = await queue.snapshot.entries
        #expect(queued.first?.dismissed != true)
        #expect(queued.last?.source == nil && queued.last?.remote == nil && queued.last?.recoveryOf == source.id)
        #expect(queued.last?.sha256 == (try UploadQueue.sha256(files[1])))
        try await queue.setUserPaused(false)
        try await Self.until(queue) { $0.entries.last?.state == .sent }
        let delivered = await queue.snapshot.entries
        #expect(delivered.first?.dismissed == true && delivered.first?.sha256 == source.sha256)
        #expect(try await !queue.hasPhotoDeleteMappings())
        #expect(await queue.knows(source: "photos:invented"))
    }

    @Test func compatibleRecoveryReplaysExactPairAfterRestartAndUndoReopensOriginal() async throws {
        final class RecoveryOffline: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool {
                request.url?.lastPathComponent == "recovery"
            }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
            override func stopLoading() {}
        }
        let mock = try await MockHMC.start()
        let normal = try await Self.client(mock)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecoveryOffline.self]
        let offline = HMCClient(origin: mock.origin, store: MemoryCredentialStore(), session: URLSession(configuration: config))
        try await offline.login(user: "alice", passphrase: "alice-pass")
        let root = Self.dir()
        let files = try Self.files(3, tag: "compatible-pair")
        defer {
            try? FileManager.default.removeItem(at: root)
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
        let first = try await normal.ingest(file: files[0], filename: "Original.heic", mime: "image/heic",
            targets: .apps([IngestTarget(app: "demo")]))
        let other = try await normal.ingest(file: files[2], filename: "Original.heic", mime: "image/heic",
            targets: .apps([IngestTarget(app: "demo")]))
        #expect(first.first?.result == .refused && other.first?.result == .refused)
        let queue = try UploadQueue(directory: root, client: offline, transport: URLSessionTransport(identifier: nil), keep: 1)
        let original = try #require(try await queue.enqueue(file: files[0], filename: "Original.heic",
            mime: "image/heic", source: "photos:invented", remote: "ios-local:invented"))
        await queue.start()
        try await Self.until(queue) { $0.entries.last?.state == .failed }
        try await queue.sendCompatibleCopy(of: original.id, file: files[1], filename: "Copy.jpg", mime: "image/jpeg")
        try await Self.until(queue) { $0.entries.last?.recoveryLinks?.count == 1 }
        // Force normal settled rows to prune while the failed confirmation is still pending.
        for n in 1...2 {
            try await queue.enqueue(file: files[2], filename: "Additional \(n).txt", mime: "text/plain")
            await queue.pump()
            try await Self.until(queue) { rows in rows.entries.contains { $0.filename == "Additional \(n).txt" && $0.state.settled } }
        }
        let before = await queue.snapshot.entries
        let failure = try #require(before.first?.receipts.first)
        let copy = try #require(before.first(where: { $0.recoveryOf == original.id })?.receipts.first)
        #expect(!before.contains { $0.filename == "Additional 1.txt" })
        #expect(failure > (first.first?.id ?? 0))
        #expect(before.first?.dismissed != true)
        await queue.shutdown()

        let cold = try UploadQueue(directory: root, client: normal, transport: URLSessionTransport(identifier: nil), keep: 1)
        try await cold.refreshDeliveryFailures()
        let recovered = await cold.snapshot.entries
        #expect(recovered.first?.dismissed == true)
        #expect(recovered.first(where: { $0.recoveryOf == original.id })?.recoveryState == .linked)
        let history = try await normal.receipts()
        #expect(history.first(where: { $0.id == copy })?.recovers == failure)
        #expect(history.first(where: { $0.id == copy })?.source == nil)
        #expect(history.first(where: { $0.id == failure })?.result == .refused)
        #expect(history.first(where: { $0.id == other.first?.id })?.recovers == nil)
        #expect(try await !cold.hasPhotoDeleteMappings())
        try await normal.undo(receipt: copy)
        await cold.compatibleReceiptUndone(copy)
        let undone = await cold.snapshot.entries
        #expect(undone.first?.dismissed != true)
        let revertedCopy = undone.first { $0.recoveryOf == original.id }
        #expect(revertedCopy == nil || (revertedCopy?.recoveryState == .lapsed && revertedCopy?.state == .undone))
        await cold.shutdown()
    }

    @Test func pendingReceiptBecomesResendableAfterRelaunch() async throws {
        final class ReceiptFailure: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { request.url?.lastPathComponent == "receipts" }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(#"{"receipts":[{"id":7101,"at":1,"filename":"late.txt","app":"demo","via":"upload","result":"refused","detail":"synthetic"}],"next":null}"#.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }
        final class PendingTransport: UploadTransport {
            let events: AsyncStream<UploadEvent>
            let continuation: AsyncStream<UploadEvent>.Continuation
            init() { (events, continuation) = AsyncStream.makeStream(of: UploadEvent.self) }
            func start(_ request: URLRequest, body: URL, key: String) {
                continuation.yield(.finished(key: key, status: 200,
                    body: Data(#"{"receipts":[{"id":7101,"at":1,"filename":"late.txt","app":"demo","via":"upload","result":"pending","detail":""}]}"#.utf8), error: nil))
            }
            func inFlight() async -> Set<String> { [] }
        }
        let mock = try await MockHMC.start()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReceiptFailure.self]
        let client = HMCClient(origin: mock.origin, store: MemoryCredentialStore(), session: URLSession(configuration: config))
        try await client.login(user: "alice", passphrase: "alice-pass")
        let dir = Self.dir()
        let queue = try UploadQueue(directory: dir, client: client, transport: PendingTransport())
        let file = try Self.files(1, tag: "late-receipt")[0]
        let initial = try #require(try await queue.enqueue(file: file, filename: "late.txt", mime: "text/plain"))
        await queue.start()
        try await Self.until(queue) { $0.entries.first?.awaitingDelivery == true }
        await queue.shutdown()
        let reopened = try UploadQueue(directory: dir, client: client, transport: URLSessionTransport(identifier: nil))
        try await reopened.setUserPaused(true)
        try await reopened.refreshDeliveryFailures()
        let failed = try #require(await reopened.snapshot.entries.first)
        #expect(failed.state == .failed && failed.detail.contains("synthetic"))
        #expect(await reopened.resendFailed([failed]) { _ in nil }.isEmpty)
        let resent = try #require(await reopened.snapshot.entries.first)
        #expect(resent.id != initial.id && resent.directedTargets == [IngestTarget(app: "demo")])
        #expect(resent.state == .queued && resent.receipts.isEmpty)
    }

    /// A refused source stays known: photo sync must not stage it again on every pass.
    @Test func refusedSourceNotEnqueuedAgain() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: URLSessionTransport(identifier: nil))
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("hm-q-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        try await q.enqueue(file: pdf, filename: "x.pdf", mime: "application/pdf", source: "asset-pdf")
        await q.start()
        try await Self.until(q) { $0.entries.first?.state == .failed }
        #expect(await q.knows(source: "asset-pdf"))
        #expect(try await q.enqueue(file: pdf, filename: "x.pdf", mime: "application/pdf", source: "asset-pdf") == nil)
    }

    /// The same source is held once; the same bytes from another source are HMC's `duplicate`.
    @Test func sourceHeldOnceAndBytesDeduplicatedByHMC() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: URLSessionTransport(identifier: nil))
        let f = try Self.files(1, tag: "dup")[0]
        #expect(try await q.enqueue(file: f, filename: "d.txt", mime: "text/plain", source: "asset-1") != nil)
        #expect(try await q.enqueue(file: f, filename: "d.txt", mime: "text/plain", source: "asset-1") == nil)
        await q.start()
        try await Self.until(q) { $0.entries.first?.state == .sent }
        try await q.enqueue(file: f, filename: "d.txt", mime: "text/plain", source: "share-1")
        await q.pump()
        try await Self.until(q) { $0.entries.last?.state == .duplicate }
    }

    /// Past `keep` settled entries the oldest leave the ledger, their sources stay known across a
    /// relaunch, and a pruned source is not queued again.
    @Test func settledEntriesPrunedSourcesKept() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let d = Self.dir()
        let q = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil), keep: 4)
        let fs = try Self.files(12, tag: "prune")
        for (i, f) in fs.enumerated() {
            try await q.enqueue(file: f, filename: "p\(i).txt", mime: "text/plain", source: "asset-\(i)")
        }
        await q.start()
        try await Self.until(q) { $0.waiting == 0 }
        let left = await q.snapshot.entries
        #expect(left.count >= 4 && left.count <= 5 && left.allSatisfy { $0.state == .sent })

        await q.shutdown()
        let q2 = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil), keep: 4)
        #expect(await q2.snapshot.entries.count == left.count)
        for i in 0..<12 { #expect(await q2.knows(source: "asset-\(i)")) }
        #expect(try await q2.enqueue(file: fs[0], filename: "p0.txt", mime: "text/plain", source: "asset-0") == nil)
    }

    /// Undo takes the delivery back in HMC; the entry is `undone` and its source stays known.
    @Test func undoTakesItBack() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: URLSessionTransport(identifier: nil))
        let e = try await q.enqueue(file: try Self.files(1, tag: "undo")[0], filename: "u.txt", mime: "text/plain", source: "asset-u")!
        await q.start()
        try await Self.until(q) { $0.entries.first?.state == .sent }
        try await q.undo(e.id)
        let after = await q.snapshot.entries[0]
        #expect(after.state == .undone)
        let rs = try await c.receipts().filter { after.receipts.contains($0.id) }
        #expect(!rs.isEmpty && rs.allSatisfy { $0.result == .undone })
        #expect(await q.knows(source: "asset-u"))
    }

    /// Take back undoes on HMC what the ledger still holds and, by file name, what it pruned;
    /// every source is forgotten, so it can be queued again.
    @Test func takeBackUndoesAndForgets() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let q = try UploadQueue(directory: Self.dir(), client: c, transport: URLSessionTransport(identifier: nil), keep: 2)
        let fs = try Self.files(6, tag: "back")
        for (i, f) in fs.enumerated() {
            try await q.enqueue(file: f, filename: "b\(i).txt", mime: "text/plain", source: "asset-b\(i)")
        }
        await q.start()
        try await Self.until(q) { $0.waiting == 0 }
        #expect(await q.snapshot.entries.count < 6)
        let items = (0..<6).map { (source: "asset-b\($0)", filename: "b\($0).txt", remote: String?.none) }

        let dry = try await q.takeBack(items, dryRun: true)
        #expect(dry.matched == 6 && dry.forgotten == 6 && dry.busy == 0)
        for i in 0..<6 { #expect(await q.knows(source: "asset-b\(i)")) }

        let done = try await q.takeBack(items)
        #expect(done.matched == 6 && done.undone == dry.undone && done.failed == 0 && done.forgotten == 6)
        let rs = try await c.receipts().filter { $0.filename.hasPrefix("b") && $0.parent == nil }
        #expect(rs.count == 6 && rs.allSatisfy { $0.result == .undone })
        for i in 0..<6 { #expect(await !q.knows(source: "asset-b\(i)")) }
        #expect(try await q.enqueue(file: fs[0], filename: "b0.txt", mime: "text/plain", source: "asset-b0") != nil)
    }

    /// Sources adopted from HMC's index are known, survive a reopen, and Take back forgets them
    /// like any other; an old ledger without `remote` still decodes.
    @Test func adoptedSourcesAreKnown() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.client(m)
        let d = Self.dir()
        let q = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        await q.adopt(["photos:A", "photos:B"])
        let known = await q.known
        #expect(known.isSuperset(of: ["photos:A", "photos:B"]))
        #expect(try await q.enqueue(file: try Self.files(1, tag: "adopt")[0], filename: "a.txt", mime: "text/plain", source: "photos:A") == nil)
        let e = try #require(try await q.enqueue(file: try Self.files(1, tag: "adopt2")[0], filename: "c.txt", mime: "text/plain",
                                                  source: "photos:C", remote: "ios-cloud:C"))
        #expect(e.remote == "ios-cloud:C")
        await q.shutdown()
        let again = try UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil))
        #expect(await again.knows(source: "photos:B"))
        #expect(await again.snapshot.entries.first?.remote == "ios-cloud:C")
        _ = try await again.takeBack([(source: "photos:B", filename: "b.txt", remote: "ios-cloud:B")])
        #expect(await !again.knows(source: "photos:B"))

        var old = try JSONSerialization.jsonObject(with: Data(contentsOf: d.appendingPathComponent("ledger.json"))) as! [[String: Any]]
        old[0]["remote"] = nil
        try JSONSerialization.data(withJSONObject: old).write(to: d.appendingPathComponent("ledger.json"))
        #expect(try await UploadQueue(directory: d, client: c, transport: URLSessionTransport(identifier: nil)).snapshot.entries.first?.remote == nil)
    }
}
