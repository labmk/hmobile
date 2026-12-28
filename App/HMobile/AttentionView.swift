import HMSDK
import SwiftUI

/// Native Attention: one header and separate remedy, read-only Details and acknowledgment.
/// All update remedies start inline with one explicit tap and remain visible through readback.
struct AttentionView: View {
    static let route = "hm:attention"
    @Environment(Session.self) private var session
    @State private var attention: Attention?
    @State private var error: String?
    @State private var busyKey: String?
    private var busy: Bool { busyKey != nil }
    /// The red item waiting for its reason.
    @State private var acking: AttentionItem?
    @State private var dismissing = false
    /// HMC answers contract 1.53 or later; an older one would treat Dismiss as a plain ack.
    var dismissable = false
    /// The item a tapped notification named. It opens over the list once HMC has answered; one that
    /// is gone leaves the list on screen.
    @State var tapped: String?
    @State private var reason = ""
    @Environment(\.pushNativePage) private var push
    /// The operation each item's update started, by item key.
    @State private var running: [String: String] = [:]
    @State private var hmcKey: String?
    @State private var hmcUpdate: HMCUpdate?
    @State private var hmcRequestedAt: Date?
    @State private var hmcRunningVersion: String?
    @State private var hmcDone = false

    static func colour(_ l: AttentionLevel) -> Color {
        switch l {
        case .red: return Theme.danger
        case .yellow: return Theme.warning
        case .green: return Theme.good
        case .other: return Theme.faint
        }
    }

    var body: some View {
        let items = attention?.items ?? []
        // HMC orders them; the split is stable and keeps that order inside each part.
        let open = items.filter { $0.ack == nil }
        let acked = items.filter { $0.ack != nil }
        List {
            if let error {
                Section { Text(error).foregroundStyle(Theme.danger) }
            }
            if !open.isEmpty {
                Section("Needs attention") { ForEach(open, id: \.key) { row($0) } }
            }
            if !acked.isEmpty {
                Section("Acknowledged") { ForEach(acked, id: \.key) { row($0) } }
            }
            if attention == nil && error == nil {
                Section { HStack { Spacer(); WorkProgress(); Spacer() } }
            }
            if attention != nil && items.isEmpty {
                ContentUnavailableView("All clear", systemImage: "checkmark.circle",
                                       description: Text("HMC has nothing for you to look at."))
            }
        }
        .paperPageTitle(translated("Attention"))
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .alert(dismissing ? "Dismiss a red item" : "Acknowledge a red item", isPresented: Binding(get: { acking != nil }, set: { if !$0 { acking = nil } })) {
            TextField("Reason", text: $reason)
            Button(dismissing ? "Dismiss" : "Acknowledge", role: .destructive) {
                if let item = acking { Task { await acknowledge(item, reason: reason, dismiss: dismissing) } }
            }
            .disabled(reason.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) { acking = nil }
        } message: {
            Text(acking?.text ?? "")
        }
        .refreshable { await load() }
        .task { if attention == nil { await load() } }
        .task {
            for await change in await session.client.activity.updates() {
                if case .receiptRecovery = change { await load() }
            }
        }
        .task(id: hmcUpdate?.tag) {
            guard hmcUpdate != nil else { return }
            while !Task.isCancelled, hmcUpdate != nil {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard !Task.isCancelled else { return }
                await checkHMCVersion()
                if hmcUpdate != nil, let since = hmcRequestedAt, Date().timeIntervalSince(since) > 180 {
                    hmcUpdate = nil
                    error = translated("HMC has not confirmed the requested version. Check the running version before trying again.")
                }
            }
        }
    }

