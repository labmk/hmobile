import HMSDK
import SwiftUI

struct SettingChoicesPage: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let field: Setting
    let selected: String
    let load: () async throws(HMError) -> [SettingChoice]
    let pick: (SettingChoice) -> Void

    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var choices: [SettingChoice]?
    @State private var error: String?
    @State private var retry = 0

    private func label(_ value: String) -> String {
        field.choiceLabels?[value] ?? (value.isEmpty ? translated("Not set") : value)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search choices", text: $query)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { searchFocused = false }
                        .accessibilityIdentifier("hm.setting.choice.search")
                }.frame(minHeight: 44)
            }
            if let choices {
                let visible = choices.filter { choice in
                    query.isEmpty || label(choice.value).localizedStandardContains(query)
                }
                ForEach(visible, id: \.value) { choice in
                    Button {
                        searchFocused = false
                        pick(choice)
                        dismiss()
                    } label: {
                        HStack {
                            Text(label(choice.value))
                            Spacer(minLength: 8)
                            if choice.value == selected {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(choice.value))
                    .accessibilityIdentifier("hm.setting.choice." + choice.value)
                    .accessibilityAddTraits(choice.value == selected ? .isSelected : [])
                }
                if visible.isEmpty { Text("No matching choices").foregroundStyle(.secondary) }
            } else if let error {
                Text(error).foregroundStyle(Theme.danger)
                Button("Retry") { retry += 1 }.frame(minHeight: 44)
            } else {
                WorkProgress(translated("Loading choices"))
            }
        }
        .paperPageTitle(field.label)
        .task(id: retry) { await fetch() }
    }

    private func fetch() async {
        error = nil
        do throws(HMError) {
            let result = try await load()
            guard !Task.isCancelled else { return }
            var seen: Set<String> = [""]
            choices = [SettingChoice(value: "")] + result.filter { seen.insert($0.value).inserted }
        } catch {
            guard !Task.isCancelled else { return }
            if case .unauthenticated = error { session.expired(); return }
            self.error = SignInView.message(error)
        }
    }
}
