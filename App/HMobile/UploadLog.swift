import Foundation

/// The upload log: one timestamped line per queue event, app phase and background wake, in the
/// App Group, shared from the Uploads screen ("let me download logs").
/// No filenames or addresses, since the file leaves the phone. Past `limit` the file moves to
/// `uploads.1.log` and a new one starts; both are shared.
enum UploadLog {
    /// Larger in advanced mode, whose lines are many and long.
    static var limit: Int { Telemetry.enabled ? 4 << 20 : 512 * 1024 }
    private static let lock = NSLock()
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)

    static var directory: URL {
        (Shared.container ?? URL.applicationSupportDirectory).appendingPathComponent("Logs")
    }
    static var current: URL { directory.appendingPathComponent("uploads.log") }
    static var previous: URL { directory.appendingPathComponent("uploads.1.log") }

    @Sendable static func write(_ line: String) {
        lock.withLock {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let text = "\(Date().formatted(format)) \(line)\n"
            if let size = (try? fm.attributesOfItem(atPath: current.path)[.size] as? Int), size > limit {
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: current, to: previous)
            }
            guard let h = try? FileHandle(forWritingTo: current) else {
                try? Data(text.utf8).write(to: current)
                return
            }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(text.utf8))
        }
    }

    static func clear() {
        lock.withLock {
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.removeItem(at: current)
        }
        write("log cleared")
    }

    /// Both files as one, oldest first, for the share sheet.
    static func export() -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("hmobile-uploads-\(Build.version.prefix { $0 != " " }).log")
        var data = Data("HMobile \(Build.version)\n".utf8)
        lock.withLock {
            for u in [previous, current] { data.append((try? Data(contentsOf: u)) ?? Data()) }
        }
        try? data.write(to: out, options: .atomic)
        return out
    }
}
