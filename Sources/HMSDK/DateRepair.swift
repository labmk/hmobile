import Foundation
import ImageIO

/// The one-off "Fix dates" pass (hmobile#193): photos sent before contract
/// 1.55 went without `taken`, so the ones whose file carries no date of their own were dated by
/// their upload in hmfoto. A duplicate ingest carrying `taken` fills a missing date and changes
/// nothing else (spec §11), so the pass resends exactly those, and only those: the same bytes HMC
/// already holds live (so the answer is a duplicate, never a new item), with no EXIF
/// `DateTimeOriginal` (a file with one is dated by it, and `taken` would be ignored anyway).
public enum DateRepair {
    public enum Decision: Sendable, Equatable {
        /// Resend with `taken`.
        case send
        /// The file is dated (and placed) by its own EXIF; nothing to fix.
        case ownDate
        /// HMC holds no live copy of these bytes (edited since, taken back): a send would add a
        /// new item, which a date fix must never do.
        case notOnHMC
    }

    /// The items each content was filed as: `sha256` → the `uri` of every receipt that still
    /// counts as live (delivered, or a duplicate naming its item). The upload index says
    /// `live` from HMC's receipts alone, and an item deleted inside the app leaves its receipt
    /// as it was, so a resend of it is taken as new (0.92.0 on mkphone, 2026-11-20: 50 photos
    /// added back to hmfoto). The pass resolves these before it sends.
    public static func items(_ receipts: [Receipt]) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for r in receipts where r.result == .delivered || r.result == .duplicate {
            guard let sha = r.sha256, let uri = r.uri else { continue }
            out[sha, default: []].insert(uri)
        }
        return out
    }

    /// What to do with one exported original. `live` is the sha256 of every live upload on HMC.
    public static func decide(file: URL, live: Set<String>) throws(HMError) -> Decision {
        try decide(file: file, live: live, date: true, place: false, overwrite: false)
    }

    /// Fix metadata with contract 1.56 (hmobile#193): `date` and `place` say what this pass would
    /// send for the file. Without `overwrite` the app keeps the file's own EXIF date and GPS, so a
    /// file that has every value sent has nothing to fix; with it, every live file is sent.
    public static func decide(file: URL, live: Set<String>, date: Bool, place: Bool, overwrite: Bool) throws(HMError) -> Decision {
        guard live.contains(try UploadQueue.sha256(file)) else { return .notOnHMC }
        guard date || place else { return .ownDate }
        if overwrite { return .send }
        if date && !hasOwnDate(file) { return .send }
        if place && !hasOwnPlace(file) { return .send }
        return .ownDate
    }

    /// Whether the image carries EXIF GPS coordinates, the place hmedia files a photo by.
    public static func hasOwnPlace(_ file: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] else { return false }
        return gps[kCGImagePropertyGPSLatitude] != nil && gps[kCGImagePropertyGPSLongitude] != nil
    }

    /// The sha256 of every live row in HMC's upload index. A row from before 1.11 has no
    /// `result` and counts as live, as the index treats it.
    public static func live(_ rows: [IndexRow]) -> Set<String> {
        Set(rows.filter { $0.result == nil || $0.result == "live" }.map(\.sha256))
    }

    /// Whether the image carries EXIF `DateTimeOriginal`, the date hmedia files a photo by.
    /// A file ImageIO cannot read has none.
    public static func hasOwnDate(_ file: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return false }
        return !date.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
