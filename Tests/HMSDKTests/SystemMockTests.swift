import Foundation
import Testing
@testable import HMSDK

/// System, API tokens, Files and Audit (spec §4, contract 1.12) against the pinned `mock-hmc`: alice
/// is an admin, bob is not; root `data` holds `demo/notes.txt`. Each test starts its own mock and
/// signs in fresh, so none depends on another's writes; creates use fresh names all the same.
@Suite(.serialized) struct SystemAgainstMockHMC {
    static func start(_ user: String = "alice") async throws -> (MockHMC, HMCClient) {
        try await PersonAgainstMockHMC.start(user)
    }

    static func word() -> String { "t" + UUID().uuidString.prefix(8).lowercased() }

    // MARK: system

    @Test func systemDecodes() async throws {
        let mock = try await Self.start()
        let s = try await mock.1.system()
        #expect(!s.version.running.isEmpty && s.version.error == nil && !s.version.newer.isEmpty)
    }

    @Test func updateHMCNeedsAnewerTag() async throws {
        let mock = try await Self.start()
        let c = mock.1
        await expectHTTP(400) { try await c.updateHMC(tag: "v0001") }
        let newer = try #require(try await c.system().version.newer.first)
        let u = try await c.updateHMC(tag: newer)
        #expect(u.tag == newer && !u.from.isEmpty)
    }

    // MARK: not an admin

    @Test func bobGets404OnSystem() async throws {
        let mock = try await Self.start("bob")
        let c = mock.1
        await expectHTTP(404) { try await c.system() }
        await expectHTTP(404) { try await c.updateHMC(tag: "v0001") }
    }
}