    private func row(_ item: AttentionItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            AttentionHeader(item: item)
            if item.update?.busy == true && running[item.key] == nil && hmcKey != item.key { WorkProgress(translated("Updating")) }
            if item.update?.action == .hmc, hmcKey == item.key {
                if busyKey == item.key { WorkProgress(translated("Sending request")) }
                else if hmcUpdate != nil { WorkProgress(translated("Waiting for HMC to restart")) }
                else { StatusBadge(text: hmcDone ? translated("Done") : translated("Failed"), colour: hmcDone ? Theme.good : Theme.danger) }
                if let hmcRunningVersion {
                    LabeledContent("Running", value: hmcRunningVersion)
                        .accessibilityElement(children: .ignore).accessibilityLabel("Running")
                        .accessibilityValue(hmcRunningVersion).accessibilityIdentifier("hmc-running-version")
                }
                ActionRows {
                    if hmcUpdate == nil && !hmcDone && !busy {
                        action(translated("Update")) { if let offer = item.update { Task { await updateHMC(item.key, offer) } } }
                    }
                    action(translated("Details")) { push(NativePage { AttentionDetails(item: item) }) }
                        .accessibilityIdentifier("attention-details-" + item.key)
                    if item.ack == nil {
                        action(translated("Acknowledge")) { startAck(item) }.disabled(busy)
                            .accessibilityIdentifier("attention-ack-" + item.key)
                    }
                    if hmcUpdate == nil && !busy { dismissButton(item) }
                    if hmcUpdate != nil { action(translated("Check HMC version")) { Task { await checkHMCVersion() } } }
                }.font(.callout).buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 8))
            } else if let u = item.update, let op = running[item.key] {
                OpInlineStatus(app: u.app, op: op, actionButtons: true,
                    acknowledge: item.ack == nil ? { startAck(item) } : nil)
            } else {
                if busyKey == item.key { WorkProgress(translated("Sending request")) }
                ActionRows {
                    if let u = item.update, item.ack == nil {
                        switch u.action {
                        case .hmc:
                            action(translated("Update")) { Task { await updateHMC(item.key, u) } }
                                .accessibilityLabel("Update to \(u.tag)").disabled(busy || u.busy || hmcUpdate != nil)
                        case .update, .refresh:
                            action(u.busy ? translated("Updating") : translated("Update")) { Task { await update(item.key, u) } }
                                .accessibilityLabel(u.busy ? "Updating" : "Update to \(u.tag)").disabled(busy || u.busy)
                        case .other:
                            action(translated("Open")) { open(item) }.accessibilityLabel("Open update in web")
                        }
                    }
                    if item.update == nil || item.ack != nil {
                        action(translated("Open")) { open(item) }
                            .accessibilityIdentifier("attention-open-" + item.key)
                    }
                    action(translated("Details")) { push(NativePage { AttentionDetails(item: item) }) }
                        .accessibilityIdentifier("attention-details-" + item.key)
                    if item.ack == nil {
                        action(translated("Acknowledge")) { startAck(item) }.disabled(busy)
                            .accessibilityIdentifier("attention-ack-" + item.key)
                    }
                    dismissButton(item)
                }.font(.callout).buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 8))
            }
        }
        .swipeActions {
            if item.ack == nil {
                Button("Acknowledge") { startAck(item) }.tint(.blue)
            }
            if dismissable { Button("Dismiss") { startAck(item, dismiss: true) }.tint(.gray) }
        }
        // The swipe has no other way in for VoiceOver.
        .accessibilityAction(named: "Acknowledge") { if item.ack == nil { startAck(item) } }
        .accessibilityAction(named: "Dismiss") { if dismissable { startAck(item, dismiss: true) } }
    }

    private func action(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    /// Dismiss (1.53, hmobile#239) sits beside Acknowledge and takes the same reason rule.
    private func startAck(_ item: AttentionItem, dismiss: Bool = false) {
        guard !busy else { return }
        if item.severity == .red {
            reason = ""
            dismissing = dismiss
            acking = item
        } else {
            Task { await acknowledge(item, reason: nil, dismiss: dismiss) }
        }
    }
    @ViewBuilder private func dismissButton(_ item: AttentionItem) -> some View {
        if dismissable {
            action(translated("Dismiss")) { startAck(item, dismiss: true) }.disabled(busy)
                .accessibilityIdentifier("attention-dismiss-" + item.key)
        }
    }

    /// Follow the declared destination. Text is an explanation, never a repair command.
    private func open(_ item: AttentionItem) {
        guard let url = item.destination(in: session.origin) else {
            push(NativePage {
                List {
                    Section("Reported by HMC") { Text(item.text) }
                    Section { Text("HMC supplied no usable repair link. Review this report with the HMC administrator.") }
                }.paperPageTitle(translated("Attention item"))
            })
            return
        }
        push(NativePage { MountedWebPage(title: translated("Attention"), url: url) })
    }

    private func load() async {
        do {
            attention = try await session.client.attention()
            error = nil
            guard let key = tapped, !Task.isCancelled else { return }
            tapped = nil
            if let item = attention?.items.first(where: { $0.key == key }) { push(NativePage { AttentionDetails(item: item) }) }
        } catch {
            fail(error)
        }
    }

    private func updateHMC(_ key: String, _ offer: AttentionItem.Update) async {
        guard !busy, !offer.busy, hmcUpdate == nil, (hmcKey != key || !hmcDone), offer.action == .hmc else { return }
        busyKey = key; hmcKey = key; hmcDone = false; hmcRunningVersion = nil
        defer { busyKey = nil }
        do {
            hmcUpdate = try await session.client.updateHMC(tag: offer.tag)
            hmcRequestedAt = Date(); error = nil
        } catch { fail(error) }
    }

    private func checkHMCVersion() async {
        guard let update = hmcUpdate else { return }
        do {
            let system = try await session.client.system()
            hmcRunningVersion = system.version.running
            if "v" + system.version.running.replacingOccurrences(of: ".", with: "") == update.tag {
                hmcDone = true; hmcUpdate = nil
            }
        } catch {
            // Restart and temporary registry failures do not prove the update failed.
            // Keep the bar until the requested running version or the bounded timeout.
            if case .unauthenticated = error { session.expired() }
        }
    }

    private func update(_ key: String, _ u: AttentionItem.Update) async {
        guard !busy, !u.busy, let action = u.action.managedOperation else { return }
        busyKey = key
        defer { busyKey = nil }
        Telemetry.trace("attention update POST /_hmc/api/ops/apps/\(u.app)/\(action) tag=\(u.tag)")
        do {
            switch u.action {
            case .refresh: running[key] = try await session.client.refreshApp(u.app, tag: u.tag)
            default: running[key] = try await session.client.update(u.app, tag: u.tag)
            }
            Telemetry.trace("attention update accepted action=\(action)")
            error = nil
        } catch {
            Telemetry.trace("attention update failed \(Telemetry.operationFailure(error))")
            // 409 is "busy": another operation already runs on that app.
            fail(error)
        }
    }

    private func acknowledge(_ item: AttentionItem, reason: String?, dismiss: Bool = false) async {
        guard !busy else { return }
        busyKey = item.key
        defer { busyKey = nil }
        do {
            attention = try await session.client.acknowledge(key: item.key, reason: reason?.trimmingCharacters(in: .whitespaces), dismiss: dismiss)
            error = nil
        } catch {
            fail(error)
        }
    }

    private func fail(_ e: HMError) {
        if case .unauthenticated = e { session.expired(); return }
        error = SignInView.message(e)
    }
}

