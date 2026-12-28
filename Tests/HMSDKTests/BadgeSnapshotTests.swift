import Foundation
import Testing
@testable import HMSDK

struct BadgeSnapshotTests {
    private func body() -> [String: Any] {
        ["as_of": "2026-11-01T10:00:00Z", "complete": true, "total": 4, "hmc": ["attention": 0],
         "apps": [["app": "demo", "state": "ok", "count": 4, "attention": 2, "incoming": 2, "as_of": "2026-11-01T10:00:00Z"]]]
    }
    @Test func contradictoryOrIncompleteSnapshotsAreRefused() throws {
        for mutation in ["duplicate", "total", "complete", "negative", "unknown", "missing", "failed", "stale", "bool", "fraction", "overflow"] {
            var value = body(), rows = value["apps"] as! [[String: Any]]
            switch mutation {
            case "duplicate": rows.append(rows[0]); value["total"] = 8
            case "total": value["total"] = 7
            case "complete": value["complete"] = false
            case "negative": rows[0]["incoming"] = -1
            case "unknown": rows[0]["state"] = "undocumented"
            case "missing": rows[0].removeValue(forKey: "incoming")
            case "failed": rows[0]["state"] = "failed"; value["complete"] = false
            case "stale": rows[0]["state"] = "stale"; rows[0]["as_of"] = NSNull(); value["complete"] = false
            case "bool": rows[0]["count"] = true
            case "fraction": rows[0]["count"] = 4.5
            case "overflow": rows[0]["attention"] = Int.max; rows[0]["incoming"] = 1; rows[0]["count"] = Int.max; value["total"] = Int.max
            default: Issue.record("Unrecognized mutation")
            }
            value["apps"] = rows
            do { _ = try BadgeSnapshot.parse(JSONSerialization.data(withJSONObject: value)); Issue.record("Accepted malformed snapshot: \(mutation)") }
            catch HMError.contract {}
        }
    }
    @Test func failedIncomingIsUnknownAndStaleValuesRetainTheirReadTime() throws {
        var value = body(), rows = value["apps"] as! [[String: Any]]
        rows[0].merge(["state": "failed", "count": 2, "incoming": NSNull(), "as_of": NSNull()]) { _, new in new }
        value["apps"] = rows; value["total"] = 2; value["complete"] = false
        let failed = try BadgeSnapshot.parse(JSONSerialization.data(withJSONObject: value))
        #expect(!failed.complete && failed.total == 2)
        #expect(failed.apps[0].incoming == nil && failed.apps[0].state == .failed)
        value = body(); rows = value["apps"] as! [[String: Any]]
        rows[0]["state"] = "stale"; value["apps"] = rows; value["complete"] = false
        let stale = try BadgeSnapshot.parse(JSONSerialization.data(withJSONObject: value))
        #expect(stale.total == 4 && !stale.complete)
        #expect(stale.apps[0].incoming == 2 && stale.apps[0].asOf == "2026-11-01T10:00:00Z")
    }
}
