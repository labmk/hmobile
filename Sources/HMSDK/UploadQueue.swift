import CryptoKit
import Foundation

// The upload engine (docs/architecture.md). The queue is the app's, not iOS's: a ledger file in
// the queue's directory is the truth after a relaunch, and upload tasks are only how entries get
// sent. HMC chooses destinations; a provenance hint uses its declared automatic routes.

/// What a transport reports about one upload, keyed by the key it was started with.
public enum UploadEvent: Sendable, Equatable {
    case progress(key: String, sent: Int64, total: Int64)
    /// `status` is nil when no answer came (offline, cancelled, the task was lost).
    /// `retryAfter`: the seconds the answer's `Retry-After` names, when it has one.
    case finished(key: String, status: Int?, body: Data, error: String?, retryAfter: TimeInterval? = nil)
}

/// Moves a body file to HMC. The app uses a background `URLSession`; tests a foreground one.
public protocol UploadTransport: Sendable {
    var events: AsyncStream<UploadEvent> { get }
    func start(_ request: URLRequest, body: URL, key: String)
    /// The same, not begun before `notBefore`: a retry iOS holds while the app is suspended.
    func start(_ request: URLRequest, body: URL, key: String, notBefore: Date?)
    /// Keys still in flight: after a relaunch, the tasks iOS kept running while the app was gone.
    func inFlight() async -> Set<String>
    /// Keys of tasks iOS holds that have not sent a byte yet.
    func unstarted() async -> Set<String>
    func cancel(_ keys: Set<String>)
}

extension UploadTransport {
    public func start(_ request: URLRequest, body: URL, key: String, notBefore: Date?) { start(request, body: body, key: key) }
    public func unstarted() async -> Set<String> { [] }
    public func cancel(_ keys: Set<String>) {}
}

