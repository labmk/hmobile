import Foundation
import Testing
@testable import HMSDK

/// hmobile#252: a tile mark only after 3 minutes of unavailability.
@Suite struct FailureMarksTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func noMarkBeforeThreeMinutes() {
        var m = FailureMarks()
        m.failed("hmtree", at: t0)
        #expect(m.marked(at: t0.addingTimeInterval(179)).isEmpty)
        #expect(m.marked(at: t0.addingTimeInterval(180)) == ["hmtree"])
        #expect(m.nextMark(after: t0.addingTimeInterval(10)) == t0.addingTimeInterval(180))
        #expect(m.nextMark(after: t0.addingTimeInterval(180)) == nil)
    }

    @Test func repeatedFailuresKeepTheFirstAndRecoveryClears() {
        var m = FailureMarks()
        m.failed("hmtrip", at: t0)
        m.failed("hmtrip", at: t0.addingTimeInterval(120))
        #expect(m.marked(at: t0.addingTimeInterval(200)) == ["hmtrip"])
        m.recovered("hmtrip")
        #expect(m.marked(at: t0.addingTimeInterval(400)).isEmpty)
        m.failed("hmtrip", at: t0.addingTimeInterval(400))
        #expect(m.marked(at: t0.addingTimeInterval(500)).isEmpty, "A new outage starts a new clock")
    }

    @Test func zeroDelayMarksAtOnce() {
        var m = FailureMarks()
        m.failed("hmtree", at: t0)
        #expect(m.marked(at: t0, delay: 0) == ["hmtree"])
    }
}
