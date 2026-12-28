import SwiftUI

/// An app's help (views `help`, 1.16, hmobile#81): its own words in the household language, one
/// paragraph per blank-line block, as the web's help panel shows them.
struct AppHelpView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let paragraphs: [String]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, p in Text(p) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .textSelection(.enabled)
            }
            .paperHeaderTitle("\(title) help")
            .toolbar { PaperHeaderItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
