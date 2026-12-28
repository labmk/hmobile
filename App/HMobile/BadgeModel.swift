import Foundation
import HMSDK
import Observation
import UIKit
import UserNotifications

/// One account owns one snapshot and one OS badge writer. OS failures never
/// suppress tile counts. Upload queue totals are separate from server badges.
@MainActor @Observable final class BadgeModel {
    struct Label { let text: String; let value: String; var updateAvailable = false }
    private(set) var snapshot: BadgeSnapshot?
    private(set) var stale = false
    private(set) var unavailable = false
    private(set) var reading = false
    private(set) var permissionDenied = false
    private var client: HMCClient?
    private var account: String?
    private var home: Home?
    private var expired: (@MainActor () -> Void)?
    private var generation = UUID()
    private var fetching: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var again = false
    private var iconWork: Task<Void, Never>?
    private var iconRevision: UInt64 = 0
    private var iconTarget = 0

    func attach(_ client: HMCClient, account: String, expired: @escaping @MainActor () -> Void) {
        guard self.client !== client || self.account != account else { return }
        clear()
        self.client = client; self.account = account; self.expired = expired
        watching = Task { [weak self] in
            for await _ in await client.activity.updates() {
                guard !Task.isCancelled, let self, self.client === client else { return }
                self.refresh(debounce: true)
            }
        }
    }
    func clear() {
        generation = UUID(); fetching?.cancel(); watching?.cancel()
        fetching = nil; watching = nil; again = false
        snapshot = nil; stale = false; unavailable = false; reading = false; home = nil
        client = nil; account = nil; expired = nil
        icon(0)
    }
    func acceptHome(_ home: Home) {
        self.home = home
        guard home.supportsBadges else {
            generation = UUID(); fetching?.cancel(); fetching = nil
            snapshot = nil; stale = false; unavailable = false; reading = false; icon(0)
            return
        }
        // Revoked tiles must not retain a count while the new snapshot is read.
        if let snapshot, !Set(snapshot.apps.map(\.app)).isSubset(of: Set(home.apps.map(\.app))) {
            self.snapshot = nil; stale = false; icon(0)
        }
        refresh()
    }
    func markNotCurrent() { if snapshot != nil { stale = true } }

    func refresh(debounce: Bool = false) {
        guard let client, home?.supportsBadges == true else { return }
        if fetching != nil { again = true; return }
        let token = generation
        fetching = Task { [weak self] in
            guard let self else { return }
            if debounce { try? await Task.sleep(for: .milliseconds(200)) }
            repeat {
                guard !Task.isCancelled, token == self.generation, self.client === client, let home = self.home else { return }
                self.again = false
                self.reading = true
                do throws(HMError) {
                    let value = try await client.badges(advertisedBy: home)
                    guard !Task.isCancelled, token == self.generation, self.client === client else { return }
                    self.snapshot = value; self.stale = false; self.unavailable = false
                    self.icon(value?.total ?? 0)
                } catch {
                    guard !Task.isCancelled, token == self.generation, self.client === client else { return }
                    switch error {
                    case .unauthenticated:
                        let expired = self.expired; self.clear(); expired?(); return
                    case .transport, .http(500...599, _):
                        self.stale = true; self.unavailable = true
                    default:
                        self.snapshot = nil; self.stale = false; self.unavailable = true; self.icon(0)
                    }
                }
            } while self.again
            guard token == self.generation else { return }
            self.reading = false
            self.fetching = nil
        }
    }

    func label(for entry: AppEntry, updates: Set<String> = [], connected: Bool = true) -> Label? {
        let update = updates.contains(entry.app)
        let marker = Label(text: "", value: translated("Update available"), updateAvailable: true)
        guard connected, home?.supportsBadges == true, !stale,
              let row = snapshot?.apps.first(where: { $0.app == entry.app }),
              row.state == .ok, row.count > 0 else { return update ? marker : nil }
        return Label(text: update && row.count == 1 ? "" : String(row.count),
                     value: (update ? translated("Update available") + ", " : "") + translated("\(row.count) waiting"), updateAvailable: update)
    }

    var currentSummary: String? {
        guard !stale, let snapshot, snapshot.complete, snapshot.total > 0 else { return nil }
        return translated("\(snapshot.total) waiting in apps and HMC")
    }

    var summary: String? {
        guard home?.supportsBadges == true else { return nil }
        guard let snapshot else { return unavailable ? translated("App and HMC counts unavailable") : nil }
        if !stale && snapshot.complete { return snapshot.total > 0 ? translated("\(snapshot.total) waiting in apps and HMC") : nil }
        return snapshot.total > 0 ? translated("\(snapshot.total) waiting in apps and HMC · not current") : translated("App and HMC waiting count unavailable")
    }

    /// A probe run asks for badge permission only when it tests that prompt (`-hmBadgePrompt`,
    /// BadgeChecks). Elsewhere the system alert appeared mid-check once a fixture had a count and
    /// took the next tap, so unrelated checks failed (hmobile#199, 2026-11-21).
    private static var mayAsk: Bool {
        let args = ProcessInfo.processInfo.arguments
        return !args.contains("-hmPinchProbe") || args.contains("-hmBadgePrompt")
    }

    /// Keep one serial OS writer across account changes. A late old completion
    /// is followed by the latest target, never allowed to overwrite it permanently.
    private func icon(_ count: Int) {
        iconTarget = count; iconRevision &+= 1
        guard iconWork == nil else { return }
        iconWork = Task { [weak self] in
            guard let self else { return }
            var delivered: UInt64 = 0
            while delivered != self.iconRevision {
                let revision = self.iconRevision
                let center = UNUserNotificationCenter.current()
                var settings = await center.notificationSettings()
                if settings.authorizationStatus == .notDetermined, self.iconTarget > 0,
                   UIApplication.shared.applicationState == .active, Self.mayAsk {
                    _ = try? await center.requestAuthorization(options: [.badge])
                    settings = await center.notificationSettings()
                }
                self.permissionDenied = settings.authorizationStatus == .denied || (settings.authorizationStatus != .notDetermined && settings.badgeSetting == .disabled)
                // iOS represents a number only; freshness is explicit inside Home.
                try? await center.setBadgeCount(self.iconTarget)
                delivered = revision
            }
            self.iconWork = nil
        }
    }
}
