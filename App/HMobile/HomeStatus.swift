/// Presentation state for the one Home light. Unknown attention must never imply healthy.
enum HomeStatus: String {
    case loading, green, yellow, red
    enum Attention { case notRequired, unknown, green, yellow, red }
    static func resolve(loaded: Bool, usable: Bool, connectionFailed: Bool, attention: Attention) -> Self {
        if case .red = attention { return .red }
        guard loaded else { return .loading }
        if connectionFailed { return usable ? .yellow : .red }
        switch attention {
        case .green, .notRequired: return .green
        case .yellow, .unknown: return .yellow
        case .red: return .red
        }
    }
}
