import BackgroundTasks
import HMSDK
import os
import SwiftUI
import WidgetKit

/// One foreground owner per verified session, not per screen. Sync includes unopened apps.
@Observable @MainActor final class CarriedLibrary {
    let account: String
    let origin: URL
    private let hmc: HMCClient
    private let root: URL
    private var launcher: CarriedLauncher?
    private var readers: [String: CarriedReader] = [:]
    private var opening: [CarriedIdentity: Task<CarriedReader, Error>] = [:]
    private static let launchLog = OSSignposter(subsystem: "com.arzumani.hmobile", category: "Startup")
    private var onlineOnly: [String: AppEntry] = [:]
    private var jobs: [String: Task<Void, Never>] = [:]
    private var reruns: Set<String> = []
    private var resetBackoff: Set<String> = []
    private var retryTimers: [String: Task<Void, Never>] = [:]
    var syncing: Bool { !jobs.isEmpty }
    var current: String? {
        home?.apps.first { jobs[$0.app] != nil }.map { $0.name ?? $0.app }
    }
    private var locked = false
    static var backgroundTask: String { Shared.appBundle + ".carried.sync" }
    private(set) var networkAvailable = Net.shared.available
    private var lastAttempt = Date.distantPast
    private var locationRequest = 0
    private(set) var home: Home? {
        didSet {
            let off = Set((home?.apps ?? []).map(identity).filter { CarriedRemoval.isRemoved(root: root, identity: $0) })
            if off != switchedOff { switchedOff = off }
        }
    }
    /// Copies the person removed from this phone: these apps work online until switched on again (hmobile#467).
    private var switchedOff: Set<CarriedIdentity> = []
    private(set) var location: HomeLocation?
    private(set) var statuses: [String: CarriedProgress] = [:]
    private(set) var error: String?
    private(set) var quietFailures: Set<String> = []
    private(set) var appErrors: [String: String] = [:]
    /// Apps whose tile carries the mark: failing for `markDelay` (hmobile#252, `FailureMarks`).
    private(set) var marked: Set<String> = []
    private var failures = FailureMarks()
    private var markWake: Task<Void, Never>?
    /// 180 s; probes pass `-hmCarriedMarkDelay 0` so a check does not wait three minutes.
    private var markDelay: TimeInterval {
        #if DEBUG
        if let v = UserDefaults.standard.object(forKey: "hmCarriedMarkDelay") as? Double { return v }
        if let s = UserDefaults.standard.string(forKey: "hmCarriedMarkDelay"), let v = Double(s) { return v }
        #endif
        return FailureMarks.delay
    }
    /// 30 s between unforced syncs; `scripts/places-probe` passes `-hmCarriedSyncGap 0`.
    private var syncGap: TimeInterval {
        #if DEBUG
        if let s = UserDefaults.standard.string(forKey: "hmCarriedSyncGap"), let v = Double(s) { return v }
        #endif
        return 30
    }
    private(set) var appRevisions = CarriedRevisions()
    private(set) var draftCounts: [String: Int] = [:]

    init(account: String, hmc: HMCClient) {
        self.account = account; self.hmc = hmc; origin = hmc.origin
        root = URL.applicationSupportDirectory.appendingPathComponent("Carried", isDirectory: true)
        do { launcher = try CarriedLauncher(root: root, origin: origin, account: account) }
        catch { self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription }
    }
    func restoreLauncher() async {
        let interval = Self.launchLog.beginInterval("Restore launcher")
        defer { Self.launchLog.endInterval("Restore launcher", interval) }
        do {
            let held = try await launcher?.read()
            guard !locked else { return }
            home = held
            // Attempts made offline before this launch leave waits of up to an hour. A connection
            // regained while the app was closed is never seen as a change, so clear them once here.
            resetBackoff.formUnion(held?.apps.map(\.app) ?? [])
            if held?.supportsHomeLocation == true {
                Task(priority: .utility) { [weak self] in await self?.restoreLocation() }
            }
        } catch { if !locked { self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription } }
    }

    private func restoreLocation() async {
        let request = locationRequest
        let held = try? await launcher?.readLocation()
        if !locked, request == locationRequest { location = held }
    }

