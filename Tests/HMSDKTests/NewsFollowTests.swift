import Foundation
import Testing
@testable import HMSDK

@Suite struct NewsFollowTests {
    private func read<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try JSONDecoder().decode(type, from: Data(json.utf8)) }

    @Test func aThreadIsSentAsItWasRead() throws {
        let t = try read(NewsThread.self, #"{"id":"7","name":"Energy","words_any":"wind farm, grid,, Grid","words_none":null,"days":30,"feeds":"A, B","feed_ids":["2","9"],"household":true,"editable":true}"#)
        #expect(t.any == ["wind farm", "grid"] && t.none.isEmpty && t.editable && t.household)
        #expect(t.body == ["name": .string("Energy"), "words_any": .string("wind farm, grid"), "words_none": .string(""), "days": .number(30),
                           "feed_ids": .array([.string("2"), .string("9")]), "household": .bool(true)])
    }

    @Test func aCopyWithoutFeedNumbersIsNotEditable() throws {
        let item = Item(id: "3", values: ["name": .string("Berlin"), "days": .number(7), "feeds": .string("A"), "words_any": .null])
        let t = try #require(item.decoded(NewsThread.self))
        #expect(t.id == "3" && t.feeds == "A" && !t.editable)
    }

    @Test func aRuleNeedsANameAndSomethingToDo() throws {
        var r = try read(NewsRule.self, #"{"name":"Mute: x","about":"x","do_mute":true,"do_feed":false,"min_heat":"2.5"}"#)
        #expect(r.valid && r.id.isEmpty && r.look["min_heat"] == .string("2.5"))
        r.mute = false
        #expect(!r.valid)
        #expect(NewsRule().alert && NewsRule().look["min_heat"] == .string("0"))
    }
}
