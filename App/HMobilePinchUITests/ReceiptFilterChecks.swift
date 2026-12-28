import XCTest

final class ReceiptFilterChecks: XCTestCase {
    @MainActor private func launch(_ user: String) throws -> XCUIApplication {
        continueAfterFailure = false
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_RECEIPTS_PORT"])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:\(port)",
                               "-hmSignIn", "\(user):\(user)-pass"]
        app.launch()
        return app
    }

    @MainActor private func openReceipts(_ app: XCUIApplication) {
        let receipts = app.buttons["Receipts"]
        XCTAssertTrue(receipts.waitForExistence(timeout: 10))
        receipts.tap()
    }

    @MainActor func testFilterPagesDetailsAndExactDestinations() throws {
        let app = try launch("alice")
        defer { app.terminate() }
        let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 20))
        account.tap()
        app.buttons["App settings"].tap()
        openReceipts(app)

        let query = app.textFields["File name or label"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        let status = app.buttons.matching(NSPredicate(format: "label CONTAINS 'All statuses'")).firstMatch
        status.tap()
        app.buttons["Not delivered"].tap()
        query.tap()
        query.typeText("*.HEIC\n")
        let older = app.buttons["Older receipts"]
        reveal(older, in: app, down: true, limit: 28)
        older.tap()
        let oldFailure = app.buttons["hm.receipts.row.1"]
        reveal(oldFailure, in: app, down: true, limit: 8)
        oldFailure.tap()
        XCTAssertTrue(app.staticTexts["Invented failure reason"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["This delivery has no destination item to open."].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(oldFailure.waitForExistence(timeout: 8))
        XCTAssertTrue(oldFailure.isHittable)

        let clear = app.buttons["Clear filters"]
        reveal(clear, in: app, down: false, limit: 28)
        clear.tap()
        for (id, label) in [(56, "Invented delivered destination"), (55, "Invented duplicate destination")] {
            let item = app.buttons["hm.receipts.row.\(id)"]
            reveal(item, in: app, down: true, limit: 8)
            item.tap()
            XCTAssertTrue(app.webViews.staticTexts[label].waitForExistence(timeout: 10))
            let back = app.buttons["Receipts"]
            XCTAssertTrue(back.waitForExistence(timeout: 8))
            back.tap()
        }
        let undone = app.buttons["hm.receipts.row.54"]
        reveal(undone, in: app, down: true, limit: 8)
        undone.tap()
        XCTAssertTrue(app.staticTexts["This receipt no longer points to a live item."].waitForExistence(timeout: 8))
    }

    @MainActor func testMemberRoutingActivityReturnsToNativeFilters() throws {
        let app = try launch("bob")
        defer { app.terminate() }
        let settings = app.scrollViews.buttons["gearshape"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        openReceipts(app)

        let query = app.textFields["File name or label"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        query.typeText("*.HEIC\n")
        let activity = app.buttons["Routing Activity"]
        reveal(activity, in: app, down: false, limit: 6)
        activity.tap()
        let week = app.webViews.links["Last 7 days"]
        XCTAssertTrue(week.waitForExistence(timeout: 10))
        week.tap()
        XCTAssertTrue(app.webViews.staticTexts["Activity range: last seven days"].waitForExistence(timeout: 10))
        app.navigationBars["Routing Activity"].buttons["Back"].tap()
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        XCTAssertEqual(query.value as? String, "*.HEIC")
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, down: Bool, limit: Int) {
        for _ in 0..<limit {
            if element.isHittable { return }
            if down { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.isHittable)
    }
}
