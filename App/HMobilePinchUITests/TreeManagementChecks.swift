import XCTest

final class TreeManagementChecks: XCTestCase {
    @MainActor private func openTrees() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_TREE_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMtree'")).firstMatch.tap()
        // The wrench holds the app's own settings; the account menu is the same in every app (hmkit design/maui.md, P5).
        let tools = app.buttons["HMtree tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 15)); tools.tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5), "Tree management belongs in the app's tools")
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Trees"].waitForExistence(timeout: 5)); app.buttons["Trees"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Other tree'")).firstMatch.waitForExistence(timeout: 10))
        return app
    }
    @MainActor private func replace(_ field: XCUIElement, _ value: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // A centred tap can put the caret before existing text on newer iOS.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String)?.count ?? 0))
        field.typeText(value)
        XCTAssertEqual(field.value as? String, value)
    }
    @MainActor func testTreeLifecycleAndCancel() {
        let app = openTrees(); defer { app.terminate() }
        let create = app.buttons["Create a tree"]
        XCTAssertTrue(create.exists); create.tap()
        replace(app.textFields["Name"], "Never saved")
        app.buttons["Cancel"].tap()
        create.tap(); replace(app.textFields["Name"], "Scratch tree"); app.buttons["Save"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Scratch tree'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10)); row.tap()
        XCTAssertTrue(app.buttons["Rename"].waitForExistence(timeout: 10), app.debugDescription); app.buttons["Rename"].tap()
        replace(app.textFields["Name"], "Renamed scratch"); app.buttons["Save"].tap()
        XCTAssertFalse(app.buttons["Cancel"].exists)
        XCTAssertTrue(app.buttons["Archive"].waitForExistence(timeout: 5)); app.buttons["Archive"].tap()
        let archived = app.descendants(matching: .any)["hm.field.archived"].firstMatch
        XCTAssertTrue(NSPredicate(format: "label ENDSWITH 'Yes' OR value == 'Yes'").evaluate(with: archived) || XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH 'Yes' OR value == 'Yes'"), object: archived)], timeout: 5) == .completed, app.debugDescription)
        app.buttons["Unarchive"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH 'No' OR value == 'No'"), object: archived)], timeout: 5), .completed, app.debugDescription)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Renamed scratch'")).firstMatch.waitForExistence(timeout: 5))
    }
    @MainActor func testOwnerRefusalAndBackHome() {
        let app = openTrees(); defer { app.terminate() }
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Other tree'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Archive"].waitForExistence(timeout: 10), app.debugDescription); app.buttons["Archive"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Not allowed:'")).firstMatch.waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["HMtree menu"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Trees"].exists)
        app.buttons["HMC home"].tap()
        XCTAssertTrue(app.buttons["Search every app"].waitForExistence(timeout: 5))
    }
}
