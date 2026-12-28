import HMSDK
import Observation
import SwiftUI
import UIKit

/// A visible chooser default, never a phone-side routing rule. HMC still owns automatic routing.
@MainActor
struct ShareDestinationPreference {
    let defaults: UserDefaults
    private func key(_ account: String) -> String { "share.destination." + account }
    func selection(account: String, compatible: [String]) -> String {
        guard let saved = defaults.string(forKey: key(account)),
              saved == "automatic" || compatible.contains(saved) else { return "automatic" }
        return saved
    }
    func remember(_ destination: String, account: String) {
        defaults.set(destination, forKey: key(account))
    }
}

/// The same chooser is rendered by the extension and exercised with invented native providers.
@MainActor @Observable
final class ShareModel {
    enum Phase: Equatable {
        case preparing, choosing, sending(done: Int, of: Int)
        case sent(Int, skipped: Int, livePhotos: Int), stopped(String)
    }
    struct Destination: Identifiable {
        let id: String
        let label: String
        let hints: [String]
    }
    var phase: Phase = .preparing
    var destinations: [Destination] = []
    var selected: String?
    var hint: String?
    var warning: String?
    var queued = 0
    private(set) var skipped = 0
    private(set) var files = 0
    private var selections: [ShareResources.Selection] = []
    private var client: HMCClient?
    private var inbox: ShareInbox?
    private var user = ""
    private var current: () -> Bool = { false }
    private var cancelled = false
    private let preference: ShareDestinationPreference
    private let transport: UploadTransport
    private var monitor: Task<Void, Never>?

    /// The household's `parts_above`, as the app last read it: a file over it waits for the app.
    /// Passed in, not read here: the UI tests compile this file without App/Common/Shared.swift.
    private let partsAbove: () -> Int?
    init(transport: UploadTransport, defaults: UserDefaults = .standard, partsAbove: @escaping () -> Int? = { nil }) {
        self.transport = transport; self.partsAbove = partsAbove
        self.preference = ShareDestinationPreference(defaults: defaults)
    }

    func stop(_ message: String) { phase = .stopped(message) }

    func prepare(_ providers: [NSItemProvider], client: HMCClient, directory: URL,
                 user: String, current: @escaping () -> Bool) async {
        guard self.client == nil, !cancelled else { return }
        self.client = client; self.inbox = ShareInbox(directory: directory)
        self.user = user; self.current = current
        do {
            guard current(), try await client.me().sub == user else {
                stop(translated("Open HMC and sign in again before sharing.")); return
            }
            for provider in providers {
                guard !cancelled else { return }
                do {
                    let selection = try await ShareResources.load(provider)
                    if cancelled { ShareResources.cleanup(selection); return }
                    selections.append(selection)
                } catch ShareResources.Failure.unsupported { skipped += 1 }
                catch ShareResources.Failure.unreadable { skipped += 1 }
                catch is CancellationError { cleanup(); return }
                catch {
                    cleanup(); stop(translated("This Live Photo could not be read. Nothing was sent.")); return
                }
            }
            files = selections.reduce(0) { $0 + $1.files.count }
            guard files > 0 else { cleanup(); stop(translated("Nothing to send. Share text, images, PDFs, Wallet passes or Live Photos.")); return }
            await loadDestinations()
        } catch {
            cleanup(); stop(Self.message(error))
        }
    }

