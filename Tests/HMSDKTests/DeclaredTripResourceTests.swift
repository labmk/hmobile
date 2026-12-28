import Foundation
import Testing
@testable import HMSDK

struct DeclaredTripResourceTests {
    @Test func originalFilesAreAuthenticatedIndependentAndUnchanged() async throws {
        let (mock, app) = try await ViewsAgainstMockHMC.start()
        defer { withExtendedLifetime(mock) {} }
        let views = try await ViewsAgainstMockHMC.views(app)
        let entity = try #require(views.entity("photo"))
        let first = try #require(try await app.items(entity).items.first)
        let detail = try await app.item(entity, first.id)
        let resources = FileResource.values(detail["attachment"])
        #expect(resources.map(\.name) == ["kit.pdf", "ticket.pkpass"])
        #expect(resources.map(\.mime) == ["application/pdf", "application/vnd.apple.pkpass"])
        let pdf = try await app.file(try #require(resources.first))
        #expect(pdf == Data("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".utf8))
        let pass = try await app.file(resources[1])
        #expect(pass == Data([0x50, 0x4b, 0x05, 0x06] + Array(repeating: 0, count: 18)))
        let stranger = AppClient(base: app.base, auth: nil)
        do { _ = try await stranger.file(resources[0]); Issue.record("Unauthenticated original accepted") }
        catch { if case HMError.unauthenticated = error {} else { throw error } }
        var object: [String: JSONValue] = ["path": .string(resources[0].path), "name": .string("kit.pdf"), "mime": .string("application/pdf"), "bytes": .number(1)]
        let mismatched = try #require(FileResource.values(.object(object)).first)
        await #expect(throws: HMError.decoding("Original file length differs from its descriptor")) { try await app.file(mismatched) }
        object["path"] = .string("api/v1/files/gone.pdf")
        await expectHTTP(404) { try await app.file(try #require(FileResource.values(.object(object)).first)) }
    }
    @Test func fileDescriptorsCannotEscapeTheAppOrLocalFolder() {
        for path in ["https://foreign.example/a", "//foreign.example/a", "/_hmc/api/me", "../a", "a/../b", "%2e%2e/a", "a/%2E%2E/b", "%2fa", "a\\b", "file:///a", "a#fragment"] {
            #expect(FileResource.values(.object(["path": .string(path), "name": .string("x.pdf"), "mime": .string("application/pdf")])).isEmpty)
        }
        for name in ["../file", "/tmp/file", "a\\b", ".", "..", "bad\nname"] {
            #expect(FileResource.values(.object(["path": .string("kit?trip=4"), "name": .string(name), "mime": .string("application/pdf")])).isEmpty)
        }
        #expect(FileResource.values(.null).isEmpty)
        #expect(FileResource.values(.object(["path": .string("kit?trip=4"), "name": .string("Invented journey.pdf"), "mime": .string("application/pdf")])).count == 1)
    }
    @Test func conditionalActionsUseThePinnedSharedExpectations() async throws {
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/sdk-cases.json"))) as! [String: Any]
        let test = try #require((manifest["cases"] as? [[String: Any]])?.first { $0["id"] as? String == "views.action-when" })
        let (mock, app) = try await ViewsAgainstMockHMC.start()
        defer { withExtendedLifetime(mock) {} }
        let views = try await ViewsAgainstMockHMC.views(app)
        for step in try #require(test["steps"] as? [[String: Any]]) {
            let args = step["args"] as? [String: Any] ?? [:]
            guard let kind = args["kind"] as? String else { continue }
            let entity = try #require(views.entity(kind)), id = args["id"] as? String ?? ""
            let expected = (step["expect"] as? [String: Any]) ?? [:]
            switch step["op"] as? String {
            case "offered":
                let item = try await app.item(entity, id)
                #expect(entity.itemActions(for: item).map(\.id) == expected["result"] as? [String])
            case "act":
                let action = try #require(entity.actions.first { $0.id == args["action"] as? String })
                let form = try JSONDecoder().decode([String: JSONValue].self, from: JSONSerialization.data(withJSONObject: args["form"] ?? [:]))
                if expected["error"] != nil { await expectHTTP(400) { try await app.perform(action, id, form) } }
                else { #expect(try await app.perform(action, id, form)?["kind"] == .string("sight")) }
            case "detail":
                let item = try await app.item(entity, id)
                #expect(item["name"] == .string("A sight"))
            default: throw MockHMC.Missing(what: "Unknown conditional action operation")
            }
        }
        let place = try #require(views.entity("place"))
        #expect(place.itemActions(for: Item(id: "missing", values: [:])).isEmpty)
    }
    @Test func tripTargetSurvivesEncodingAndHintDecoration() throws {
        let target = IngestTarget(app: "demo", hint: "note", into: "hm://demo/trip/t1")
        #expect(try JSONSerialization.jsonObject(with: Data(IngestTargets.apps([target]).field.utf8)) as? [[String: String]] == [["app": "demo", "hint": "note", "into": "hm://demo/trip/t1"]])
        let raw = #"{"spool":"s","sha256":"x","preselected":[],"automatic":[{"app":"demo","into":"hm://demo/trip/t1"}],"targets":[{"app":"demo","label":"Demo","hints":["note"],"into":["trip"]}]}"#
        let spool = try JSONDecoder().decode(Spooled.self, from: Data(raw.utf8))
        #expect(spool.targets.first?.into == ["trip"])
        #expect(spool.automaticTargets(adding: "note") == .apps([target]))
    }
}
