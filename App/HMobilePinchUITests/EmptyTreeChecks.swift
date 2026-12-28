import XCTest

final class EmptyTreeChecks: XCTestCase {
    @MainActor private func start(_ user: String, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_EMPTY_TREE_PORT"]!, "-hmSignIn", user + ":" + user + "-pass"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); openTree(app)
        return app
    }
    @MainActor private func openTree(_ app: XCUIApplication) {
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMtree'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["photo-section-tree"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }
    @MainActor private func empty(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["No tree yet"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Create a tree"].isHittable, app.debugDescription)
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor func testCancelEmptyTreeWritesNothing() {
        let app = start("emptycancel"); defer { app.terminate() }
        empty(app); app.buttons["Create a tree"].tap()
        let name = app.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText("Unsent tree")
        app.buttons["Cancel"].tap(); empty(app)
        app.buttons["HMC home"].tap()
        XCTAssertTrue(app.buttons["Search every app"].waitForExistence(timeout: 5))
    }
    @MainActor func testRefusalRetrySelectsFirstTreeAcrossRestart() {
        let app = start("emptycreate"); defer { app.terminate() }
        empty(app); app.buttons["Create a tree"].tap()
        let name = app.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText("Invented tree")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Invented tree refusal"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(name.value as? String, "Invented tree")
        app.buttons["Save"].tap()
        let selected = app.buttons["Invented tree"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(selected.isSelected)
        XCTAssertFalse(app.staticTexts["No tree yet"].exists)
        XCTAssertTrue(app.staticTexts["No people yet"].waitForExistence(timeout: 10))
        capture(app, "First created tree is visibly selected")
        app.terminate(); app.launch(); openTree(app)
        XCTAssertTrue(selected.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(selected.isSelected)
        XCTAssertTrue(app.staticTexts["No people yet"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        capture(app, "First tree remains selected after cold restart")
    }
    @MainActor func testLargeEmptyTreeCreateAndCancel() {
        let app = start("emptylarge", large: true); defer { app.terminate() }
        empty(app); capture(app, "Empty tree at maximum text")
        app.buttons["Create a tree"].tap()
        XCTAssertTrue(app.textFields["Name"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        app.buttons["Cancel"].tap(); empty(app)
    }
}
