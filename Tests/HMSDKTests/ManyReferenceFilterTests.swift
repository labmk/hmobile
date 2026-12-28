import Foundation
import Testing
@testable import HMSDK

struct ManyReferenceFilterTests {
    @Test func aPersonNarrowsPhotographsThroughTheDeclaredManyReference() async throws {
        let entity = try JSONDecoder().decode(ViewEntity.self, from: Data(#"{"kind":"photograph","title":{"en":"Photographs"},"list":{"path":"api/hm/items","filters":[{"key":"who"},{"key":"labels"}]},"detail":{"path":"api/hm/items/{id}"},"fields":[{"key":"name","type":"text","role":"title"},{"key":"who","type":"ref","of":"person","many":true},{"key":"labels","type":"text","many":true}],"layouts":["gallery"]}"#.utf8))
        #expect(entity.filters.map(\.id) == ["who"])
        let host = "people-\(UUID().uuidString).test"
        let log = Stub.register(host) { _ in (200, #"{"items":[{"id":"p2","name":"Invented","who":["hm://hmfoto/person/c"]}],"next":null}"#) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [Stub.self]
        let app = AppClient(base: URL(string: "https://\(host)/hmfoto/")!, auth: StaticToken("invented"), session: URLSession(configuration: config))
        let page = try await app.items(entity, filters: ["who": "c", "labels": "undeclared-array"])
        #expect(page.items.first?["who"] == .array([.string("hm://hmfoto/person/c")]))
        let url = try #require(log.requests.first?.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "who", value: "c")))
        #expect(!query.contains { $0.name == "labels" })
    }
}
