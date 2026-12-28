import Foundation

/// HMFoto's person-authenticated, mounted feed. Its cursor is local to this device.
public struct DeviceDeletePage: Decodable, Sendable {
    public struct Request: Decodable, Sendable {
        public let id: Int
        public let uri: String
    }
    public let requests: [Request]
    public let next: Int
}

struct BoardPhotoDeletePage: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let id: Int
        let uri: String
        let kind: String
        let origin: String
        let at: String
    }

    let deletes: [Entry]
    let next: String?
}

extension AppClient {
    public func deviceDeleteRequests(after: Int) async throws(HMError) -> DeviceDeletePage {
        let data = try await get("api/memes/device-delete-requests?after=\(after)&limit=100")
        return try HTTP.decode(DeviceDeletePage.self, data)
    }
}

/// Stored within the origin/account-scoped upload directory. A receipt mapping survives
/// upload history pruning. The only source of a mapping is this queue's delivered Photos upload.
struct DeviceDeleteJournal: Codable {
    var sources: [String: Set<String>] = [:]
    var cursor = 0
    var pending: Set<String> = []
    // Optional so ledgers created by older releases remain readable. Write before PhotoKit
    // is called so a process exit during the system prompt cannot erase the provenance.
    var freed: Set<String>?
    var originals: [String: Set<String>]?
    var boardDeletes: BoardDeletes?
    var removedByHMFoto: Set<String>?
    var originalDeliveries: [String: Set<PhotoOriginalDelivery>]?
    var archiveDeleteHistory: ArchiveDeleteHistory?
    var legacyProofRead: Bool?
    var legacyCleanupProofRead: Bool?
    var cleanupDeliveries: [String: [PhotoPart: Set<PhotoCleanupReceipt>]]?
    var automaticCleanup: AutomaticCleanupState?
    var photoRunCounts: PhotoRunCounts?
    var pendingPhotoRun: PhotoDeviceRun?
    var reportedPhotoFailures: Set<String>?
    var binnedURIs: Set<String>?

    struct BoardDeletes: Codable, Equatable {
        var cursor = 0
        var activation: Date?
        var pending: Set<String> = []
    }

    init() {}

    init(url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } else {
            self.init()
        }
    }

    func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    mutating func markFreed(_ assets: Set<String>) -> Set<String> {
        let previous = freed ?? []
        freed = previous.union(assets)
        return assets.subtracting(previous)
    }

    mutating func cancelFreeing(_ added: Set<String>) {
        freed?.subtract(added)
    }

    static func localAsset(_ source: String?) -> String? {
        guard let source, source.hasPrefix("photos:") else { return nil }
        return PhotoPart.split(String(source.dropFirst("photos:".count))).base
    }

    mutating func record(_ receipts: [Receipt], source: String?) -> Bool {
        guard let asset = Self.localAsset(source) else { return false }
        var changed = false
        for receipt in receipts where receipt.app == "hmfoto" && receipt.result == .delivered {
            guard let uri = receipt.uri, uri.hasPrefix("hm://hmfoto/") else { continue }
            if sources[uri, default: []].insert(asset).inserted { changed = true }
            if let source {
                let part = PhotoPart.split(source).part
                if part == .main {
                    if originals == nil { originals = [:] }
                    if originals?[asset, default: []].insert(uri).inserted == true {
                        countPhotoWork { $0.uploaded += 1 }
                        changed = true
                    }
                    if rememberOriginal(receipt, asset: asset) { changed = true }
                }
                if rememberCleanupPart(receipt, asset: asset, part: part) { changed = true }
            }
        }
        return changed
    }

    mutating func setBoardDeleteActivation(_ activation: Date?) {
        guard boardDeletes?.activation != activation else { return }
        var state = boardDeletes ?? BoardDeletes()
        state.activation = activation
        state.pending = []
        boardDeletes = state
    }

    mutating func consume(_ page: BoardPhotoDeletePage) throws {
        guard var current = boardDeletes, let since = current.activation else { return }
        var previous = 0
        for request in page.deletes {
            guard request.id > previous else { throw HMError.transport("Invalid board deletion order") }
            previous = request.id
            guard request.id > current.cursor, request.kind == "item", request.origin == "board" else { continue }
            guard let date = photoSyncDate(request.at) else { throw HMError.transport("Invalid board deletion time") }
            if date >= since, let local = sources[request.uri], local.count == 1 {
                current.pending.formUnion(local.subtracting(freed ?? []))
            }
        }
        if let next = page.next, next != String(previous) || previous <= current.cursor {
            throw HMError.transport("Invalid board deletion cursor")
        }
        current.cursor = max(current.cursor, previous)
        boardDeletes = current
    }

    mutating func markHMFotoRemoval(_ assets: Set<String>) -> Set<String> {
        let before = removedByHMFoto ?? []
        removedByHMFoto = before.union(assets)
        return assets.subtracting(before)
    }

    mutating func consume(_ page: DeviceDeletePage) throws {
        var previous = 0
        for request in page.requests {
            guard request.id > previous else { throw HMError.transport("Invalid HMFoto deletion feed order") }
            previous = request.id
        }
        guard page.next == (page.requests.last?.id ?? cursor) || page.next <= cursor else {
            throw HMError.transport("Invalid HMFoto deletion feed cursor")
        }
        for request in page.requests where request.id > cursor {
            if let local = sources[request.uri], local.count == 1 { pending.formUnion(local) }
        }
        cursor = max(cursor, page.next)
    }
}

extension UploadQueue {
    /// Atomically published by the origin/account queue, including after history pruning.
    public nonisolated static func photoAlbumReceipts(in directory: URL) throws -> [String: Set<String>] {
        try DeviceDeleteJournal(url: directory.appendingPathComponent("hmfoto-device-deletes.json")).originals ?? [:]
    }
}
