import Foundation
import Testing
import HMSDK

struct SyncCodecTests {
    @Test func finalPageSurvivesDurableRoundTripWithExplicitNullCursor() throws {
        let raw = Data(#"{"as_of":5,"scope":"invented","next":null,"changes":[]}"#.utf8)
        let page = try JSONDecoder().decode(SyncPage.self, from: raw)
        let encoded = try JSONEncoder().encode(page)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["next"] is NSNull)
        #expect(try JSONDecoder().decode(SyncPage.self, from: encoded) == page)
    }
    @Test func corruptedBoundariesAndResourcesAreRefused() throws {
        for raw in [
            #"{"as_of":5,"scope":"invented","changes":[]}"#,
            #"{"as_of":5,"scope":"","next":null,"changes":[]}"#,
            #"{"as_of":5,"scope":"invented","next":"","changes":[]}"#,
            #"{"as_of":5,"scope":"invented","next":null,"changes":[{"uri":"hm://demo/note/1","rev":6,"deleted":true}]}"#,
            #"{"as_of":5,"scope":"invented","next":null,"changes":[{"uri":"hm://demo/note/1","rev":2,"deleted":true,"item":null}]}"#,
            #"{"as_of":5,"scope":"invented","next":null,"changes":[{"uri":"hm://demo/note/1","rev":2,"item":{"id":"2"},"resources":[]}]}"#,
            #"{"as_of":5,"scope":"invented","next":null,"changes":[{"uri":"hm://demo/note/1","rev":2,"deleted":true},{"uri":"hm://demo/note/1","rev":3,"deleted":true}]}"#
        ] { #expect(throws: (any Error).self) { try JSONDecoder().decode(SyncPage.self, from: Data(raw.utf8)) } }
        let invalid = #"{"path":"../escape","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","bytes":1,"mime":"application/pdf","optional":false}"#
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SyncResource.self, from: Data(invalid.utf8)) }
    }
}
