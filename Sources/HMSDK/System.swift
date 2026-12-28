import Foundation

// HMC's own version and its update, which Attention offers and follows. Everything else about the
// server is HMC's web pages. Admin only: a non-admin gets 404.

public struct SystemInfo: Sendable, Equatable, Decodable {
    public struct Version: Sendable, Equatable, Decodable {
        /// HMC's own `VERSION`.
        public let running: String
        /// The image tags it can move to.
        public let newer: [String]
        /// Why `newer` could not be read, else nil.
        public let error: String?
    }
    public let version: Version
}

/// What `system/update` answers: HMC restarts within a minute and puts `from` back if `tag` is not
/// healthy in 90 s.
public struct HMCUpdate: Sendable, Equatable, Decodable {
    public let tag: String
    public let from: String
}

extension HMCClient {
    public func system() async throws(HMError) -> SystemInfo {
        try HTTP.decode(SystemInfo.self, try await callOK("GET", "system"))
    }

    /// `tag` is one of `version.newer` (400 otherwise); 502 when the host agent refused. HMC restarts
    /// within a minute, so the next read may fail for a while.
    public func updateHMC(tag: String) async throws(HMError) -> HMCUpdate {
        try HTTP.decode(HMCUpdate.self, try await callOK("POST", "system/update", ["tag": .string(tag)]))
    }
}
