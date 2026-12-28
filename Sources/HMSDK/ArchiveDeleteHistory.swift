import Foundation

/// A change-history token and the exact Photos identifiers observed after it.
/// This never infers deletion from failure to fetch an item.
public struct PhotoLibraryDeletionChanges: Sendable {
    public let token: Data
    public let baseline: Bool
    public let deleted: Set<String>

    public init(token: Data, baseline: Bool, deleted: Set<String> = []) {
        self.token = token; self.baseline = baseline; self.deleted = deleted
    }
}

public struct ArchiveDeleteReview: Equatable, Sendable {
    public let count: Int
    let revision: Int
    let observedAt: String
}

struct PhotoOriginalDelivery: Codable, Hashable, Sendable {
    let uri: String
    let sha256: String
}

struct ArchiveDeleteHistory: Codable, Equatable, Sendable {
    struct Candidate: Codable, Equatable, Sendable {
        let local: String
        let original: PhotoOriginalDelivery
    }
    struct Batch: Codable, Equatable, Sendable {
        let key: String
        let candidates: [Candidate]
    }

    let activation: Date
    let revision: Int
    var token: Data?
    var observedAt: String?
    var requiresConfirmation = false
    var consent = false
    var pending: [Candidate] = []
    var batch: Batch?

    var count: Int { pending.count + (batch?.candidates.count ?? 0) }
    var review: ArchiveDeleteReview? {
        guard requiresConfirmation, !consent, count > 0, let observedAt else { return nil }
        return .init(count: count, revision: revision, observedAt: observedAt)
    }
}

extension DeviceDeleteJournal {
    mutating func rememberOriginal(_ receipt: Receipt, asset: String) -> Bool {
        guard receipt.app == "hmfoto", receipt.result == .delivered,
              let uri = receipt.uri, let id = ItemURI(uri), id.app == "hmfoto",
              let digest = receipt.sha256, digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              sources[uri] == [asset] else { return false }
        if originalDeliveries == nil { originalDeliveries = [:] }
        return originalDeliveries?[asset, default: []].insert(.init(uri: uri, sha256: digest)).inserted == true
    }

    mutating func observeArchiveDeletes(_ changes: PhotoLibraryDeletionChanges, present: Set<String>, now: Date) {
        guard var tracker = archiveDeleteHistory else { return }
        tracker.token = changes.token
        // Seeing a previously removed asset again means Photos restored it or the
        // original transaction never completed. Its next real deletion is eligible.
        freed?.subtract(present)
        removedByHMFoto?.subtract(present)
        if changes.baseline {
            tracker.pending = []
            tracker.batch = nil
            tracker.observedAt = nil
            tracker.requiresConfirmation = false
            tracker.consent = false
            archiveDeleteHistory = tracker
            return
        }
        let ignored = (freed ?? []).union(removedByHMFoto ?? []).union(pending).union(boardDeletes?.pending ?? [])
        let proofs = (originalDeliveries ?? [:]).compactMapValues { evidence -> PhotoOriginalDelivery? in
            guard evidence.count == 1, let original = evidence.first, sources[original.uri]?.count == 1 else { return nil }
            return original
        }
        let candidates = changes.deleted.subtracting(present).subtracting(ignored).sorted().compactMap { asset in
            proofs[asset].map { ArchiveDeleteHistory.Candidate(local: asset, original: $0) }
        }
        tracker.pending = candidates
        tracker.observedAt = candidates.isEmpty ? nil : now.formatted(.iso8601.time(includingFractionalSeconds: true))
        let eligibleUploads = Set(proofs.keys).subtracting(ignored).count
        tracker.requiresConfirmation = candidates.count > 100 || candidates.count > eligibleUploads / 10
        tracker.consent = false
        archiveDeleteHistory = tracker
    }
}
