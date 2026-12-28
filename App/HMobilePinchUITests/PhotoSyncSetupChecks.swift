import XCTest

final class PhotoSyncSetupChecks: XCTestCase {
    @MainActor func testBoardFirstUploadAndSingleSavedDecision() throws {
        continueAfterFailure = false
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_BOARD_PORT"])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:\(port)",
                               "-hmSignIn", "alice:alice-pass"]
        app.launch()
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 20))
        uploads.tap()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Albums'")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.tap()
        let album = app.cells.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Favorites'")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8))
        album.tap()
        let uploadOnly = app.buttons["hm.photoSync.uploadOnly"]
        XCTAssertTrue(uploadOnly.waitForExistence(timeout: 8))
        app.buttons["Review sync settings"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Invented account photo sync board"].waitForExistence(timeout: 10))
        app.buttons["Photo sync setup"].tap()
        XCTAssertTrue(uploadOnly.waitForExistence(timeout: 8))
        app.buttons["Cancel"].tap()

        album.tap()
        XCTAssertTrue(uploadOnly.waitForExistence(timeout: 8))
        uploadOnly.tap()
        XCTAssertTrue(uploadOnly.waitForNonExistence(timeout: 8))
        XCTAssertTrue(album.waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        let chosen = app.buttons.matching(NSPredicate(format: "label CONTAINS '1 chosen'")).firstMatch
        XCTAssertTrue(chosen.waitForExistence(timeout: 8))
        chosen.tap()
        album.tap()  // Deselect the album.
        album.tap()  // Select again against the now-configured board.
        XCTAssertFalse(uploadOnly.waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(chosen.waitForExistence(timeout: 8))
    }
}
