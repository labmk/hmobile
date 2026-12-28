import Foundation

/// Which upload queue directory belongs to which HMC (hmobile#210).
///
/// Before 0.97 the directory was `Uploads/<host>/<user>`: scheme and port were dropped, so two
/// HMCs on one host (`http://127.0.0.1:8790` and `:8791`, or http and https) shared a ledger,
/// sources, the pause marker and share entries. Now the name carries the complete origin, and
/// each directory holds an `owner` file with the canonical origin it belongs to.
///
/// The common case keeps its name: `https` on the default port is named by the bare host, as
/// before, so the live HMC's queue on a phone needs no move at all.
public enum QueueOwner {
    static let marker = "owner"

    /// Lowercased scheme and host, the port only when it is not the scheme's default.
    public static func canonical(_ origin: URL) -> String {
        let scheme = (origin.scheme ?? "https").lowercased()
        let host = (origin.host() ?? "hmc").lowercased()
        let port = origin.port.flatMap { $0 == defaultPort(scheme) ? nil : $0 }
        return scheme + "://" + host + (port.map { ":\($0)" } ?? "")
    }

    /// The directory name: the bare host for `https` on its default port, otherwise
    /// `<scheme>-<host>-<port>` (port omitted when default). Never contains a `/` or `:`.
    public static func name(_ origin: URL) -> String {
        let scheme = (origin.scheme ?? "https").lowercased()
        let host = (origin.host() ?? "hmc").lowercased()
        let port = origin.port.flatMap { $0 == defaultPort(scheme) ? nil : $0 }
        if scheme == "https", port == nil { return host }
        return [scheme, host, port.map(String.init)].compactMap { $0 }.joined(separator: "-")
    }

    /// Makes `directory` (`<root>/<name>/<user>`) the queue of `origin` and returns it.
    ///
    /// - A directory stamped for `origin` is used as it is.
    /// - The pre-0.97 directory `<root>/<host>/<user>`, unstamped, is adopted only when
    ///   `lastOrigin` (the HMC this device was signed in to when it was written) is `origin`:
    ///   moved into `directory` if the names differ, then stamped. Anything else is ambiguous and
    ///   never adopted: it stays where it is, or, when it sits at `directory` itself, is set aside
    ///   as `<host>.legacy-<n>` untouched, so no file of another HMC is sent or shown.
    /// - A directory stamped for another origin is set aside the same way (it cannot happen with
    ///   the names above; it guards a hand-made or future layout).
    public static func claim(root: URL, origin: URL, user: String, lastOrigin: URL?) throws -> URL {
        let fm = FileManager.default
        let own = canonical(origin)
        let directory = root.appendingPathComponent(name(origin)).appendingPathComponent(user)
        let legacyName = (origin.host() ?? "hmc").lowercased()
        let legacy = root.appendingPathComponent(legacyName).appendingPathComponent(user)
        // By name, not URL: appendingPathComponent adds a trailing slash for a directory that exists.
        let inPlace = name(origin) == legacyName
        let adoptable = lastOrigin.map(canonical) == own

        if fm.fileExists(atPath: directory.path) {
            switch stamp(directory) {
            case own?: return directory
            case nil where adoptable && inPlace: try write(own, into: directory); return directory
            default: try setAside(directory, root: root)
            }
        }
        if !inPlace, adoptable, fm.fileExists(atPath: legacy.path), stamp(legacy) == nil {
            try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: legacy, to: directory)
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(own, into: directory)
        return directory
    }

    /// The canonical origin a directory is stamped for, nil when it carries no stamp.
    public static func stamp(_ directory: URL) -> String? {
        (try? String(contentsOf: directory.appendingPathComponent(marker), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func write(_ origin: String, into directory: URL) throws {
        try Data((origin + "\n").utf8).write(to: directory.appendingPathComponent(marker), options: .atomic)
    }

    private static func setAside(_ directory: URL, root: URL) throws {
        let fm = FileManager.default
        let parent = directory.deletingLastPathComponent()
        var n = 1
        var target: URL { root.appendingPathComponent(parent.lastPathComponent + ".legacy-\(n)").appendingPathComponent(directory.lastPathComponent) }
        while fm.fileExists(atPath: target.path) { n += 1 }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: directory, to: target)
    }

    private static func defaultPort(_ scheme: String) -> Int? {
        switch scheme { case "https": 443; case "http": 80; default: nil }
    }
}
