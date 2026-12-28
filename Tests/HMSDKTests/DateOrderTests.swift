import Foundation
import Testing
@testable import HMSDK

struct DateOrderTests {
    @Test func sendsOnlyDeclaredDirectionAndKeepsSearchFilterAndCursor() async throws {
        let host = "order-\(UUID().uuidString).test"
        let log = Stub.register(host) { _ in (200, #"{"items":[],"next":null}"#) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [Stub.self]
        let app = AppClient(base: URL(string: "https://\(host)/demo/")!, auth: StaticToken("invented"), session: URLSession(configuration: config))
        func entity(_ order: Bool, date: Bool = true) throws -> ViewEntity {
            let value: [String: Any] = ["kind": "photo", "title": ["en": "Photos"],
                "list": ["path": "items", "search": true, "histogram": true, "order": order,
                         "filters": [["key": "favorite"], ["key": "album", "path": "albums"]]],
                "detail": ["path": "items/{id}"],
                "fields": [["key": "taken", "type": "date", "role": date ? "date" : "subtitle"],
                           ["key": "favorite", "type": "bool"]], "layouts": ["gallery"]]
            return try JSONDecoder().decode(ViewEntity.self, from: JSONSerialization.data(withJSONObject: value))
        }
        let photo = try entity(true)
        _ = try await app.items(photo, after: "opaque-oldest", q: "invented", filters: ["favorite": "true"], order: .oldest)
        let query = URLComponents(url: try #require(log.requests.first?.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        #expect(values["order"] == "oldest" && values["after"] == "opaque-oldest")
        #expect(values["q"] == "invented" && values["favorite"] == "true")
        _ = try await app.items(photo, filters: ["album": "invented"], order: .oldest)
        _ = try await app.items(photo, until: "2026-01", order: .oldest)
        _ = try await app.items(try entity(false), order: .oldest)
        _ = try await app.items(try entity(true, date: false), order: .oldest)
        for request in log.requests.dropFirst() {
            #expect(!(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains { $0.name == "order" })
        }
    }
}
