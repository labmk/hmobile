import Foundation
import HMSDK
import MetricKit
import Network
import UIKit

/// Advanced mode (for the test period): every upload's timings, token,
/// network, headers and errors go into the upload log, and Settings offers a diagnostic report
/// with everything the app can collect. Off, the log keeps its short lines. The switch is in the
/// App Group so the share extension's process would see the same setting.
enum Telemetry {
    static let key = "hmAdvanced"

    static var enabled: Bool { Shared.defaults.bool(forKey: key) }

    @MainActor static func set(_ on: Bool) {
        Shared.defaults.set(on, forKey: key)
        UploadLog.write("advanced mode \(on ? "on" : "off")")
        apply()
        if on { trace("environment \(environment())") }
    }

    /// A detailed line, written only in advanced mode.
    @Sendable static func trace(_ line: String) {
        guard enabled else { return }
        UploadLog.write("· " + line)
    }

    /// Operation diagnostics record status categories, never server bodies or authorization values.
    static func operationFailure(_ error: HMError) -> String {
        switch error {
        case .http(let status, _): "HTTP \(status)"
        case .forbidden: "HTTP 403"
        case .unauthenticated: "HTTP 401"
        case .transport: "transport"
        case .decoding: "decode"
        case .contract: "contract"
        }
    }

    /// The transports' own trace follows the switch.
    static func apply() {
        let f: (@Sendable (String) -> Void)? = enabled ? trace : nil
        for t in [Uploads.transport, Uploads.largeTransport, Uploads.shareTransport] { t.setTrace(f) }
    }

    /// Power, heat, battery, storage and the network in one line.
    @MainActor static func environment() -> String {
        let p = ProcessInfo.processInfo
        let d = UIDevice.current
        d.isBatteryMonitoringEnabled = true
        let battery = d.batteryLevel < 0 ? "?" : "\(Int(d.batteryLevel * 100))%"
        let state = ["unknown", "unplugged", "charging", "full"][min(d.batteryState.rawValue, 3)]
        let thermal = ["nominal", "fair", "serious", "critical"][min(p.thermalState.rawValue, 3)]
        let refresh = ["restricted", "denied", "available"][min(UIApplication.shared.backgroundRefreshStatus.rawValue, 2)]
        return "battery \(battery) \(state), low power \(p.isLowPowerModeEnabled), thermal \(thermal), "
            + "background refresh \(refresh), free disk \(Report.freeDisk()), memory available \(os_proc_available_memory() / 1_000_000) MB, "
            + "net \(Net.shared.describe)"
    }
}

/// The network path, watched from launch: every change is a log line (a switch from Wi-Fi to
/// cellular moves an upload from the LAN to Cloudflare's edge, and its limit with it).
final class Net: @unchecked Sendable {
    static let shared = Net()
    static let changed = Notification.Name("hmobile.networkPathChanged")
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var path: NWPath?
    /// Called on the main actor after each change.
    var onChange: (@MainActor () -> Void)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            let before = self.lock.withLock { () -> String in defer { self.path = p }; return self.path.map(Self.text) ?? "" }
            let now = Self.text(p)
            guard now != before else { return }
            UploadLog.write("net: \(now)")
            Task { @MainActor in
                self.onChange?()
                NotificationCenter.default.post(name: Self.changed, object: nil)
            }
        }
        monitor.start(queue: DispatchQueue(label: "hmobile.net"))
    }

    /// A path can rule out connectivity; a satisfied path does not prove HMC answers.
    var available: Bool? { lock.withLock { path.map { $0.status == .satisfied } } }
    /// Up over Wi-Fi or a wire, and neither expensive (a hotspot) nor Low Data Mode: forced sync
    /// may send a whole library over it.
    var unmetered: Bool? {
        lock.withLock {
            path.map { p in p.status == .satisfied && !p.isExpensive && !p.isConstrained
                && (p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet)) }
        }
    }
    var describe: String { lock.withLock { path.map(Self.text) ?? "unknown" } }

    static func text(_ p: NWPath) -> String {
        let status = ["satisfied": "up", "unsatisfied": "down", "requiresConnection": "needs connection"]["\(p.status)"] ?? "\(p.status)"
        var kinds: [String] = []
        for (t, n) in [(NWInterface.InterfaceType.wifi, "wifi"), (.cellular, "cellular"), (.wiredEthernet, "wired"), (.loopback, "loopback"), (.other, "other")]
        where p.usesInterfaceType(t) { kinds.append(n) }
        var flags: [String] = []
        if p.isExpensive { flags.append("expensive") }
        if p.isConstrained { flags.append("constrained") }
        if p.supportsIPv4 { flags.append("ipv4") }
        if p.supportsIPv6 { flags.append("ipv6") }
        if p.supportsDNS { flags.append("dns") }
        return "\(status) \(kinds.joined(separator: "+")) [\(flags.joined(separator: ","))]"
            + (p.unsatisfiedReason == .notAvailable ? "" : " reason \(p.unsatisfiedReason)")
    }
}

/// MetricKit's crash, hang and energy reports, kept as iOS delivers them (about daily, and the
/// past ones on first subscribe), for the diagnostic report.
final class Diagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Diagnostics()
    static var directory: URL { UploadLog.directory.appendingPathComponent("diagnostics") }

    func start() {
        MXMetricManager.shared.add(self)
        keep(MXMetricManager.shared.pastDiagnosticPayloads.map { ("diagnostic", $0.jsonRepresentation()) })
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        keep(payloads.map { ("metrics", $0.jsonRepresentation()) })
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        UploadLog.write("diagnostics: \(payloads.count) report(s) from iOS")
        keep(payloads.map { ("diagnostic", $0.jsonRepresentation()) })
    }

    private func keep(_ items: [(String, Data)]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        for (kind, data) in items {
            let name = "\(kind)-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4)).json"
            try? data.write(to: Self.directory.appendingPathComponent(name))
        }
        // The newest 20 are enough; older ones go.
        let all = ((try? fm.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .sorted { Report.modified($0) > Report.modified($1) }
        for u in all.dropFirst(20) { try? fm.removeItem(at: u) }
    }
}
