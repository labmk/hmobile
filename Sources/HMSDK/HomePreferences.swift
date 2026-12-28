import Foundation

/// The person's server-owned launcher arrangement, contract §4.
public struct HomePreferences: Codable, Sendable, Equatable {
    public let order: [String]
    public let defaultApp: String?
    enum CodingKeys: String, CodingKey { case order, defaultApp = "default" }
    public init(order: [String], defaultApp: String?) { self.order = order; self.defaultApp = defaultApp }

    /// Reorder only identified tile slots. Opaque keys (including links this client does
    /// not identify) retain their exact positions and are never reconstructed.
    public func moving(_ app: String, to target: String, apps: [String]) -> [String] {
        guard app != target, apps.contains(app), apps.contains(target) else { return order }
        let known = Set(apps)
        var complete = order
        complete += apps.filter { !complete.contains($0) }
        guard Set(complete).count == complete.count else { return order }
        var arranged = complete.filter { known.contains($0) }
        guard let index = arranged.firstIndex(of: target) else { return order }
        arranged.removeAll { $0 == app }
        arranged.insert(app, at: index)
        var cursor = 0
        return complete.map { key in
            guard known.contains(key) else { return key }
            defer { cursor += 1 }; return arranged[cursor]
        }
    }
}

public enum HomeDefault: Sendable { case unchanged, app(String), none }

extension Home {
    public var supportsPreferences: Bool {
        guard let contract, let version = ContractVersion(contract) else { return false }
        return (version.major == 2 || (version.major == 1 && version.minor >= 52)) && preferences != nil
    }
}

extension HMCClient {
    /// Each named field replaces itself only. A refused or ambiguous write is
    /// surfaced to the caller, never automatically replayed as a safe read.
    public func putHome(order: [String]? = nil, defaultApp: HomeDefault = .unchanged) async throws(HMError) -> HomePreferences {
        var fields: [String: JSONValue] = [:]
        if let order { fields["order"] = .array(order.map(JSONValue.string)) }
        switch defaultApp {
        case .unchanged: break
        case .app(let id): fields["default"] = .string(id)
        case .none: fields["default"] = .null
        }
        var request = URLRequest(url: api("home")); request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(fields)
        return try HTTP.decode(HomePreferences.self, await HTTP.authorized(request, auth: self, http: http))
    }
}
