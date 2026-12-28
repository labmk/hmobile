import Foundation
import Testing
@testable import HMSDK

struct HomeLocationTests {
    func home(_ version: String?) throws -> Home {
        var data: [String: Any] = ["apps": []]
        if let version { data["contract"] = version }
        return try JSONDecoder().decode(Home.self, from: JSONSerialization.data(withJSONObject: data))
    }
    @Test(arguments: [nil, "1.34", "3.35", "garbage"] as [String?])
    func oldServerIsNeverProbed(_ version: String?) async throws {
        let (client, log) = await PersonStubbed().client { _ in (500, "Must not request") }
        #expect(try await client.homeLocation(advertisedBy: home(version)) == nil)
        #expect(log.requests.isEmpty)
    }
    @Test func authenticatedNewServerReadAndBadResponseRefused() async throws {
        let (client, log) = await PersonStubbed().client { _ in
            (200, #"{"precision":"city","lat":52.5,"lon":13.4,"radius_m":8000,"country":"DE","city":"Invented City","timezone":"Europe/Berlin"}"#)
        }
        let location = try await client.homeLocation(advertisedBy: home("2.0"))
        #expect(location?.hasPoint == true && location?.radiusM == 8000)
        #expect(log.requests.count == 1 && log.requests[0].url?.path == "/_hmc/api/location")
        #expect(log.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let (bad, _) = await PersonStubbed().client { _ in (200, #"{"precision":"city","lat":91,"lon":0,"radius_m":8000}"#) }
        await #expect(throws: HMError.decoding("Invalid home location")) { try await bad.homeLocation(advertisedBy: home("1.35")) }
    }
    @Test func validNoneAndFuturePrecisionDoNotDraw() throws {
        let none = try JSONDecoder().decode(HomeLocation.self, from: Data(#"{"precision":"none"}"#.utf8))
        #expect(!none.hasPoint && none.summary == "Not set")
        #expect(!HomeLocation(precision: "future", lat: 0, lon: 0, radiusM: 1).hasPoint)
        #expect(!HomeLocation.validPoint(.nan, 0))
        #expect(!HomeLocation(precision: "city", lat: 0, lon: 0, radiusM: -1).hasPoint)
    }
    @Test func wrappedViewportMembership() {
        let point = HomeLocation(precision: "city", lat: 5, lon: -179, radiusM: 8000)
        #expect(point.isInside(lat: 5, lon: 179, latSpan: 4, lonSpan: 6))
        #expect(!point.isInside(lat: 5, lon: 160, latSpan: 4, lonSpan: 6))
        #expect(!point.isInside(lat: 20, lon: 179, latSpan: 4, lonSpan: 6))
    }
    @Test func locationReferenceIsReadonlyEvenIfDeclaredInstance() throws {
        let setting = try JSONDecoder().decode(Setting.self, from: Data(#"{"key":"home","type":"location","layer":"instance","ref":"hm/location","label":"Home"}"#.utf8))
        #expect(!setting.isWritable)
        let choice = try JSONDecoder().decode(SettingChoice.self, from: Data(#"{"value":"City","at":[52,13],"fills":{"timezone":"Europe/Berlin"}}"#.utf8))
        #expect(choice.at == [52, 13])
    }
    @Test func carriedLocationIsScopedRefusedAndLocked() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let origin = URL(string: "https://home.invalid")!
        let first = try CarriedLauncher(root: root, origin: origin, account: "alice")
        try await first.save(home("1.35"))
        let location = HomeLocation(precision: "city", lat: 52, lon: 13, radiusM: 8000)
        try await first.saveLocation(location)
        let cold = try CarriedLauncher(root: root, origin: origin, account: "alice")
        #expect(try await cold.readLocation() == location)
        let other = try CarriedLauncher(root: root, origin: origin, account: "bob")
        #expect(try await other.readLocation() == nil)
        let remote = try CarriedLauncher(root: root, origin: URL(string: "https://other.invalid")!, account: "alice")
        #expect(try await remote.readLocation() == nil)
        try await cold.refuseLocation()
        try await cold.save(home("1.35"))
        #expect(try await cold.readLocation() == nil)
        try await cold.saveLocation(location)
        try await cold.refuse()
        #expect(try await cold.readLocation() == nil)
        await cold.lock()
        await #expect(throws: CarriedError.locked) { try await cold.readLocation() }
    }
}
