import Foundation

/// The files one photo-library asset is uploaded as (hmobile#41, docs/architecture.md):
/// a Live Photo's motion and an edit's rendering go beside the original, so the phone's copy can
/// be deleted without losing them. The part rides on the asset's key and wire source as
/// `#<part>`; `main` keeps the bare key, as every upload before 0.27 did.
public enum PhotoPart: String, Codable, Sendable, CaseIterable, Comparable {
    case main, motion, edit
    case editMotion = "edit-motion"

    /// The parts an asset has, from what Photos says about it without reading its resources.
    public static func expected(live: Bool, edited: Bool) -> [PhotoPart] {
        var out: [PhotoPart] = [.main]
        if live { out.append(.motion) }
        if edited { out.append(.edit) }
        if live && edited { out.append(.editMotion) }
        return out
    }

    /// `base` plus this part's suffix.
    public func key(_ base: String) -> String { self == .main ? base : base + "#" + rawValue }

    /// A key or source back into its base and part. An unknown suffix is not ours and stays in
    /// the base, read as `main`.
    public static func split(_ s: String) -> (base: String, part: PhotoPart) {
        guard let i = s.lastIndex(of: "#"), let p = PhotoPart(rawValue: String(s[s.index(after: i)...])),
              p != .main else { return (s, .main) }
        return (String(s[..<i]), p)
    }

    /// The name an edit goes as: the original's base with `-edited`, the rendering's extension.
    public static func editedName(original: String, rendered: String) -> String {
        let base = (original as NSString).deletingPathExtension
        let ext = (rendered as NSString).pathExtension
        return base + "-edited" + (ext.isEmpty ? "" : "." + ext)
    }

    public static func < (a: PhotoPart, b: PhotoPart) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}
