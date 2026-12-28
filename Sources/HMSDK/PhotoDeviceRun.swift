import Foundation

public enum PhotoRunKind: String, Codable, Sendable {
    case sync, force, check
}

public struct PhotoDeviceRun: Codable, Equatable, Sendable {
    public let kind: PhotoRunKind
    let finished: Date
    let counts: PhotoRunCounts

    public var report: JSONValue {
        .object(["kind": .string(kind.rawValue), "finished": .string(finished.formatted(.iso8601)),
                 "uploaded": .number(Double(counts.uploaded)), "deleted": .number(Double(counts.deleted)),
                 "freed": .number(Double(counts.freed)), "freed_bytes": .number(Double(counts.freedBytes)),
                 "failed": .number(Double(counts.failed))])
    }
}

struct PhotoRunCounts: Codable, Equatable, Sendable {
    var uploaded = 0
    var deleted = 0
    var freed = 0
    var freedBytes = 0
    var failed = 0
}

extension DeviceDeleteJournal {
    mutating func countPhotoWork(_ update: (inout PhotoRunCounts) -> Void) {
        var counts = photoRunCounts ?? PhotoRunCounts()
        update(&counts)
        photoRunCounts = counts
    }
}

public struct PhotoReceiptStates: Equatable, Sendable {
    public let freed: Set<String>
    public let binned: Set<String>

    public init(freed: Set<String> = [], binned: Set<String> = []) {
        self.freed = freed
        self.binned = binned
    }
}

extension AppClient {
    public func binnedPhotoURIs(using declaration: PhotoSyncDeclaration) async throws(HMError) -> Set<String> {
        var after: Int?, held: Set<String> = []
        repeat {
            let page = try await binnedPhotos(after: after, limit: 500, using: declaration)
            guard case .array(let items)? = page["items"] else { throw .decoding("Incomplete HMFoto bin page") }
            for item in items {
                guard let uri = item["uri"]?.string, ItemURI(uri)?.app == "hmfoto" else { throw .decoding("Invalid HMFoto bin entry") }
                held.insert(uri)
            }
            if let next = page["next"], next != .null {
                guard let cursor = next.string.flatMap(Int.init), cursor > (after ?? 0) else {
                    throw .decoding("HMFoto bin cursor did not advance")
                }
                after = cursor
            } else {
                after = nil
            }
        } while after != nil
        return held
    }
}
