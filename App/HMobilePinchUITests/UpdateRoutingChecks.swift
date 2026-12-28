import XCTest

final class UpdateRoutingChecks: XCTestCase {
    @MainActor private func openAttention(_ user: String, largeText: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_UPDATE_PORT"]!, "-hmSignIn", user + ":" + user + "-pass"]
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons["hm.home.status"].tap()
        XCTAssertTrue(app.buttons["hm.status.attention"].waitForExistence(timeout: 5)); app.buttons["hm.status.attention"].tap()
        XCTAssertTrue(app.navigationBars["Attention"].waitForExistence(timeout: 10))
        return app
    }
    @MainActor func testHmcAttentionUpdatesInlineOnce() {
        let app = openAttention("alice"); defer { app.terminate() }
        let offer = app.buttons.matching(NSPredicate(format: "label IN %@", ["Update to v0003", "Review HMC update to v0003"])).firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 10))
        let details = app.buttons["Details"]
        XCTAssertTrue(app.staticTexts["HMC"].exists)
        XCTAssertTrue(app.staticTexts["v0003 available, running v0001"].exists)
        XCTAssertEqual(offer.frame.minY, details.frame.minY, accuracy: 1)
        details.tap()
        XCTAssertTrue(app.navigationBars["Attention item"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.webViews.count, 0)
        app.navigationBars["Attention item"].buttons.element(boundBy: 0).tap()
        offer.tap()
        XCTAssertTrue(app.navigationBars["Attention"].exists)
        XCTAssertFalse(app.sheets.firstMatch.exists)
        XCTAssertFalse(app.navigationBars["Version"].exists)
        XCTAssertTrue(app.staticTexts["Waiting for HMC to restart"].waitForExistence(timeout: 10))
        let check = app.buttons["Check HMC version"]
        XCTAssertTrue(check.waitForExistence(timeout: 10)); check.tap()
        let running = app.descendants(matching: .any).matching(identifier: "hmc-running-version").firstMatch
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0.00.3'"), object: running)], timeout: 10), .completed, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Done"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Waiting for HMC to restart"].exists)
    }
    @MainActor func testManagedUpdateStillUsesManagedOperation() {
        let app = openAttention("managed"); defer { app.terminate() }
        let update = app.buttons["Update to v0002"]
        XCTAssertTrue(update.waitForExistence(timeout: 10))
        let row = app.staticTexts["HMdemo"]
        let y = row.frame.minY
        let details = app.buttons["Details"], ack = app.buttons["attention-ack-newer:demo@v0002"]
        XCTAssertEqual(update.frame.minY, details.frame.minY, accuracy: 1)
        XCTAssertEqual(details.frame.minY, ack.frame.minY, accuracy: 1)
        XCTAssertLessThanOrEqual(update.frame.maxX, details.frame.minX)
        XCTAssertLessThanOrEqual(details.frame.maxX, ack.frame.minX)
        snapshot("attention-inline-update")
        app.buttons["Details"].tap()
        XCTAssertTrue(app.navigationBars["Attention item"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["v0002 available, running v0001"].exists)
        snapshot("attention-managed-details"); XCTAssertTrue(app.staticTexts["App, demo"].exists, app.debugDescription)
        XCTAssertEqual(app.webViews.count, 0)
        app.navigationBars["Attention item"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Attention"].waitForExistence(timeout: 5))
        update.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Attention"].exists)
        XCTAssertFalse(app.navigationBars["Operation"].exists)
        XCTAssertTrue(app.sheets.count == 0)
        XCTAssertEqual(row.frame.minY, y, accuracy: 1)
        XCTAssertTrue(app.staticTexts["Done"].waitForExistence(timeout: 20))
        XCTAssertEqual(row.frame.minY, y, accuracy: 1)
        app.buttons["Details"].tap()
        XCTAssertTrue(app.navigationBars["Operation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Synthetic managed update detail"].waitForExistence(timeout: 10))
        app.navigationBars["Operation"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Attention"].waitForExistence(timeout: 5))
    }
    @MainActor func testRefreshUsesDeclaredOperation() {
        let app = openAttention("refresh"); defer { app.terminate() }
        let update = app.buttons["Update to v0002"]
        XCTAssertTrue(update.waitForExistence(timeout: 10)); update.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Done"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Refresh"].exists)
    }
    @MainActor func testUnknownActionDoesNotGuessAnOperation() {
        let app = openAttention("unknown"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open update in web"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Update to v0002"].exists)
    }
    @MainActor private func snapshot(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
    }
    @MainActor func testRulesetOpenAndVisibleAcknowledge() {
        let app = openAttention("rules"); defer { app.terminate() }
        let open = app.buttons["attention-open-fixture:rules"]
        let ack = app.buttons["attention-ack-fixture:rules"]
        XCTAssertTrue(open.waitForExistence(timeout: 10)); XCTAssertTrue(ack.exists)
        XCTAssertGreaterThanOrEqual(open.frame.height, 44); XCTAssertGreaterThanOrEqual(ack.frame.height, 44)
        XCTAssertEqual(open.frame.minY, ack.frame.minY, accuracy: 1)
        let details = app.buttons["attention-details-fixture:rules"]
        XCTAssertEqual(open.frame.minY, details.frame.minY, accuracy: 1)
        XCTAssertLessThanOrEqual(open.frame.maxX, details.frame.minX)
        XCTAssertLessThanOrEqual(details.frame.maxX, ack.frame.minX)
        XCTAssertTrue(app.staticTexts["Ruleset Inbox"].exists)
        XCTAssertTrue(app.staticTexts["New items"].exists)
        XCTAssertFalse(app.staticTexts["Yellow"].exists)
        details.tap()
        XCTAssertTrue(app.navigationBars["Attention item"].waitForExistence(timeout: 5))
        snapshot("attention-rules-details"); XCTAssertTrue(app.staticTexts["Source, Shared drive"].exists, app.debugDescription)
        app.navigationBars["Attention item"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Attention"].waitForExistence(timeout: 5))
        snapshot("attention-light")
        open.tap()
        XCTAssertTrue(app.webViews.staticTexts["Synthetic ruleset review"].waitForExistence(timeout: 10))
        app.buttons["Back"].tap()
        XCTAssertTrue(app.navigationBars["Attention"].waitForExistence(timeout: 5))
        ack.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Acknowledged by rules'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(ack.exists)
    }
    @MainActor func testAccessOpensFilteredAudit() {
        let app = openAttention("access"); defer { app.terminate() }
        let open = app.buttons["attention-open-fixture:access"]
        XCTAssertTrue(open.waitForExistence(timeout: 10)); XCTAssertEqual(open.label, "Open")
        app.buttons["attention-details-fixture:access"].tap()
        XCTAssertTrue(app.navigationBars["Attention item"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["demo-secret"].exists)
        XCTAssertTrue(app.staticTexts["Secret read on the host"].exists)
        XCTAssertEqual(app.webViews.count, 0)
        app.navigationBars["Attention item"].buttons.element(boundBy: 0).tap()
        open.tap()
        // Audit is HMC's web page (docs/architecture.md); Back returns to Attention.
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        app.buttons["Back"].tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5) && open.isHittable, "Back returns to Attention, not Home")
    }
    @MainActor func testMissingAndUnsafeDestinationsDescribeReport() {
        for user in ["missing", "unsafe"] {
            let app = openAttention(user)
            let open = app.buttons["attention-open-fixture:" + user]
            XCTAssertTrue(open.waitForExistence(timeout: 10)); XCTAssertEqual(open.label, "Open"); open.tap()
            XCTAssertTrue(app.navigationBars["Attention item"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Synthetic access report: review administrator configuration."].exists)
            XCTAssertTrue(app.staticTexts["HMC supplied no usable repair link. Review this report with the HMC administrator."].exists)
            XCTAssertEqual(app.webViews.count, 0)
            app.terminate()
        }
    }
    @MainActor func testRedReasonCancelRefusalAndRetry() {
        let app = openAttention("red"); defer { app.terminate() }
        let ack = app.buttons["attention-ack-fixture:red"]
        XCTAssertTrue(ack.waitForExistence(timeout: 10)); ack.tap()
        let dialog = app.alerts["Acknowledge a red item"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 5)); XCTAssertFalse(dialog.buttons["Acknowledge"].isEnabled)
        dialog.buttons["Cancel"].tap()
        XCTAssertTrue(ack.waitForExistence(timeout: 5)); ack.tap()
        dialog.textFields["Reason"].tap(); dialog.textFields["Reason"].typeText("Investigating fixture")
        dialog.buttons["Acknowledge"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Synthetic acknowledgment refusal'")).firstMatch.waitForExistence(timeout: 10))
        ack.tap()
        dialog.textFields["Reason"].tap(); dialog.textFields["Reason"].typeText("Investigating fixture")
        dialog.buttons["Acknowledge"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Acknowledged by red: Investigating fixture'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(ack.exists)
    }
    @MainActor func testBusyAndAcknowledgedUpdates() {
        let busyApp = openAttention("busy")
        XCTAssertTrue(busyApp.buttons["Updating"].waitForExistence(timeout: 10))
        XCTAssertFalse(busyApp.buttons["Updating"].isEnabled)
        XCTAssertTrue(busyApp.buttons["Details"].exists)
        busyApp.terminate()
        let acked = openAttention("acked"); defer { acked.terminate() }
        XCTAssertTrue(acked.buttons["Details"].waitForExistence(timeout: 10))
        XCTAssertFalse(acked.buttons["Update to v0002"].exists)
        XCTAssertFalse(acked.buttons["attention-ack-newer:demo@v0002"].exists)
    }
    @MainActor func testLargeTextActions() {
        let app = openAttention("large", largeText: true); defer { app.terminate() }
        let open = app.buttons["attention-open-fixture:large"], ack = app.buttons["attention-ack-fixture:large"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        if !ack.isHittable { app.swipeUp() }   // the largest text is taller than the phone
        XCTAssertTrue(ack.isHittable)
        for button in [open, ack] {
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertGreaterThanOrEqual(button.frame.minX, 0)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX)
        }
        XCTAssertLessThanOrEqual(open.frame.maxY, ack.frame.minY)
        snapshot("attention-large")
    }
    @MainActor func testDarkActions() {
        let app = openAttention("dark"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["attention-open-fixture:dark"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["attention-ack-fixture:dark"].isHittable)
        snapshot("attention-dark")
    }

}
