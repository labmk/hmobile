import Foundation

public struct PhotoCorrectionMark: Codable, Equatable, Sendable {
    public let uri: String
    public let corrected: String

    public init(uri: String, corrected: String) {
        self.uri = uri; self.corrected = corrected
    }
}

public struct PhotoCorrectionSource: Equatable, Sendable {
    public let local: String
    public let originalDigest: String
}

public enum PhotoCorrectionEdit: Equatable, Sendable {
    case absent, original, otherEdit, correction(PhotoCorrectionMark)
}

public protocol PhotoCorrectionLibrary: Sendable {
    func correctionEdit(_ asset: String) async throws -> PhotoCorrectionEdit
    func writeCorrection(_ png: Data, for asset: String, originalDigest: String,
                         mark: PhotoCorrectionMark, replacing expected: PhotoCorrectionEdit,
                         allowWrite: @Sendable () async -> Bool) async throws
    func revertCorrection(_ asset: String, matching mark: PhotoCorrectionMark,
                          allowWrite: @Sendable () async -> Bool) async throws -> Bool
}

public struct PhotoCorrectionResult: Sendable {
    public var written = 0
    public var reverted = 0
    public var leftAlone = 0
    public var changed = false
    public var notice: String?
}

private struct PhotoCorrectionLedger: Codable {
    struct Active: Codable, Equatable {
        let local: String
        let mark: PhotoCorrectionMark
    }

    var cursor = 0
    var pending: [String: PhotoVersion] = [:]
    var active: [String: Active] = [:]
    var submitted: [String: Active] = [:]
}

/// The account upload directory is scoped to the complete HMC origin and account.
/// Cursor and write intent are persisted before Photos can change.
public actor PhotoCorrectionStore {
    private static let key = "photo-corrections.json"
    private let disk: CarriedDisk
    private var running = false

    public init(directory: URL) { disk = CarriedDisk(directory: directory) }

    public nonisolated static func heldAssets(in directory: URL) throws -> Set<String> {
        let ledger = try CarriedDisk(directory: directory).read(PhotoCorrectionLedger.self, key)
        return Set((ledger?.active.values.map(\.local) ?? []) + (ledger?.submitted.values.map(\.local) ?? []))
    }

    public func synchronize(app: AppClient, declaration: PhotoSyncDeclaration, sources: [String: PhotoCorrectionSource],
                            library: any PhotoCorrectionLibrary,
                            current: @Sendable () async -> Bool) async throws -> PhotoCorrectionResult {
        guard !running else { return PhotoCorrectionResult() }
        running = true
        defer { running = false }
        var state = try disk.read(PhotoCorrectionLedger.self, Self.key) ?? PhotoCorrectionLedger()
        var more = true
        for _ in 0..<5 {
            guard await current() else { throw CancellationError() }
            let page = try await app.photoVersions(after: state.cursor, using: declaration)
            var latest = state.cursor
            for version in page.versions {
                guard version.id > latest, ItemURI(version.uri) != nil, photoDigest(version.sha256),
                      photoSyncDate(version.at) != nil, version.corrected.map(photoDigest) ?? true else {
                    throw CarriedError.protocolViolation("Invalid photo version feed")
                }
                latest = version.id
                if sources[version.uri]?.originalDigest == version.sha256 {
                    state.pending[version.uri] = version
                }
            }
            if let next = page.next, next != String(latest) || latest <= state.cursor {
                throw CarriedError.protocolViolation("Photo version cursor did not advance")
            }
            if latest != state.cursor {
                state.cursor = latest
                try disk.write(state, Self.key)
            }
            more = page.next != nil
            if !more { break }
        }
        var result = PhotoCorrectionResult()
        // Finish the walk first so two revisions of the same item are never
        // applied in the wrong order across separate pages.
        guard !more else { return result }
        for uri in state.pending.keys.sorted() {
            try Task.checkCancellation()
            guard await current() else { throw CancellationError() }
            guard let version = state.pending[uri], let source = sources[uri], source.originalDigest == version.sha256 else {
                state.pending[uri] = nil
                state.submitted[uri] = nil
                try disk.write(state, Self.key)
                continue
            }
            let edit: PhotoCorrectionEdit
            do {
                edit = try await library.correctionEdit(source.local)
            } catch CarriedError.unavailable {
                result.notice = translated("A photo is unavailable on this iPhone. The correction will be checked again.")
                continue
            }
            if let intent = state.submitted[uri] {
                // A restart between PhotoKit's commit and our last write is
                // reconciled using the mark on the asset, never by repeating it.
                if intent.local == source.local, edit == .correction(intent.mark) { state.active[uri] = intent }
                else { result.leftAlone += 1 }
                state.submitted[uri] = nil
                if version.corrected == intent.mark.corrected {
                    state.pending[uri] = nil
                    try disk.write(state, Self.key)
                    continue
                }
                try disk.write(state, Self.key)
            }
            let active = state.active[uri]
            if let digest = version.corrected {
                let mark = PhotoCorrectionMark(uri: uri, corrected: digest)
                if edit == .correction(mark), state.active[uri]?.mark == mark {
                    state.pending[uri] = nil
                } else if edit == .original || (active?.local == source.local && active.map { edit == .correction($0.mark) } == true) {
                    switch try await app.photoVersionImage(uri: uri, corrected: digest, using: declaration) {
                    case .changed:
                        result.changed = true
                        continue
                    case .png(let png):
                        guard await current() else { throw CancellationError() }
                        let intent = PhotoCorrectionLedger.Active(local: source.local, mark: mark)
                        state.submitted[uri] = intent
                        try disk.write(state, Self.key)
                        do {
                            try await library.writeCorrection(png, for: source.local, originalDigest: source.originalDigest,
                                                              mark: mark, replacing: edit, allowWrite: current)
                            state.active[uri] = intent
                            result.written += 1
                        } catch AlbumMutationError.refused(let reason) {
                            result.leftAlone += 1
                            result.notice = reason
                        }
                        state.submitted[uri] = nil
                        state.pending[uri] = nil
                    }
                } else {
                    result.leftAlone += 1
                    state.pending[uri] = nil
                }
            } else {
                if let active, active.local == source.local, edit == .correction(active.mark) {
                    guard await current() else { throw CancellationError() }
                    if try await library.revertCorrection(source.local, matching: active.mark, allowWrite: current) {
                        result.reverted += 1
                    } else { result.leftAlone += 1 }
                }
                state.active[uri] = nil
                state.pending[uri] = nil
            }
            try disk.write(state, Self.key)
        }
        return result
    }
}

extension UploadQueue {
    public func photoCorrectionSources() async throws -> [String: PhotoCorrectionSource] {
        let parts = try await cleanupReceipts()
        var candidates: [String: [PhotoCorrectionSource]] = [:]
        for (local, proof) in parts {
            guard let main = proof[.main], main.count == 1, let original = main.first else { continue }
            candidates[original.uri, default: []].append(.init(local: local, originalDigest: original.sha256))
        }
        return candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
    }
}
