import XCTest

final class PasskeyChecks: XCTestCase {
    @MainActor private func control(_ mode: String) async throws {
        let origin = "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PASSKEY_PORT"]!
        let (_, response) = try await URLSession.shared.data(from: URL(string: origin + "/__passkey/" + mode)!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }
    @MainActor private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PASSKEY_PORT"]!]
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        XCTAssertTrue(app.textFields["Username"].waitForExistence(timeout: 15), app.debugDescription)
        return app
    }
    @MainActor private func browser(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["hm.signin.passkey"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["hm.signin.passkey"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let consent = springboard.alerts.buttons["Continue"]
        if consent.waitForExistence(timeout: 5) { consent.tap() }
        else if app.alerts.buttons["Continue"].exists { app.alerts.buttons["Continue"].tap() }
    }
    @MainActor func testSystemBrowserHandoffAndAccountManagement() async throws {
        try await control("success")
        let app = launch(); defer { app.terminate() }
        browser(app)
        let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 20), app.debugDescription)
        account.tap(); app.buttons["Account"].tap()
        XCTAssertTrue(app.buttons["hm.account.passkeys"].waitForExistence(timeout: 10)); app.buttons["hm.account.passkeys"].tap()
        XCTAssertTrue(app.buttons["Open HMC Account in Safari"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'sign in as alice'")).firstMatch.exists, app.debugDescription)
        let rename = app.buttons["hm.passkey.rename.invented-key"]
        XCTAssertTrue(rename.waitForExistence(timeout: 10), app.debugDescription)
        rename.tap(); app.buttons["Cancel"].tap()
        XCTAssertTrue(rename.waitForExistence(timeout: 5)); rename.tap()
        let name = app.textFields["hm.passkey.nickname"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap()
        let old = name.value as? String ?? ""; name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + "Renamed invented phone")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Renamed invented phone"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["hm.passkey.remove.invented-key"].tap(); app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Renamed invented phone"].exists)
        app.buttons["hm.passkey.remove.invented-key"].tap(); app.alerts.buttons["Remove"].tap()
        XCTAssertTrue(app.staticTexts["No passkeys yet"].waitForExistence(timeout: 10), app.debugDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Invented passkey controls"; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor func testBrowserCancellationLeavesSignInUsable() async throws {
        try await control("cancel")
        let app = launch(); defer { app.terminate() }
        browser(app)
        let service = XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")
        let cancel = service.buttons["Cancel"].firstMatch
        if cancel.waitForExistence(timeout: 5) { cancel.tap() }
        else {
            let close = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription + service.debugDescription); close.tap()
        }
        XCTAssertTrue(app.buttons["hm.signin.passkey"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["hm.signin.passkey"].isEnabled)
        XCTAssertTrue(app.textFields["Username"].isEnabled)
        try await control("retry")
        browser(app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }
    @MainActor func testAbsentCapabilityKeepsPassphraseSignIn() async throws {
        try await control("absent")
        let app = launch(); defer { app.terminate() }
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(app.buttons["hm.signin.passkey"].exists)
        let user = app.textFields["Username"]; user.tap(); user.typeText("alice")
        let passphrase = app.secureTextFields.firstMatch
        XCTAssertTrue(passphrase.exists); passphrase.tap(); passphrase.typeText("alice-pass\n")
        if app.buttons["Sign in"].exists && app.buttons["Sign in"].isEnabled { app.buttons["Sign in"].tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }
}
