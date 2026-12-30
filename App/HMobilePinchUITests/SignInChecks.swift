import XCTest
import SwiftUI
import UIKit

final class SignInChecks: XCTestCase {
    @MainActor func testAddressRequiredOnFirstSignIn() throws {
        continueAfterFailure = false
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_ADMIN_PORT"])
        let origin = "http://127.0.0.1:" + port
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }

        let address = app.textFields["HMC address"]
        XCTAssertTrue(address.waitForExistence(timeout: 15))
        XCTAssertEqual(address.value as? String, address.placeholderValue)
        XCTAssertTrue(app.staticTexts["Enter the HMC address you use in your browser. The app uses HTTPS by default."].exists)
        XCTAssertFalse(app.buttons["hm.signin.passkey"].exists)

        let username = app.textFields["Username"]
        username.tap()
        username.typeText("alice")
        let passphrase = app.secureTextFields["sign-in-passphrase"]
        passphrase.tap()
        passphrase.typeText("alice-pass")
        let signIn = app.buttons["Sign in"]
        XCTAssertFalse(signIn.isEnabled)

        address.tap()
        address.typeText(origin)
        XCTAssertTrue(signIn.isEnabled)
        signIn.tap()
        let uploadsOff = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch
        XCTAssertTrue(uploadsOff.waitForExistence(timeout: 20))

        app.terminate()
        app.launch()
        XCTAssertTrue(uploadsOff.waitForExistence(timeout: 20))
    }

    @MainActor func testCacheIsolation() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let origin = "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_ADMIN_PORT"]!
        for stage in ["seed", "offline", "logout", "reopen", "expired", "reopen", "rejected", "reopen"] {
            app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmCacheProbe", stage]
            app.launch()
            let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Cache check '")).firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 30), stage)
            XCTAssertEqual(status.label, "Cache check passed", stage)
            app.terminate()
        }
    }

    @MainActor func testMomentaryMaskTransitions() {
        let input = HeldPassphraseInput(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        input.text = "invented-passphrase"
        XCTAssertTrue(input.isSecureTextEntry)
        for end in [UIControl.Event.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit] {
            input.revealButton.sendActions(for: .touchDown)
            XCTAssertFalse(input.isSecureTextEntry)
            XCTAssertEqual(input.text, "invented-passphrase")
            input.revealButton.sendActions(for: end)
            XCTAssertTrue(input.isSecureTextEntry)
            XCTAssertEqual(input.text, "invented-passphrase")
        }
        input.revealButton.sendActions(for: .touchDown)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertTrue(input.isSecureTextEntry)
        input.revealButton.sendActions(for: .touchDown)
        input.isEnabled = false
        XCTAssertTrue(input.isSecureTextEntry)
        input.isEnabled = true
        let coordinator = MomentaryPassphraseField(text: .constant("invented-passphrase"), submit: {}).makeCoordinator()
        input.revealButton.sendActions(for: .touchDown)
        coordinator.textFieldDidEndEditing(input)
        XCTAssertTrue(input.isSecureTextEntry)
    }
    @MainActor func testNativeSignInAndRevealRelease() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_ADMIN_PORT"]!]
        app.launch(); defer { app.terminate() }
        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 15)); username.tap(); username.typeText("alice")
        let password = app.secureTextFields["sign-in-passphrase"]
        XCTAssertTrue(password.exists); password.tap(); password.typeText("wrong")
        let reveal = app.buttons["sign-in-reveal"]
        // XCTest reports accessibility coordinates as floating-point values.
        XCTAssertGreaterThanOrEqual(reveal.frame.width, 44 - 0.001)
        XCTAssertGreaterThanOrEqual(reveal.frame.height, 44 - 0.001)
        reveal.press(forDuration: 1)
        XCTAssertTrue(password.exists)
        XCTAssertNotEqual(password.value as? String, "wrong")
        reveal.press(forDuration: 0.1, thenDragTo: username)
        XCTAssertTrue(password.exists)
        app.buttons["Sign in"].tap()
        XCTAssertTrue(app.staticTexts["Wrong username or passphrase."].waitForExistence(timeout: 10))
        password.tap(); password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "alice-pass")
        app.buttons["Sign in"].tap()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
    }
}
