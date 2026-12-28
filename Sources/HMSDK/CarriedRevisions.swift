/// How often each app's carried copy got news. A screen follows its own app's number: one number
/// for all apps restarted HMFoto's list on every sync of HMNews (hmobile#455).
public struct CarriedRevisions: Sendable, Equatable {
    private var counts: [String: Int] = [:]
    public init() {}
    public subscript(app: String) -> Int { counts[app] ?? 0 }
    public mutating func moved(_ app: String) { counts[app, default: 0] += 1 }
}