    func loadDestinations() async {
        guard let client, !cancelled else { return }
        phase = .preparing; selected = nil; hint = nil; warning = nil; destinations = []
        do {
            guard current(), try await client.me().sub == user else {
                cleanup(); stop(translated("Open HMC and sign in again before sharing.")); return
            }
            let apps = try await client.apps()
            var unavailable: [String] = []
            // A program HMC only mounts (Grafana, Vaultwarden) is no HM app: no health route, and no contract to ask for.
            for entry in apps where entry.health != nil {
                guard !cancelled else { return }
                do {
                    let contract = try await client.app(entry).contract()
                    guard contract.app == entry.app, let ingest = contract.ingest,
                          ingest.intoOnly != true else { continue }
                    let compatible = selections.flatMap(\.files).allSatisfy { file in
                        guard let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                              ingest.maxBytes.map({ size <= $0 }) ?? true else { return false }
                        return ingest.accepts.contains { pattern in
                            pattern == file.mime || (pattern.hasSuffix("/*") && file.mime.hasPrefix(String(pattern.dropLast())))
                        }
                    }
                    if compatible {
                        destinations.append(Destination(id: entry.app, label: entry.name ?? contract.name ?? entry.app,
                                                        hints: ingest.hints ?? []))
                    }
                } catch {
                    unavailable.append(entry.name ?? entry.app)
                    // Log the error category/status, never a response body or transport URL/credentials.
                    let detail: String
                    switch error {
                    case HMError.http(let status, _): detail = "HTTP \(status)"
                    case HMError.transport: detail = "transport"
                    default: detail = String(describing: type(of: error))
                    }
                    NSLog("HM_SHARE contract %@ failed: %@", entry.app, detail)
                }
            }
            guard !cancelled else { cleanup(); return }
            guard current() else { cleanup(); stop(translated("Open HMC and sign in again before sharing.")); return }
            if !unavailable.isEmpty { warning = translated("Could not check \(unavailable.joined(separator: ", ")). Retry to refresh the list.") }
            // Preselection stays visible; Send carries this explicit target, or asks HMC to decide.
            selected = preference.selection(account: user, compatible: destinations.map(\.id))
            phase = .choosing
        } catch {
            guard !cancelled else { return }
            warning = Self.message(error)
            selected = "automatic"
            phase = .choosing
        }
    }

    func choose(_ id: String) {
        guard phase == .choosing, id == "automatic" || destinations.contains(where: { $0.id == id }) else { return }
        selected = id; hint = nil
    }

    func cancel() {
        // After Send, Done only closes the sheet. Finish handing off the batch, including
        // both Live Photo parts; the task retains the model and owns temporary copies.
        if case .sending = phase { return }
        cancelled = true
        cleanup()
    }

    func send() async {
        guard phase == .choosing, !cancelled, let selected, let client, let inbox else { return }
        let targets: IngestTargets
        if selected == "automatic" { targets = .auto }
        else {
            guard let destination = destinations.first(where: { $0.id == selected }),
                  hint == nil || destination.hints.contains(hint!) else { return }
            targets = .apps([IngestTarget(app: selected, hint: hint)])
        }
        phase = .sending(done: 0, of: files)
        defer { cleanup() }
        do {
            guard current(), try await client.me().sub == user, !cancelled else {
                stop(translated("Open HMC and sign in again before sharing.")); return
            }
        } catch { stop(Self.message(error)); return }
        let events = transport.events
        monitor = Task { for await event in events { inbox.record(event) } }
        var sent = 0, livePhotos = 0
        for selection in selections {
            guard !cancelled, current() else { return }
            let result = await ShareResources.handoff(selection) { file in
                guard !self.cancelled, self.current() else { throw CancellationError() }
                let entry = try await inbox.send(file: file.url, filename: file.name, mime: file.mime,
                                                client: client, transport: self.transport, targets: targets,
                                                partsAbove: self.partsAbove())
                if entry.state == .queued { self.queued += 1 }
                self.phase = .sending(done: sent + 1, of: self.files)
                sent += 1
            }
            guard result.complete else {
                stop(selection.live
                     ? translated("Live Photo incomplete: \(result.sent) of \(result.expected) parts handed off. Check HMC's Uploads before sharing again. Earlier uploads may continue.")
                     : translated("Could not hand off this file. Check HMC's Uploads before sharing again. Earlier uploads may continue."))
                return
            }
            if selection.live { livePhotos += 1 }
        }
        if current() { preference.remember(selected, account: user) }
        phase = .sent(sent, skipped: skipped, livePhotos: livePhotos)
    }

