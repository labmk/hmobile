import Foundation
import Testing
@testable import HMSDK

/// Registry, links and app operations (spec §4, contract 1.12) against the pinned `mock-hmc`: alice
/// is an admin, bob is not; app `demo`, link `wiki`. Each test starts its own mock and signs in
/// fresh, as PersonAgainstMockHMC does, so none depends on another's writes.
/// The call fails with `HMError.http(status, _)`.
func expectHTTP<T>(_ status: Int, _ call: () async throws -> T) async {
    do { _ = try await call(); Issue.record("accepted, expected \(status)") }
    catch let e as HMError { if case .http(let st, _) = e { #expect(st == status) } else { Issue.record("\(e)") } }
    catch { Issue.record("\(error)") }
}

@Suite(.serialized) struct OpsAgainstMockHMC {
    static func start(_ user: String = "alice") async throws -> (MockHMC, HMCClient) {
        try await PersonAgainstMockHMC.start(user)
    }

    static func word() -> String { "t" + UUID().uuidString.prefix(8).lowercased() }

    // MARK: operations

    @Test func updateIsFollowedToItsEnd() async throws {
        let mock = try await Self.start()
        let c = mock.1
        let op = try await c.update("demo", tag: "v0002")
        var seen: [AppOperation] = []
        for try await o in c.follow("demo", op, every: .milliseconds(50)) { seen.append(o) }
        let last = try #require(seen.last)
        #expect(last.op == op && last.kind == "update" && last.app == "demo" && last.who == "alice")
        #expect(last.state == .ok && last.finished != nil && last.isFinished)
        #expect(last.toImage?.hasSuffix(":v0002") == true)
        // Unix seconds, not ISO.
        #expect((last.started ?? 0) > 1_000_000_000)
        #expect(seen.dropLast().allSatisfy { !$0.isFinished })
    }

    @Test func updateToAnUnlistedTagIsRefused() async throws {
        let mock = try await Self.start()
        let c = mock.1
        await expectHTTP(400) { try await c.update("demo", tag: "v9999") }
    }

    @Test func unknownAppAndOperationAre404() async throws {
        let mock = try await Self.start()
        let c = mock.1
        await expectHTTP(404) { try await c.update("nope", tag: "v0001") }
        await expectHTTP(404) { try await c.operation("demo", "9999") }
    }

    /// A failed poll ends the stream with its error, after one request, not after `every`.
    @Test func followEndsWithTheError() async throws {
        let mock = try await Self.start()
        let c = mock.1
        await expectHTTP(404) { for try await _ in c.follow("demo", "9999", every: .seconds(60)) {} }
    }
}
