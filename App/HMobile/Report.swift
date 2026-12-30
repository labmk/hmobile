import BackgroundTasks
import CoreTransferable
import Foundation
import HMSDK
import OSLog
import Photos
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// The diagnostic report of advanced mode: one text file with everything the app can collect
/// about itself, built when shared. Unlike the upload log it carries file names and addresses;
/// Settings says so next to the button.
struct Report: Transferable, Sendable {
    let session: Session
    let uploads: Uploads
    let photos: PhotoSync

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { r in SentTransferredFile(await r.build()) }
    }

    @MainActor func build() async -> URL {
        var out: [String] = []
        func section(_ title: String, _ lines: [String]) {
            out.append("")
            out.append("== \(title) ==")
            out.append(contentsOf: lines)
        }
        let started = Date()
        out.append("HMobile diagnostic report, \(Build.version), \(started.formatted(.iso8601))")

        section("Device", device())
        section("Environment", [Telemetry.environment()])
        section("Session", await sessionLines())
        section("Settings and permissions", await permissions())
        section("Queue", await queueLines())
        section("Background sessions", await transportLines())
        section("Scheduled background work", await BGTaskScheduler.shared.pendingTaskRequests().map {
            "\($0.identifier) earliest \($0.earliestBeginDate?.formatted(.iso8601) ?? "-")"
                + (($0 as? BGProcessingTaskRequest).map { " network \($0.requiresNetworkConnectivity) power \($0.requiresExternalPower)" } ?? "")
        })
        section("Files", files())
        section("Defaults", defaults())
        section("iOS diagnostics (MetricKit)", diagnostics())
        section("Process log, last 30 minutes", await processLog())
        section("Upload log", uploadLog())
        out.append("")
        out.append("built in \(String(format: "%.1fs", Date().timeIntervalSince(started)))")

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hmobile-report-\(Build.version.prefix { $0 != " " })-\(Int(started.timeIntervalSince1970)).txt")
        try? Data(out.joined(separator: "\n").utf8).write(to: url, options: .atomic)
        return url
    }

    @MainActor private func device() -> [String] {
        var u = utsname()
        uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let p = ProcessInfo.processInfo
        let d = UIDevice.current
        return [
            "model \(model) (\(d.model)), \(d.systemName) \(d.systemVersion)",
            "memory \(p.physicalMemory / 1_000_000) MB, \(p.activeProcessorCount) cores, up \(Int(p.systemUptime / 60)) min",
            "locale \(Locale.current.identifier), time zone \(TimeZone.current.identifier)",
            "bundle \(Bundle.main.bundleIdentifier ?? "-"), app group \(Shared.appGroup), container \(Shared.container != nil)",
            "app state \(["active", "inactive", "background"][min(UIApplication.shared.applicationState.rawValue, 2)])",
        ]
    }

    @MainActor private func sessionLines() async -> [String] {
        guard let client = session.server else { return ["server address not set"] }
        var lines = ["origin \(client.origin.absoluteString), state \(session.state), last user \(Shared.lastUser ?? "-")",
                     "refresh token stored \(await client.isSignedIn)"]
        let t0 = Date()
        do {
            let me = try await client.me()
            lines.append("me \(me.sub), access token expires in \(me.exp - Int(Date().timeIntervalSince1970))s "
                         + "(\(String(format: "%.2fs", Date().timeIntervalSince(t0))))")
        } catch { lines.append("me failed: \(error)") }
        let t1 = Date()
        do {
            let h = try await client.home()
            lines.append("home in \(String(format: "%.2fs", Date().timeIntervalSince(t1))): \(h.apps.count) apps, \(h.links.count) links, "
                         + "me \(h.me.map { "\($0.handle) admin \($0.isAdmin)" } ?? "-"), "
                         + "upload \(h.upload.map { "max \($0.maxBytes) hmc \($0.hmcMaxBytes ?? -1) edge \($0.viaEdge ?? false)" } ?? "-")")
            for a in h.apps { lines.append("  app \(a.app) \(a.version) \(a.basePath) health \(a.health ?? "-")") }
        } catch { lines.append("home failed: \(error)") }
        let t2 = Date()
        var req = URLRequest(url: client.origin.appendingPathComponent("_hmc/healthz"))
        req.timeoutInterval = 10
        if let (d, r) = try? await URLSession.shared.data(for: req), let h = r as? HTTPURLResponse {
            let cf = h.value(forHTTPHeaderField: "CF-Ray").map { " cf-ray \($0)" } ?? " no CF-Ray (not via Cloudflare)"
            lines.append("healthz \(h.statusCode) \(String(decoding: d.prefix(40), as: UTF8.self)) in \(String(format: "%.2fs", Date().timeIntervalSince(t2)))\(cf)")
        } else { lines.append("healthz: no answer") }
        return lines
    }

    @MainActor private func permissions() async -> [String] {
        let n = await UNUserNotificationCenter.current().notificationSettings()
        let photo = ["not determined", "restricted", "denied", "authorized", "limited"]
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite).rawValue
        return [
            "advanced mode \(Telemetry.enabled)",
            "photos \(s < photo.count ? photo[s] : String(s)), albums chosen \(photos.albums.count), auto upload \(photos.enabled)",
            "notifications \(n.authorizationStatus.rawValue), badge \(n.badgeSetting.rawValue)",
        ]
    }

    @MainActor private func queueLines() async -> [String] {
        guard let q = uploads.queue else { return ["no queue (signed out)"] }
        let s = await q.snapshot
        var counts: [String: Int] = [:]
        for e in s.entries { counts[e.state.rawValue, default: 0] += 1 }
        return ["directory \(q.directory.path)",
                "paused \(await q.paused), limit \(await q.uploadLimit.map(String.init) ?? "none"), "
                    + counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "),
                "progress " + s.progress.map { "\($0.key.prefix(8)) \(Int($0.value * 100))%" }.joined(separator: ", ")]
            + (await q.describe())
    }

    @MainActor private func transportLines() async -> [String] {
        var lines: [String] = []
        for t in [Uploads.transport, Uploads.largeTransport, Uploads.shareTransport] { lines += await t.describe() }
        return lines.isEmpty ? ["no tasks"] : lines
    }

    /// Every file under the App Group and Application Support, with its size and age: staged
    /// copies, bodies, inbox, ledger.
    @MainActor private func files() -> [String] {
        var lines: [String] = []
        let fm = FileManager.default
        for root in [Shared.container, URL.applicationSupportDirectory, fm.temporaryDirectory].compactMap({ $0 }) {
            var total = 0, count = 0
            let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
            var listed: [String] = []
            while let u = e?.nextObject() as? URL {
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
                if v?.isDirectory == true { continue }
                let size = v?.fileSize ?? 0
                total += size; count += 1
                if listed.count < 400 {
                    let rel = u.path.replacingOccurrences(of: root.path, with: "")
                    listed.append("  \(rel) \(size) \(v?.contentModificationDate?.formatted(.iso8601) ?? "")")
                }
            }
            lines.append("\(root.path): \(count) files, \(total) bytes")
            lines += listed
        }
        return lines
    }

    @MainActor private func defaults() -> [String] {
        let app = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("hm") }
        // A suite's dictionary includes the global domain; only the app's own keys.
        let shared = Shared.defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("hm") || $0.key == Shared.userKey }
        return (app.map { "app \($0.key) = \($0.value)" } + shared.map { "group \($0.key) = \($0.value)" }).sorted()
    }

    @MainActor private func diagnostics() -> [String] {
        let fm = FileManager.default
        let all = ((try? fm.contentsOfDirectory(at: Diagnostics.directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .sorted { Self.modified($0) > Self.modified($1) }
        guard !all.isEmpty else { return ["none delivered yet (iOS sends them about once a day)"] }
        return all.flatMap { u in ["-- \(u.lastPathComponent)", String(decoding: (try? Data(contentsOf: u)) ?? Data(), as: UTF8.self)] }
    }

    /// What this process logged through OSLog (the app, CFNetwork in-process, WebKit), newest
    /// 3000 entries. iOS lets an app read its own process only.
    @MainActor private func processLog() async -> [String] {
        await Task.detached(priority: .utility) {
            guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return ["log store unavailable"] }
            let since = store.position(date: Date().addingTimeInterval(-1800))
            guard let all = try? store.getEntries(at: since) else { return ["log unreadable"] }
            let f = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
            var lines: [String] = []
            for case let e as OSLogEntryLog in all {
                lines.append("\(e.date.formatted(f)) \(e.subsystem)/\(e.category) \(e.composedMessage)")
            }
            return Array(lines.suffix(3000))
        }.value
    }

    @MainActor private func uploadLog() -> [String] {
        [UploadLog.previous, UploadLog.current].map { String(decoding: (try? Data(contentsOf: $0)) ?? Data(), as: UTF8.self) }
    }

    nonisolated static func modified(_ u: URL) -> Date {
        (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    nonisolated static func freeDisk() -> String {
        let v = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let free = v?.volumeAvailableCapacityForImportantUsage.map { "\($0 / 1_000_000_000) GB" } ?? "?"
        let total = v?.volumeTotalCapacity.map { "\($0 / 1_000_000_000) GB" } ?? "?"
        return "\(free) of \(total)"
    }
}
