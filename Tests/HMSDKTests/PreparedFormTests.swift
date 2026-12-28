import Foundation
import Testing
@testable import HMSDK

@Suite struct PreparedForms {
    static func action(_ type: String = "string", choices: [String]? = nil) throws -> ViewAction {
        var field: [String: Any] = ["key": "description", "type": type, "label": "Description"]
        if let choices { field["choices"] = choices }
        return try JSONDecoder().decode(ViewAction.self, from: JSONSerialization.data(withJSONObject: [
            "id": "describe", "label": ["en": "Describe"], "method": "PATCH",
            "path": "api/items/{id}", "prepare": "api/items/{id}/describe", "form": [field]
        ]))
    }

    @Test func separateValuesAndProposalsArePreserved() throws {
        let action = try Self.action()
        let result = try PreparedForm.parse(Data(#"{"values":{"description":"By a person"},"proposals":{"description":"Model words"}}"#.utf8), for: action)
        #expect(result.values == ["description": "By a person"])
        #expect(result.proposals == ["description": "Model words"])
        // Compare against the stored item, not the proposal: an unchanged suggestion is savable.
        let blank = Item(id: "1", values: ["description": ""])
        #expect(action.prefill(blank).values["description"]?.value != .string("Model words"))
    }

    @Test(arguments: [
        #"{}"#, #"{"values":{},"proposals":{},"extra":true}"#,
        #"{"values":{"unknown":"text"},"proposals":{}}"#,
        #"{"values":{"description":true},"proposals":{}}"#,
        #"{"values":{},"proposals":{"description":1}}"#,
        #"{"values":{},"proposals":{"unknown":"text"}}"#
    ])
    func malformedResponsesFail(_ body: String) throws {
        let action = try Self.action()
        #expect(throws: HMError.self) { try PreparedForm.parse(Data(body.utf8), for: action) }
    }

    @Test func typedValuesAndSecrets() throws {
        let cases: [(String, JSONValue, JSONValue)] = [
            ("int", 3, true), ("bool", false, 0), ("enum", "one", "two"),
            ("date", "2028-02-29", "2026-02-29"),
            ("datetime", "2026-10-27T12:00:00+01:00", "2026-10-27T12:00:00")
        ]
        for (type, good, bad) in cases {
            let action = try Self.action(type, choices: type == "enum" ? ["one"] : nil)
            func body(_ v: JSONValue) throws -> Data {
                try JSONEncoder().encode(["values": JSONValue.object(["description": v]), "proposals": .object([:])])
            }
            #expect(try PreparedForm.parse(body(good), for: action).values["description"] == good)
            #expect(throws: HMError.self) { try PreparedForm.parse(body(bad), for: action) }
        }
        let secret = try Self.action("secret")
        #expect(throws: HMError.self) {
            try PreparedForm.parse(Data(#"{"values":{"description":"synthetic"},"proposals":{}}"#.utf8), for: secret)
        }
    }
}

extension ViewsAgainstMockHMC {
    @Test func preparingDoesNotSaveAndExplicitSubmissionDoes() async throws {
        let mock = try await Self.start(); let app = mock.1
        let note = try #require(try await Self.views(app).entity("note"))
        let action = try #require(note.actions.first { $0.prepare != nil })
        let before = try await app.item(note, "1")
        let proposal = try await app.prepare(action, "1")
        #expect(proposal.values["label"] == before["label"])
        #expect(proposal.proposals["label"] == "A suggested label")
        #expect(try await app.item(note, "1") == before)
        let saved = try await app.perform(action, "1", ["label": .string(try #require(proposal.proposals["label"]))])
        #expect(saved?["label"] == "A suggested label")
        let bob = try await Self.start("bob")
        await #expect(throws: HMError.forbidden("only its owner edits it")) { try await bob.1.prepare(action, "1") }
    }
}

@Suite struct OrderedContentForms {
    static func action(_ method: String = "PUT") throws -> ViewAction {
        let body = """
        {"id":"replace","label":{"en":"Edit photos"},"method":"\(method)","path":"api/hm/collections/{id}","form":[
        {"key":"title","type":"string","label":"Title"},
        {"key":"items","type":"items","of":"photo","label":"Photos"},
        {"key":"chapters","type":"lines","max":3,"label":"Chapters"}]}
        """
        return try JSONDecoder().decode(ViewAction.self, from: Data(body.utf8))
    }
    @Test func orderedPrefillAndReplacementPreserveUneditedFields() throws {
        let action = try Self.action()
        let item = Item(id: "album", values: ["title": "Invented weekend", "items": .array(["hm://demo/photo/p2", "hm://demo/photo/p1"]), "chapters": .array(["1: Saturday"])])
        #expect(action.form.last?.contentLineLimit == 3)
        #expect(action.prefill(item).values["items"]?.value == .array(["p2", "p1"]))
        #expect(action.submission(["items": .array(["p1", "p2"])], from: item) == ["title": "Invented weekend", "items": .array(["p1", "p2"]), "chapters": .array(["1: Saturday"])])
        #expect(try Self.action("PATCH").submission(["title": "Renamed"], from: item) == ["title": "Renamed"])
    }
}
