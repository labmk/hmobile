import XCTest

final class TripPassChecks: XCTestCase {
    @MainActor private func start(_ user: String, large: Bool = false, openPasses: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PASS_PORT"]!, "-hmSignIn", user + ":" + user + "-pass", "-itinerary.hmtrip.trip", "t1"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMTrip'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["hm.trip.tools"].waitForExistence(timeout: 15)); app.tripSection("docs")
        let tool = app.buttons["hm.trip.passes"]; XCTAssertTrue(tool.waitForExistence(timeout: 15))
        if !openPasses { return app }; tool.tap()
        XCTAssertTrue(app.navigationBars["Boarding passes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 of 4"].waitForExistence(timeout: 5))
        return app
    }
    @MainActor private func symbol(_ app: XCUIApplication, _ name: String) {
        let image = app.images["hm.pass.symbol"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10), app.debugDescription)
        let page = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "hm.pass.page.")).firstMatch
        // An existing image can be partly below the viewport at large text sizes.
        // Move its actual rendered frame into view before taking a scan sample.
        for _ in 0..<8 {
            let visible = page.frame.intersection(app.frame).insetBy(dx: 0, dy: 24)
            let frame = image.frame
            if visible.contains(frame) { break }
            let displacement = frame.maxY > visible.maxY ? min(180, frame.maxY - visible.maxY + 8) : -min(180, visible.minY - frame.minY + 8)
            let start = page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -displacement)))
        }
        XCTAssertTrue(page.frame.intersection(app.frame).insetBy(dx: 0, dy: 8).contains(image.frame), "Scan sample must contain the whole visible symbol")
        // The host probe decodes these displayed pixels independently. Simulator
        // Vision can fail before inference, which must not hide navigation results.
        let attachment = XCTAttachment(screenshot: image.screenshot())
        attachment.name = "symbol-" + name; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor func testCarouselOriginalAndBack() throws {
        let app = start("passes"); defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Invented Passenger One"].waitForExistence(timeout: 10)); symbol(app, "qr")
        capture(app, "Invented first boarding pass")
        app.swipeLeft(); XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Invented Passenger Two"].waitForExistence(timeout: 5))
        symbol(app, "aztec")
        let original = app.buttons["hm.pass.original.p2"]; XCTAssertTrue(original.waitForExistence(timeout: 5)); original.tap()
        XCTAssertTrue(app.staticTexts["Invented-2.pkpass"].waitForExistence(timeout: 10))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 5))
        app.buttons["hm.pass.next"].tap(); XCTAssertTrue(app.staticTexts["3 of 4"].waitForExistence(timeout: 5))
        symbol(app, "pdf417")
        app.swipeLeft(); XCTAssertTrue(app.staticTexts["4 of 4"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["INVENTED-UNSUPPORTED"].waitForExistence(timeout: 5))
        capture(app, "Invented unsupported pass fallback")
        XCTAssertFalse(app.buttons["hm.pass.next"].isEnabled)
        app.buttons["hm.pass.previous"].tap(); XCTAssertTrue(app.staticTexts["3 of 4"].waitForExistence(timeout: 5))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["hm.trip.passes"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["photo-title"].label, "HMTrip")
    }
    @MainActor func testBarcodeRetry() throws {
        let app = start("retry"); defer { app.terminate() }
        let retry = app.buttons["hm.pass.symbol.retry"]; XCTAssertTrue(retry.waitForExistence(timeout: 10)); retry.tap()
        symbol(app, "retry-qr"); XCTAssertTrue(app.staticTexts["1 of 4"].exists)
    }
    @MainActor func testMissingCardRetry() {
        let app = start("missing"); defer { app.terminate() }
        let retry = app.buttons["hm.pass.retry.p1"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10)); retry.tap()
        XCTAssertTrue(app.staticTexts["Invented Passenger One"].waitForExistence(timeout: 10))
        symbol(app, "card-retry-qr")
    }
    @MainActor func testLargestCard() throws {
        let app = start("large", large: true); defer { app.terminate() }
        symbol(app, "largest-qr")
        let original = app.buttons["hm.pass.original.p1"]
        for _ in 0..<8 {
            if original.exists && original.isHittable && original.frame.maxY < app.frame.maxY - 30 { break }
            app.swipeUp()
        }
        XCTAssertTrue(original.isHittable); XCTAssertGreaterThanOrEqual(original.frame.height, 44)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "INV204")).firstMatch.exists)
        capture(app, "Largest text boarding pass")
        original.tap(); XCTAssertTrue(app.navigationBars["File"].waitForExistence(timeout: 5))
    }
    @MainActor func testWarmPagingAndReopen() async throws {
        let app = start("slow", openPasses: false); defer { app.terminate() }
        func probe(_ command: String) async throws -> [String: Any] {
            let url = URL(string: "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PASS_PORT"]! + "/__passes/" + command + "?user=slow")!
            let (data, _) = try await URLSession.shared.data(from: url)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let deadline = Date().addingTimeInterval(15)
        while (try await probe("stats")["ready"] as? [String])?.count != 3 && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let ready = try await probe("stats")
        XCTAssertEqual(ready["ready"] as? [String], ["p1", "p2", "p3"])
        _ = try await probe("freeze")
        app.buttons["hm.trip.passes"].tap()
        XCTAssertTrue(app.staticTexts["1 of 4"].waitForExistence(timeout: 2))
        symbol(app, "warm-qr")
        app.buttons["hm.pass.next"].tap()
        XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 2)); symbol(app, "warm-aztec")
        app.buttons["hm.pass.original.p2"].tap()
        XCTAssertTrue(app.staticTexts["Invented-2.pkpass"].waitForExistence(timeout: 5))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 2))
        app.buttons["hm.pass.next"].tap()
        XCTAssertTrue(app.staticTexts["3 of 4"].waitForExistence(timeout: 2)); symbol(app, "warm-pdf417")
        app.buttons["hm.pass.next"].tap()
        XCTAssertTrue(app.staticTexts["INVENTED-UNSUPPORTED"].waitForExistence(timeout: 2))
        app.buttons["hm.pass.previous"].tap(); app.buttons["hm.pass.previous"].tap(); app.buttons["hm.pass.previous"].tap()
        XCTAssertTrue(app.images["hm.pass.symbol"].firstMatch.exists)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["hm.trip.passes"].tap()
        XCTAssertTrue(app.staticTexts["Invented Passenger One"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.images["hm.pass.symbol"].firstMatch.exists)
        let final = try await probe("stats")
        XCTAssertEqual(final["blocked"] as? Int, 0, "Warm paging/reopen must make no pass or symbol reads")
    }
}