    func accept(_ value: Home, forceSync: Bool = false, asked: Bool = false) async {
        guard !locked else { return }
        do {
            try await launcher?.save(value)
            guard !locked else { return }
            home = value
            Task { [weak self] in await self?.refreshLocation(value) }
            let removed = readers.keys.filter { key in
                guard let entry = value.apps.first(where: { $0.app == key }) else { return true }
                return readers[key]?.store.identity != identity(entry)
            }
            for key in removed {
                if let reader = readers.removeValue(forKey: key) { try? await reader.store.refuse(); await reader.lock() }
                statuses[key] = nil; appErrors[key] = nil; failures.recovered(key); quietFailures.remove(key)
                draftCounts[key] = nil
            }
            refreshMarks()
            if !removed.isEmpty { error = appErrors.keys.sorted().first.flatMap { appErrors[$0] } }
            if asked { syncNow() } else { requestSync(force: forceSync) }
        } catch { if !locked { self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription } }
    }
    func refuse() async {
        locationRequest += 1
        home = nil
        location = nil
        try? await launcher?.refuse()
        await lockReaders(refused: true)
    }
    func lock() async {
        let held = Array(jobs.values)
        locked = true; jobs.removeAll()
        for work in held { work.cancel() }
        for timer in retryTimers.values { timer.cancel() }
        retryTimers.removeAll()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTask)
        await launcher?.lock(); await lockReaders(); home = nil; location = nil
        for work in held { await work.value }
    }
    func refreshLocation(_ home: Home) async {
        guard !locked else { return }
        locationRequest += 1
        let request = locationRequest
        do {
            let value = try await hmc.homeLocation(advertisedBy: home)
            guard !locked, request == locationRequest else { return }
            if let value { try await launcher?.saveLocation(value) }
            else { try await launcher?.refuseLocation() }
            if !locked, request == locationRequest { location = value }
        } catch {
            guard !locked, request == locationRequest else { return }
            switch error {
            case HMError.unauthenticated, HMError.forbidden, HMError.http(404, _):
                location = nil; try? await launcher?.refuseLocation()
            default: break // A transient outage preserves this account's last authorized copy.
            }
        }
    }
    private func lockReaders(refused: Bool = false) async {
        let held = readers; readers = [:]; statuses = [:]; appErrors = [:]; quietFailures = []
        let pending = opening; opening = [:]
        failures.removeAll(); refreshMarks()
        for reader in held.values { if refused { try? await reader.store.refuse() }; await reader.lock() }
        for task in pending.values {
            if let reader = try? await task.value {
                if refused { try? await reader.store.refuse() }
                await reader.lock()
            }
        }
    }
    private func identity(_ entry: AppEntry) -> CarriedIdentity {
        CarriedIdentity(origin: origin, account: account, app: entry.app, mount: entry.basePath)
    }

    func isRemoved(_ entry: AppEntry) -> Bool { switchedOff.contains(identity(entry)) }

    /// What a screen reads from. None for a copy that was removed: the app then reads online.
    func reader(_ entry: AppEntry, declared: Bool = false) async throws -> CarriedReader? {
        isRemoved(entry) ? nil : try await held(entry, declared: declared)
    }

    /// The store and its unsent changes, also when the copy itself is removed.
    func held(_ entry: AppEntry, declared: Bool = false) async throws -> CarriedReader? {
        let key = identity(entry)
        guard allows(key), onlineOnly[entry.app] != entry || declared else { return nil }
        if let reader = readers[entry.app], reader.store.identity == key { return reader }
        let task: Task<CarriedReader, Error>
        if let pending = opening[key] {
            task = pending
        } else {
            guard declared || FileManager.default.fileExists(atPath: root.appendingPathComponent(key.storageKey).path) else { return nil }
            let directory = root
            let completeProtection = (entry.product ?? entry.app) == "hmfin"
            task = Task.detached(priority: .utility) { [weak self] in
                let store = try CarriedStore(root: directory, identity: key, completeProtection: completeProtection)
                return try CarriedReader(store: store, canSend: { [weak self] in await self?.canSend(key) == true }) { [weak self] in
                    await self?.changed(key)
                }
            }
            opening[key] = task
        }
        do {
            let value = try await task.value
            guard opening[key] == task else {
                return allows(key) && readers[entry.app] === value ? value : nil
            }
            opening[key] = nil
            guard allows(key) else {
                if !locked { try? await value.store.refuse() }
                await value.lock()
                return nil
            }
            readers[entry.app] = value
            onlineOnly[entry.app] = nil
            let status = await value.store.progress(includeResources: false)
            guard allows(key), readers[entry.app] === value else { return nil }
            if statuses[entry.app] == nil { statuses[entry.app] = status }
            return value
        } catch {
            if opening[key] == task { opening[key] = nil }
            throw error
        }
    }

    private func allows(_ key: CarriedIdentity) -> Bool {
        !locked && home?.apps.contains(where: { identity($0) == key }) == true
    }

    private func canSend(_ key: CarriedIdentity) -> Bool {
        allows(key) && networkAvailable != false
    }

    private func changed(_ key: CarriedIdentity) async {
        guard allows(key), let reader = readers[key.app] else { return }
        let operations = (try? await reader.outbox.operations()) ?? []
        guard allows(key), readers[key.app] === reader else { return }
        draftCounts[key.app] = operations.filter { ![.sent, .discarded].contains($0.state) }.count
        // Not for a draft kept on the phone: offline, a reload would replace the widget by an error.
        if operations.last?.state == .sent { reloadWidgets(key.app) }
        requestSync(app: key.app)
    }

    /// The widgets that draw this app's data, once HMC has a change. WidgetKit otherwise keeps
    /// the old timeline for the feed's whole refresh interval, up to an hour for a coming trip.
    private func reloadWidgets(_ app: String) {
        guard let entry = home?.apps.first(where: { $0.app == app }) else { return }
        let kinds: [String] = switch entry.product ?? entry.app {
        case "hmtrip": ["HMTrip", "HMToday"]  // Today lists the trip's legs too
        case "hmbi": ["HMToday"]
        default: []
        }
        for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    }

    func connectionChanged() {
        let wasAvailable = networkAvailable
        networkAvailable = Net.shared.available
        if networkAvailable == false && wasAvailable != false {
            for task in jobs.values { task.cancel() }
        }
        if networkAvailable == true {
            if wasAvailable != true { resetBackoff.formUnion(home?.apps.map(\.app) ?? []) }
            requestSync(force: wasAvailable != true || !quietFailures.isEmpty)
        }
    }

    func requestSync(force: Bool = false) {
        guard !locked, let home, Net.shared.available != false else { return }
        guard force || Date().timeIntervalSince(lastAttempt) >= syncGap else { return }
        lastAttempt = Date()
        for entry in home.apps { schedule(entry, again: force) }
    }

    /// The person asked. A change waiting out a failed send goes now (hmobile#445); an automatic
    /// sync keeps that wait, so a refusing server is not hammered.
    func syncNow() {
        resetBackoff.formUnion(home?.apps.map(\.app) ?? [])
        requestSync(force: true)
    }

    func requestSync(app: String) {
        guard !locked, Net.shared.available != false,
              let entry = home?.apps.first(where: { $0.app == app }) else { return }
        schedule(entry, again: true)
    }

    private func schedule(_ entry: AppEntry, again: Bool) {
        guard onlineOnly[entry.app] != entry else { return }
        if jobs[entry.app] != nil {
            if again { reruns.insert(entry.app) }
            return
        }
        jobs[entry.app] = Task { [weak self] in
            guard let self else { return }
            await self.synchronize(entry)
            await self.wakeForRetry(entry)
            self.jobs[entry.app] = nil
            if self.reruns.remove(entry.app) != nil { self.requestSync(app: entry.app) }
        }
    }

    /// Sends a waiting change when its own wait ends. Right after a reconnect iOS still answers
    /// "offline" for a moment, and nothing else would try again while the app stays open (hmobile#443).
    private func wakeForRetry(_ entry: AppEntry) async {
        retryTimers.removeValue(forKey: entry.app)?.cancel()
        guard !locked, let due = try? await readers[entry.app]?.outbox.nextRetry(), !locked else { return }
        // A past date means this sync ended before the change's turn; do not spin on it.
        let wait = due.timeIntervalSinceNow > 0 ? due.timeIntervalSinceNow + 0.5 : 30
        retryTimers[entry.app] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.requestSync(app: entry.app)
        }
    }

    // MARK: storage (hmobile#467)

    /// Bytes of each app's copy, without what stays: unsent changes and choices.
    func copySizes() async -> [String: Int] {
        let root = root, apps = (home?.apps ?? []).map { ($0.app, identity($0)) }
        return await Task.detached(priority: .utility) {
            apps.reduce(into: [:]) { $0[$1.0] = CarriedRemoval.bytes(root: root, identity: $1.1) }
        }.value
    }

    func isSyncing(_ entry: AppEntry) -> Bool { jobs[entry.app] != nil }

    func unsent(_ entry: AppEntry) async -> Int {
        guard let reader = try? await held(entry), let operations = try? await reader.outbox.operations() else { return 0 }
        return operations.filter { ![.sent, .discarded].contains($0.state) }.count
    }

    /// Sends one app's waiting changes and returns how many still wait.
    func send(_ entry: AppEntry) async -> Int {
        resetBackoff.insert(entry.app)
        requestSync(app: entry.app)
        // The sync running now may have passed its sending already; the one asked for follows it.
        while let job = jobs[entry.app] { await job.value }
        return await unsent(entry)
    }

    /// Removes the copy, first stopping its sync. `again` downloads a new one from the start.
    func removeCopy(_ entry: AppEntry, again: Bool = false) async throws {
        let key = identity(entry)
        guard allows(key) else { throw CarriedError.locked }
        switchedOff.insert(key)
        reruns.remove(entry.app)
        if let job = jobs[entry.app] { job.cancel(); await job.value }
        do {
            // A copy too damaged to open is removed all the same.
            if let reader = try? await held(entry) {
                try await reader.store.remove()
                if again { try await reader.store.keep() }
                statuses[entry.app] = await reader.store.progress()
            } else {
                guard allows(key) else { throw CarriedError.locked }
                try CarriedRemoval.remove(root: root, identity: key, completeProtection: (entry.product ?? entry.app) == "hmfin")
                if again { try await held(entry)?.store.keep() }
            }
        } catch {
            if !CarriedRemoval.isRemoved(root: root, identity: key) { switchedOff.remove(key) }
            throw error
        }
        appErrors[entry.app] = nil; quietFailures.remove(entry.app)
        failures.recovered(entry.app); refreshMarks()
        error = appErrors.keys.sorted().first.flatMap { appErrors[$0] }
        if again { switchedOff.remove(key) }
        appRevisions.moved(entry.app)
        requestSync(app: entry.app)
    }

    func keepCopy(_ entry: AppEntry) async throws {
        guard let reader = try await held(entry) else { throw CarriedError.unavailable }
        try await reader.store.keep()
        switchedOff.remove(identity(entry))
        requestSync(app: entry.app)
    }

    func scheduleBackground() {
        guard !locked, home?.apps.contains(where: { onlineOnly[$0.app] != $0 }) == true else { return }
        let request = BGProcessingTaskRequest(identifier: Self.backgroundTask)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { UploadLog.write("carried: background request refused") }
    }
    func backgroundSync() async -> Bool {
        requestSync(force: true)
        let work = Array(jobs.values)
        guard !work.isEmpty else { return false }
        return await withTaskCancellationHandler {
            for task in work { await task.value }
            return !Task.isCancelled && !statuses.isEmpty && statuses.values.allSatisfy { $0.state == .ready }
        } onCancel: { for task in work { task.cancel() } }
    }

    private func synchronize(_ entry: AppEntry) async {
        guard !Task.isCancelled, allows(identity(entry)),
              (entry.product ?? entry.app) != "hmfin" || UIApplication.shared.isProtectedDataAvailable else { return }
        var reading = true
        let started = Date()
        do {
            let reader = try await held(entry)
            if isRemoved(entry) {
                // Online only: nothing is downloaded, but what waits here is still sent.
                guard let reader, await unsent(entry) > 0 else { return }
                reading = false
                if resetBackoff.remove(entry.app) != nil { try await reader.outbox.resetBackoff() }
                try await drain(reader, app: hmc.app(entry).withoutReadRecovery())
                appErrors[entry.app] = nil; quietFailures.remove(entry.app)
                failures.recovered(entry.app); refreshMarks()
                error = appErrors.keys.sorted().first.flatMap { appErrors[$0] }
                return
            }
            let before = try? await reader?.store.current()
            if let reader, before != nil {
                reading = false
                if resetBackoff.remove(entry.app) != nil { try await reader.outbox.resetBackoff() }
                try await drain(reader, app: hmc.app(entry).withoutReadRecovery())
                reading = true
            }
            var walked: Bool
            do { walked = try await walk(entry, app: hmc.app(entry).withoutReadRecovery(), reading: &reading) }
            catch where reading && Self.transient(error) && !locked && !Task.isCancelled {
                // The first walk after the phone wakes can hang on a connection that died
                // while it slept, until the 60 s bound cuts it (hmobile#252). One silent
                // retry on a new URLSession opens a new connection; only its failure counts.
                UploadLog.write("carried: \(entry.app) retrying on a fresh connection after \(Self.seconds(since: started)): \(error)")
                reading = true
                let fresh = hmc.app(entry).withoutReadRecovery().withFreshConnection()
                defer { fresh.finish() }
                walked = try await walk(entry, app: fresh, reading: &reading)
            }
            guard !locked, !Task.isCancelled else { return }
            guard walked else { return }
            appErrors[entry.app] = nil
            quietFailures.remove(entry.app)
            failures.recovered(entry.app); refreshMarks()
            error = appErrors.keys.sorted().first.flatMap { appErrors[$0] }
            let after = try await readers[entry.app]?.store.current()
            UploadLog.write("carried: \(entry.app) synced in \(Self.seconds(since: started)), \(after?.items.count ?? 0) items")
            if before?.asOf != after?.asOf || before?.scope != after?.scope || before?.metadata != after?.metadata {
                appRevisions.moved(entry.app)
                // A replayed draft, an edit on the web or by someone else arrives here.
                if before != nil { reloadWidgets(entry.app) }
            }
            if after?.declaration.offline?.isEmpty == false, let reader = readers[entry.app] {
                try? await reader.store.downloadOfflineFiles(using: hmc.app(entry).withoutReadRecovery())
            }
        } catch {
            guard !locked, !Task.isCancelled, !(error is CancellationError) else { return }
            if let reader = readers[entry.app] {
                if case HMError.unauthenticated = error { try? await reader.store.refuse(authentication: true) }
                if case HMError.forbidden = error { try? await reader.store.refuse() }
                if case HMError.http(404, _) = error { try? await reader.store.refuse() }
                statuses[entry.app] = await reader.store.progress()
            } else {
                if case HMError.http(404, _) = error { onlineOnly[entry.app] = entry }
                return
            }
            let detail: String
            // Keep the cause: "could not refresh" alone left hmobile#237 undiagnosable.
            if reading, case HMError.transport(let cause) = error {
                detail = translated("Could not refresh the carried copy (\(cause)). Retry sync when the connection is available.")
            } else if reading, let cause = error as? URLError {
                detail = translated("Could not refresh the carried copy (\(cause.localizedDescription)). Retry sync when the connection is available.")
            } else { detail = (error as? HMError).map(SignInView.message) ?? error.localizedDescription }
            appErrors[entry.app] = (entry.name ?? entry.app) + ": " + detail
            if reading && Self.isQuietReadFailure(error, status: statuses[entry.app]) {
                failures.recovered(entry.app)
                quietFailures.insert(entry.app)
            } else {
                failures.failed(entry.app)
                quietFailures.remove(entry.app)
            }
            refreshMarks()
            UploadLog.write("carried: \(entry.app) failed after \(Self.seconds(since: started)): \(error)")
            self.error = appErrors.keys.sorted().first.flatMap { appErrors[$0] }
        }
    }

    private static func isQuietReadFailure(_ error: Error, status: CarriedProgress?) -> Bool {
        guard status?.readable == true, status?.completedAt != nil else { return false }
        switch error {
        case HMError.transport, is URLError: return true
        case HMError.http(let code, _): return [408, 425, 429].contains(code) || code >= 500
        default: return false
        }
    }

    /// Marks the apps failing for `markDelay`, and wakes when the next one gets there: Home redraws
    /// from `marked`, so nothing else has to poll.
    private func refreshMarks() {
        let now = Date()
        let next = failures.marked(at: now, delay: markDelay)
        if next != marked { marked = next }
        markWake?.cancel(); markWake = nil
        guard let due = failures.nextMark(after: now, delay: markDelay) else { return }
        markWake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.1, due.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.refreshMarks()
        }
    }
    /// Pull current metadata and rows after any already-authorized outbox has run.
    private func walk(_ entry: AppEntry, app: AppClient, reading: inout Bool) async throws -> Bool {
        let contractData = try await app.get(".well-known/hm-app.json")
        let contract = try AppContract.parse(contractData, fetchedFrom: app.base)
        guard contract.app == entry.app else { throw HMError.contract(["App mount identity changed"]) }
        guard let declaration = contract.sync, let path = contract.views else {
            // Withdrawing the declaration also withdraws access to an existing copy.
            if let reader = readers[entry.app] {
                try await reader.store.refuse()
                statuses[entry.app] = await reader.store.progress()
            } else {
                onlineOnly[entry.app] = entry
            }
            return false
        }
        guard !isRemoved(entry), let reader = try await held(entry, declared: true) else { return false }
        let metadata = CarriedMetadata(contract: contractData, views: try await app.get(path))
        _ = try await reader.store.synchronize(using: app, declaration: declaration, metadata: metadata) { [weak self] status in
            await self?.progress(status, app: entry.app)
        }
        guard !locked, !Task.isCancelled else { return true }
        // A locked or absent snapshot first needs authorization. Drain after that first pull.
        reading = false
        let sent = try await drain(reader, app: app)
        reading = true
        if sent {
            _ = try await reader.store.synchronize(using: app, declaration: declaration, metadata: metadata) { [weak self] status in
                await self?.progress(status, app: entry.app)
            }
        }
        return true
    }

    @discardableResult
    private func drain(_ reader: CarriedReader, app: AppClient) async throws -> Bool {
        let before = try await reader.outbox.operations()
        try await reader.outbox.drain(using: app)
        let after = try await reader.outbox.operations()
        let key = reader.store.identity.app
        if readers[key] === reader { draftCounts[key] = after.filter { ![.sent, .discarded].contains($0.state) }.count }
        return before != after
    }
    /// A dropped or timed-out connection, not an answer from HMC.
    private static func transient(_ error: Error) -> Bool {
        if case HMError.transport = error { return true }
        return error is URLError
    }
    private static func seconds(since start: Date) -> String { String(format: "%.1f s", Date().timeIntervalSince(start)) }
    private func progress(_ status: CarriedProgress, app: String) {
        guard !locked else { return }; statuses[app] = status
    }
}