public actor UploadQueue {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public enum State: String, Codable, Sendable {
            case queued, uploading, sent, duplicate, failed, undone
            /// Done with: nothing more will happen to it, so pruning may drop it from the ledger.
            public var settled: Bool { self == .sent || self == .duplicate || self == .undone }
        }
        public let id: String
        /// Where the file came from (a Photos asset id, a share): a source already held is not
        /// enqueued twice. HMC still answers `duplicate` for the same bytes from anywhere.
        public let source: String?
        public let filename: String
        public let mime: String
        public let sha256: String
        public let added: Date
        public internal(set) var state: State
        /// The key of the upload now running for it; an answer for an older key is a late one.
        public internal(set) var task: String?
        public internal(set) var attempts: Int
        public internal(set) var receipts: [Int]
        public internal(set) var app: String?
        public internal(set) var detail: String
        /// The `source` HMC records for it (1.10): the same photo's id on every device of the
        /// person where one exists, while `source` is this phone's own key. Absent in a ledger
        /// written before 0.18.
        public internal(set) var remote: String? = nil
        /// Import provenance, retained even on duplicate/no-upload paths.
        public internal(set) var ingestHint: String? = nil
        /// Persisted between the background staging and send tasks, including a process restart.
        public internal(set) var spool: Spooled? = nil
        /// Explicit share-sheet intent, retained through pause, retries and process recovery.
        /// Absent in older ledgers: automatic routing remains unchanged.
        public internal(set) var directedTargets: [IngestTarget]? = nil
        /// A transient outage waits durably instead of consuming the refusal budget.
        public internal(set) var retryAt: Date? = nil
        public internal(set) var transientFailures: Int? = nil
        /// When the file was made (1.55 `taken`), e.g. a Photos asset's creation date. Absent in
        /// older ledgers and for files whose date is unknown.
        public internal(set) var taken: String? = nil
        /// Where the file was made (1.56 `place`), e.g. a Photos asset's location.
        public internal(set) var place: String? = nil
        /// The upload in parts running for it (1.59), kept through a relaunch so a resume sends
        /// only what HMC lacks. Nil for a file that goes in one request.
        public internal(set) var parts: Parts? = nil
        /// True while HMC owns a pending delivery and the staged original is still needed.
        public internal(set) var awaitingDelivery: Bool? = nil
        public internal(set) var dismissed: Bool? = nil
        public internal(set) var photoReceiptsIndexed: Bool? = nil

        /// Format refusals have no useful same-byte retry. Older ledgers retain the HTTP
        /// status in the message, including the prefix from a destination receipt.
        public var unsupportedMIME: Bool {
            detail.range(of: #"\bHTTP 400: no app takes\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        }

        public var permanentFormatRefusal: Bool {
            unsupportedMIME || detail.range(of: #"\bHTTP 415\b"#, options: .regularExpression) != nil
        }

        /// A compatible copy is a separate delivery. It is never registered as an exact
        /// Photos original, so neither the upload index nor storage cleanup can claim it.
        public internal(set) var recoveryOf: String? = nil
        public internal(set) var recoveryState: RecoveryState? = nil
        var recoveryLinks: [RecoveryLink]? = nil

        public enum RecoveryState: String, Codable, Sendable {
            case linked, localOnly, lapsed, refused
        }

        struct RecoveryLink: Codable, Sendable, Equatable {
            let original: Int
            let copy: Int
        }
    }

    /// An entry's upload in parts: HMC's handle, the part size it answered, and the parts it is
    /// known to hold. `received` is rechecked with `GET` once per launch and after a 401 or a
    /// lost answer, since a part may have arrived without its answer reaching the app.
    public struct Parts: Codable, Sendable, Equatable {
        public let upload: String
        public let partBytes: Int
        public let bytes: Int
        public let expires: String
        public internal(set) var received: [Int]
        var plan: PartUpload { PartUpload(upload: upload, partBytes: partBytes, expires: expires) }
        public var count: Int { plan.count(bytes) }
        public var receivedBytes: Int { received.reduce(0) { $0 + plan.range($1, of: bytes).count } }
        var missing: Int? { (0..<count).first { !received.contains($0) } }
    }

    public struct Snapshot: Sendable, Equatable {
        public let entries: [Entry]
        /// Explicit user intent, separate from a sign-in failure's temporary pause.
        public let paused: Bool
        /// Bytes sent / total per uploading entry id, while it runs. Not persisted.
        public let progress: [String: Double]
        public var waiting: Int { entries.filter { $0.state == .queued || $0.state == .uploading }.count }
    }

    public nonisolated let directory: URL
    private let client: HMCClient
    private let transport: UploadTransport
    /// Files of `largeFrom` bytes or more go on their own session. iOS wakes a suspended app for a
    /// background session's answers only once every task in it has finished, so one long video kept
    /// the photos' answers from waking the app: in 45 minutes of the phone log (0.14.2, 2026-10-21)
    /// the app was never woken, every batch waited for the person to open it, and two large uploads
    /// sat in the session the whole time.
    private let large: UploadTransport?
    private let largeFrom: Int
    private var transports: [UploadTransport] { [transport] + (large.map { [$0] } ?? []) }
    /// Sessions this queue hears answers from without starting uploads on them: the share
    /// extension's, when iOS wakes the app for it.
    private var listened: [UploadTransport] = []
    private let parallel: Int
    private let maxAttempts: Int
    private let retryDelays: [TimeInterval]
    private var retryWake: Task<Void, Never>?
    private var retryGeneration = UUID()
    private let keep: Int
    /// One line per event, for the upload log the person can share (no filenames: the log leaves
    /// the phone).
    private let log: @Sendable (String) -> Void
    /// The detailed lines of the app's advanced mode (timings, tokens, file names): the app turns
    /// them on or off, the queue writes them regardless.
    private let trace: @Sendable (String) -> Void
    /// The largest file HMC takes on this connection (`Home.UploadLimit`), when known. A bigger
    /// file waits in the queue instead of being sent: the 161 MB video of the 0.14.4 phone log
    /// (2026-10-21) went through Cloudflare five times, each dying at the edge's 100 MB cap as
    /// "cannot parse response" or a 401 after the token ran out, and was given up.
    private var limit: Int?
    /// Over this a file goes in parts (`upload.parts_above`, or `max_bytes` from a 1.59 HMC); nil
    /// when HMC takes none. `hmcMax` is HMC's own limit, which parts do not lift.
    private var splitAbove: Int?
    private var hmcMax: Int?
    /// Uploads whose `received` was read from HMC in this launch.
    private var checked: Set<String> = []
    /// When each running upload started and what it had sent, for the trace.
    private var began: [String: Date] = [:]
    private var sentSoFar: [String: Int64] = [:]
    private var entries: [Entry] = []
    /// Sources of entries pruned from the ledger, and those HMC's upload index holds (`adopt`):
    /// still known, so never sent again.
    private var pruned: Set<String> = []
    private var sourceHints: [String: String] = [:]
    /// HMC keeps an upload index (1.10): uploads carry their `remote` source and Take back pages
    /// through every receipt. Off until the app has seen the index answer.
    private var indexed = false
    private var progress: [String: Double] = [:]
    /// Uploading keys that had sent nothing at the last `reclaim`.
    private var idleSeen: Set<String> = []
    /// The bearer token each running upload carried, for `renew(after:)` on a 401. Memory only:
    /// after a relaunch a 401 renews from scratch.
    private var tokens: [String: String] = [:]
    /// Set when HMC refused the refresh token: nothing is sent until the person signs in again.
    public private(set) var paused = false
    private var userPaused = false
    private var consuming = false
    private var stopped = false
    private var reconcilingRecovery = false
    private var nextRecoveryPoll = Date.distantPast
    private let continuation: AsyncStream<Snapshot>.Continuation
    public nonisolated let updates: AsyncStream<Snapshot>

    /// `directory` holds `ledger.json`, `sources.json` (pruned sources), `files/` (the staged
    /// copies) and `bodies/` (multipart). `keep` settled entries stay in the ledger for the screen.
    public init(directory: URL, client: HMCClient, transport: UploadTransport, large: UploadTransport? = nil,
                largeFrom: Int = 16 << 20, parallel: Int = 3, maxAttempts: Int = 5,
                keep: Int = 200, retryDelays: [TimeInterval] = [1, 2, 5, 10, 30], log: @escaping @Sendable (String) -> Void = { _ in },
                trace: @escaping @Sendable (String) -> Void = { _ in }) throws {
        self.directory = directory
        self.log = log
        self.trace = trace
        self.client = client
        self.transport = transport
        self.large = large
        self.largeFrom = largeFrom
        self.parallel = parallel
        self.maxAttempts = maxAttempts
        self.retryDelays = retryDelays.isEmpty ? [30] : retryDelays.map { $0.isFinite ? max(0.01, $0) : 30 }
        self.keep = keep
        if let d = try? Data(contentsOf: directory.appendingPathComponent("sources.json")) {
            pruned = try JSONDecoder().decode(Set<String>.self, from: d)
        }
        if let d = try? Data(contentsOf: directory.appendingPathComponent("provenance.json")) {
            sourceHints = try JSONDecoder().decode([String: String].self, from: d)
        }
        userPaused = Self.isUserPaused(in: directory)
        // Before the last stored property: a nonisolated init cannot touch state after that.
        if let d = try? Data(contentsOf: directory.appendingPathComponent("ledger.json")) {
            entries = try JSONDecoder().decode([Entry].self, from: d)
        }
        for i in entries.indices {
            if let source = entries[i].source, let hint = sourceHints[source] { entries[i].ingestHint = hint }
        }
        (updates, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        let fm = FileManager.default
        for d in ["files", "bodies", "inbox", "answers"] {
            try fm.createDirectory(at: directory.appendingPathComponent(d), withIntermediateDirectories: true)
        }
    }

    public var isRunning: Bool { !stopped }

    public var snapshot: Snapshot { Snapshot(entries: entries, paused: userPaused, progress: progress) }

    /// Copies `file` into the queue (the original may be a share's temporary file) and queues it.
    /// Returns nil when `source` is already known (`knows(source:)`).
    @discardableResult
    public func enqueue(file: URL, filename: String, mime: String, source: String? = nil,
                        remote: String? = nil, hint: String? = nil, taken: String? = nil, place: String? = nil) throws(HMError) -> Entry? {
        if let source, let hint { try remember(hint: hint, sources: [source]) }
        if let source, knows(source: source) { return nil }
        let id = UUID().uuidString
        let staged = fileURL(id)
        do { try FileManager.default.copyItem(at: file, to: staged) } catch {
            throw .transport("cannot stage \(filename): \(error.localizedDescription)")
        }
        var e = Entry(id: id, source: source, filename: filename, mime: mime, sha256: try Self.sha256(staged),
                      added: Date(), state: .queued, task: nil, attempts: 0, receipts: [], app: nil, detail: "",
                      remote: remote, ingestHint: source.flatMap { sourceHints[$0] } ?? hint)
        e.taken = taken
        e.place = place
        entries.append(e)
        changed()
        log("enqueue \(id.prefix(8)) \(mime) \(Self.size(staged)) bytes")
        trace("enqueue \(id) \(filename) source \(source ?? "-") sha256 \(e.sha256.prefix(16))")
        markOversize()
        return e
    }

    /// Merge album overlap before filtering the upload index or queue. An ordinary-album pass
    /// never erases Favorites provenance; remembering a source never forces a server mutation.
    public func remember(hint: String, sources: [String]) throws(HMError) {
        var next = sourceHints
        for source in sources { next[source] = hint }
        guard next != sourceHints else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: directory.appendingPathComponent("provenance.json"), options: .atomic)
        } catch { throw .transport("cannot persist import provenance") }
        sourceHints = next
        for i in entries.indices {
            if let source = entries[i].source, let hint = next[source] { entries[i].ingestHint = hint }
        }
        changed()
    }

    public func hint(for source: String) -> String? { sourceHints[source] }

    /// Whether `source` was ever enqueued. Photo sync asks before it exports an asset, which is the
    /// expensive part. A failed entry counts too: HMC refused it, and sending it again on every
    /// pass would loop (the simulator check, 2026-10-14, re-staged refused photos); `retry` is the
    /// person's to press.
    public func knows(source: String) -> Bool {
        pruned.contains(source) || entries.contains { $0.source == source }
    }

    /// All sources known, for a caller checking many at once (photo sync walks the whole library).
    public var known: Set<String> {
        pruned.union(entries.compactMap(\.source))
    }

    public func setIndexed(_ on: Bool) { indexed = on }

    /// Sources HMC already holds (its upload index, or a file found there by its hash): known from
    /// now on, as if this phone had sent them.
    public func adopt(_ sources: some Sequence<String>) {
        let next = pruned.union(sources)
        guard next != pruned, let d = try? JSONEncoder().encode(next),
              (try? d.write(to: directory.appendingPathComponent("sources.json"), options: .atomic)) != nil else { return }
        log("adopt: \(next.count - pruned.count) sources from HMC")
        pruned = next
    }

    /// Takes a sent entry back out of HMC: every receipt it carries (the app's copy and HMC's
    /// automatic ones) is undone. A 409 is a receipt with nothing left to undo. The source stays
    /// known, so a photo undone is not sent again by the next sync.
    public func undo(_ id: String) async throws(HMError) {
        guard let e = entries.first(where: { $0.id == id }), e.state == .sent else { return }
        for r in e.receipts.sorted(by: >) {
            do { try await client.undo(receipt: r) } catch .http(409, _) {}
        }
        reopenCompatibleOriginal(id)
        update(id) { $0.state = .undone; $0.detail = "" }
        if e.recoveryOf != nil { await client.activity.record(.receiptRecovery) }
    }

    /// What `takeBack` found or did.
    public struct TakeBack: Sendable, Equatable {
        /// Items with a delivery on HMC to undo.
        public var matched = 0
        /// Receipts undone (the app's copy and HMC's automatic ones).
        public var undone = 0
        /// Items left known because an undo was refused (403, 502): sending them again would only
        /// land as a duplicate.
        public var failed = 0
        /// Items forgotten, so the next sync sends them again.
        public var forgotten = 0
        /// Items still queued or uploading, left alone.
        public var busy = 0
    }

    /// Takes uploads back so they can be sent again (push an album again
    /// after background uploads went wrong). Each delivery is undone on HMC, then the source is
    /// forgotten. An entry still in the ledger uses its own receipts. One pruned from it kept only
    /// its source, so it is matched to the newest unclaimed delivery of the same file name among
    /// the person's receipts: camera names repeat only after 9999 shots, and the newest wins.
    /// A source with nothing on HMC is forgotten too, so it is sent. `dryRun` counts only.
    /// With HMC's index (1.10) every receipt is read, not the newest 200, and a receipt carrying
    /// the item's `remote` source is matched by it before any file name.
    public func takeBack(_ items: [(source: String, filename: String, remote: String?)], dryRun: Bool = false) async throws(HMError) -> TakeBack {
        var out = TakeBack()
        let all = indexed ? try await client.receipts(pages: 50) : try await client.receipts()
        let children = Dictionary(grouping: all.filter { $0.parent != nil }, by: { $0.parent! })
        var claimed = Set<Int>()
        var plan: [(source: String, receipts: [Int])] = []
        for item in items {
            let mine = entries.filter { $0.source == item.source }
            if mine.contains(where: { !$0.state.settled && $0.state != .failed }) { out.busy += 1; continue }
            var roots = mine.flatMap(\.receipts).filter { !claimed.contains($0) }
            let open = { (r: Receipt) in r.parent == nil && r.result == .delivered && !claimed.contains(r.id) }
            if mine.isEmpty, let r = all.first(where: { open($0) && item.remote != nil && $0.source == item.remote })
                ?? all.first(where: { open($0) && $0.filename == item.filename }) {
                roots = [r.id]
            }
            claimed.formUnion(roots)
            let ids = roots + roots.flatMap { children[$0]?.map(\.id) ?? [] }
            let live = all.filter { ids.contains($0.id) && $0.result == .delivered }.map(\.id)
            if !live.isEmpty { out.matched += 1 }
            plan.append((item.source, live))
        }
        if dryRun {
            out.undone = plan.reduce(0) { $0 + $1.receipts.count }
            out.forgotten = plan.count
            return out
        }
        var forget = Set<String>()
        for p in plan {
            var refused = false
            for r in p.receipts.sorted(by: >) {
                do { try await client.undo(receipt: r); out.undone += 1 } catch .http(409, _) {} catch { refused = true }
            }
            if refused { out.failed += 1 } else { forget.insert(p.source) }
        }
        forgetSources(forget)
        out.forgotten = forget.count
        log("takeBack: \(out.matched) matched, \(out.undone) undone, \(out.failed) refused, \(out.forgotten) forgotten, \(out.busy) busy")
        return out
    }

    /// Drops `sources` from the ledger and from `sources.json`, with their staged files.
    private func forgetSources(_ sources: Set<String>) {
        guard !sources.isEmpty else { return }
        let next = pruned.subtracting(sources)
        if next != pruned, let d = try? JSONEncoder().encode(next),
           (try? d.write(to: directory.appendingPathComponent("sources.json"), options: .atomic)) != nil {
            pruned = next
        }
        for e in entries where e.source.map(sources.contains) == true {
            try? FileManager.default.removeItem(at: fileURL(e.id))
        }
        entries.removeAll { $0.source.map(sources.contains) == true }
        changed()
    }

    /// On launch: what the share extension left is imported, then entries the ledger says are
    /// uploading but no transport task carries were lost (the app was killed before iOS took the
    /// task, or iOS dropped it) and go back to the queue. Then consume the transport's events and
    /// fill the free slots.
    public func start() async {
        // What is unfinished, one line each, so a stuck entry in a shared log has a size and a
        // history even when its enqueue line has rotated out (phone log, 2026-10-21).
        for e in entries where !e.state.settled {
            log("held \(e.id.prefix(8)) \(e.state.rawValue) \(e.mime) \(Self.size(fileURL(e.id))) bytes, \(e.attempts) attempts")
        }
        if !consuming {
            consuming = true
            for t in transports {
                let events = t.events
                Task { [weak self] in for await ev in events { await self?.handle(ev) } }
            }
        }
        await collect()
    }

    /// Hears another session's answers (the extension's, after iOS woke the app for it).
    public func listen(_ other: UploadTransport) {
        listened.append(other)
        let events = other.events
        Task { [weak self] in for await ev in events { await self?.handle(ev) } }
    }

    /// What the share extension left since: its entries, then the answers it received. Called
    /// when the app becomes active. A share entry no live task carries past the grace is lost.
    public func collect() async {
        importInbox()
        sweep(Date().addingTimeInterval(-ShareInbox.grace))
        await requeueLost(Date().addingTimeInterval(-ShareInbox.grace))
        await playAnswers()
        changed()
        await pump()
    }

    /// Entries the extension wrote, into the ledger; the inbox file goes once the ledger holds it.
    private func importInbox() {
        guard !stopped else { return }
        let inbox = ShareInbox(directory: directory)
        var got: [URL] = []
        for f in inbox.pending("inbox") {
            guard let d = try? Data(contentsOf: f), let e = try? JSONDecoder().decode(Entry.self, from: d) else { continue }
            if index(e.id) == nil { entries.append(e) }
            got.append(f)
        }
        guard !got.isEmpty else { return }
        changed()
        for f in got { try? FileManager.default.removeItem(at: f) }
    }

    private func playAnswers() async {
        guard !stopped else { return }
        let inbox = ShareInbox(directory: directory)
        for f in inbox.pending("answers") {
            if let d = try? Data(contentsOf: f), let a = try? JSONDecoder().decode(ShareInbox.Answer.self, from: d) {
                await finished(key: a.key, status: a.status, body: a.body, error: a.error)
            }
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Removes what a kill left behind: staged copies and bodies no entry names, and the temporary
    /// file of an interrupted atomic write. A kill between staging and the ledger write left the copy
    /// unnamed, and photo sync stages that photo again on its next pass, so each such kill kept a
    /// whole original (simulator check, 2026-10-21). Only what is older than `cutoff` goes: the
    /// extension stages its file before it writes the inbox entry that names it.
    private func sweep(_ cutoff: Date) {
        guard !stopped else { return }
        let fm = FileManager.default
        let named = Set(entries.map(\.id))
        let old = { (u: URL) in
            ((try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture) < cutoff
        }
        let list = { (d: URL) in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] }
        for sub in ["files", "bodies"] {
            for u in list(directory.appendingPathComponent(sub)) {
                let id = Self.owner(u.lastPathComponent)
                if !named.contains(id) && old(u) { try? fm.removeItem(at: u) }
            }
        }
        for u in list(directory) where u.lastPathComponent.contains(".sb-") && old(u) { try? fm.removeItem(at: u) }
    }

    /// Uploading entries no task carries go back to the queue. The app's own are lost at once; a
    /// share entry only when added before `shareCutoff`, since the extension's session may still
    /// carry it.
    private func requeueLost(_ shareCutoff: Date) async {
        let candidates = Set(entries.filter { $0.state == .uploading }.compactMap(\.task))
        var live = await inFlight()
        for t in listened { live.formUnion(await t.inFlight()) }
        for i in entries.indices where entries[i].state == .uploading {
            guard let key = entries[i].task, candidates.contains(key), !live.contains(key),
                  began[key].map({ $0 < shareCutoff }) ?? true else { continue }
            if Self.isShare(entries[i].task) && entries[i].added >= shareCutoff { continue }
            entries[i].state = .queued
            entries[i].task = nil
        }
    }

    /// The reason a failed entry shows, as the Uploads screen prints it: "HTTP 400: no app takes
    /// application/pdf", not the enum's debug form (simulator check, 2026-10-21).
    static func detail(_ e: HMError) -> String {
        switch e {
        case .http(let st, let m): m.isEmpty ? "HTTP \(st)" : "HTTP \(st): \(m)"
        case .unauthenticated(let m), .forbidden(let m), .decoding(let m), .transport(let m): m
        case .contract(let ms): ms.joined(separator: "; ")
        }
    }

    static func isShare(_ task: String?) -> Bool { task?.contains(ShareInbox.lane) ?? false }

    /// Stops reading events and writing the ledger, which stays as it is: the queue's side of the
    /// process ending. Tests use it to stand for a kill.
    public func shutdown() { stopped = true; paused = true; retryWake?.cancel(); retryWake = nil; retryGeneration = UUID() }

    /// A shared, account-scoped marker also gates the extension. Only an explicit
    /// Resume removes it; foregrounding, reauthentication and OS handoff cannot.
    public nonisolated static func isUserPaused(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("uploads-paused").path)
    }
    nonisolated static func controlLock(_ directory: URL) -> FileLock {
        FileLock(directory.appendingPathComponent("uploads-control.lock"))
    }
    public func setUserPaused(_ value: Bool) async throws(HMError) {
        let lock = Self.controlLock(directory), fd = await Self.controlLock(directory).acquire()
        guard fd >= 0 else { throw .transport(translated("Cannot save upload pause")) }
        do {
            let marker = directory.appendingPathComponent("uploads-paused")
            if value { try Data().write(to: marker, options: .atomic) }
            else if Self.isUserPaused(in: directory) { try FileManager.default.removeItem(at: marker) }
        } catch {
            lock.release(fd); throw .transport(translated("Cannot save upload pause"))
        }
        userPaused = value; lock.release(fd)
        continuation.yield(snapshot)
        if !value { await pump() }
    }

    /// After a new sign-in: send again. Explicit user pause is preserved.
    public func resume() async {
        paused = false
        await pump()
    }

    /// A failed entry back into the queue, attempts from zero.
    public func reviewFailures(dismiss: Set<String> = [], restore: Set<String> = [],
                               drop: Set<String> = []) throws {
        guard !stopped else { return }
        let next = entries.compactMap { entry -> Entry? in
            guard entry.state == .failed else { return entry }
            if drop.contains(entry.id) { return nil }
            var reviewed = entry
            if dismiss.contains(entry.id) { reviewed.dismissed = true }
            if restore.contains(entry.id) { reviewed.dismissed = nil }
            return reviewed
        }
        guard next != entries else { return }
        try JSONEncoder().encode(next).write(to: ledgerURL, options: .atomic)
        entries = next
        for id in drop where index(id) == nil { clean(id) }
        continuation.yield(snapshot)
    }

    public func retry(_ id: String) async {
        guard let i = index(id), entries[i].state == .failed, entries[i].dismissed != true, !entries[i].permanentFormatRefusal, FileManager.default.fileExists(atPath: fileURL(id).path) else { return }
        entries[i].state = .queued
        entries[i].attempts = 0
        entries[i].transientFailures = nil
        entries[i].parts = nil
        entries[i].retryAt = nil
        entries[i].detail = ""
        changed()
        markOversize()
        log("retry \(id.prefix(8))")
        await pump()
    }

    private var deviceDeleteJournalURL: URL { directory.appendingPathComponent("hmfoto-device-deletes.json") }
    private var freeingPhotos = false
    private var applyingHMFotoDeletion = false
    private var trackingArchiveDeletes = false

    /// Cleanup uses the same account-scoped ledger as the exact delivery mappings. A known
    /// refusal can undo its new marks; an uncertain result keeps them for reconciliation.
    public func freePhotos(_ assets: Set<String>, delete: @Sendable () async throws -> Void) async throws {
        guard !stopped, !freeingPhotos, !applyingHMFotoDeletion else { throw CancellationError() }
        try Task.checkCancellation()
        guard !assets.isEmpty else { return }
        freeingPhotos = true
        defer { freeingPhotos = false }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        let added = journal.markFreed(assets)
        try journal.save(to: deviceDeleteJournalURL)
        do {
            try await delete()
        } catch is CancellationError {
            if !stopped {
                // Receipt delivery and device-feed polling may have advanced while Photos
                // was presenting the system prompt. Mutate the current ledger.
                var latest = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
                latest.cancelFreeing(added)
                try latest.save(to: deviceDeleteJournalURL)
            }
            throw CancellationError()
        }
    }

    public func hasPhotoDeleteMappings() throws -> Bool {
        try !DeviceDeleteJournal(url: deviceDeleteJournalURL).sources.isEmpty
    }

    public func pendingPhotoDeletes() throws -> Set<String> {
        try DeviceDeleteJournal(url: deviceDeleteJournalURL).pending
    }

    /// The intersection of explicit server intents and this device's unambiguous receipts.
    public func pendingPhotoDeletes(for uris: Set<String>) throws -> Set<String> {
        let journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        let mapped = Set(uris.compactMap { uri in
            guard let assets = journal.sources[uri], assets.count == 1 else { return nil as String? }
            return assets.first
        })
        return journal.pending.intersection(mapped)
    }

    public func completePhotoDeletes(_ assets: Set<String>) throws {
        guard !stopped else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        journal.pending.subtract(assets)
        journal.boardDeletes?.pending.subtract(assets)
        try journal.save(to: deviceDeleteJournalURL)
    }

    public func cachedBoardPhotoDeletes() throws -> Set<String> {
        let journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        return (journal.boardDeletes?.pending ?? []).subtracting(journal.freed ?? [])
    }

    public func pendingBoardPhotoDeletes(activation: Date?) throws -> Set<String> {
        guard !stopped else { return [] }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        let previous = journal.boardDeletes
        journal.setBoardDeleteActivation(activation)
        if journal.boardDeletes != previous { try journal.save(to: deviceDeleteJournalURL) }
        return (journal.boardDeletes?.pending ?? []).subtracting(journal.freed ?? [])
    }

    public func pollBoardPhotoDeletes(_ app: AppClient, using declaration: PhotoSyncDeclaration,
                                      activation: Date?) async throws {
        _ = try pendingBoardPhotoDeletes(activation: activation)
        guard !stopped, let activation else { return }
        for _ in 0..<5 {
            let starting = try DeviceDeleteJournal(url: deviceDeleteJournalURL).boardDeletes
            guard let starting, starting.activation == activation else { return }
            let page = try await app.boardPhotoDeletes(after: starting.cursor, using: declaration)
            guard !stopped else { return }
            var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
            guard journal.boardDeletes?.activation == activation,
                  journal.boardDeletes?.cursor == starting.cursor else { return }
            try journal.consume(page)
            if journal.boardDeletes != starting { try journal.save(to: deviceDeleteJournalURL) }
            if page.next == nil { return }
        }
    }

    /// Keep a durable origin mark before the Photos prompt so an outbound
    /// history watcher cannot treat our own completed deletion as a local one.
    public func applyHMFotoDeletion(_ assets: Set<String>,
                                    delete: @Sendable () async throws -> Set<String>) async throws -> Set<String> {
        guard !stopped, !applyingHMFotoDeletion, !freeingPhotos else { throw CancellationError() }
        try Task.checkCancellation()
        applyingHMFotoDeletion = true
        defer { applyingHMFotoDeletion = false }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        let added = journal.markHMFotoRemoval(assets)
        try journal.save(to: deviceDeleteJournalURL)
        do {
            let deleted = try await delete()
            if !stopped, !deleted.isEmpty {
                var latest = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
                latest.pending.subtract(deleted)
                latest.boardDeletes?.pending.subtract(deleted)
                latest.countPhotoWork { $0.deleted += deleted.count }
                try latest.save(to: deviceDeleteJournalURL)
            }
            return deleted
        } catch is CancellationError {
            if !stopped {
                var latest = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
                latest.removedByHMFoto?.subtract(added)
                try latest.save(to: deviceDeleteJournalURL)
            }
            throw CancellationError()
        }
    }

    public func pollPhotoDeletes(_ app: AppClient) async throws {
        guard !stopped else { return }
        for _ in 0..<5 {
            let after = try DeviceDeleteJournal(url: deviceDeleteJournalURL).cursor
            let page = try await app.deviceDeleteRequests(after: after)
            guard !stopped else { return }
            // The ledger may record a delivery while a page is in flight.
            var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
            guard journal.cursor == after else { return }
            try journal.consume(page)
            if journal.cursor == after { return }
            try journal.save(to: deviceDeleteJournalURL)
            if page.requests.count < 100 { return }
        }
    }

    public func archiveDeleteReview() throws -> ArchiveDeleteReview? {
        try DeviceDeleteJournal(url: deviceDeleteJournalURL).archiveDeleteHistory?.review
    }

    public func resetArchiveDeleteHistory() throws {
        guard !stopped else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard journal.archiveDeleteHistory != nil else { return }
        journal.archiveDeleteHistory = nil
        try journal.save(to: deviceDeleteJournalURL)
    }

    /// The original digest for older device uploads comes from its exact
    /// already-established URI mapping and the receipt of the original part.
    private func restorePhotoDeliveryProof() async throws {
        let saved = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard saved.legacyCleanupProofRead != true else { return }
        var next: Int?
        repeat {
            try Task.checkCancellation()
            let page = try await client.receiptPage(app: "hmfoto", before: next, limit: 1_000, result: "delivered")
            guard !stopped else { throw CancellationError() }
            var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
            for receipt in page.receipts {
                guard let uri = receipt.uri, let source = receipt.source,
                      source.hasPrefix("ios-local:") || source.hasPrefix("ios-cloud:"),
                      let owners = journal.sources[uri], owners.count == 1, let asset = owners.first else { continue }
                let part = PhotoPart.split(source).part
                if part == .main { _ = journal.rememberOriginal(receipt, asset: asset) }
                _ = journal.rememberCleanupPart(receipt, asset: asset, part: part)
            }
            if let cursor = page.next, cursor <= 0 || next.map({ cursor >= $0 }) == true {
                throw CarriedError.protocolViolation("HMFoto receipts did not advance")
            }
            next = page.next
            journal.legacyProofRead = next == nil
            journal.legacyCleanupProofRead = next == nil
            try journal.save(to: deviceDeleteJournalURL)
        } while next != nil
    }

    public func syncArchiveDeletes(app: AppClient, using declaration: PhotoSyncDeclaration,
                                   policy: BoardPhotoDeletePolicy, device: String,
                                   confirmation: ArchiveDeleteReview? = nil,
                                   readHistory: @Sendable (Data?) async throws -> PhotoLibraryDeletionChanges,
                                   visibleAssets: @Sendable (Set<String>) async throws -> Set<String>) async throws {
        guard !stopped else { return }
        guard !trackingArchiveDeletes, !freeingPhotos, !applyingHMFotoDeletion else {
            if confirmation != nil { throw AlbumMutationError.refused(translated("Photos deletions are being checked. Try again shortly.")) }
            return
        }
        guard let activation = policy.toHMFotoSince else { try resetArchiveDeleteHistory(); return }
        trackingArchiveDeletes = true
        defer { trackingArchiveDeletes = false }
        try await restorePhotoDeliveryProof()

        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        if journal.archiveDeleteHistory?.activation != activation || journal.archiveDeleteHistory?.revision != policy.revision {
            journal.archiveDeleteHistory = .init(activation: activation, revision: policy.revision)
            try journal.save(to: deviceDeleteJournalURL)
        }
        guard var tracker = journal.archiveDeleteHistory else { return }
        if tracker.count == 0 {
            let history = try await readHistory(tracker.token)
            let candidates = history.deleted.union(journal.freed ?? []).union(journal.removedByHMFoto ?? [])
            let present = try await visibleAssets(candidates)
            try Task.checkCancellation()
            guard !stopped, !freeingPhotos, !applyingHMFotoDeletion else { return }
            journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
            guard journal.archiveDeleteHistory == tracker else { return }
            let clearedOrigin = !(present.intersection((journal.freed ?? []).union(journal.removedByHMFoto ?? [])).isEmpty)
            journal.observeArchiveDeletes(history, present: present, now: Date())
            if journal.archiveDeleteHistory != tracker || clearedOrigin {
                try journal.save(to: deviceDeleteJournalURL)
            }
            guard let updated = journal.archiveDeleteHistory else { return }
            tracker = updated
        }
        if let review = tracker.review {
            guard confirmation == review else { return }
            tracker.consent = true
        }
        guard let observedAt = tracker.observedAt, tracker.count > 0 else { return }
        let pendingIDs = Set((tracker.pending + (tracker.batch?.candidates ?? [])).map(\.local))
        let restored = try await visibleAssets(pendingIDs)
        journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard !stopped, !freeingPhotos, !applyingHMFotoDeletion,
              journal.archiveDeleteHistory?.revision == policy.revision else { return }
        let suppressed = restored.union(journal.freed ?? []).union(journal.removedByHMFoto ?? [])
        tracker.pending.removeAll { suppressed.contains($0.local) }
        if let batch = tracker.batch, batch.candidates.contains(where: { suppressed.contains($0.local) }) {
            tracker.pending.insert(contentsOf: batch.candidates.filter { !suppressed.contains($0.local) }, at: 0)
            tracker.batch = nil
        }
        if tracker.batch == nil, !tracker.pending.isEmpty {
            let count = min(tracker.pending.count, 500)
            tracker.batch = .init(key: UUID().uuidString, candidates: Array(tracker.pending.prefix(count)))
            tracker.pending.removeFirst(count)
        }
        journal.archiveDeleteHistory = tracker
        try journal.save(to: deviceDeleteJournalURL)
        guard let batch = tracker.batch else { return }
        let items: [JSONValue] = batch.candidates.map {
            .object(["uri": .string($0.original.uri), "sha256": .string($0.original.sha256), "deleted": .string(observedAt)])
        }
        try Task.checkCancellation()
        let response = try await app.binPhotos(items, device: device, revision: policy.revision,
                                               key: batch.key, confirmed: tracker.consent, using: declaration)
        journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard !stopped, journal.archiveDeleteHistory?.batch == batch else { return }
        switch response {
        case .boardChanged:
            _ = try? await client.readSyncBoard()
            throw AlbumMutationError.refused(translated("Photo sync settings changed. Sync again with the latest settings."))
        case .confirmationRequired:
            tracker.pending.insert(contentsOf: batch.candidates, at: 0)
            tracker.batch = nil
            tracker.consent = false
            tracker.requiresConfirmation = true
        case .applied(let reply):
            guard case .array(let results)? = reply["items"], results.count == batch.candidates.count,
                  zip(batch.candidates, results).allSatisfy({ candidate, result in
                      result["uri"]?.string == candidate.original.uri &&
                      ["binned", "already_binned", "refused"].contains(result["result"]?.string ?? "")
                  }) else { throw CarriedError.protocolViolation("Incomplete HMFoto bin results") }
            let newlyBinned = results.filter { $0["result"]?.string == "binned" }
            let confirmed = results.filter { ["binned", "already_binned"].contains($0["result"]?.string ?? "") }
            journal.binnedURIs = (journal.binnedURIs ?? []).union(confirmed.compactMap { $0["uri"]?.string })
            journal.countPhotoWork { $0.deleted += newlyBinned.count }
            let refused = results.count - confirmed.count
            log("photo bin: \(results.count - refused) confirmed, \(refused) refused")
            tracker.batch = nil
        }
        journal.archiveDeleteHistory = tracker
        try journal.save(to: deviceDeleteJournalURL)
    }

    public func lastAutomaticCleanup(policy: PhotoCleanupPolicy) throws -> PhotoCleanupRun? {
        let record = try DeviceDeleteJournal(url: deviceDeleteJournalURL).automaticCleanup
        return record?.policy == policy ? record?.run : nil
    }

    public func saveAutomaticCleanup(_ policy: PhotoCleanupPolicy, count: Int, bytes: Int) throws -> PhotoCleanupRun {
        guard !stopped else { throw CancellationError() }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        let run = PhotoCleanupRun(finished: Date(), freed: count, bytes: bytes)
        journal.automaticCleanup = .init(policy: policy, run: run)
        journal.countPhotoWork { $0.freed += count; $0.freedBytes += bytes }
        try journal.save(to: deviceDeleteJournalURL)
        return run
    }

    public func countManualPhotoCleanup(count: Int, bytes: Int) throws {
        guard !stopped else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        journal.countPhotoWork { $0.freed += count; $0.freedBytes += bytes }
        try journal.save(to: deviceDeleteJournalURL)
    }

    public func hasPhotoRunWork() throws -> Bool {
        let journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        return journal.pendingPhotoRun != nil || (journal.photoRunCounts ?? PhotoRunCounts()) != PhotoRunCounts()
    }

    public func preparePhotoRun(_ kind: PhotoRunKind, allowEmpty: Bool = false) throws -> PhotoDeviceRun? {
        guard !stopped else { return nil }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        if let pending = journal.pendingPhotoRun { return pending }
        let counts = journal.photoRunCounts ?? PhotoRunCounts()
        guard allowEmpty || counts != PhotoRunCounts() else { return nil }
        let run = PhotoDeviceRun(kind: kind, finished: Date(), counts: counts)
        journal.photoRunCounts = nil
        journal.pendingPhotoRun = run
        try journal.save(to: deviceDeleteJournalURL)
        return run
    }

    public func completePhotoRun(_ run: PhotoDeviceRun) throws {
        guard !stopped else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard journal.pendingPhotoRun == run else { return }
        journal.pendingPhotoRun = nil
        try journal.save(to: deviceDeleteJournalURL)
    }

    private func countFailedPhoto(_ entry: Entry) {
        guard !stopped, DeviceDeleteJournal.localAsset(entry.source) != nil else { return }
        do {
            var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
            var seen = (journal.reportedPhotoFailures ?? []).intersection(entries.map(\.id))
            guard seen.insert(entry.id).inserted else { return }
            journal.reportedPhotoFailures = seen
            journal.countPhotoWork { $0.failed += 1 }
            try journal.save(to: deviceDeleteJournalURL)
        } catch { log("photo sync: could not record failed delivery") }
    }

    public func freedPhotoAssetIDs() throws -> Set<String> {
        try DeviceDeleteJournal(url: deviceDeleteJournalURL).freed ?? []
    }

    public func photoReceiptStates() throws -> PhotoReceiptStates {
        let journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        let freed = journal.freed ?? []
        return .init(freed: Set(journal.sources.filter { owners in
            owners.value.count == 1 && !owners.value.isDisjoint(with: freed)
        }.keys), binned: journal.binnedURIs ?? [])
    }

    public func saveBinnedReceiptURIs(_ current: Set<String>) throws {
        guard !stopped else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard journal.binnedURIs != current else { return }
        journal.binnedURIs = current
        try journal.save(to: deviceDeleteJournalURL)
    }

    public func restoreBinnedReceipt(_ uri: String) throws {
        guard !stopped else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard journal.binnedURIs?.remove(uri) != nil else { return }
        try journal.save(to: deviceDeleteJournalURL)
    }

    public func cleanupReceipts() async throws -> [String: [PhotoPart: Set<PhotoCleanupReceipt>]] {
        try await restorePhotoDeliveryProof()
        guard !stopped else { throw CancellationError() }
        let journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        return (journal.cleanupDeliveries ?? [:]).compactMapValues { parts in
            parts[.main]?.isEmpty == false ? parts : nil
        }
    }

    public func reconcileRestoredCleanupIDs(_ present: Set<String>) throws {
        guard !stopped, !freeingPhotos, !applyingHMFotoDeletion else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        guard let old = journal.freed, !present.isDisjoint(with: old) else { return }
        journal.freed = old.subtracting(present)
        try journal.save(to: deviceDeleteJournalURL)
    }

    private func recordPhotoDelivery(_ receipts: [Receipt], source: String?) throws {
        guard DeviceDeleteJournal.localAsset(source) != nil else { return }
        var journal = try DeviceDeleteJournal(url: deviceDeleteJournalURL)
        if journal.record(receipts, source: source) { try journal.save(to: deviceDeleteJournalURL) }
    }

    /// Reconcile the exact receipts for current uploads, including ledger entries from earlier
    /// releases that treated every Pending response as Sent.
    public func refreshDeliveryFailures() async throws(HMError) {
        let candidates = entries.filter {
            $0.state == .sent && ($0.awaitingDelivery != false
                || ($0.photoReceiptsIndexed != true && DeviceDeleteJournal.localAsset($0.source) != nil))
        }
        let ids = Set(candidates.flatMap(\.receipts))
        let candidateIDs = Set(candidates.map(\.id))
        let receipts = try await readReceipts(ids)
        guard !stopped else { return }
        var changedEntries = false
        for i in entries.indices where entries[i].state == .sent && candidateIDs.contains(entries[i].id) {
            let ids = entries[i].receipts
            let current = ids.compactMap { receipts[$0] }
            guard !ids.isEmpty && current.count == ids.count else { continue }
            let own = current.filter { $0.parent == nil }
            guard !own.isEmpty && own.allSatisfy({ $0.result.isFinal }) else { continue }
            do {
                try recordPhotoDelivery(current, source: entries[i].source)
                entries[i].photoReceiptsIndexed = true
            } catch {
                // Leave this row eligible to retry the mapping before pruning or consuming intents.
                continue
            }
            if entries[i].awaitingDelivery == false {
                changedEntries = true
                continue
            }
            entries[i].awaitingDelivery = false
            if own.contains(where: { $0.result == .failed || $0.result == .refused }) {
                Self.markDeliveryFailure(&entries[i], receipts: own)
            } else {
                if own.allSatisfy({ $0.result == .undone }) {
                    entries[i].state = .undone
                } else if own.contains(where: { $0.result == .delivered || $0.result == .duplicate }) {
                    settleLocalRecovery(entries[i].id)
                }
                clean(entries[i].id)
            }
            changedEntries = true
        }
        if changedEntries { changed() }
        await refreshCompatibleRecoveries()
    }

    private func readReceipts(_ ids: Set<Int>) async throws(HMError) -> [Int: Receipt] {
        guard let oldest = ids.min() else { return [:] }
        var receipts: [Int: Receipt] = [:]
        var cursor: Int?
        repeat {
            let page = try await client.receiptPage(before: cursor, limit: 500)
            for receipt in page.receipts where ids.contains(receipt.id) { receipts[receipt.id] = receipt }
            guard !stopped, let next = page.next, next > oldest,
                  cursor.map({ next < $0 }) ?? true else { break }
            cursor = next
        } while receipts.count < ids.count
        return receipts
    }

    /// Upload completion and foreground reconciliation can run concurrently. One pass owns
    /// each pair until HMC answers; the ledger retains unresolved copies across pruning and restart.
    private func refreshCompatibleRecoveries() async {
        guard !stopped, !reconcilingRecovery else { return }
        let poll = Date() >= nextRecoveryPoll
        let copies = entries.filter {
            $0.recoveryOf != nil && ($0.state == .sent || $0.state == .duplicate)
                && $0.awaitingDelivery != true && ($0.recoveryState == nil || (poll && $0.recoveryState == .linked))
        }
        guard !copies.isEmpty else { return }
        reconcilingRecovery = true
        defer { reconcilingRecovery = false }
        if poll { nextRecoveryPoll = Date().addingTimeInterval(60) }
        do {
            let supported: Bool
            if copies.contains(where: { $0.recoveryState == nil }) {
                let home = try await client.home()
                let version = home.contract.flatMap(ContractVersion.init)
                supported = version?.major == 2 || (version?.major == 1 && (version?.minor ?? 0) >= 68)
            } else {
                supported = true // An existing link already negotiated the recovery route.
            }
            for copy in copies {
                guard !stopped else { return }
                if !supported {
                    if copy.recoveryState == nil { await setRecovery(copy, state: .localOnly) }
                    continue
                }
                try await reconcileCompatibleCopy(copy)
            }
        } catch {
            // A lost response leaves the same receipt identities eligible for idempotent replay.
            log("compatible-copy reconciliation deferred")
        }
    }

    private func reconcileCompatibleCopy(_ copy: Entry) async throws(HMError) {
        guard let original = entries.first(where: { $0.id == copy.recoveryOf }) else {
            await setRecovery(copy, state: .refused)
            return
        }
        if original.receipts.isEmpty {
            await setRecovery(copy, state: .localOnly)
            return
        }
        var links = copy.recoveryLinks ?? []
        if links.isEmpty {
            let receipts = try await readReceipts(Set(original.receipts + copy.receipts))
            let failed = original.receipts.compactMap { receipts[$0] }.filter {
                $0.parent == nil && ($0.result == .failed || $0.result == .refused)
            }
            let live = copy.receipts.compactMap { receipts[$0] }.filter {
                $0.parent == nil && ($0.result == .delivered || $0.result == .duplicate)
            }
            if copy.receipts.compactMap({ receipts[$0] }).contains(where: { $0.parent == nil && $0.result == .undone }) {
                await setRecovery(copy, state: .lapsed)
                return
            }
            links = live.compactMap { replacement in
                failed.filter { $0.app == replacement.app && $0.hint == replacement.hint }
                    .max(by: { $0.id < $1.id }).map { Entry.RecoveryLink(original: $0.id, copy: replacement.id) }
            }
            guard !links.isEmpty, Set(links.map(\.original)) == Set(failed.map(\.id)) else {
                await setRecovery(copy, state: .refused)
                return
            }
            guard let i = index(copy.id), !stopped, entries[i] == copy else { return }
            entries[i].recoveryLinks = links
            changed()
        }
        var state = Entry.RecoveryState.linked
        for pair in links {
            guard !stopped, let i = index(copy.id), entries[i].state != .undone else { return }
            switch try await client.recoverReceipt(pair.original, by: pair.copy) {
            case .linked(let original, let replacement, "resolved") where original == pair.original && replacement == pair.copy:
                continue
            case .linked(_, _, "lapsed"), .refused("not_live"):
                state = .lapsed
            case .refused:
                if state != .lapsed { state = .refused }
            default:
                return
            }
        }
        await setRecovery(copy, state: state)
    }

    private func setRecovery(_ copy: Entry, state: Entry.RecoveryState) async {
        guard !stopped, let i = index(copy.id), entries[i].state != .undone,
              entries[i].receipts == copy.receipts, entries[i].recoveryState != state else { return }
        entries[i].recoveryState = state
        switch state {
        case .linked, .localOnly: settleCompatibleCopy(copy.id)
        case .lapsed, .refused: reopenCompatibleOriginal(copy.id)
        }
        changed()
        if state == .linked || state == .lapsed { await client.activity.record(.receiptRecovery) }
    }

    /// Use the exact receipt when Undo was performed from Receipts instead of Uploads.
    public func compatibleReceiptUndone(_ receipt: Int) async {
        guard !stopped, let i = entries.firstIndex(where: {
            $0.recoveryOf != nil && ($0.recoveryLinks?.contains { $0.copy == receipt }
                ?? ($0.receipts == [receipt]))
        }) else { return }
        let copy = entries[i]
        await setRecovery(copy, state: .lapsed)
        if copy.receipts.count == 1 {
            update(copy.id) { $0.state = .undone }
        }
    }

    public func failedBytes(_ id: String) -> URL? {
        guard let i = index(id), entries[i].state == .failed, entries[i].dismissed != true else { return nil }
        let url = fileURL(id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func sendCompatibleCopy(of id: String, file: URL, filename: String, mime: String) async throws(HMError) {
        guard !stopped, let i = index(id), entries[i].state == .failed, entries[i].dismissed != true else {
            throw .transport(translated("This upload no longer needs a compatible copy"))
        }
        let original = entries[i]
        let root = original.recoveryOf ?? id
        guard !entries.contains(where: {
            $0.recoveryOf == root && $0.state != .failed && $0.state != .undone && $0.recoveryState != .lapsed
        }) else {
            throw .transport(translated("This upload already has a compatible copy"))
        }
        let copy = UUID().uuidString
        let sha = try Self.sha256(file)
        guard sha != original.sha256 else { throw .transport("The export contains the same bytes") }
        var entry = Entry(id: copy, source: nil, filename: filename, mime: mime, sha256: sha,
                          added: Date(), state: .queued, task: nil, attempts: 0,
                          receipts: [], app: nil, detail: "", ingestHint: original.ingestHint)
        entry.taken = original.taken
        entry.place = original.place
        entry.directedTargets = original.directedTargets
        entry.recoveryOf = root
        do {
            try FileManager.default.copyItem(at: file, to: fileURL(copy))
            let next = entries + [entry]
            try JSONEncoder().encode(next).write(to: ledgerURL, options: .atomic)
            entries = next
        } catch {
            try? FileManager.default.removeItem(at: fileURL(copy))
            throw .transport(translated("Could not stage the compatible copy"))
        }
        changed()
        markOversize()
        await pump()
    }

    private func settleCompatibleCopy(_ id: String) {
        guard let row = index(id), let original = entries[row].recoveryOf else { return }
        for i in entries.indices where entries[i].state == .failed &&
            (entries[i].id == original || entries[i].recoveryOf == original) {
            entries[i].dismissed = true
        }
    }

    private func settleLocalRecovery(_ id: String) {
        guard let i = index(id), let original = entries[i].recoveryOf,
              entries.first(where: { $0.id == original })?.receipts.isEmpty == true else { return }
        entries[i].recoveryState = .localOnly
        settleCompatibleCopy(id)
    }

    private func reopenCompatibleOriginal(_ id: String) {
        guard let i = index(id), let original = entries[i].recoveryOf,
              let root = index(original), entries[root].state == .failed else { return }
        entries[root].dismissed = nil
    }

    /// Bulk resend creates a fresh queue item and preserves the old failure if the original
    /// cannot be recovered. The replacement and its source become visible in one ledger write.
    public func resendFailed(_ failed: [Entry], nowAccepted: Set<String> = [], restore: @Sendable (Entry) async -> URL?) async -> [String] {
        var missing: [String] = []
        for entry in failed {
            guard !stopped, index(entry.id).map({ entries[$0].state == .failed && entries[$0].dismissed != true && (!entries[$0].permanentFormatRefusal || (entries[$0].unsupportedMIME && nowAccepted.contains(entries[$0].mime))) }) == true else { continue }
            let oldFile = fileURL(entry.id)
            let restored = FileManager.default.fileExists(atPath: oldFile.path) ? nil : await restore(entry)
            defer { if let restored { try? FileManager.default.removeItem(at: restored) } }
            guard !stopped, let index = index(entry.id), entries[index].state == .failed, entries[index].dismissed != true, (!entries[index].permanentFormatRefusal || (entries[index].unsupportedMIME && nowAccepted.contains(entries[index].mime))) else { continue }
            let original = restored ?? oldFile
            let replacementID = UUID().uuidString
            let replacementFile = fileURL(replacementID)
            do {
                if let restored, try Self.sha256(restored) != entry.sha256 {
                    missing.append(entry.filename)
                    continue
                }
                // A hard link keeps the original durable until the new ledger is committed.
                do { try FileManager.default.linkItem(at: original, to: replacementFile) }
                catch { try FileManager.default.copyItem(at: original, to: replacementFile) }
                var replacement = Entry(id: replacementID, source: entry.source, filename: entry.filename,
                    mime: entry.mime, sha256: entry.sha256, added: Date(), state: .queued, task: nil,
                    attempts: 0, receipts: [], app: nil, detail: "", remote: entry.remote,
                    ingestHint: entry.ingestHint)
                replacement.directedTargets = entries[index].directedTargets
                replacement.taken = entry.taken
                replacement.place = entry.place
                replacement.recoveryOf = entry.recoveryOf
                var next = entries
                next.remove(at: index)
                next.append(replacement)
                try JSONEncoder().encode(next).write(to: ledgerURL, options: .atomic)
                entries = next
                clean(entry.id)
            } catch {
                try? FileManager.default.removeItem(at: replacementFile)
                missing.append(entry.filename)
            }
        }
        continuation.yield(snapshot)
        markOversize()
        await pump()
        return missing
    }

    private static func markDeliveryFailure(_ entry: inout Entry, receipts: [Receipt]) {
        let failed = receipts.filter { $0.result == .failed || $0.result == .refused }
        entry.state = .failed
        entry.detail = failed.map { translated("Not delivered to \($0.app): \($0.detail)") }.joined(separator: "; ")
        entry.directedTargets = failed.map { receipt in
            entry.directedTargets?.first(where: { $0.app == receipt.app })
                ?? IngestTarget(app: receipt.app, hint: receipt.hint)
        }
    }

    /// The connection's limit changed (the app read it from HMC's home answer). Entries over it
    /// wait and say why; under a larger one they go again.
    public func setLimit(_ bytes: Int?) async {
        guard bytes != limit else { return }
        log("limit: \(bytes.map { "\($0) bytes" } ?? "none")")
        limit = bytes
        markOversize()
        await pump()
    }

    public var uploadLimit: Int? { limit }

    /// From `GET apps` `upload` (1.60): `above` its `splitAbove`, `hmcMax` its `hmc_max_bytes`. The
    /// same on every path, so a network change leaves it.
    public func setParts(above: Int?, hmcMax: Int?) async {
        guard above != splitAbove || hmcMax != self.hmcMax else { return }
        log("parts above: \(above.map { "\($0) bytes" } ?? "none")")
        splitAbove = above
        self.hmcMax = hmcMax
        markOversize()
        await pump()
    }

    /// A file over `parts_above` and within HMC's own limit goes in parts, at home and away.
    private func goesInParts(_ size: Int) -> Bool {
        guard let splitAbove, size > splitAbove else { return false }
        return hmcMax.map { size <= $0 } ?? true
    }

    private func fits(_ id: String) -> Bool {
        guard let e = entries.first(where: { $0.id == id }) else { return false }
        if e.spool != nil || e.parts != nil { return true }
        let size = Self.size(fileURL(id))
        if goesInParts(size) { return true }
        guard let limit else { return true }
        return size <= limit
    }

    /// The words are kept in the queue, so a line written before the language changed still counts.
    static func saysWaiting(_ detail: String) -> Bool {
        ["Waits for", "Wartet auf eine Verbindung", "Ждёт соединения"].contains { detail.hasPrefix($0) }
    }

    /// The reason a waiting entry shows, kept in step with the limit.
    private func markOversize() {
        var touched = false
        for i in entries.indices where entries[i].state == .queued {
            let size = Self.size(fileURL(entries[i].id))
            let over = !fits(entries[i].id)
            let now = limit ?? hmcMax ?? size
            let why = over ? translated("Waits for a connection that takes \(Self.mb(size)) (\(Self.mb(now)) now)") : ""
            if over || Self.saysWaiting(entries[i].detail) {
                if entries[i].detail != why { entries[i].detail = why; touched = true }
            }
        }
        if touched { changed() }
    }

    /// The send order: the newest item first, then back through history, so
    /// a photo just taken or a file just shared goes before a backlog. An item is as new as when it
    /// was made (`taken`, a Photos asset's creation date) or, without one, when it was queued (a
    /// shared file). Ties keep queue order.
    static func newestFirst(_ entries: [Entry]) -> [Entry] {
        let parse = ISO8601DateFormatter()
        parse.formatOptions = [.withInternetDateTime]
        let when = entries.map { e in e.taken.flatMap { parse.date(from: $0) } ?? e.added }
        return entries.indices.sorted { a, b in
            when[a] != when[b] ? when[a] > when[b] : entries[a].added < entries[b].added
        }.map { entries[$0] }
    }

    public static func mb(_ n: Int) -> String { "\(n / 1_000_000) MB" }

    /// Fills free slots, newest first (`newestFirst`). Marked `uploading` before any await, so a second pump
    /// running meanwhile cannot pick the same entry.
    public func pump() async {
        await fill(parallel, busy: entries.filter { $0.state == .uploading && !Self.isShare($0.task) }.count)
        scheduleRetry()
    }

    private func scheduleRetry() {
        retryWake?.cancel(); retryWake = nil
        let generation = UUID(); retryGeneration = generation
        guard !stopped, !paused, !userPaused else { return }
        let now = Date()
        guard let deadline = entries.filter({ $0.state == .queued && fits($0.id) }).compactMap(\.retryAt).filter({ $0 > now }).min() else { return }
        retryWake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.01, deadline.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.retryDue(generation)
        }
    }
    private func retryDue(_ generation: UUID) async {
        guard generation == retryGeneration, !stopped else { return }
        retryWake = nil
        await pump()
    }
    /// An outage on the way to HMC, not a refusal of the file: the gateway's own answers and
    /// Cloudflare's 520 to 530 (524: HMC took over two minutes, 530: its tunnel is down). They wait
    /// and never use up the attempts; seven photos were given up on in seconds during a tunnel
    /// restart, and an immediate retry after 524 competed with the delivery still running.
    static func isOutage(_ status: Int) -> Bool { (502...504).contains(status) || (520...530).contains(status) }

    /// The longest wait a `Retry-After` can ask for.
    public static let longestRetryAfter: TimeInterval = 300

    private func reconnect(_ id: String, detail: String, retryAfter: TimeInterval? = nil) {
        guard let i = index(id) else { return }
        let attempt = entries[i].transientFailures ?? 0
        let asked = min(retryAfter ?? 0, Self.longestRetryAfter)
        let deadline = Date().addingTimeInterval(max(asked, retryDelays[min(attempt, retryDelays.count - 1)]))
        update(id) { $0.state = .queued; $0.task = nil; $0.attempts += 1; $0.transientFailures = attempt + 1; $0.detail = detail; $0.retryAt = deadline }
        log("reconnecting \(id.prefix(8)): retry after backoff")
    }

    /// Called on screen every few seconds: an upload iOS holds but has not begun at two calls in a
    /// row is cancelled and queued again. The phone log (2026-10-21) showed tasks iOS never began,
    /// handed over from the background (iOS starts those at its own discretion, whatever
    /// `isDiscretionary` says) and some from the foreground too; each held a slot, so with 20
    /// such tasks nothing at all was sent after the app came back.
    public func reclaim() async {
        let mine = Set(entries.filter { $0.state == .uploading && !Self.isShare($0.task) }.compactMap(\.task))
        var held: Set<String> = []
        for t in transports { held.formUnion(await t.unstarted()) }
        let idle = mine.intersection(held)
        let stale = idle.intersection(idleSeen)
        idleSeen = idle.subtracting(stale)
        guard !stale.isEmpty else { return }
        // Requeued before the cancel: the cancelled task's answer is then a late one and ignored.
        for i in entries.indices where stale.contains(entries[i].task ?? "") {
            entries[i].state = .queued
            entries[i].task = nil
        }
        changed()
        for t in transports { t.cancel(stale) }
        log("reclaim: \(stale.count) not begun by iOS, sent again")
        await pump()
    }

    /// Before the app is suspended, and on each background wake: gives iOS up to `slots` uploads
    /// at once, so they keep running while the app does not. `pump`'s three slots stopped the
    /// queue as soon as the app left the screen: iOS wakes a suspended app to start the next ones
    /// rarely, and later each time (operator, phone, 2026-10-21). Bounded, because each task
    /// carries a 15-minute token from now; one iOS starts later answers 401 and is queued again.
    /// Counts only what iOS still carries: on a wake, answers not yet handled hold no slot.
    ///
    /// Eight, not more: HMC answers only once the app has the file, so each upload in flight waits
    /// for the ones before it, and with ten or more the wait passed Cloudflare's 125 s and came
    /// back as 524 (phone log, 2026-12-24).
    ///
    /// `ahead`: a retry due within this many seconds is handed over too, for iOS to begin when it
    /// is due. A suspended app runs no timer, so it would otherwise wait for the app to be opened.
    public func handOff(_ slots: Int = 8, ahead: TimeInterval = 0) async {
        let live = await inFlight()
        let busy = entries.filter { $0.state == .uploading && !Self.isShare($0.task) && live.contains($0.task ?? "") }.count
        let queued = entries.filter { $0.state == .queued }.count
        let over = entries.filter { $0.state == .queued && !fits($0.id) }.count
        log("hand off: \(busy) running, \(queued) queued\(over > 0 ? " (\(over) over the limit)" : ""), paused \(paused)")
        await fill(slots, busy: busy, ahead: ahead)
        scheduleRetry()
    }

    private func fill(_ slots: Int, busy: Int, ahead: TimeInterval = 0) async {
        guard !stopped, !paused, !userPaused else { return }
        // The extension's uploads run on its own session, not in these slots.
        let free = slots - busy
        guard free > 0 else { return }
        let now = Date()
        let ready = Self.newestFirst(entries.filter { $0.state == .queued && fits($0.id) && ($0.retryAt ?? .distantPast) <= now.addingTimeInterval(ahead) })
        // What can go now comes before a retry that iOS would hold.
        let picked = (ready.filter { ($0.retryAt ?? .distantPast) <= now } + ready.filter { ($0.retryAt ?? .distantPast) > now }).prefix(free).map(\.id)
        // Checked again for each: another fill (a hand-off while pump runs) may have taken the
        // entry during this one's awaits, and taking it again replaced the running task's key, so
        // the same file went up twice and one answer counted as late ("start … dropped", phone
        // log, 2026-10-21).
        for id in picked {
            guard !paused, !userPaused else { break }
            guard let i = index(id), entries[i].state == .queued else { continue }
            let inParts = entries[i].spool == nil && (entries[i].parts != nil || goesInParts(Self.size(fileURL(id))))
            let stagesForHint = entries[i].ingestHint != nil && entries[i].directedTargets == nil
            let phase = entries[i].spool != nil ? ".send-" : inParts ? ".parts-" : stagesForHint ? ".spool-" : "."
            let key = id + phase + UUID().uuidString.prefix(8)
            entries[i].state = .uploading
            entries[i].task = key
            began[key] = Date()
            changed()
            await launch(id, key: key)
            if !isCurrent(id, key) { began.removeValue(forKey: key) }
        }
    }

    /// One body file per attempt (`bodies/<key>.multipart`), and the entry checked again after the
    /// body is written. The phone crashed four times (2026-10-21) in `uploadTask(fromFile:)`, each
    /// right after a late answer or a hand-off: the body was one file per entry, so a late answer
    /// settling the entry (`clean`) or a new attempt deleted it under a task being created, and a
    /// background session throws an Objective-C exception, not an error, on a body it cannot read.
    private func launch(_ id: String, key: String) async {
        if key.contains(".parts-") { await launchParts(id, key: key); return }
        guard let e = entries.first(where: { $0.id == id }) else { return }
        let body = bodyURL(key)
        do throws(HMError) {
            let req: URLRequest, url: URL
            if let spool = e.spool, let hint = e.ingestHint {
                (req, url) = try await client.backgroundSend(spool: spool.spool, targets: spool.automaticTargets(adding: hint), bodyFile: body)
                log("route \(id.prefix(8)): \(spool.automatic == nil ? "legacy auto, hint unavailable" : "declared automatic, hint " + hint)")
            } else {
                (req, url) = try await client.backgroundIngest(file: fileURL(id), filename: e.filename, mime: e.mime,
                    targets: e.directedTargets.map(IngestTargets.apps) ?? (key.contains(".spool-") ? nil : .auto), source: indexed ? e.remote : nil, taken: e.taken, place: e.place, bodyFile: body)
            }
            let control = Self.controlLock(directory), fd = await Self.controlLock(directory).acquire()
            guard fd >= 0 else { throw HMError.transport("Cannot check upload pause") }
            defer { control.release(fd) }
            guard isCurrent(id, key) else {
                try? FileManager.default.removeItem(at: url)
                log("start \(id.prefix(8)) dropped: settled meanwhile")
                return
            }
            if paused || Self.isUserPaused(in: directory) {
                try? FileManager.default.removeItem(at: url)
                update(id) { $0.state = .queued; $0.task = nil }
                return
            }
            tokens[key] = req.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) }
            let size = Self.size(fileURL(id))
            let big = e.spool == nil && large != nil && size >= largeFrom
            (big ? large! : transport).start(req, body: url, key: key, notBefore: e.retryAt)
            log("start \(id.prefix(8)) \(size) bytes\(big ? " large" : "")")
            began[key] = Date()
            let left = tokens[key].flatMap(Self.secondsLeft).map { "\($0)s" } ?? "?"
            trace("start \(key) \(e.filename) \(e.mime) attempt \(e.attempts + 1) token left \(left) body \(Self.size(url)) bytes")
        } catch .unauthenticated {
            try? FileManager.default.removeItem(at: body)
            guard isCurrent(id, key) else { return }
            log("start \(id.prefix(8)): signed out, paused")
            paused = true
            update(id) { $0.state = .queued; $0.task = nil }
        } catch .transport(let reason) {
            try? FileManager.default.removeItem(at: body)
            guard isCurrent(id, key) else { return }
            if FileManager.default.fileExists(atPath: fileURL(id).path) {
                reconnect(id, detail: reason)
            } else {
                update(id) { $0.state = .failed; $0.task = nil; $0.detail = translated("Staged upload file is missing") }
            }
        } catch {
            try? FileManager.default.removeItem(at: body)
            guard isCurrent(id, key) else { return }
            update(id) { $0.state = .failed; $0.task = nil; $0.detail = Self.detail(error) }
            log("start \(id.prefix(8)) failed: \(Self.detail(error))")
        }
    }

    private func handle(_ ev: UploadEvent) async {
        guard !stopped else { return }
        switch ev {
        case let .progress(key, sent, total):
            guard total > 0, let i = entries.firstIndex(where: { $0.task == key }) else { return }
            if progress[entries[i].id] == nil { log("sending \(entries[i].id.prefix(8))") }
            sentSoFar[key] = sent
            if let p = entries[i].parts, p.bytes > 0, key.contains(".part-") {
                // The whole file's share: the parts HMC holds, and this one so far.
                progress[entries[i].id] = min(1, Double(p.receivedBytes + Int(sent)) / Double(p.bytes))
            } else {
                progress[entries[i].id] = Double(sent) / Double(total)
            }
            continuation.yield(snapshot)
        case let .finished(key, status, body, error, retryAfter):
            await finished(key: key, status: status, body: body, error: error, retryAfter: retryAfter)
            await pump()
        }
    }

    private func finished(key: String, status: Int?, body: Data, error: String?, retryAfter: TimeInterval? = nil) async {
        let id = String(key.prefix { $0 != "." })
        let staging = key.contains(".spool-")
        let token = tokens.removeValue(forKey: key)
        // The attempt is over, whatever came back: its body is not needed again.
        try? FileManager.default.removeItem(at: bodyURL(key))
        // An answer for an entry the extension wrote after the last import.
        if index(id) == nil { importInbox() }
        guard let i = index(id) else { return }
        let current = entries[i].task == key
        log("answer \(id.prefix(8)): \(status.map(String.init) ?? "none")\(error.map { " \($0)" } ?? "")\(current ? "" : " (late)")")
        let took = began.removeValue(forKey: key).map { String(format: "%.1fs", Date().timeIntervalSince($0)) } ?? "? (started before this launch)"
        let sent = sentSoFar.removeValue(forKey: key).map(String.init) ?? "?"
        let left = token.flatMap(Self.secondsLeft).map { "\($0)s" } ?? "?"
        trace("answer \(key) after \(took), body bytes sent \(sent), file \(Self.size(fileURL(id))) bytes, token left \(left), "
              + "attempts \(entries[i].attempts), body \(staging ? "staging metadata" : String(decoding: body.prefix(300), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))")
        progress[id] = nil
        // A late answer (an upload from before a relaunch) counts only if it delivered; a
        // finished entry ignores everything after.
        if entries[i].state.settled { return }
        if key.contains(".part-") {
            // A late part changes nothing: the next launch reads `received` from HMC.
            if current { await partAnswered(id, key: key, status: status, body: body, error: error, token: token, retryAfter: retryAfter) }
            return
        }
        if !current && !(200..<300).contains(status ?? 0) { return }
        if key.contains("done-"), let upload = entries[i].parts?.upload {
            switch status {
            case .some(409):
                // HMC names what it lacks; only those go again.
                let missing = Set((try? JSONDecoder().decode(PartsMissing.self, from: body))?.missing ?? [])
                checked.insert(upload)
                update(id) { e in e.parts?.received.removeAll { missing.contains($0) }; e.state = .queued; e.task = nil }
                log("complete \(id.prefix(8)): \(missing.count) parts missing")
                return
            case .some(404), .some(410):
                // Expired, or a complete whose answer was lost: start the upload again. HMC answers
                // `duplicate` for bytes it already took.
                update(id) { $0.parts = nil; $0.state = .queued; $0.task = nil; $0.attempts += 1 }
                giveUpIfSpent(id)
                return
            case .some(400):
                // The sha256 differs (the upload is gone) or one of ingest's own refusals (it is
                // kept): either way it will not complete, so free it.
                try? await client.cancelUpload(upload)
                update(id) { $0.parts = nil; $0.state = .failed; $0.task = nil; $0.detail = Self.detail(HTTP.error(400, body)) }
                return
            case .none, .some(401), .some(502), .some(503), .some(504): checked.remove(upload)
            default: break
            }
            if (200..<300).contains(status ?? 0), staging { update(id) { $0.parts = nil } }
        }

        switch status {
        case .some(200..<300):
            do {
                if staging {
                    let spool = try HMCClient.spoolAnswer(status: status!, body: body)
                    guard current else { try? await client.discard(spool: spool.spool); return }
                    update(id) { $0.spool = spool; $0.state = .queued; $0.task = nil }
                    return
                }
                let rs = try HMCClient.ingestAnswer(status: status!, body: body)
                await settle(id, receipts: rs)
            } catch {
                update(id) { $0.state = .failed; $0.task = nil; $0.detail = Self.detail(error) }
            }
            logResult(id)
        case .some(401):
            update(id) { $0.state = .queued; $0.task = nil; $0.attempts += 1 }
            do { _ = try await client.renew(after: token ?? "") } catch .unauthenticated { paused = true } catch {}
            giveUpIfSpent(id)
        case .some(let st) where (st == 404 || st == 410) && key.contains(".send-"):
            // Expired spool, or a send whose successful response was lost: restage. Exact-byte
            // duplicates keep the server's existing favourite flag; never repair it by PATCH.
            update(id) { $0.spool = nil; $0.state = .queued; $0.task = nil; $0.attempts += 1 }
            giveUpIfSpent(id)
        case .none, .some(_) where status.map(Self.isOutage) ?? true:
            reconnect(id, detail: status.map { "HTTP \($0)" } ?? (error ?? "no answer"), retryAfter: retryAfter)
        case .some(408), .some(429), .some(500...):
            let why = status.map { "HTTP \($0)" } ?? (error ?? "no answer")
            update(id) { $0.state = .queued; $0.task = nil; $0.attempts += 1; $0.detail = why }
            giveUpIfSpent(id)
        case .some(let st):
            let msg = HTTP.error(st, body)
            update(id) { $0.state = .failed; $0.task = nil; $0.detail = Self.detail(msg) }
        }
    }

    /// A part's answer. 204 counts it and queues the entry for its next step (a part or `complete`),
    /// which the wake handler starts as the next background task.
    private func partAnswered(_ id: String, key: String, status: Int?, body: Data, error: String?, token: String?, retryAfter: TimeInterval?) async {
        guard let upload = entries.first(where: { $0.id == id })?.parts?.upload else { return }
        let n = Int(key.split(separator: ".").last?.split(separator: "-").dropFirst().first ?? "") ?? -1
        switch status {
        case .some(200..<300):
            update(id) { e in
                if !(e.parts?.received.contains(n) ?? true) { e.parts?.received.append(n); e.parts?.received.sort() }
                e.state = .queued; e.task = nil; e.retryAt = nil; e.transientFailures = nil; e.detail = ""
            }
            log("part \(id.prefix(8)) \(n): stored")
        case .some(401):
            checked.remove(upload)
            update(id) { $0.state = .queued; $0.task = nil; $0.attempts += 1 }
            do { _ = try await client.renew(after: token ?? "") } catch .unauthenticated { paused = true } catch {}
            giveUpIfSpent(id)
        case .some(404), .some(410):
            update(id) { $0.parts = nil; $0.state = .queued; $0.task = nil; $0.attempts += 1 }
            log("part \(id.prefix(8)) \(n): upload gone, starting again")
            giveUpIfSpent(id)
        case .none, .some(_) where status.map(Self.isOutage) ?? true:
            checked.remove(upload)
            reconnect(id, detail: status.map { "HTTP \($0)" } ?? (error ?? "no answer"), retryAfter: retryAfter)
        case .some(408), .some(429), .some(500...):
            update(id) { $0.state = .queued; $0.task = nil; $0.attempts += 1; $0.detail = "HTTP \(status!)" }
            giveUpIfSpent(id)
        case .some(let st):
            try? await client.cancelUpload(upload)
            update(id) { $0.parts = nil; $0.state = .failed; $0.task = nil; $0.detail = Self.detail(HTTP.error(st, body)) }
            log("part \(id.prefix(8)) \(n) refused: HTTP \(st)")
        }
    }

    /// The next step of an upload in parts (hmobile#266): announce the file, or after a relaunch,
    /// a 401 or a lost answer read what HMC holds, then start the first missing part, or
    /// `complete` once HMC holds them all. One step at a time per entry: each is a background
    /// upload task from a file, so the chain goes on from the wake handler while suspended.
    private func launchParts(_ id: String, key: String) async {
        guard let e = entries.first(where: { $0.id == id }) else { return }
        let file = fileURL(id), size = Self.size(file)
        var step = key
        do throws(HMError) {
            var p = e.parts
            if let cur = p, cur.bytes != size { p = nil }
            if let cur = p, !checked.contains(cur.upload) {
                do {
                    let s = try await client.uploadStatus(cur.upload)
                    p?.received = s.received
                } catch .http(404, _) { p = nil }
                if let p { checked.insert(p.upload) }
            }
            if p == nil {
                let u = try await client.startUpload(bytes: size, sha256: e.sha256, name: e.filename, type: e.mime)
                p = Parts(upload: u.upload, partBytes: u.partBytes, bytes: size, expires: u.expires, received: [])
                checked.insert(u.upload)
                log("parts \(id.prefix(8)): \(p!.count) of \(u.partBytes) bytes")
            }
            guard isCurrent(id, key), let parts = p else { return }
            update(id) { $0.parts = parts }
            let rand = UUID().uuidString.prefix(8)
            let req: URLRequest, url: URL
            if let n = parts.missing {
                step = id + ".part-\(n)-" + rand
                (req, url) = try await client.backgroundPart(parts.upload, n, file: file, range: parts.plan.range(n, of: size), bodyFile: bodyURL(step))
            } else {
                // With a provenance hint HMC first spools it, as a single upload does (`.spool-`).
                let staging = e.ingestHint != nil && e.directedTargets == nil
                step = id + (staging ? ".spool-done-" : ".done-") + rand
                let targets: IngestTargets? = staging ? nil : (e.directedTargets.map(IngestTargets.apps) ?? .auto)
                (req, url) = try await client.backgroundComplete(parts.upload, fields: PartFields(targets: targets, source: indexed ? e.remote : nil, taken: e.taken, place: e.place), bodyFile: bodyURL(step))
            }
            let control = Self.controlLock(directory), fd = await Self.controlLock(directory).acquire()
            guard fd >= 0 else { throw HMError.transport("Cannot check upload pause") }
            defer { control.release(fd) }
            guard isCurrent(id, key) else {
                try? FileManager.default.removeItem(at: url)
                log("start \(id.prefix(8)) dropped: settled meanwhile")
                return
            }
            if paused || Self.isUserPaused(in: directory) {
                try? FileManager.default.removeItem(at: url)
                update(id) { $0.state = .queued; $0.task = nil }
                return
            }
            update(id) { $0.task = step }
            tokens[step] = req.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) }
            let bodySize = Self.size(url)
            let big = large != nil && bodySize >= largeFrom
            (big ? large! : transport).start(req, body: url, key: step, notBefore: e.retryAt)
            log("start \(id.prefix(8)) \(step.contains(".part-") ? "part \(parts.missing!) of \(parts.count), \(bodySize)" : "complete, \(size)") bytes\(big ? " large" : "")")
            began[step] = Date()
        } catch .unauthenticated {
            try? FileManager.default.removeItem(at: bodyURL(step))
            guard isCurrent(id, key) else { return }
            log("start \(id.prefix(8)): signed out, paused")
            paused = true
            update(id) { $0.state = .queued; $0.task = nil }
        } catch .transport(let reason) {
            try? FileManager.default.removeItem(at: bodyURL(step))
            guard isCurrent(id, key) else { return }
            if FileManager.default.fileExists(atPath: file.path) { reconnect(id, detail: reason) }
            else { update(id) { $0.state = .failed; $0.task = nil; $0.detail = translated("Staged upload file is missing") } }
        } catch .http(let st, let m) where [502, 503, 504, 408, 429].contains(st) || st >= 500 {
            guard isCurrent(id, key) else { return }
            reconnect(id, detail: m.isEmpty ? "HTTP \(st)" : "HTTP \(st): \(m)")
        } catch {
            try? FileManager.default.removeItem(at: bodyURL(step))
            guard isCurrent(id, key) else { return }
            update(id) { $0.parts = nil; $0.state = .failed; $0.task = nil; $0.detail = Self.detail(error) }
            log("start \(id.prefix(8)) failed: \(Self.detail(error))")
        }
    }

    /// HMC answered with receipts: delivered (or pending, which HMC retries itself) is sent; all
    /// duplicates is duplicate; nothing taken is failed with the apps' reasons.
    private func settle(_ id: String, receipts rs: [Receipt]) async {
        let own = rs.filter { $0.parent == nil }
        let taken = own.filter { [.delivered, .pending].contains($0.result) }
        let pending = own.contains { !$0.result.isFinal }
        var indexed = true
        do { try recordPhotoDelivery(rs, source: entries.first { $0.id == id }?.source) }
        catch { indexed = false; log("cannot save device deletion receipt mapping") }
        let dup = own.filter { $0.result == .duplicate }
        if !pending && !own.contains(where: { $0.result == .failed || $0.result == .refused }),
           !taken.isEmpty || !dup.isEmpty { settleLocalRecovery(id) }
        update(id) { e in
            e.task = nil
            e.retryAt = nil
            e.spool = nil
            e.parts = nil
            e.receipts = rs.map(\.id)
            e.app = (taken.first ?? dup.first)?.app
            e.awaitingDelivery = pending
            e.photoReceiptsIndexed = indexed && !pending
            if pending { e.state = .sent; e.detail = "" }
            else if own.contains(where: { $0.result == .failed || $0.result == .refused }) {
                Self.markDeliveryFailure(&e, receipts: own)
            } else if !taken.isEmpty { e.state = .sent; e.detail = "" }
            else if !dup.isEmpty { e.state = .duplicate; e.detail = "" }
            else { e.state = .failed; e.detail = own.map { "\($0.app): \($0.detail)" }.joined(separator: "; ") }
        }
        if let entry = entries.first(where: { $0.id == id }), entry.state != .failed {
            if !pending { clean(id) }
            await client.activity.record(.write)
            if entry.recoveryOf != nil && !pending { await refreshCompatibleRecoveries() }
        }
    }

    /// What a 2xx came to, unless sent. The phone log (2026-10-21) showed entries answered 200 and then retried
    /// as failed, with nothing in the log to say why. The filename is masked: the log leaves the phone.
    private func logResult(_ id: String) {
        guard let e = entries.first(where: { $0.id == id }), e.state != .sent else { return }
        let why = e.detail.isEmpty ? "" : ": " + e.detail.replacingOccurrences(of: e.filename, with: "<file>")
        log("result \(id.prefix(8)) \(e.state.rawValue)\(why)")
    }

    private func giveUpIfSpent(_ id: String) {
        guard let i = index(id), entries[i].attempts - (entries[i].transientFailures ?? 0) >= maxAttempts else { return }
        update(id) { $0.state = .failed }
        log("gave up \(id.prefix(8)) after \(maxAttempts) attempts")
    }

    private func clean(_ id: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL(id))
        // Every attempt's body, and the extension's (`bodies/<id>.multipart`).
        let bodies = directory.appendingPathComponent("bodies")
        for name in (try? fm.contentsOfDirectory(atPath: bodies.path)) ?? [] where Self.owner(name) == id {
            try? fm.removeItem(at: bodies.appendingPathComponent(name))
        }
    }

    /// Whether `key` is still the entry's attempt: a late answer may have settled it meanwhile.
    private func isCurrent(_ id: String, _ key: String) -> Bool { entries.first { $0.id == id }?.task == key }

    private func inFlight() async -> Set<String> {
        var live: Set<String> = []
        for t in transports { live.formUnion(await t.inFlight()) }
        return live
    }

    /// Seconds until a `hm-access/1` token's `exp`, read from its payload without verifying: for
    /// the trace only. Negative when it has run out.
    static func secondsLeft(_ jwt: String) -> Int? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var b = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let exp = (o["exp"] as? NSNumber)?.intValue else { return nil }
        return exp - Int(Date().timeIntervalSince1970)
    }

    /// One line per entry, for the diagnostic report: everything the ledger holds, file names included.
    public func describe() -> [String] {
        entries.map { e in
            "\(e.id) \(e.state.rawValue) \(e.mime) \(Self.size(fileURL(e.id))) bytes attempts \(e.attempts) task \(e.task ?? "-") "
                + "added \(e.added.ISO8601Format()) app \(e.app ?? "-") receipts \(e.receipts) source \(e.source ?? "-") "
                + "file \(e.filename)\(e.detail.isEmpty ? "" : " detail: \(e.detail)")"
                + " hint \(e.ingestHint ?? "-") staged \(e.spool != nil)"
        }
    }

    static func size(_ u: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? -1 }

    private func bodyURL(_ key: String) -> URL { directory.appendingPathComponent("bodies/\(key).multipart") }
    /// The entry id a file in `files/` or `bodies/` belongs to: the name up to its first dot.
    static func owner(_ name: String) -> String { String(name.prefix { $0 != "." }) }

    // MARK: ledger

    private var ledgerURL: URL { directory.appendingPathComponent("ledger.json") }
    private func fileURL(_ id: String) -> URL { directory.appendingPathComponent("files/\(id)") }
    private func index(_ id: String) -> Int? { entries.firstIndex { $0.id == id } }

    private func update(_ id: String, _ f: (inout Entry) -> Void) {
        guard let i = index(id) else { return }
        let wasFailed = entries[i].state == .failed
        f(&entries[i])
        if !wasFailed, entries[i].state == .failed { countFailedPhoto(entries[i]) }
        changed()
    }

    /// Written on every change, atomically: the ledger is read after a kill at any point.
    private func changed() {
        guard !stopped else { return }
        prune()
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: ledgerURL, options: .atomic) }
        continuation.yield(snapshot)
    }

    /// Past `keep` settled entries (with slack, so it is not every change), the oldest leave the
    /// ledger and their sources go to `sources.json` first: a kill between the two writes leaves
    /// a source in both, never in neither.
    private func prune() {
        let settled = entries.filter {
            $0.state.settled && $0.awaitingDelivery != true
                && ($0.state == .undone || $0.recoveryOf == nil || ($0.recoveryState != nil && $0.recoveryState != .linked))
                && ($0.state != .sent || $0.photoReceiptsIndexed == true || DeviceDeleteJournal.localAsset($0.source) == nil)
        }
        guard settled.count > keep + keep / 4 else { return }
        let drop = Set(settled.sorted { $0.added < $1.added }.prefix(settled.count - keep).map { $0.id })
        let gone = entries.filter { drop.contains($0.id) }.compactMap { $0.source }
        if !gone.isEmpty {
            let next = pruned.union(gone)
            guard let d = try? JSONEncoder().encode(next),
                  (try? d.write(to: directory.appendingPathComponent("sources.json"), options: .atomic)) != nil else { return }
            pruned = next
        }
        entries.removeAll { drop.contains($0.id) }
    }

    public static func sha256(_ url: URL) throws(HMError) -> String {
        do {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            var sha = SHA256()
            while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { sha.update(data: chunk) }
            return sha.finalize().map { String(format: "%02x", $0) }.joined()
        } catch { throw .transport("cannot read \(url.lastPathComponent): \(error.localizedDescription)") }
    }
}

