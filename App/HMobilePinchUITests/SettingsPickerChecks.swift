import XCTest

final class SettingsPickerChecks: XCTestCase {
    @MainActor private func visible(_ element: XCUIElement, _ app: XCUIApplication) {
        for attempt in 0..<24 {
            if element.exists && element.isHittable && element.frame.minY > 110 && element.frame.maxY < app.frame.maxY - 38 { return }
            let down = element.exists ? element.frame.minY < 110 : (8..<16).contains(attempt)
            let scroll = app.collectionViews.firstMatch
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: down ? 0.25 : 0.75))
                .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: down ? 0.75 : 0.25)))
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }

    @MainActor func testHomeMarkerViewport() async throws {
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        continueAfterFailure = false
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PICKER_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        app.launch(); defer { app.terminate() }
        let tile = app.buttons["hm.home.app.demo"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20), app.debugDescription); tile.tap()
        let layout = app.segmentedControls.buttons["map"]
        XCTAssertTrue(layout.waitForExistence(timeout: 10), app.debugDescription); layout.tap()
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 15), app.debugDescription)
        let home = app.staticTexts["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 10), app.debugDescription)
        let camera = app.staticTexts["hm.navigation.map"]
        let span = try XCTUnwrap(Double(camera.value as? String ?? ""))
        XCTAssertLessThan(span, 0.1, "Home must not widen content framing")
        func control(_ mode: String) async throws {
            let url = URL(string: "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PICKER_PORT"]! + "/_probe/home/" + mode)!
            let (_, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        try await control("outside")
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(home.waitForNonExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(try XCTUnwrap(Double(camera.value as? String ?? "")), span, accuracy: 0.00001)
        try await control("inside")
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(try XCTUnwrap(Double(camera.value as? String ?? "")), span, accuracy: 0.00001)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Home within app map"; shot.lifetime = .keepAlways; add(shot)
        app.segmentedControls.buttons["gallery"].tap()
        let item = app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription); item.tap()
        let preview = app.descendants(matching: .any)["hm.field.at"].firstMatch
        visible(preview, app)
        XCTAssertTrue(app.staticTexts["Home"].waitForExistence(timeout: 10), app.debugDescription)
    }

}
