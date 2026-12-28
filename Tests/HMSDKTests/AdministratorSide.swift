@testable import HMSDK

extension HMCClient {
    /// The administrator's side of a shared case, to set one up: the app itself has no such call.
    func setAccess(_ handle: String, levels: [String: String]) async throws {
        _ = try await callOK("PUT", "people/" + handle + "/access", ["levels": .object(levels.mapValues { .string($0) })])
    }
}
