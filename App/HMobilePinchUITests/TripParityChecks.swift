import XCTest

final class TripParityChecks: XCTestCase {
    @MainActor private func openTrip(large: Bool = false, dark: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PHOTO_PORT"]!,
                               "-hmSignIn", "alice:alice-pass", "-layout.hmtrip.trip", "timeline", "-itinerary.hmtrip.trip", "t1",
                               "-AppleInterfaceStyle", dark ? "Dark" : "Light"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMTrip'")).firstMatch.tap()
        XCTAssertTrue(app.scrollViews["hm.trip.timeline"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r1"].waitForExistence(timeout: 10))
        return app
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name
        attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 {
            if element.isHittable { return }
            app.scrollViews["hm.trip.timeline"].swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }
    @MainActor private func onlyTimeline(_ app: XCUIApplication) {
        XCTAssertEqual(app.segmentedControls.count, 0)
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        XCTAssertFalse(app.textFields.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["photo-date"].label.contains("archived"), app.staticTexts["photo-date"].label)
        capture(app, "Collapsed itinerary")
    }
    @MainActor func testTimelineOnlySwitchTripAndOpenRecord() {
        let app = openTrip(); defer { app.terminate() }
        onlyTimeline(app)
        func archived() {
            app.buttons["photo-options"].tap(); app.buttons["Archived trips"].tap()
            XCTAssertTrue(app.buttons["Invented first trip"].waitForExistence(timeout: 5)); app.buttons["Invented first trip"].tap()
        }
        let other = app.buttons["hm.trip.choice.t2"]
        XCTAssertTrue(other.waitForExistence(timeout: 5)); other.tap()
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r1"].waitForNonExistence(timeout: 5))
        // Switch away while the other trip's record response is deliberately delayed.
        archived()
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r1"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["hm.trip.disclosure.r2"].waitForExistence(timeout: 6))
        other.tap()
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r2"].waitForExistence(timeout: 10))
        archived()
        let flight = app.buttons["hm.trip.disclosure.r1"]
        XCTAssertTrue(flight.waitForExistence(timeout: 10)); flight.tap()
        XCTAssertTrue(app.staticTexts["INV-FLIGHT"].waitForExistence(timeout: 5))
        app.tripSection("map"); app.tripSection("timeline")
        XCTAssertTrue(app.staticTexts["INV-FLIGHT"].exists, "A section keeps its place and its disclosure")
        app.buttons["hm.trip.open.r1"].tap()
        XCTAssertTrue(app.navigationBars["Invented flight Bluehaven → Amberport"].waitForExistence(timeout: 5))
        app.swipeLeft()
        XCTAssertTrue(app.navigationBars["Invented transfer Amberport Airport → Lantern House"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["INV-FLIGHT"].waitForExistence(timeout: 5))
        XCTAssertEqual(flight.value as? String, "Expanded")
        flight.tap()
        XCTAssertFalse(app.staticTexts["INV-FLIGHT"].exists)
        XCTAssertEqual(app.staticTexts["hm.trip.day.2027-05-10"].label, "Mon 10 May 2027")
    }
    @MainActor func testConnectedCardsAndDocumentRetry() throws {
        let before = try observedReads().count
        let app = openTrip(); defer { app.terminate() }
        XCTAssertFalse(try observedReads().dropFirst(before).contains { $0.contains("/documents/") }, "Collapsed cards must not fetch documents")
        let flight = app.buttons["hm.trip.disclosure.r1"]
        let transfer = app.buttons["hm.trip.disclosure.r3"]
        let activity = app.buttons["hm.trip.disclosure.r4"]
        let stay = app.buttons["hm.trip.disclosure.r5"]
        XCTAssertFalse(app.staticTexts["INV-FLIGHT"].exists)
        XCTAssertGreaterThanOrEqual(flight.frame.height, 44)
        XCTAssertGreaterThanOrEqual(flight.frame.minX, 24)
        XCTAssertLessThanOrEqual(flight.frame.maxX, app.frame.maxX - 12)
        XCTAssertLessThan(flight.frame.maxY, transfer.frame.minY)
        XCTAssertLessThan(transfer.frame.maxY, activity.frame.minY)
        // Stay at 15:00 follows the 18:00 activity: the authoritative order is not clock order.
        XCTAssertLessThan(activity.frame.maxY, stay.frame.minY)
        assertRail(flight, rgb: [0x1a, 0x5f, 0xb4], in: app)
        assertRail(activity, rgb: [0x6b, 0x3f, 0xa0], in: app)
        assertRail(stay, rgb: [0xa6, 0x57, 0x0f], in: app)
        flight.tap()
        let document = app.buttons["hm.trip.document.d1"]
        XCTAssertTrue(document.waitForExistence(timeout: 10))
        if app.buttons["hm.trip.retry.d2"].waitForExistence(timeout: 2) { app.buttons["hm.trip.retry.d2"].tap() }
        XCTAssertTrue(app.buttons["hm.trip.document.d2"].waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(document.frame.height, 44)
        capture(app, "Expanded booking and framed documents")
        document.tap()
        XCTAssertTrue(app.navigationBars["Invented boarding pass.pdf"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        XCTAssertEqual(flight.value as? String, "Expanded")
        XCTAssertTrue(flight.isHittable, "Returning from a document preserves the visible booking")
        flight.tap()
        reveal(app.buttons["hm.trip.disclosure.w1"], in: app)
        XCTAssertTrue(app.staticTexts["Wishes, no day"].exists)
        app.buttons["hm.trip.disclosure.w1"].tap()
        XCTAssertTrue(app.buttons["hm.trip.open.w1"].exists)
        capture(app, "Undated wish after the journey")
    }
    @MainActor func testDarkCards() {
        let app = openTrip(dark: true); defer { app.terminate() }
        assertRail(app.buttons["hm.trip.disclosure.r1"], rgb: [0x7f, 0xb0, 0xf0], in: app)
        app.buttons["hm.trip.disclosure.r1"].tap()
        XCTAssertTrue(app.buttons["hm.trip.document.d1"].waitForExistence(timeout: 10))
        capture(app, "Dark itinerary disclosure")
    }
    @MainActor func testCreateCancelAndLargeText() {
        let app = openTrip(large: true); defer { app.terminate() }
        onlyTimeline(app)
        let flight = app.buttons["hm.trip.disclosure.r1"]
        XCTAssertGreaterThanOrEqual(flight.frame.height, 44)
        XCTAssertLessThanOrEqual(flight.frame.maxX, app.frame.maxX - 12)
        flight.tap()
        let document = app.buttons["hm.trip.document.d1"]
        XCTAssertTrue(document.waitForExistence(timeout: 10))
        reveal(document, in: app)
        XCTAssertLessThanOrEqual(document.frame.maxX, app.frame.maxX - 12)
        XCTAssertEqual(app.staticTexts["photo-date"].label, "Mon 10 May 2027", "The bar names the day scrolled past")
        capture(app, "Largest text disclosure")
        app.tripTool("add")
        XCTAssertTrue(app.textFields["Name"].waitForExistence(timeout: 5))
        app.textFields["Name"].tap(); app.textFields["Name"].typeText("Unsaved synthetic trip")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.scrollViews["hm.trip.timeline"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Unsaved synthetic trip"].exists)
    }
    private func observedReads() throws -> [String] {
        let url = URL(string: "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PHOTO_PORT"]! + "/__trip-probe/reads")!
        let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: [String]]
        return value["paths"]!
    }
    /// Sample the rendered rail and its matching node, not a view-model colour string.
    @MainActor private func assertRail(_ button: XCUIElement, rgb: [Int], in app: XCUIApplication) {
        let image = XCUIScreen.main.screenshot().image.cgImage!
        let scale = CGFloat(image.width) / app.frame.width
        for point in [CGPoint(x: button.frame.minX + 2, y: button.frame.midY),
                      CGPoint(x: button.frame.minX - 18, y: button.frame.minY + 22)] {
            let crop = image.cropping(to: CGRect(x: point.x * scale, y: point.y * scale, width: 1, height: 1))!
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            for channel in 0..<3 { XCTAssertLessThan(abs(Int(pixel[channel]) - rgb[channel]), 20, "Rendered category rail/node at \(point)") }
        }
    }
}
