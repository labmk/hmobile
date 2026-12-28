import XCTest

/// The Notifications switch, this phone's registration on the pinned mock, and a tapped message
/// (scripts/push-probe delivers it with simctl). Real delivery through Apple is a phone check.
final class PushChecks: XCTestCase {
    @MainActor private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PUSH_PORT"]! }
    @MainActor private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    @MainActor @discardableResult private func control(_ route: String) async throws -> [[String: Any]] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: origin + "/__push/" + route)!)
        return try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
    }
    @MainActor private func registered(_ count: Int) async throws -> [[String: Any]] {
        for _ in 0..<100 {
            let rows = try await control("state")
            if rows.count == count { return rows }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("HMC never held \(count) installation(s)")
        return []
    }
    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", "alice:alice-pass"] + extra
        app.launch()
        return app
    }
    @MainActor private func openSettings(_ app: XCUIApplication) {
        let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 20))
        account.tap()
        XCTAssertTrue(app.buttons["App settings"].waitForExistence(timeout: 10))
        app.buttons["App settings"].tap()
    }
    @MainActor private func toggle(_ app: XCUIApplication) -> XCUIElement {
        let row = app.switches["hm.push.switch"].firstMatch
        for _ in 0..<6 { if row.exists && row.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(row.exists)
        return row
    }
    @MainActor private func flip(_ row: XCUIElement) {
        let inner = row.switches.firstMatch
        (inner.exists ? inner : row).tap()
    }
    @MainActor private func value(_ row: XCUIElement, _ value: String) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: row)], timeout: 15), .completed)
    }
    @MainActor private func enabled(_ row: XCUIElement) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: row)], timeout: 15), .completed)
    }
    @MainActor private func tapMessage(_ title: String) {
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'NotificationShortLookView' AND label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "No banner for \(title)")
        banner.tap()
    }
    @MainActor private func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    @MainActor func test1WithoutAKeyTheSwitchSaysWhy() async throws {
        try await control("reset?platforms=")
        let app = launch(); defer { app.terminate() }
        openSettings(app)
        let row = toggle(app)
        XCTAssertFalse(row.isEnabled)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'adds the Apple key'")).firstMatch.waitForExistence(timeout: 10))
        picture(app, "No Apple key")
    }

    /// The badge prompt comes first on a real phone, and asks for the badge alone. Turning push on
    /// afterwards must still end in visible messages.
    @MainActor func test2RegistersAndAMessageOpensItsItem() async throws {
        try await control("reset?platforms=apns")
        let app = launch(["-hmBadgePrompt"]); defer { app.terminate() }
        let allow = springboard.buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "No badge prompt"); allow.tap()
        openSettings(app)
        let row = toggle(app)
        enabled(row); flip(row)
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let held = try await registered(1)
        XCTAssertEqual(held.first?["environment"] as? String, "development")
        XCTAssertEqual(held.first?["handle"] as? String, "alice")
        value(row, "1")
        XCTAssertFalse(app.staticTexts["hm.push.problem"].exists)
        picture(app, "Notifications on")

        XCUIDevice.shared.press(.home)
        try await control("send?key=health:demo&title=Invented%20health")
        tapMessage("Invented health")
        XCTAssertTrue(app.staticTexts["Reported by HMC"].waitForExistence(timeout: 15), "The item did not open")
        XCTAssertTrue(app.staticTexts["HMdemo is not answering its health check"].exists)
        picture(app, "Tapped item")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["attention-details-health:demo"].waitForExistence(timeout: 10))

        // While the app is on screen the message still shows; an item that is gone leaves the list.
        try await control("send?key=health:gone&title=Invented%20past")
        tapMessage("Invented past")
        XCTAssertTrue(app.buttons["attention-details-health:demo"].waitForExistence(timeout: 15))
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(app.staticTexts["Reported by HMC"].exists)
    }

    @MainActor func test3OffAndSignOutBothEndTheRegistration() async throws {
        try await control("reset?platforms=apns")
        let app = launch(); defer { app.terminate() }
        // The choice made before stands for this person on this HMC, so a start registers again.
        _ = try await registered(1)
        openSettings(app)
        let row = toggle(app)
        value(row, "1"); enabled(row); flip(row); value(row, "0")
        _ = try await registered(0)
        enabled(row); flip(row); value(row, "1")
        _ = try await registered(1)
        let out = app.buttons["Sign out"]
        for _ in 0..<10 { if out.exists && out.isHittable { break }; app.swipeUp() }
        out.tap(); app.alerts.buttons["Sign out"].tap()
        _ = try await registered(0)
        XCTAssertTrue(app.buttons["Sign in"].firstMatch.waitForExistence(timeout: 15))
    }
}
