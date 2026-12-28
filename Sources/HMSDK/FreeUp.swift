import Foundation

/// Which photos *Free up space* may delete from the phone (hmobile#41, docs/architecture.md).
/// Pure, so it is tested without Photos: the app describes each asset, this decides.
public enum FreeUp {
    /// What the app knows about an asset before it exports anything.
    public struct Asset: Sendable, Equatable {
        public var created: Date?
        public var video: Bool
        public var favorite: Bool
        public var inKeptAlbum: Bool

        public init(created: Date?, video: Bool, favorite: Bool = false, inKeptAlbum: Bool = false) {
            self.created = created; self.video = video; self.favorite = favorite; self.inKeptAlbum = inKeptAlbum
        }
    }

    public struct Filter: Sendable, Equatable {
        /// Only assets created before this go; nil, any date.
        public var before: Date?
        public var keepFavorites = true
        public var keepPhotos = false
        public var keepVideos = false

        public init(before: Date? = nil, keepFavorites: Bool = true, keepPhotos: Bool = false, keepVideos: Bool = false) {
            self.before = before; self.keepFavorites = keepFavorites
            self.keepPhotos = keepPhotos; self.keepVideos = keepVideos
        }
    }

    /// Why an asset stays, in the order the review lists them.
    public enum Kept: String, Sendable, CaseIterable, Comparable {
        case newer, favorite, album, photo, video
        /// The original is not on this phone (iCloud keeps it): deleting frees nothing here.
        case notLocal
        /// Its content is not among HMC's live uploads, or the size differs.
        case unconfirmed
        /// A Live Photo whose motion (or edited motion) is not on HMC yet.
        case live
        /// An edit whose rendering is not on HMC yet, or was edited again after it went.
        case edited

        public static func < (a: Kept, b: Kept) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }
    }

    /// The reason an asset stays before its content is looked at; nil, it is worth exporting.
    public static func keep(_ a: Asset, _ f: Filter) -> Kept? {
        if let before = f.before, (a.created ?? .distantFuture) >= before { return .newer }
        if f.keepFavorites && a.favorite { return .favorite }
        if a.inKeptAlbum { return .album }
        if a.video ? f.keepVideos : f.keepPhotos { return a.video ? .video : .photo }
        return nil
    }

    /// HMC's live uploads by content: `bytes` nil where HMC has no size (rows from before 1.11).
    /// A row taken back (`result` other than `live`) proves nothing.
    public static func held(_ rows: [IndexRow]) -> [String: Int?] {
        var out: [String: Int?] = [:]
        for r in rows where r.result == nil || r.result == "live" { out[r.sha256] = r.bytes }
        return out
    }

    /// The exported original confirms the asset: its hash is a live upload and, where HMC knows
    /// the size, the size is the same.
    public static func confirms(_ held: [String: Int?], sha256: String, bytes: Int) -> Bool {
        guard let known = held[sha256] else { return false }
        return known.map { $0 == bytes } ?? true
    }

    /// An asset's parts as read from the phone (nil: not readable without network) against HMC:
    /// nil when every part is a live upload, else why it stays. The original decides first.
    public static func check(_ held: [String: Int?], parts: [PhotoPart: (sha256: String, bytes: Int)?],
                             expected: [PhotoPart] = [.main]) -> Kept? {
        func ok(_ p: PhotoPart) -> Bool {
            guard case let x?? = parts[p] else { return false }
            return confirms(held, sha256: x.sha256, bytes: x.bytes)
        }
        if case nil? = parts[.main] { return .notLocal }
        if !ok(.main) { return .unconfirmed }
        for p in Set(expected).union(parts.keys).sorted() where p != .main && !ok(p) { return p == .edit ? .edited : .live }
        return nil
    }
}
