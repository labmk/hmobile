import HMSDK
import SwiftUI

/// Where a search result leads: HMC's web page that holds the setting.
struct SettingsPlace: Hashable {
    let title: String
    let url: URL
    private let occurrence = UUID()
    init(title: String, url: URL) { self.title = title; self.url = url }
}

/// Searches HMC's settings and every app's in the index HMC keeps for its own menu: one read, and
/// the page it opens scrolls to the field and marks it.
struct SettingsSearchView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let selected: (SettingsPlace) -> Void
    @State private var query = ""
    @State private var entries: [SettingsIndex.Entry]?
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Setting name or description", text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focused).accessibilityIdentifier("settings-search-query")
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(Theme.danger)
                        Button("Retry") { Task { await load() } }.frame(minHeight: 44)
                    }
                } else if let entries {
                    let matches = SettingsIndex.matching(query, in: entries)
                    if matches.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("No matching settings")
                    }
                    ForEach(matches) { entry in
                        Button { open(entry) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.label).font(.body.weight(.medium))
                                Text(entry.path).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("settings-result-" + entry.id)
                    }
                } else { WorkProgress(translated("Loading settings")) }
            }
            .paperHeaderTitle(translated("Search settings"))
            .toolbar { PaperHeaderItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task { focused = true; await load() }
        }
    }

    private func open(_ entry: SettingsIndex.Entry) {
        guard let url = entry.url(in: session.origin) else { return }
        focused = false
        dismiss()
        selected(SettingsPlace(title: entry.section, url: url))
    }

    private func load() async {
        error = nil
        do throws(HMError) { entries = try await session.client.settingsIndex().entries }
        catch {
            if case .unauthenticated = error { session.expired(); return }
            self.error = SignInView.message(error)
        }
    }
}
