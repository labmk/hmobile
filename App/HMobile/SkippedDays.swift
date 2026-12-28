import HMSDK
import SwiftUI

/// The days a repeating event or task leaves out, as HMBI keeps them: one `YYYY-MM-DD` a line, with a
/// time only where an imported one differs from the series' own (hmbi 3.24.0 `skipped`).
enum SkippedDays {
    static func read(_ item: Item) -> [String] {
        (item["skipped"]?.string ?? "").split(whereSeparator: \.isNewline).map(String.init)
    }
    static func value(_ days: [String]) -> JSONValue {
        days.isEmpty ? .null : .string(Set(days).sorted().joined(separator: "\n"))
    }
    static func with(_ day: String, _ item: Item) -> JSONValue {
        let days = read(item)
        return value(days.contains { $0.hasPrefix(day) } ? days : days + [day])
    }
    static func title(_ day: String) -> String {
        SettingsForm<EmptyView, EmptyView>.instant(String(day.prefix(10))).map { EuropeanFormat.string($0, .longDate) } ?? day
    }
    static func summary(_ item: Item) -> String? {
        let days = read(item)
        guard !days.isEmpty else { return nil }
        return days.count > 3 ? translated("\(days.count) days") : days.map(title).joined(separator: "\n")
    }
}

struct SkippedDaysForm: View {
    @Environment(Session.self) private var session
    let item: Item
    let save: ([String: JSONValue]) async throws(HMError) -> Void
    @State private var days: [String]
    @State private var next: Date
    @State private var saving = false
    @State private var error: String?

    init(item: Item, save: @escaping ([String: JSONValue]) async throws(HMError) -> Void) {
        self.item = item; self.save = save
        _days = State(initialValue: SkippedDays.read(item))
        // The first date still ahead: that is the one somebody opens this for.
        let first = (item["start"] ?? item["due"])?.string.flatMap { SettingsForm<EmptyView, EmptyView>.instant(String($0.prefix(10))) }
        _next = State(initialValue: max(first ?? Date(), Date()))
    }

    private var day: String { SettingsForm<EmptyView, EmptyView>.stamp(next, time: false) }
    private var known: Bool { days.contains { $0.hasPrefix(day) } }

    var body: some View {
        List {
            Section {
                ForEach(days, id: \.self) { day in
                    HStack {
                        Text(SkippedDays.title(day))
                        Spacer()
                        Button { days.removeAll { $0 == day } } label: {
                            Image(systemName: "minus.circle").foregroundStyle(Theme.danger)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(translated("Do not skip \(SkippedDays.title(day))"))
                        .accessibilityIdentifier("hm.calendar.skip.remove." + day.prefix(10))
                    }
                }
                if days.isEmpty { Text("No day is skipped.").foregroundStyle(.secondary) }
            }
            Section {
                DatePicker("Day", selection: $next, displayedComponents: .date)
                    .environment(\.locale, EuropeanFormat.locale())
                    .accessibilityIdentifier("hm.calendar.skip.day")
                Button("Skip this day") { days = Set(days + [day]).sorted() }
                    .frame(minHeight: 44)
                    .disabled(known)
                    .accessibilityIdentifier("hm.calendar.skip.add")
            }
            if let error { Section { Text(error).foregroundStyle(Theme.danger) } }
        }
        .toolbar {
            PaperHeaderItem(placement: .confirmationAction) {
                Button("Save") { Task { await submit() } }.disabled(saving || days == SkippedDays.read(item))
            }
        }
        .workIndicator(saving, translated("Saving"))
        .interactiveDismissDisabled(saving)
    }

    private func submit() async {
        guard !saving else { return }
        saving = true; error = nil
        defer { saving = false }
        do throws(HMError) { try await save(["skipped": SkippedDays.value(days)]) }
        catch .unauthenticated { session.expired() }
        catch { self.error = SignInView.message(error) }
    }
}
