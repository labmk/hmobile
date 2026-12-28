import HMSDK
import SwiftUI

/// Info in the account menu (hmobile#254, contract 1.57), as HMC's `/_hmc/info`: HMC's own version,
/// then every app the person may open with its version, sorted by name. The numbers come from the
/// `GET apps` Home reads; no route of its own. An older HMC sends no `hmc`: the HMC line is left
/// out rather than shown as a fault. An app with an empty version shows "unknown". HMobile's own
/// version leads, read from the bundle, so it shows even when HMC cannot be reached (operator,
/// 2026-11-21).
struct InfoView: View {
    @Environment(Session.self) private var session
    @State private var home: Home?
    @State private var error: String?

    var body: some View {
        List {
            Section { LabeledContent("HMobile") { Text(Build.version).monospacedDigit() } }
            if let error {
                Section { Text(error).foregroundStyle(Theme.danger) }
            }
            if let home {
                if let hmc = home.hmc {
                    Section { LabeledContent("HMC", value: hmc) }
                }
                Section("Apps") {
                    ForEach(Self.rows(home.apps), id: \.app) { row in
                        LabeledContent(row.name) {
                            if row.version.isEmpty { Text("unknown").foregroundStyle(Theme.faint) }
                            else { Text(row.version).monospacedDigit() }
                        }
                    }
                }
            } else if error == nil {
                WorkProgress()
            }
        }
        .paperPageTitle(translated("Info"))
        .refreshable { await load() }
        .task { await load() }
    }

    struct Row { let app: String; let name: String; let version: String }

    /// By name, case-insensitive, as the web page sorts them.
    static func rows(_ apps: [AppEntry]) -> [Row] {
        apps.map { Row(app: $0.app, name: ($0.name?.isEmpty == false ? $0.name : nil) ?? $0.app, version: $0.version) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func load() async {
        do {
            home = try await session.client.home()
            error = nil
        } catch let e as HMError {
            if case .unauthenticated = e { session.expired(); return }
            if home == nil { error = SignInView.message(e) }
        } catch {}
    }
}
