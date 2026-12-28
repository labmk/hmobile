import XCTest

/// The Style choice in the account menu (hmobile#470), against mock-hmc with invented drawings:
/// one flat colour per style, so a tile tells which one it shows.
final class AccountStyleChecks: XCTestCase {
    @MainActor func testStyleRedrawsTheTilesAndARefusalKeepsTheTick() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_STYLE_PORT"]!, "-hmSignIn", "bob:bob-pass"]
        app.launch(); defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        let tile = app.buttons["hm.home.app.demo"], menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account: '")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20), app.debugDescription)
        try wait(for: "sketchy", tile)
        menu.tap()
        let sketchy = app.buttons["Sketchy"], brushy = app.buttons["Brushy"]
        XCTAssertTrue(sketchy.waitForExistence(timeout: 10) && brushy.isHittable, "both rows stand in the menu itself")
        XCTAssertTrue(app.staticTexts["Style"].exists, app.debugDescription)
        XCTAssertTrue(sketchy.isSelected && !brushy.isSelected)
        keep("menu", app); brushy.tap()
        try wait(for: "brushy", tile); keep("brushy", app)
        // The fixture refuses the next change.
        menu.tap(); XCTAssertTrue(brushy.waitForExistence(timeout: 5) && brushy.isSelected); sketchy.tap()
        XCTAssertTrue(app.alerts["Style was not changed"].waitForExistence(timeout: 10), app.debugDescription)
        keep("refused", app); app.alerts.buttons["OK"].tap()
        try wait(for: "brushy", tile)
        menu.tap(); XCTAssertTrue(brushy.waitForExistence(timeout: 5) && brushy.isSelected)
    }
    @MainActor private func keep(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    /// Sketchy is drawn blue, brushy red.
    @MainActor private func wait(for style: String, _ tile: XCUIElement) throws {
        var pixel: [UInt8] = []
        for _ in 0..<40 {
            let image = try XCTUnwrap(tile.screenshot().image.cgImage)
            pixel = [0, 0, 0, 0]
            let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            // The point a third down the tile is inside its picture, off the count in the corner.
            context?.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) * 2 / 3, width: CGFloat(image.width), height: CGFloat(image.height)))
            if style == "brushy" ? (pixel[0] > 180 && pixel[2] < 90) : (pixel[2] > 180 && pixel[0] < 90) { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("the tile does not show \(style): \(pixel)")
    }
}
