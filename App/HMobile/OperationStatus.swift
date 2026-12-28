import HMSDK
import SwiftUI

/// One operation, polled to its end (`ops/apps/<app>/operations/<op>` through `follow`): its kind,
/// state and detail as HMC reports them, then the final state. Closing the sheet does not stop the
/// operation, which runs in HMC; it only stops watching. Shown from the app screen and from Attention.
struct OpFollowView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let app: String
    let op: String
    @State private var current: AppOperation?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section { Text(error).foregroundStyle(Theme.danger) }
                }
                if let o = current {
                    Section {
                        HStack(spacing: 8) {
                            if !o.isFinished { WorkProgress() }
                            Text(o.kind.capitalized).font(.headline)
                            Spacer()
                            StatusBadge(text: o.state.word, colour: o.state.colour)
                        }
                        .frame(minHeight: 44)
                        if let d = o.detail, !d.isEmpty { Text(d).font(.callout) }
                        if let from = o.fromImage, let to = o.toImage {
                            LabeledContent("From", value: from)
                            LabeledContent("To", value: to)
                        }
                    } header: {
                        Text(app)
                    } footer: {
                        Text(o.isFinished ? "Finished." : "HMC carries on if you close this.")
                    }
                } else if error == nil {
                    HStack { Spacer(); WorkProgress(); Spacer() }
                }
            }
            .paperHeaderTitle(translated("Operation"))
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .toolbar {
                PaperHeaderItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            // Cancelled with the sheet, which stops the polling.
            .task { await watch() }
        }
    }

    private func watch() async {
        do {
            for try await o in session.client.follow(app, op) { current = o }
        } catch {
            if let e = error as? HMError {
                if case .unauthenticated = e { session.expired(); return }
                self.error = SignInView.message(e)
            } else if !(error is CancellationError) {
                self.error = error.localizedDescription
            }
        }
    }
}

/// An operation followed in the row that started it (hmobile#97): a spinner and its state while it
/// runs, then the final state, which stays. Details opens `OpFollowView`; nothing pops up by itself,
/// and the screen around it is not reloaded while it runs, so the row does not move under the finger.
struct OpInlineStatus: View {
    @Environment(Session.self) private var session
    let app: String
    let op: String
    var actionButtons = false
    var acknowledge: (() -> Void)? = nil
    /// Told once, with the final state.
    var finished: (AppOperation) -> Void = { _ in }
    @State private var current: AppOperation?
    @State private var error: String?
    @State private var details = false

    var body: some View {
        Group {
            if actionButtons {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) { summary; Spacer() }
                    ActionRows {
                        Button { details = true } label: { Text("Details").frame(minWidth: 44, minHeight: 44) }
                        if let acknowledge {
                            Button(action: acknowledge) { Text("Acknowledge").frame(minWidth: 44, minHeight: 44) }
                        }
                    }.font(.callout).buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 8))
                }
            } else {
                HStack(spacing: 8) {
                    summary
                    Spacer()
                    Button("Details") { details = true }.buttonStyle(.borderless)
                }
            }
        }
        .frame(minHeight: 44)
        .sheet(isPresented: $details) { OpFollowView(app: app, op: op) }
        .task(id: op) { await watch() }
    }

    @ViewBuilder private var summary: some View {
            if current?.isFinished != true && error == nil { WorkProgress() }
            if let error {
                Text(error).font(.callout).foregroundStyle(Theme.danger).lineLimit(2)
            } else {
                Text(current?.kind.capitalized ?? translated("Starting")).foregroundStyle(.primary)
                StatusBadge(text: current?.state.word ?? translated("Running"), colour: current?.state.colour ?? Theme.accentText)
            }
    }

    private func watch() async {
        do {
            for try await o in session.client.follow(app, op) {
                current = o
                if o.isFinished { finished(o) }
            }
        } catch {
            if let e = error as? HMError {
                if case .unauthenticated = e { session.expired(); return }
                self.error = SignInView.message(e)
            } else if !(error is CancellationError) {
                self.error = error.localizedDescription
            }
        }
    }
}

/// A word in a capsule (`PeopleBadge`'s look), for state.
struct StatusBadge: View {
    let text: String
    let colour: Color

    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(colour)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(colour))
    }
}

extension OpState {
    var word: String {
        switch self {
        case .running: translated("Running")
        case .ok: translated("Done")
        case .rolledBack: translated("Rolled back")
        case .unhealthy: translated("Unhealthy")
        case .failed: translated("Failed")
        case .stopped: translated("Stopped")
        case .other(let t): t
        }
    }

    var colour: Color {
        switch self {
        case .running: Theme.accentText
        case .ok: Theme.good
        case .rolledBack, .unhealthy: Theme.warning
        case .failed: Theme.danger
        case .stopped, .other: Theme.faint
        }
    }
}
