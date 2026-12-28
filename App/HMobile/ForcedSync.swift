import HMSDK
import Observation
import HMSDK
import UIKit

/// Forced sync (App settings › Uploads): while the phone is on Wi-Fi, plugged in and HMobile is
/// open, photo sync stops waiting for iOS and walks the whole chosen library, keeping the queue
/// full and more uploads running at once, until everything is on HMC. Any condition lost and it
/// falls back to the ordinary trickle (`PhotoSync.low`), so a phone on LTE or battery never
/// spends either on it. The screen stays on while it runs, because a locked phone suspends the
/// app and the foreground is the only place iOS starts uploads at once (UploadQueue.handOff).
@MainActor @Observable
final class ForcedSync {
    static let key = "hmForcedSync"
    /// Queue depth and running uploads while forced; the trickle keeps `PhotoSync.low` and 3.
    static let low = 60, slots = 8
    /// Seconds between passes while running, and between rescans once all is sent.
    static let tick: Double = 10, rescan: Double = 300

    enum State: Equatable {
        case off
        /// On, but held back: the conditions not met, in words ("Wi-Fi, power").
        case waiting(String)
        case running(Int)
        case done
    }

    private(set) var on = UserDefaults.standard.bool(forKey: key)
    private(set) var state: State = .off
    private let photos: PhotoSync
    private let uploads: Uploads
    private var active = false
    private var loop: Task<Void, Never>?

    init(photos: PhotoSync, uploads: Uploads) {
        self.photos = photos
        self.uploads = uploads
        UIDevice.current.isBatteryMonitoringEnabled = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        nc.addObserver(forName: Net.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
    }

    func set(_ value: Bool) {
        on = value
        UserDefaults.standard.set(value, forKey: Self.key)
        UploadLog.write("forced sync: \(value ? "on" : "off")")
        evaluate()
    }

    /// The scene's phase: forced sync runs only while HMobile is on the screen.
    func setActive(_ value: Bool) {
        active = value
        evaluate()
    }

    /// What holds forced sync back now; empty when it may run.
    var missing: [String] {
        var out: [String] = []
        #if DEBUG
        // `-hmForcedSyncPlugged`: the simulator reports no battery and a Mac's path; take Wi-Fi
        // and power as met so the loop itself can be checked there.
        let plugged = ProcessInfo.processInfo.arguments.contains("-hmForcedSyncPlugged")
        #else
        let plugged = false
        #endif
        if !plugged, Net.shared.unmetered != true { out.append(translated("Wi-Fi")) }
        if !plugged, ![.charging, .full].contains(UIDevice.current.batteryState) { out.append("power") }
        if !active { out.append(translated("HMobile open")) }
        // The pause button wins: nothing is sent while paused, so forced sync must not claim to run.
        if uploads.snapshot?.paused == true { out.append(translated("uploads resumed")) }
        return out
    }

    private func evaluate() {
        let missing = missing
        guard on, photos.enabled, uploads.queue != nil else { stop(.off); return }
        guard missing.isEmpty else { stop(.waiting(missing.joined(separator: ", "))); return }
        guard loop == nil else { return }
        UploadLog.write("forced sync: running")
        photos.forced = true
        uploads.drainBelow = Self.low
        ScreenAwake.hold("forced sync")
        state = .running(uploads.waiting)
        loop = Task { [weak self] in await self?.run() }
    }

    private func stop(_ next: State) {
        if loop != nil {
            loop?.cancel()
            loop = nil
            UploadLog.write("forced sync: stopped (\(Self.text(next)))")
        }
        photos.forced = false
        uploads.drainBelow = PhotoSync.low
        ScreenAwake.release("forced sync")
        state = next
    }

    /// Passes until cancelled: stage what is new, give iOS `slots` uploads, wait a tick. Once the
    /// library is exhausted and nothing waits, it rests and looks again every `rescan` (a new
    /// photo comes through the library observer sooner).
    private func run() async {
        var rested = Date.distantPast
        while !Task.isCancelled {
            if photos.exhausted, Date().timeIntervalSince(rested) >= Self.rescan {
                photos.exhausted = false
                rested = Date()
            }
            await photos.run(pump: false)
            await uploads.queue?.handOff(Self.slots)
            let waiting = uploads.waiting
            state = photos.exhausted && waiting == 0 ? .done : .running(waiting)
            if state == .done { await uploads.reportPhotoRun(kind: .force) }
            try? await Task.sleep(for: .seconds(Self.tick))
        }
    }

    static func text(_ s: State) -> String {
        switch s {
        case .off: "off"
        case .waiting(let why): translated("waits for \(why)")
        case .running(let n): n > 0 ? translated("running, \(n) waiting") : translated("running")
        case .done: translated("all sent")
        }
    }
}

/// The screen stays on while any holder wants it (Fix metadata, forced sync): one releasing
/// must not let the screen lock under the other.
@MainActor enum ScreenAwake {
    private static var holders: Set<String> = []

    static func hold(_ who: String) {
        holders.insert(who)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    static func release(_ who: String) {
        holders.remove(who)
        UIApplication.shared.isIdleTimerDisabled = !holders.isEmpty
    }
}
