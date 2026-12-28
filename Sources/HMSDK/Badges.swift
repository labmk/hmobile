import Foundation

/// One authoritative server snapshot. Display supplied counts; never combine
/// incoming and Attention data from separate routes or different reads.
public struct BadgeSnapshot: Codable, Sendable, Equatable {
    public enum Freshness: String, Codable, Sendable { case ok, stale, failed }
    public struct Governor: Codable, Sendable, Equatable { public let attention: Int }
    public struct App: Codable, Sendable, Equatable {
        public let app: String
        public let state: Freshness
        public let count: Int
        public let attention: Int
        public let incoming: Int?
        public let asOf: String?
        enum CodingKeys: String, CodingKey { case app, state, count, attention, incoming, asOf = "as_of" }
    }
    public let asOf: String
    public let complete: Bool
    public let total: Int
    public let hmc: Governor
    public let apps: [App]
    enum CodingKeys: String, CodingKey { case asOf = "as_of", complete, total, hmc, apps }

    static func parse(_ data: Data) throws(HMError) -> BadgeSnapshot {
        do {
            let raw = try JSONSerialization.jsonObject(with: data)
            guard let root = raw as? [String: Any], Set(root.keys) == ["as_of", "complete", "total", "hmc", "apps"],
                  let hmc = root["hmc"] as? [String: Any], Set(hmc.keys) == ["attention"],
                  let rows = root["apps"] as? [[String: Any]], rows.allSatisfy({ Set($0.keys) == ["app", "state", "count", "attention", "incoming", "as_of"] }) else {
                throw HMError.contract(["Badges must contain the declared snapshot and row fields"])
            }
            let value = try JSONDecoder().decode(BadgeSnapshot.self, from: data)
            var ids: Set<String> = [], sum = value.hmc.attention
            guard value.total >= 0, sum >= 0 else { throw HMError.contract(["Badge counts must be non-negative"]) }
            for row in value.apps {
                guard ids.insert(row.app).inserted, row.count >= 0, row.attention >= 0 else {
                    throw HMError.contract(["Badge rows require unique apps and non-negative counts"])
                }
                if row.state == .failed {
                    guard row.incoming == nil, row.asOf == nil, row.count == row.attention else {
                        throw HMError.contract(["Failed badge rows contain only their known Attention count"])
                    }
                } else {
                    guard let incoming = row.incoming, incoming >= 0, row.asOf != nil else {
                        throw HMError.contract(["Current and stale badge rows require incoming counts and their read time"])
                    }
                    let count = row.attention.addingReportingOverflow(incoming)
                    guard !count.overflow, row.count == count.partialValue else {
                        throw HMError.contract(["Badge row count disagrees with its supplied components"])
                    }
                }
                let next = sum.addingReportingOverflow(row.count)
                guard !next.overflow else { throw HMError.contract(["Badge total overflow"]) }
                sum = next.partialValue
            }
            guard sum == value.total, value.complete == value.apps.allSatisfy({ $0.state == .ok }) else {
                throw HMError.contract(["Badge completeness or total disagrees with its rows"])
            }
            return value
        } catch let error as HMError { throw error }
        catch { throw .contract(["Invalid badge snapshot shape"]) }
    }
}

extension Home {
    /// Attention Dismiss (`attention/ack` with `dismiss`), contract 1.53.
    public var supportsAttentionDismiss: Bool {
        guard let contract, let version = ContractVersion(contract) else { return false }
        return version.major > 1 || (version.major == 1 && version.minor >= 53)
    }
    /// `place`, `overwrite` and `overwrite_manual` on ingest, contract 1.56.
    public var supportsIngestOverwrite: Bool {
        guard let contract, let version = ContractVersion(contract) else { return false }
        return version.major > 1 || (version.major == 1 && version.minor >= 56)
    }
    public var supportsBadges: Bool {
        guard let contract, let version = ContractVersion(contract) else { return false }
        return version.major == 2 || (version.major == 1 && version.minor >= 51)
    }
}

extension HMCClient {
    /// Discover on every read, so an older HMC receives no request to an absent route.
    public func badges() async throws(HMError) -> BadgeSnapshot? {
        try await badges(advertisedBy: home())
    }
    public func badges(advertisedBy home: Home) async throws(HMError) -> BadgeSnapshot? {
        guard home.supportsBadges else { return nil }
        return try BadgeSnapshot.parse(await HTTP.authorized(URLRequest(url: api("badges")), auth: self, http: http))
    }
}