    private func cleanup() {
        selections.forEach(ShareResources.cleanup)
        selections = []
    }

    private static func message(_ error: any Error) -> String {
        guard let error = error as? HMError else { return translated("Could not prepare sharing. Try again.") }
        switch error {
        case .unauthenticated: return translated("Open HMC and sign in again before sharing.")
        case .forbidden: return translated("Sharing is not allowed for this account.")
        case .http(_, let detail), .transport(let detail): return detail.isEmpty ? translated("HMC could not be reached. Try again.") : detail
        default: return translated("HMC's destination list could not be read. Try again.")
        }
    }
}

struct ShareView: View {
    @Environment(\.colorScheme) private var scheme
    let model: ShareModel
    let close: () -> Void

    var body: some View {
        NavigationStack {
            List {
                switch model.phase {
                case .preparing: WorkProgress(translated("Preparing shared files and destinations"))
                case .choosing:
                    Section {
                        Text("Choose where to send \(model.files) files.")
                        destination("automatic", label: translated("Let HMC decide"))
                        ForEach(model.destinations) { destination($0.id, label: $0.label) }
                    } header: { Text("Send to") } footer: {
                        Text("Only apps accepting every file are shown. Destinations requiring a specific item are available inside that item in HMC.")
                    }
                    if let selected = model.destinations.first(where: { $0.id == model.selected }), !selected.hints.isEmpty {
                        Picker("This is", selection: Binding(get: { model.hint }, set: { model.hint = $0 })) {
                            Text("Let the app decide").tag(String?.none)
                            ForEach(selected.hints, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
                        }
                    }
                    if let warning = model.warning {
                        Section {
                            Text(warning).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button("Retry destinations") { Task { await model.loadDestinations() } }
                        }
                    }
                    if model.skipped > 0 { Text("\(model.skipped) unsupported or unreadable files skipped.").foregroundStyle(.secondary) }
                case let .sending(done, of):
                    WorkProgress(value: Double(done), total: Double(max(1, of)))
                    Text("\(done) of \(of) handed to HMC…")
                case let .sent(n, skipped, livePhotos):
                    Label("Handed to HMC", systemImage: "checkmark.circle")
                    Text(model.queued > 0 ? "\(model.queued) files queued. Resume uploads in HMC."
                         : "\(n) files are on their way to HMC.")
                    if livePhotos > 0 { Text("Still and motion were handed off together.") }
                    if skipped > 0 { Text("\(skipped) skipped or could not be read.") }
                    Text("HMC's Uploads screen shows delivery results.").font(.footnote).foregroundStyle(.secondary)
                case let .stopped(why):
                    Label("Sharing stopped", systemImage: "exclamationmark.triangle")
                    Text(why).fixedSize(horizontal: false, vertical: true)
                }
            }
            // hmkit --accent-text token pair, also used by the app's Theme.
            .tint(scheme == .dark ? Color(red: 1, green: 106.0/255, blue: 77.0/255)
                  : Color(red: 196.0/255, green: 52.0/255, blue: 23.0/255))
            .paperHeaderTitle("HMC")
            .toolbar {
                PaperHeaderItem(placement: .confirmationAction) {
                    Button("Send") { Task { await model.send() } }
                        .disabled(model.selected == nil || model.phase != .choosing)
                        .accessibilityIdentifier("share.send")
                }
                PaperHeaderItem(placement: .cancellationAction) {
                    Button(model.phase == .choosing || model.phase == .preparing ? "Cancel" : "Done") {
                        model.cancel(); close()
                    }
                }
            }
        }
    }

    private func destination(_ id: String, label: String) -> some View {
        Button { model.choose(id) } label: {
            HStack {
                Text(label).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if model.selected == id { Image(systemName: "checkmark") }
            }
        }
        .accessibilityIdentifier("share.destination." + id)
        .accessibilityAddTraits(model.selected == id ? .isSelected : [])
    }
}
