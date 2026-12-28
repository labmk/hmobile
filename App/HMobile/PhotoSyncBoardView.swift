import HMSDK
import SwiftUI

/// HMC renders the account's single shared photo sync policy.
struct PhotoSyncBoardView: View {
    static let route = "hm:photo-sync"

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let backLabel: String
    @State private var validated = false
    @State private var error: String?

    var body: some View {
        Group {
            if validated {
                WebAppView(title: translated("Photo sync"), url: session.origin.appendingPathComponent("_hmc/sync"),
                           backLabel: backLabel, onBack: { dismiss() })
            } else if let error {
                ContentUnavailableView {
                    Label("Photo sync unavailable", systemImage: "photo.on.rectangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { Task { await read() } }
                }
                .paperPageTitle(translated("Photo sync"))
            } else {
                WorkProgress().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .paperPageTitle(translated("Photo sync"))
            }
        }
        .task(id: session.recoveryID) { await read() }
    }

    private func read() async {
        let client = session.client, identity = session.recoveryID
        validated = false
        error = nil
        do throws(HMError) {
            guard let board = try await client.syncBoard() else {
                throw HMError.contract(["This HMC does not offer a photo sync board."])
            }
            _ = try SyncBoardSetup(board)
            guard !Task.isCancelled, session.client === client, session.recoveryID == identity else { return }
            validated = true
        } catch {
            guard !Task.isCancelled, session.client === client, session.recoveryID == identity else { return }
            if case .unauthenticated = error { session.expired() }
            else { self.error = SignInView.message(error) }
        }
    }
}