struct CarriedChangesRoute: Hashable { let app: String }

struct CarriedStatusView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let library: CarriedLibrary
    let app: String
    let reader: CarriedReader
    @State private var pending = 0
    /// Seconds a change has waited. One sent at once shows nothing: the bar came and went under
    /// the finger and moved every button (hmobile#519).
    @State private var waited = 0
    @State private var contentHeight: CGFloat = 44
    var body: some View {
        let message = library.quietFailures.contains(app) ? nil : library.appErrors[app]
        let show = pending > 0 && (waited > 2 || library.networkAvailable == false) || message != nil
        VStack(spacing: 0) {
            if show {
                statusBand(message)
            }
        }
        // Keep watching when the banner is hidden so the first queued edit brings it back.
        .task {
            while !Task.isCancelled {
                pending = (try? await reader.outbox.operations().filter { ![.sent, .discarded].contains($0.state) }.count) ?? pending
                waited = pending > 0 ? min(waited + 1, 3) : 0
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func statusBand(_ message: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    NavigationLink(value: CarriedChangesRoute(app: app)) {
                        Text(pending > 0 ? "Pending changes: \(pending)" : "Offline changes")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("hm.carried.pending")
                    Spacer()
                    if pending > 0 || message != nil {
                        Button { library.syncNow() } label: {
                            Text("Sync now").frame(minHeight: 44).contentShape(Rectangle())
                        }.accessibilityIdentifier("hm.carried.sync")
                            .disabled(library.syncing || library.networkAvailable == false)
                    }
                }
                if let message {
                    Text("Sync needs attention")
                    Text(message).foregroundStyle(Theme.danger).accessibilityIdentifier("hm.carried.error." + app)
                }
            }
            .font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background { GeometryReader { size in Color.clear.preference(key: CarriedStatusHeight.self, value: size.size.height) } }
        }
        // Long errors and accessibility text remain readable by scrolling this
        // band, without covering or consuming the app's navigation and rows.
        .frame(height: min(contentHeight, typeSize.isAccessibilitySize ? 240 : 160))
        .background(Theme.bg)
        .onPreferenceChange(CarriedStatusHeight.self) { contentHeight = max(44, $0) }
    }
}

private struct CarriedStatusHeight: PreferenceKey {
    static let defaultValue: CGFloat = 44
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
