import Foundation

public struct PhotoCleanupPolicy: Codable, Equatable, Sendable {
    public let revision: Int
    public let days: Int
    public let keepFavourites: Bool

    public init?(board: JSONValue) throws(HMError) {
        let setup = try SyncBoardSetup(board)
        guard board["sync"]?.bool == true, board["app"]?.string == "hmfoto",
              let cleanup = board["cleanup"], let days = cleanup["after_days"]?.int,
              let keepFavourites = cleanup["keep_favourites"]?.bool else { return nil }
        revision = setup.revision
        self.days = days
        self.keepFavourites = keepFavourites
    }

    public func deliveryCutoff(now: Date) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }
}

public struct PhotoCleanupReceipt: Codable, Hashable, Sendable {
    public let uri: String
    public let sha256: String
}

public struct PhotoCleanupRun: Codable, Equatable, Sendable {
    public let finished: Date
    public let freed: Int
    public let bytes: Int


}

struct AutomaticCleanupState: Codable {
    let policy: PhotoCleanupPolicy
    let run: PhotoCleanupRun
}

extension DeviceDeleteJournal {
    mutating func rememberCleanupPart(_ receipt: Receipt, asset: String, part: PhotoPart) -> Bool {
        guard receipt.app == "hmfoto", receipt.result == .delivered,
              let uri = receipt.uri, let id = ItemURI(uri), id.app == "hmfoto",
              let digest = receipt.sha256, digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              sources[uri] == [asset] else { return false }
        if cleanupDeliveries == nil { cleanupDeliveries = [:] }
        return cleanupDeliveries?[asset, default: [:]][part, default: []].insert(.init(uri: uri, sha256: digest)).inserted == true
    }
}

extension AppClient {
    /// Check every URI and digest from this device before returning the subset
    /// that HMFoto still holds and has held long enough. A malformed page stops
    /// the batch rather than authorizing a deletion from a partial response.
    public func eligibleCleanupReceipts(_ receipts: Set<PhotoCleanupReceipt>, deliveredBy cutoff: Date,
                                        using declaration: PhotoSyncDeclaration) async throws(HMError) -> Set<PhotoCleanupReceipt> {
        guard !receipts.isEmpty else { return [] }
        let ordered = receipts.sorted { ($0.uri, $0.sha256) < ($1.uri, $1.sha256) }
        let body: [JSONValue] = ordered.map { .object(["uri": .string($0.uri), "sha256": .string($0.sha256)]) }
        let reply = try await photoProof(body, using: declaration)
        guard case .array(let results)? = reply["items"], results.count == ordered.count else {
            throw .decoding("Incomplete HMFoto cleanup proof")
        }
        var eligible: Set<PhotoCleanupReceipt> = []
        for (requested, result) in zip(ordered, results) {
            guard result["uri"]?.string == requested.uri, result["sha256"]?.string == requested.sha256,
                  let state = result["state"]?.string else { throw .decoding("Invalid HMFoto cleanup proof") }
            guard state == "live", ["original", "live_video"].contains(result["part"]?.string ?? ""),
                  let at = result["delivered"]?.string, let delivered = photoSyncDate(at), delivered <= cutoff else { continue }
            eligible.insert(requested)
        }
        return eligible
    }
}
