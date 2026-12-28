import XCTest

/// Settings are HMC's web pages (docs/architecture.md): the search over its index, a result at its
/// field, the App Store, Back and the phone's text size. Against HMC's own menu fixture, invented data.
final class WebSettingsChecks: XCTestCase {
    @MainActor private func open(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile"), env = ProcessInfo.processInfo.environment
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", env["HM_WEB_ORIGIN"]!, "-hmSignIn", env["HM_WEB_SIGNIN"]!] + extra
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        XCTAssertTrue(app.buttons["Settings menu"].waitForExistence(timeout: 20), app.debugDescription)
        return app
    }
    @MainActor private func keep(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor private func search(_ text: String, _ app: XCUIApplication) {
        app.buttons["Settings menu"].tap(); app.buttons["Search settings"].tap()
        let field = app.textFields["settings-search-query"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription); field.typeText(text)
    }

    @MainActor func testSearchOpensThePageAtTheField() {
        let app = open()
        search("quiet", app)
        let began = Date()
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settings-result-' AND label CONTAINS 'Quiet hours'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(Date().timeIntervalSince(began), 3, "the search reads one index")
        keep("search", app); result.tap()
        let heading = app.webViews.staticTexts["Notifications"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
        let quiet = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Quiet hours'")).firstMatch
        XCTAssertTrue(quiet.waitForExistence(timeout: 5) && quiet.isHittable, app.debugDescription)
        Thread.sleep(forTimeInterval: 1); keep("quiet-hours", app)
        app.buttons["HMC home"].tap()
        XCTAssertTrue(app.buttons["Settings menu"].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor func testTheMenuAndTheStoreAreWebPages() {
        let app = open()
        XCTAssertTrue(app.buttons["hm.home.catalogue"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["hm.home.catalogue"].tap()
        XCTAssertTrue(app.webViews.staticTexts["App Store"].waitForExistence(timeout: 10), app.debugDescription)
        keep("store", app); app.buttons["HMC home"].tap()
        app.buttons["Settings menu"].tap(); app.buttons["System"].tap()
        let audit = app.webViews.links.matching(NSPredicate(format: "label BEGINSWITH 'Web access'")).firstMatch
        XCTAssertTrue(audit.waitForExistence(timeout: 10), app.debugDescription); keep("system", app); audit.tap()
        let back = app.webViews.links.matching(NSPredicate(format: "label CONTAINS 'Back'")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription); keep("web-access", app); back.tap()
        XCTAssertTrue(app.webViews.staticTexts["Keep it running"].waitForExistence(timeout: 10), app.debugDescription)
    }

    /// hmobile#511: the page's own heading repeated the header's words right under them.
    @MainActor func testAPageIsTitledOnce() {
        let app = open()
        func drawn(_ heading: String) -> Bool {
            // The words inside keep their size; the heading around them is what is drawn or not.
            app.webViews.otherElements.matching(NSPredicate(format: "label == %@", heading)).allElementsBoundByIndex.contains { $0.frame.width > 2 && $0.frame.minY < 260 }
        }
        app.buttons["Settings menu"].tap(); app.buttons["System"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Keep it running"].waitForExistence(timeout: 10), app.debugDescription)
        keep("titled-system", app); XCTAssertFalse(drawn("System"), app.debugDescription)
        app.buttons["HMC home"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account: '")).firstMatch.tap(); app.buttons["Account"].firstMatch.tap()
        let profile = app.buttons["Profile settings"]; XCTAssertTrue(profile.waitForExistence(timeout: 10), app.debugDescription); profile.tap()
        XCTAssertTrue(app.webViews.otherElements["Account"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["hm.web.loading"].firstMatch.waitForNonExistence(timeout: 20)); Thread.sleep(forTimeInterval: 1)
        keep("titled-profile", app); XCTAssertFalse(drawn("Account"), app.debugDescription)
    }

    @MainActor func testPagesFollowTheTextSize() {
        func height(_ extra: [String], _ name: String) -> CGFloat {
            let app = open(extra)
            app.buttons["Settings menu"].tap(); app.buttons["System"].tap()
            let caption = app.webViews.staticTexts["Keep it running"].firstMatch
            XCTAssertTrue(caption.waitForExistence(timeout: 10), app.debugDescription)
            Thread.sleep(forTimeInterval: 3); keep(name, app); defer { app.terminate() }
            return caption.frame.height
        }
        let standard = height(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"], "text-standard")
        let large = height(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"], "text-large")
        XCTAssertGreaterThan(large, standard * 1.5)
    }
}
