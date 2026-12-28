import SwiftUI

/// Shared value route for the pages an app's screens push.
struct NativePage: Hashable {
    let id: UUID
    let content: @MainActor () -> AnyView
    init(id: UUID = UUID(), @ViewBuilder content: @escaping @MainActor () -> some View) {
        self.id = id; self.content = { AnyView(content()) }
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct PushPageKey: EnvironmentKey { static let defaultValue = SteadyAction<NativePage> { _ in } }
extension EnvironmentValues {
    var pushNativePage: SteadyAction<NativePage> {
        get { self[PushPageKey.self] }
        set { self[PushPageKey.self] = newValue }
    }
}
