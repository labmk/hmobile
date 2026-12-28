import XCTest

final class DocumentScanChecks: XCTestCase {
    @MainActor func testScanReviewPDFReceiptUndoAndSignOut() throws {
        continueAfterFailure = false
        let origin = "http://127.0.0.1:" + (try XCTUnwrap(ProcessInfo.processInfo.environment["HM_SCAN_PORT"]))
        let user = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_SCAN_SIGN_IN"])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmScanProbe", "-hmcOrigin", origin, "-hmSignIn", user]
        app.launch()

        let labels = app.staticTexts["scan-shortcut-labels"]
        let scan = app.buttons["com.arzumani.hmobile.scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 20))
        XCTAssertEqual(labels.label, "Scan")

        scan.tap()
        let empty = app.buttons["Use empty scan"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        empty.tap()
        XCTAssertTrue(scan.waitForExistence(timeout: 10))

        scan.tap()
        let pages = app.buttons["Use invented pages"]
        XCTAssertTrue(pages.waitForExistence(timeout: 10))
        pages.tap()
        XCTAssertTrue(app.navigationBars["Review Scan"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(scan.waitForExistence(timeout: 10))

        scan.tap()
        XCTAssertTrue(pages.waitForExistence(timeout: 10))
        pages.tap()
        let add = app.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(add.isEnabled)

        let picker = app.buttons["scan-destination"]
        picker.tap()
        let trip = destinationOption("Invented Trip", in: app)
        XCTAssertTrue(trip.waitForExistence(timeout: 5))
        XCTAssertFalse(destinationOption("Invented Photos", in: app).exists)
        trip.tap()
        XCTAssertTrue(add.isEnabled)
        picker.tap()
        destinationOption("HMdemo", in: app).tap()

        app.buttons["scan-name-suggestion"].tap()
        let suggestion = app.buttons["Receipt"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.tap()
        let filename = app.textFields["scan-filename"]
        let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@ AND value ENDSWITH %@",
                                                                    "Receipt ", ".pdf"), object: filename)
        XCTAssertEqual(XCTWaiter.wait(for: [named], timeout: 5), .completed, "Filename: \(String(describing: filename.value))")
        let proposed = try XCTUnwrap(filename.value as? String)
        filename.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        filename.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: proposed.count) + "Invented receipt.PDF.pdf")
        filename.typeText("\n")
        screenshot("scan-review", app)

        add.tap()
        XCTAssertTrue(app.staticTexts["Waiting for HMC"].waitForExistence(timeout: 8))
        screenshot("scan-waiting", app)
        if ProcessInfo.processInfo.environment["HM_SCAN_PARTS"] == "1" {
            XCTAssertTrue(app.staticTexts["HMC accepted the scan. Waiting for delivery."].waitForExistence(timeout: 10))
        }
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 15))
        let status = app.descendants(matching: .any)["scan-receipt-status"].firstMatch
        XCTAssertEqual(status.value as? String, "Delivered")
        screenshot("scan-receipt", app)
        undo.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Undone"), object: status)], timeout: 10), .completed)
        screenshot("scan-undone", app)
        app.buttons["Done"].tap()

        XCTAssertTrue(scan.waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Account:")).firstMatch.tap()
        app.buttons["Sign out"].tap(); app.alerts.buttons["Sign out"].tap()
        XCTAssertTrue(scan.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Sign in"].waitForExistence(timeout: 10))
    }

    @MainActor private func destinationOption(_ label: String, in app: XCUIApplication) -> XCUIElement {
        // SwiftUI also exposes the Home tiles underneath the review sheet to XCTest.
        app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH %@)",
                                         label, "hm.home.app.")).firstMatch
    }

    @MainActor private func screenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
