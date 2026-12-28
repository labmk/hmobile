import Foundation
import Testing
import HMSDK

struct TripPassTests {
    static func fixture() throws -> (ViewsDocument, Item) {
        let proposal = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: Repo.root.appendingPathComponent("docs/fixtures/hmtrip-pass-cards.json"))) as? [String: Any])
        var trip = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: Repo.root.appendingPathComponent("docs/fixtures/hmtrip-tools-views.json"))) as? [String: Any])?["entities"] as? [[String: Any]]).first!
        trip["fields"] = (trip["fields"] as? [[String: Any]] ?? []) + [try #require(proposal["trip_field"] as? [String: Any])]
        let doc = try JSONDecoder().decode(ViewsDocument.self, from: JSONSerialization.data(withJSONObject: ["schema":"hm-views/1", "entities":[trip, proposal["entity"]!]]))
        let item = try JSONDecoder().decode(Item.self, from: Data(#"{"id":"t1","pass_cards":["hm://hmtrip/pass/second","hm://hmtrip/pass/first","hm://other/pass/foreign","hm://hmtrip/pass/second"]}"#.utf8))
        return (doc,item)
    }
    @Test func declaredCardRefsKeepServerOrderAndDoNotCrossAppOrKind() throws {
        let (views, item) = try Self.fixture(), trip = try #require(views.entity("trip"))
        let deck = try #require(TripPass.deck(trip: item, entity: trip, views: views, app: "hmtrip"))
        #expect(deck.1 == ["second", "first"])
        #expect(TripPass.deck(trip: item, entity: trip, views: views, app: "other")?.1 == ["foreign"])
    }
    @Test func valuesComeFromDeclaredFieldsAndUnsafeSymbolsAreRefused() throws {
        let (views, _) = try Self.fixture(), entity = try #require(views.entity("pass"))
        var raw: [String: Any] = ["id":"p1", "title":"Invented Air — Bluehaven → Amberport", "who":"Invented Passenger One", "symbol":"api/hm/passes/p1/symbol", "field1_label":"Seat", "field1_value":"4A", "issuerPrivate":"Never parsed", "original":["path":"files/p1", "name":"Invented.pkpass", "mime":"application/vnd.apple.pkpass"]]
        func card() throws -> TripPass { try TripPass(item: JSONDecoder().decode(Item.self, from: JSONSerialization.data(withJSONObject: raw)), entity: entity) }
        let first = try card()
        #expect(first.passenger == "Invented Passenger One" && first.facts.count == 1)
        #expect(first.original?.name == "Invented.pkpass")
        for path in ["../outside", "/wrong", "https://outside.test/code", "api/%2e%2e/escape"] {
            raw["symbol"] = path
            #expect(throws: (any Error).self) { try card() }
        }
        raw["symbol"] = NSNull(); raw["message"] = "INVENTED-UNSUPPORTED"
        #expect(try card().symbol == nil)
        #expect(try card().message == "INVENTED-UNSUPPORTED")
    }
    @Test func originalFileOnlyDeclarationCannotClaimCardCapability() throws {
        let views = try JSONDecoder().decode(ViewsDocument.self, from: Data(contentsOf: Repo.root.appendingPathComponent("docs/fixtures/hmtrip-tools-views.json")))
        let item = try JSONDecoder().decode(Item.self, from: Data(#"{"id":"t1"}"#.utf8))
        let trip = try #require(views.entity("trip"))
        #expect(TripPass.deck(trip: item, entity: trip, views: views, app: "hmtrip") == nil)
    }
}
