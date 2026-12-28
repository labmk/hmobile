import XCTest

final class CompatibleRecoveryChecks: XCTestCase {
    @MainActor func testCompatibleCopyLinksAndClearsOriginalRow() throws {
        continueAfterFailure = false
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_RECOVERY_PORT"])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:\(port)",
                               "-hmSignIn", "alice:alice-pass"]
        app.launch()
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 20), app.debugDescription)
        uploads.tap()
        let send = app.buttons["Send compatible copy"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), app.debugDescription)
        if !send.isHittable { app.swipeUp() }
        send.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 20), app.debugDescription)
        let copy = app.staticTexts["Invented original (compatible).jpg"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Invented original.HEIC"].exists)
    }
}