/// `URLSession` as the transport. With an `identifier` it is a background session: iOS uploads
/// from the body file while the app is suspended or gone, and hands the answers to the next
/// session made with the same identifier. Without one it is a plain foreground session.
public final class URLSessionTransport: NSObject, UploadTransport, URLSessionDataDelegate, @unchecked Sendable {
    public let events: AsyncStream<UploadEvent>
    private let continuation: AsyncStream<UploadEvent>.Continuation
    private let lock = NSLock()
    private var bodies: [Int: Data] = [:]
    /// Keys started in this process whose answer has not been delivered yet. `allTasks` drops a
    /// task once it completes, before its answer reaches the delegate: the app returning to the
    /// screen saw finished uploads as lost and sent them again (phone log, 2026-10-21, 20:49:00).
    private var open: Set<String> = []
    private var session: URLSession!
    private var finishedBackgroundEvents: (() -> Void)?
    private var invalidated = false
    /// Advanced mode's detail: metrics, errors, headers. Nil writes nothing.
    private var tracer: (@Sendable (String) -> Void)?
    /// The last quarter of the body each task reported, so progress is traced four times, not per packet.
    private var quarters: [Int: Int64] = [:]
    private let name: String

    public func setTrace(_ f: (@Sendable (String) -> Void)?) { lock.withLock { tracer = f } }
    private func trace(_ line: @autoclosure () -> String) {
        guard let f = lock.withLock({ tracer }) else { return }
        f("[\(name)] " + line())
    }

