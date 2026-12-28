import Foundation
import Testing
@testable import HMSDK

struct IntoOnlyTests {
    @Test func pinnedIntoOnlyFlowUsesPublicSDKAndNeverInventsAnAutomaticTarget() async throws {
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf:
            Repo.root.appendingPathComponent("contract/1.31/sdk-cases.json"))) as? [String: Any])
        #expect((manifest["cases"] as? [[String: Any]])?.contains { $0["id"] as? String == "routing.into-only" } == true)
        let mock = try await MockHMC.start(testControl: true), client = try await RoutingAgainstMockHMC.signedIn(mock)
        try await CarriedStoreTests.control(mock, ["into_only": true])
        let file = try RoutingAgainstMockHMC.file("Invented into-only upload")
        defer { try? FileManager.default.removeItem(at: file) }
        func refused(_ operation: () async throws -> Void) async throws {
            do { try await operation(); Issue.record("An unqualified upload must be refused") }
            catch HMError.http(400, _) {} catch { throw error }
        }
        try await refused { _ = try await client.ingest(file: file, filename: "Invented.txt", mime: "text/plain", targets: .auto) }
        let stage = try await client.ingest(file: file, filename: "Invented.txt", mime: "text/plain")
        #expect(stage.automatic == [] && stage.preselected.isEmpty)
        #expect(stage.targets.first?.intoOnly == true && stage.targets.first?.into == ["trip"])
        try await refused { _ = try await client.send(spool: stage.spool, targets: .auto) }
        try await refused { _ = try await client.send(spool: stage.spool, targets: .apps([IngestTarget(app: "demo")])) }
        let receipts = try await client.send(spool: stage.spool, targets: .apps([IngestTarget(app: "demo", into: "hm://demo/trip/t1")]))
        #expect(receipts.first?.result == .delivered)
    }
    @Test func intoOnlyWithoutItsItemKindsIsRefused() throws {
        let input: [String: Any] = ["contract":"2.0", "settings": [String](), "app":"demo", "version":"0.00.1", "health":"healthz",
            "ingest":["url":"in", "accepts":["image/*"], "into_only":true]]
        #expect(throws: HMError.self) { try AppContract.parse(JSONSerialization.data(withJSONObject: input)) }
    }
}
