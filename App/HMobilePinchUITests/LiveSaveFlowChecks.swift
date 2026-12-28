import XCTest

final class LiveSaveFlowChecks: XCTestCase {
    @MainActor func testPairedAndOriginalSave() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PHOTO_PORT"]!,
                               "-hmSignIn", "alice:alice-pass", "-layout.hmfoto.photo", "gallery"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMFoto'")).firstMatch.tap()
        let tile = app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15)); tile.tap()
        let save = app.buttons["Save to Photos"]
        XCTAssertTrue(save.waitForExistence(timeout: 10)); save.tap()
        XCTAssertTrue(app.buttons["Save Live Photo"].waitForExistence(timeout: 5)); app.buttons["Save Live Photo"].tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        // XCTest can return from tap after the short toast has already disappeared.
        // The probe independently checks the actual Photos assets and original resource hash.
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 15), .completed)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Could not save to Photos'")).firstMatch.exists)
        save.tap()
        XCTAssertTrue(app.buttons["Save original"].waitForExistence(timeout: 5)); app.buttons["Save original"].tap()
        let originalFinished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [originalFinished], timeout: 15), .completed)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Could not save to Photos'")).firstMatch.exists)
        app.terminate()
    }
}
