import Foundation

// The share extension's side of the upload queue (docs/architecture.md). Two processes, one
// person's queue: only the app writes the ledger. The extension stages a file where the queue keeps
// its files, writes the entry into `inbox/`, and starts the upload on its own background session;
// answers it lives to see go to `answers/`. The app's queue imports both (`UploadQueue.collect`).

/// A lock across processes (the app and its extension), on a file in their shared container.
/// `flock` is per open file, so two holders in one process exclude each other too. A holder that
/// dies releases it with its file.
public struct FileLock: Sendable {
    public let url: URL
    public init(_ url: URL) { self.url = url }

    /// Waits for the lock off the caller's thread. -1 when the file cannot be opened: the caller
    /// goes on unlocked rather than not at all.
    func acquire() async -> Int32 {
        let path = url.path
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let fd = open(path, O_RDWR | O_CREAT, 0o600)
                if fd >= 0 { flock(fd, LOCK_EX) }
                c.resume(returning: fd)
            }
        }
    }

    /// An expiring activity must be able to stop waiting without leaving a blocked flock behind.
    func tryAcquire() throws -> Int32? {
        let fd = open(url.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        let error = errno
        close(fd)
        if error == EWOULDBLOCK || error == EINTR { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }

    func release(_ fd: Int32) {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
    }
}

/// The handoff directory of one queue, as the extension writes it.
public struct ShareInbox: Sendable {
    /// Marks a task key as the extension's: `<entry id>.share-<n>`.
    public static let lane = ".share-"
    /// How long a share entry no visible task carries stays `uploading`: its task may be in the
    /// extension's session, which the app cannot list.
    public static let grace: TimeInterval = 3600

    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    struct Answer: Codable {
        let key: String
        let status: Int?
        let body: Data
        let error: String?
    }

    /// Stages `file` into the queue, builds its body, records the entry in `inbox/` and only then
    /// starts the upload, so an answer never arrives for an entry the app cannot find.
    @discardableResult
    /// A file over `partsAbove` (1.60) is recorded as queued and not started: the app's queue
    /// sends it in parts (hmobile#266), as it sends one shared while uploads are paused.
    public func send(file: URL, filename: String, mime: String, client: HMCClient,
                     transport: UploadTransport, targets: IngestTargets = .auto, partsAbove: Int? = nil) async throws(HMError) -> UploadQueue.Entry {
        let fm = FileManager.default
        for d in ["files", "bodies", "inbox", "answers"] {
            try? fm.createDirectory(at: directory.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        let id = UUID().uuidString
        let staged = directory.appendingPathComponent("files/\(id)")
        let body = directory.appendingPathComponent("bodies/\(id).multipart")
        do { try fm.copyItem(at: file, to: staged) } catch {
            throw .transport("cannot stage \(filename): \(error.localizedDescription)")
        }
        do throws(HMError) {
            let sha = try UploadQueue.sha256(staged)
            let inParts = partsAbove.map { UploadQueue.size(staged) > $0 } ?? false
            let ready: (request: URLRequest, body: URL)? = inParts ? nil
                : try await client.backgroundIngest(file: staged, filename: filename, mime: mime, targets: targets, bodyFile: body)
            let control = UploadQueue.controlLock(directory), fd = await UploadQueue.controlLock(directory).acquire()
            guard fd >= 0 else { throw HMError.transport("Cannot check upload pause") }
            defer { control.release(fd) }
            let paused = UploadQueue.isUserPaused(in: directory) || ready == nil
            let key = id + Self.lane + UUID().uuidString.prefix(8)
            var e = UploadQueue.Entry(id: id, source: nil, filename: filename, mime: mime, sha256: sha, added: Date(),
                                      state: paused ? .queued : .uploading, task: paused ? nil : key, attempts: 0, receipts: [], app: nil, detail: "")
            if case .apps(let selected) = targets { e.directedTargets = selected }
            try write(e, to: "inbox/\(id).json")
            if let ready {
                if paused { try? fm.removeItem(at: ready.body) }
                else { transport.start(ready.request, body: ready.body, key: key) }
            }
            return e
        } catch {
            try? fm.removeItem(at: staged)
            try? fm.removeItem(at: body)
            throw error
        }
    }

    /// An answer the extension received itself, for the app to play into its ledger.
    public func record(_ ev: UploadEvent) {
        guard case let .finished(key, status, body, error, _) = ev else { return }
        try? write(Answer(key: key, status: status, body: body, error: error), to: "answers/\(key).json")
    }

    private func write(_ v: some Encodable, to path: String) throws(HMError) {
        do {
            try JSONEncoder().encode(v).write(to: directory.appendingPathComponent(path), options: .atomic)
        } catch { throw .transport("cannot write \(path): \(error.localizedDescription)") }
    }

    func pending(_ sub: String) -> [URL] {
        let d = directory.appendingPathComponent(sub)
        let all = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