    /// `sharedContainer` is the App Group the share extension writes into (Part E), when there is one.
    public init(identifier: String?, sharedContainer: String? = nil) {
        (events, continuation) = AsyncStream.makeStream(of: UploadEvent.self)
        name = identifier.map { String($0.split(separator: ".").suffix(2).joined(separator: ".")) } ?? "foreground"
        super.init()
        let c: URLSessionConfiguration
        if let identifier {
            c = .background(withIdentifier: identifier)
            c.isDiscretionary = false
            c.sessionSendsLaunchEvents = true
            c.sharedContainerIdentifier = sharedContainer
        } else {
            c = .ephemeral
        }
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    public func start(_ request: URLRequest, body: URL, key: String) { start(request, body: body, key: key, notBefore: nil) }

    public func start(_ request: URLRequest, body: URL, key: String, notBefore: Date?) {
        // A task on an invalidated session is an Objective-C exception, not an error.
        guard !lock.withLock({ invalidated }) else {
            continuation.yield(.finished(key: key, status: nil, body: Data(), error: "session ended"))
            return
        }
        // A body that is gone is an Objective-C exception in a background session (the phone,
        // 2026-10-21), so it is an answer here instead.
        guard FileManager.default.isReadableFile(atPath: body.path) else {
            continuation.yield(.finished(key: key, status: nil, body: Data(), error: "body file missing"))
            return
        }
        let t = session.uploadTask(with: request, fromFile: body)
        t.taskDescription = key
        if let notBefore, notBefore > Date() { t.earliestBeginDate = notBefore }
        lock.withLock { _ = open.insert(key) }
        t.resume()
    }

    public func inFlight() async -> Set<String> {
        let listed = Set(await session.allTasks.filter { $0.state == .running || $0.state == .suspended }.compactMap(\.taskDescription))
        return listed.union(lock.withLock { open })
    }

    /// Every task the session holds, one line each, for the diagnostic report.
    public func describe() async -> [String] {
        await session.allTasks.map { t in
            let st = ["running", "suspended", "canceling", "completed"][min(t.state.rawValue, 3)]
            let http = (t.response as? HTTPURLResponse).map { " HTTP \($0.statusCode)" } ?? ""
            let begin = t.earliestBeginDate.map { " begin \($0.ISO8601Format())" } ?? ""
            return "\(name) \(t.taskDescription ?? "-") \(st) sent \(t.countOfBytesSent)/\(t.countOfBytesExpectedToSend) "
                + "received \(t.countOfBytesReceived)\(http)\(begin) priority \(t.priority)\(t.error.map { " error \($0.localizedDescription)" } ?? "")"
        }
    }

    public func unstarted() async -> Set<String> {
        Set(await session.allTasks.filter { $0.state != .completed && $0.countOfBytesSent == 0 }.compactMap(\.taskDescription))
    }

    public func cancel(_ keys: Set<String>) {
        session.getAllTasks { ts in for t in ts where keys.contains(t.taskDescription ?? "") { t.cancel() } }
    }

    /// The app delegate's `handleEventsForBackgroundURLSession` completion: called once iOS has
    /// delivered every answer it held for this session.
    public func whenBackgroundEventsDelivered(_ done: @escaping () -> Void) {
        lock.withLock { finishedBackgroundEvents = done }
    }

    /// Ends the session, cancelling running uploads (tests: the app "killed" mid-way).
    public func invalidate() {
        lock.withLock { invalidated = true; open = [] }
        session.invalidateAndCancel()
        continuation.finish()
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData _: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let key = task.taskDescription else { return }
        continuation.yield(.progress(key: key, sent: totalBytesSent, total: totalBytesExpectedToSend))
        if totalBytesExpectedToSend > 0 {
            let q = totalBytesSent * 4 / totalBytesExpectedToSend
            let moved = lock.withLock { () -> Bool in
                if quarters[task.taskIdentifier] == q { return false }
                quarters[task.taskIdentifier] = q
                return true
            }
            if moved { trace("progress \(key) \(totalBytesSent)/\(totalBytesExpectedToSend)") }
        }
    }

    public func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { bodies[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let body = lock.withLock { bodies.removeValue(forKey: task.taskIdentifier) } ?? Data()
        guard let key = task.taskDescription else { return }
        // Yielded after removal: an answer the queue has not handled yet counts as lost at worst,
        // and a late answer that delivered still settles the entry.
        lock.withLock { _ = open.remove(key); quarters[task.taskIdentifier] = nil }
        let answer = error == nil ? task.response as? HTTPURLResponse : nil
        let status = answer?.statusCode
        let retryAfter = answer?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        trace("complete \(key) \(Self.explain(task, error, body))")
        continuation.yield(.finished(key: key, status: status, body: body, error: error?.localizedDescription, retryAfter: retryAfter))
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, didFinishCollecting m: URLSessionTaskMetrics) {
        guard lock.withLock({ tracer }) != nil else { return }
        let key = task.taskDescription ?? "-"
        let f = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
        let t = { (d: Date?) in d.map { String($0.formatted(f).dropFirst(11).prefix(12)) } ?? "-" }
        var lines = ["metrics \(key) total \(String(format: "%.1fs", m.taskInterval.duration)) redirects \(m.redirectCount) "
                     + "transactions \(m.transactionMetrics.count)"]
        for x in m.transactionMetrics {
            var net: [String] = []
            if x.isCellular { net.append("cellular") }
            if x.isExpensive { net.append("expensive") }
            if x.isConstrained { net.append("constrained") }
            if x.isProxyConnection { net.append("proxy") }
            if x.isReusedConnection { net.append("reused") }
            let fetch = ["unknown", "network", "server push", "local cache"][min(x.resourceFetchType.rawValue, 3)]
            lines.append("  \(fetch) \(x.networkProtocolName ?? "?") \(x.remoteAddress ?? "?"):\(x.remotePort.map(String.init) ?? "?") "
                + "local \(x.localAddress ?? "?") tls \(x.negotiatedTLSProtocolVersion.map { String($0.rawValue, radix: 16) } ?? "-") "
                + "[\(net.joined(separator: ","))] fetch \(t(x.fetchStartDate)) connect \(t(x.connectStartDate))-\(t(x.connectEndDate)) "
                + "request \(t(x.requestStartDate))-\(t(x.requestEndDate)) response \(t(x.responseStartDate))-\(t(x.responseEndDate)) "
                + "sent \(x.countOfRequestBodyBytesSent) body bytes, received \(x.countOfResponseBodyBytesReceived) "
                + "status \((x.response as? HTTPURLResponse).map { String($0.statusCode) } ?? "-")")
        }
        trace(lines.joined(separator: "\n"))
    }

    /// An answer in full for the trace: the error with its domain, code and iOS's reasons, the
    /// status, the headers that say who answered (HMC, Traefik or Cloudflare), the body's start.
    static func explain(_ task: URLSessionTask, _ error: Error?, _ body: Data) -> String {
        var out: [String] = []
        if let e = error as NSError? {
            out.append("error \(e.domain) \(e.code) \(e.localizedDescription)")
            if let r = e.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int {
                out.append("cancel reason \([0: "user force-quit", 1: "no background time", 2: "insufficient system resources"][r] ?? String(r))")
            }
            if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError { out.append("underlying \(u.domain) \(u.code)") }
            if e.userInfo[NSURLSessionDownloadTaskResumeData] != nil { out.append("resume data present") }
        }
        if let r = task.response as? HTTPURLResponse {
            out.append("HTTP \(r.statusCode)")
            let keys = ["Server", "Content-Type", "Content-Length", "CF-Ray", "CF-Cache-Status", "Via", "X-Request-Id", "Date", "Retry-After", "WWW-Authenticate"]
            for k in keys { if let v = r.value(forHTTPHeaderField: k) { out.append("\(k): \(v)") } }
        } else {
            out.append("no response")
        }
        out.append("sent \(task.countOfBytesSent)/\(task.countOfBytesExpectedToSend), received \(task.countOfBytesReceived)")
        if !body.isEmpty { out.append("body \(String(decoding: body.prefix(300), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))") }
        return out.joined(separator: "; ")
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in defer { finishedBackgroundEvents = nil }; return finishedBackgroundEvents }
        if let done { DispatchQueue.main.async(execute: done) }
    }
}
