import XCTest

/// `scripts/places-probe`: HMFoto's Places over 25,000 invented carried photos (hmobile#455).
final class PlacesChecks: XCTestCase {
    @MainActor private func server(_ path: String) async throws -> [String: Any] {
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_PLACES_PORT"])
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/__places/\(path)")!)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor private func acknowledged(_ app: String) async throws -> Int {
        (try await server("state")["acknowledged"] as? [String: Int])?[app] ?? 0
    }

    /// News of one app, carried by the sync that a return to the foreground starts.
    @MainActor private func publish(_ name: String, _ app: XCUIApplication, watching: () -> Void = {}) async throws {
        let answer = try await server("news/" + name)
        let rev = try XCTUnwrap(answer["rev"] as? Int)
        // The sync after the one that brings the news names its revision.
        for _ in 0..<12 {
            XCUIDevice.shared.press(.home); app.activate()
            for _ in 0..<6 { watching(); try await Task.sleep(for: .milliseconds(250)) }
            if try await acknowledged(name) >= rev { return }
        }
        XCTFail(name + " never synced")
    }

    @MainActor func testPlacesOverACarriedCopy() async throws {
        continueAfterFailure = false
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_PLACES_PORT"])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedSyncGap", "0", "-hmcOrigin", "http://127.0.0.1:" + port, "-hmSignIn", "alice:alice-pass"]
        app.launch(); defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let tile = app.buttons["hm.home.app.hmfoto"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20), app.debugDescription)
        // The first walk is complete when a later sync names its revision.
        try await publish("hmfoto", app)
        tile.tap()
        let places = app.buttons["Places"].firstMatch, photos = app.buttons["Photographs"].firstMatch
        XCTAssertTrue(places.waitForExistence(timeout: 20), app.debugDescription)
        let map = app.descendants(matching: .any)["hm.carried.map"], list = app.staticTexts["hm.navigation.list"], camera = app.staticTexts["hm.navigation.map"]

        @MainActor func open(_ what: String) {
            let start = Date(); places.tap()
            let all = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '18001 items'"), object: map)
            XCTAssertEqual(XCTWaiter.wait(for: [all], timeout: 30), .completed, app.debugDescription)
            print("PLACES \(what): \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        }
        open("first visit")
        let first = XCTAttachment(screenshot: app.screenshot()); first.name = "places"; first.lifetime = .keepAlways; add(first)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'moved'"), object: camera)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 8), .completed)
        let reads = list.value as? String, span = camera.value as? String

        // Another app's news: the list is not read again.
        try await publish("hmnotes", app)
        XCTAssertEqual(map.value as? String, "18001 items")
        XCTAssertEqual(list.value as? String, reads, "Another app's sync restarted Places")

        // Its own news: the pins stand until the new set is read, and the camera stays.
        var fewer: [String] = []
        try await publish("hmfoto", app) {
            if let value = map.value as? String, value != "18001 items", value != "18002 items" { fewer.append(value) }
        }
        XCTAssertEqual(fewer, [], "Places went back")
        XCTAssertEqual(map.value as? String, "18002 items")
        XCTAssertNotEqual(list.value as? String, reads)
        XCTAssertEqual(camera.value as? String, span)

        // The gallery keeps its place while another app syncs.
        photos.tap()
        let tiles = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'hm.gallery.item.'"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 { app.swipeUp() }
        try await Task.sleep(for: .seconds(2))
        let shown = tiles.allElementsBoundByIndex
            .first { $0.isHittable && $0.frame.midY > app.frame.midY }
        let held = app.descendants(matching: .any)[try XCTUnwrap(shown).identifier].firstMatch, frame = held.frame
        try await publish("hmnotes", app)
        XCTAssertTrue(held.exists)
        XCTAssertEqual(held.frame.midY, frame.midY, accuracy: 2, "The gallery lost its place")

        // The sections stepped aside for the pictures; a scroll up brings them back (hmobile#466).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)))
        XCTAssertTrue(places.waitForExistence(timeout: 5), app.debugDescription)
        let start = Date(); places.tap()
        let again = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '18002 items'"), object: map)
        XCTAssertEqual(XCTWaiter.wait(for: [again], timeout: 30), .completed)
        print("PLACES second visit: \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
    }
}
