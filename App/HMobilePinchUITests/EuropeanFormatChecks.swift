import XCTest

final class EuropeanFormatChecks: XCTestCase {
    @MainActor func testUSRegionAndTwelveHourPreference() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_FORMAT_PORT"]!,
            "-hmSignIn", "alice:alice-pass", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
            "-AppleICUForce12HourTime", "YES", "-grid.demo.photo.group", "none"]
        app.launch(); defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        let demo = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 10)); demo.tap()
        let tile = app.buttons.matching(NSPredicate(format: "identifier == 'hm.gallery.item.p1'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20)); tile.tap()
        let instant = ISO8601DateFormatter().date(from: "2026-10-25T14:05:00Z")!
        let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: instant)
        let clock = String(format: "%02d:%02d", parts.hour!, parts.minute!)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "25 October 2026 \(clock)")).firstMatch.waitForExistence(timeout: 10))
        app.buttons["Change date"].tap()
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 10))
        let snapshot = app.datePickers.firstMatch.debugDescription
        print("HM_FORMAT_PICKER " + snapshot)
        XCTAssertFalse(app.buttons["PM"].exists || app.buttons["AM"].exists)
        XCTAssertTrue(snapshot.contains(clock), "Picker must ignore the US 12-hour preference")
        app.buttons["Cancel"].tap()
    }
}