/// One header for the list and read-only report. Never derive fields by parsing text.
private struct AttentionHeader: View {
    let item: AttentionItem
    private var severity: (label: String, symbol: String, color: Color) {
        switch item.severity {
        case .red: (translated("Red"), "exclamationmark.octagon.fill", Theme.danger)
        case .yellow: (translated("Yellow"), "exclamationmark.triangle.fill", Theme.warning)
        case .other(let word): (word, "questionmark.circle", Theme.faint)
        }
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: severity.symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(severity.color)
                .accessibilityLabel(severity.label)
                .accessibilityIdentifier("attention-severity-" + item.key)
            VStack(alignment: .leading, spacing: 4) {
                if let subject = item.subject, !subject.isEmpty {
                    Text(subject).font(.headline)
                    if let status = item.status, !status.isEmpty { Text(status) }
                    if let update = item.update {
                        Text(update.running.map { translated("\(update.tag) available, running \($0)") } ?? translated("\(update.tag) available"))
                    } else if let reason = item.reason, !reason.isEmpty { Text(reason) }
                } else {
                    Text(item.text)
                }
                if let ack = item.ack {
                    Text("Acknowledged by \(ack.by)\(ack.reason.flatMap { $0.isEmpty ? nil : ": \($0)" } ?? "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.multilineTextAlignment(.leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AttentionDetails: View {
    let item: AttentionItem
    var body: some View {
        List {
            Section { AttentionHeader(item: item) }
            Section("Reported by HMC") { Text(item.text) }
            if let facts = item.facts, !facts.isEmpty {
                Section("Details") {
                    ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                        LabeledContent(fact.label) { Text(fact.value).textSelection(.enabled) }
                    }
                }
            }
            if let ack = item.ack {
                Section("Acknowledged") {
                    LabeledContent("By", value: ack.by)
                    LabeledContent("At", value: ack.at)
                    if let reason = ack.reason, !reason.isEmpty { Text(reason) }
                }
            }
        }.paperPageTitle(translated("Attention item"))
    }
}
