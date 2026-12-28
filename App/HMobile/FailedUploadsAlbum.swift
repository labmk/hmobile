import Foundation
import HMSDK
import Photos

/// One owned album per upload ledger. Remember which rows have already failed so removing
/// the album is respected until a fresh failure, even across a restart.
actor FailedUploadsAlbum {
    static let title = "Failed HMC uploads"

    private struct Record: Codable {
        var album: String?
        var failures: Set<String> = []
        var published: Set<String> = []

        func save(to url: URL) throws {
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        }
    }

    private let library = OwnedPhotoLibrary()
    private var running = false
    private var requestedQueue: UploadQueue?

    func reconcile(_ queue: UploadQueue) async {
        requestedQueue = queue
        guard !running else { return }
        running = true
        defer { running = false }
        while let queue = requestedQueue {
            requestedQueue = nil
            do { try await update(queue) }
            catch { UploadLog.write("failed uploads album: reconciliation could not finish") }
        }
    }

    nonisolated static func assetID(for entry: UploadQueue.Entry) -> String? {
        guard let source = entry.source, source.hasPrefix(PhotoSync.prefix) else { return nil }
        return PhotoPart.split(String(source.dropFirst(PhotoSync.prefix.count))).base
    }

    nonisolated static func albumID(in directory: URL) -> String? {
        let url = directory.appendingPathComponent("failed-uploads-album.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(Record.self, from: data))?.album
    }

    /// An HMC-owned diagnostics album is excluded even if this session uses
    /// another account. Only the local album identifiers are read.
    nonisolated static func albumIDs(near directory: URL) -> Set<String> {
        let root = directory.deletingLastPathComponent().deletingLastPathComponent()
        let files = FileManager.default
        var ids = Set([albumID(in: directory)].compactMap { $0 })
        let origins = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for origin in origins {
            let accounts = (try? files.contentsOfDirectory(at: origin, includingPropertiesForKeys: nil)) ?? []
            for account in accounts {
                if let id = albumID(in: account) { ids.insert(id) }
            }
        }
        return ids
    }

    private func update(_ queue: UploadQueue) async throws {
        guard await library.authorized(), await queue.isRunning else { return }
        let url = queue.directory.appendingPathComponent("failed-uploads-album.json")
        var record = Record()
        if FileManager.default.fileExists(atPath: url.path) {
            record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
        }
        let failures = await queue.snapshot.entries.filter { $0.state == .failed }
        var missing: Set<String> = []
        var active: [String: String] = [:]
        for failure in failures {
            guard let key = Self.assetID(for: failure) else { continue }
            if await library.assetExists(key) {
                if failure.dismissed != true { active[failure.id] = key }
            } else {
                missing.insert(failure.id)
            }
        }
        guard await queue.isRunning else { return }
        try await queue.reviewFailures(drop: missing)

        let members = record.album.flatMap(library.albumMembers)
        if let members {
            let removed = record.published.subtracting(members)
            let dismissed = Set(active.filter { removed.contains($0.value) }.keys)
            try await queue.reviewFailures(dismiss: dismissed)
            for id in dismissed { active.removeValue(forKey: id) }
        } else {
            record.album = nil
            record.published = []
        }
        let newFailure = !Set(active.keys).subtracting(record.failures).isEmpty
        if record.album == nil, newFailure {
            let reserved = record
            record.album = try await library.create(.album(Self.title)) { id in
                var next = reserved
                next.album = id
                try next.save(to: url)
            }
        }
        let desired = Set(active.values)
        if let album = record.album, desired != (members ?? []) {
            try await library.replaceAlbum(album, title: Self.title, assets: desired.sorted())
        }
        record.failures = Set(failures.map(\.id)).subtracting(missing)
        record.published = record.album == nil ? [] : desired
        try record.save(to: url)
    }
}
