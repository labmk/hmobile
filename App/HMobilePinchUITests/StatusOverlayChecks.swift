import XCTest

final class StatusOverlayChecks: XCTestCase {
    private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_STATUS_PORT"]! }
    private func control(_ route: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(string: origin + "/__status/" + route)!)) as! [String: Any]
    }
    @MainActor private func open(_ mode: String, user: String = "alice", large: Bool = false, popover: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        _ = control("reset?mode=" + mode)
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", user + ":" + user + "-pass"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let light = app.buttons["hm.home.status"]
        XCTAssertTrue(light.waitForExistence(timeout: 15))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != 'loading'"), object: light)], timeout: 10), .completed)
        guard popover else { return app }
        light.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.status.connection"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        return app
    }
    @MainActor private func rows(_ app: XCUIApplication) -> (XCUIElement, XCUIElement) {
        let attention = app.descendants(matching: .any)["hm.status.attention"].firstMatch
        let connection = app.descendants(matching: .any)["hm.status.connection"].firstMatch
        XCTAssertTrue(attention.exists); XCTAssertTrue(connection.exists)
        XCTAssertGreaterThanOrEqual(attention.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(connection.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(connection.frame.minY, attention.frame.maxY)
        XCTAssertFalse(app.buttons["Retry connection"].exists)
        XCTAssertFalse(app.buttons["Needs attention"].exists)
        return (attention, connection)
    }
    @MainActor func testSeverityInListAndReport() {
        let app = open("severity"); defer { app.terminate() }
        let (attention, _) = rows(app)
        XCTAssertEqual(attention.label, "Needs attention: 2")
        attention.tap()
        for (index, label) in ["Red", "Yellow", "Unknown"].enumerated() {
            let marker = app.images["attention-severity-demo:\(index)"].firstMatch
            XCTAssertTrue(marker.waitForExistence(timeout: 8))
            XCTAssertEqual(marker.label, label)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Severity list"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["attention-details-demo:0"].tap()
        XCTAssertTrue(app.navigationBars["Attention item"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.images["attention-severity-demo:0"].firstMatch.label, "Red")
    }

    @MainActor func testPositiveCountAndHealthyConnectionAreIndependent() {
        let app = open("positive"); defer { app.terminate() }
        let (attention, connection) = rows(app)
        XCTAssertEqual(attention.label, "Needs attention: 3")
        XCTAssertEqual(connection.label, "Connection: OK")
        XCTAssertEqual(connection.elementType, .staticText)
        attention.tap()
        XCTAssertTrue(app.navigationBars["Attention"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["HMC needs attention"].exists)
    }
    @MainActor func testZeroHistoryAndUnavailableRemainHonest() {
        for mode in ["zero", "unavailable"] {
            let app = open(mode)
            let (attention, connection) = rows(app)
            XCTAssertEqual(attention.label, mode == "zero" ? "Needs attention: 0" : "Needs attention: Unavailable")
            XCTAssertEqual(attention.elementType, mode == "zero" ? .button : .staticText)
            XCTAssertEqual(connection.label, "Connection: OK")
            app.terminate()
        }
    }
    @MainActor func testMemberOnlySeesConnectionWhenCountsAreUnavailable() {
        let app = open("member", user: "bob"); defer { app.terminate() }
        XCTAssertEqual(app.staticTexts["hm.status.connection"].label, "Connection: OK")
        XCTAssertFalse(app.descendants(matching: .any)["hm.status.attention"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["hm.status.badge-total"].exists)
        XCTAssertFalse(app.staticTexts["App and HMC waiting count unavailable"].exists)
        XCTAssertGreaterThan(control("stats")["memberBadgeReads"] as? Int ?? 0, 0)
    }
    @MainActor func testFailedConnectionRetriesOnceAndRecovers() {
        let app = open("blocked"); defer { app.terminate() }
        let (_, connection) = rows(app)
        XCTAssertEqual(connection.label, "Connection: Not OK")
        let baseline = control("arm")["homeReads"] as! Int
        XCTAssertTrue(connection.isEnabled);connection.tap()
        XCTAssertFalse(connection.isEnabled)
        connection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(control("stats")["homeReads"] as? Int, baseline + 1)
        _ = control("release")
        let healthy = app.staticTexts["Connection: OK"]
        XCTAssertTrue(healthy.waitForExistence(timeout: 10))
        XCTAssertEqual(control("stats")["homeReads"] as? Int, baseline + 1)
        XCTAssertTrue(app.staticTexts["HMC needs attention"].exists)
    }
    @MainActor func testPaperHomeControlsAndNavigation() {
        let app = open("paper", popover: false)
        defer { app.terminate() }
        let title = app.staticTexts["HMC"]
        let search = app.buttons["Search every app"]
        let status = app.buttons["hm.home.status"]
        let uploads = app.buttons["hm.home.uploads"]
        let settings = app.buttons["Settings menu"]
        let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch
        let vault = app.buttons["hm.home.app.demo"]
        XCTAssertTrue(vault.waitForExistence(timeout: 10))
        XCTAssertEqual(vault.label, "Vaultwarden")
        XCTAssertFalse(app.navigationBars["HMC"].exists)
        XCTAssertLessThan(title.frame.maxX, search.frame.minX)
        for control in [search, status, account, settings, uploads] {
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS '3 need attention'"), object: status)], timeout: 10), .completed)
        XCTAssertTrue(app.buttons["hm.home.catalogue"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Paper Home"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        search.tap()
        XCTAssertTrue(app.textFields["Search every app"].waitForExistence(timeout: 6))
        app.buttons["Cancel"].tap()
        settings.tap()
        XCTAssertTrue(app.buttons["System"].waitForExistence(timeout: 6))
        app.buttons["System"].tap()
        let system = app.navigationBars["System"]
        XCTAssertTrue(system.waitForExistence(timeout: 10))
        system.buttons.firstMatch.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 6))

        uploads.tap()
        let uploadsPage = app.navigationBars["Uploads"]
        XCTAssertTrue(uploadsPage.waitForExistence(timeout: 10))
        let back = uploadsPage.buttons["Back"]
        XCTAssertTrue(back.isHittable)
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        let uploadImage = XCTAttachment(screenshot: app.screenshot())
        uploadImage.name = "Paper uploads"
        uploadImage.lifetime = .keepAlways
        add(uploadImage)
        back.tap()
        XCTAssertTrue(vault.waitForExistence(timeout: 6))
        account.tap()
        app.buttons["Info"].tap()
        let info = app.navigationBars["Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 10))
        info.buttons.firstMatch.tap()
        XCTAssertTrue(status.isHittable)
    }

    @MainActor func testLargestTextTwoRows() {
        let app = open("large", large: true); defer { app.terminate() }
        let (attention, connection) = rows(app)
        XCTAssertTrue(attention.isHittable)
        XCTAssertTrue(connection.isHittable)
        XCTAssertTrue(app.frame.contains(attention.frame))
        XCTAssertTrue(app.frame.contains(connection.frame))
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.lifetime = .keepAlways;add(screenshot)
    }
}
