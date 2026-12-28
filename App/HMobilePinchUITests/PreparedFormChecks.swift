import XCTest

final class PreparedFormChecks: XCTestCase {
    @MainActor private func open(_ id: String, action: String = "Describe") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PREPARE_PORT"]!,
            "-hmSignIn", "alice:alice-pass", "-grid.demo.photo.group", "none"]
        if ProcessInfo.processInfo.environment["HM_ALBUM_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        let demo = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 10)); demo.tap()
        let tile = app.buttons["hm.gallery.item." + id]
        XCTAssertTrue(app.buttons["hm.gallery.item.p1"].waitForExistence(timeout: 15))
        // The grid draws a picture only near the screen.
        for _ in 0..<4 where !tile.waitForExistence(timeout: 1) || !tile.isHittable { app.swipeUp() }
        XCTAssertTrue(tile.exists)
        tile.tap()
        let describe = app.buttons[action]
        XCTAssertTrue(describe.waitForExistence(timeout: 10)); describe.tap()
        return app
    }
    @MainActor private func field(_ app: XCUIApplication) -> XCUIElement {
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "elementType == %d OR elementType == %d",
            XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12)); return field
    }
    @MainActor private func saved(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 10))
    }
    @MainActor func testInitialProposalSavesWithoutRetyping() {
        let app = open("p1"); defer { app.terminate() }
        XCTAssertEqual(field(app).value as? String, "Proposal p1"); saved(app)
    }
    @MainActor func testExistingTextNeedsExplicitUseProposal() {
        let app = open("p2"); defer { app.terminate() }
        XCTAssertEqual(field(app).value as? String, "Written by a person. A red square sits on a white background. The full description remains readable while reviewing the proposed wording, without scrolling sideways or losing the ending.")
        XCTAssertGreaterThan(field(app).frame.height, 60)
        let existing = XCTAttachment(screenshot: app.screenshot()); existing.name = "Wrapped existing description"; existing.lifetime = .keepAlways; add(existing)
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        XCTAssertTrue(app.staticTexts["Model proposal"].exists)
        app.buttons["Use proposal"].tap()
        XCTAssertEqual(field(app).value as? String, "A simple red square on a white background. This deliberately long proposal must remain fully readable after choosing Use proposal, including this final sentence about its clean edges.")
        XCTAssertGreaterThan(field(app).frame.height, 60)
        let chosen = XCTAttachment(screenshot: app.screenshot()); chosen.name = "Wrapped chosen proposal"; chosen.lifetime = .keepAlways; add(chosen)
        saved(app)
    }
    @MainActor func testEditedProposalSavesChosenText() {
        let app = open("p3"); defer { app.terminate() }
        let input = field(app)
        input.tap()
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap(); input.typeText(" revised")
        XCTAssertEqual(input.value as? String, "Proposal p3 revised")
        saved(app)
    }
    @MainActor func testCancelLoadedForm() {
        let app = open("p4"); defer { app.terminate() }
        XCTAssertEqual(field(app).value as? String, "Written by a person")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 5))
    }
    @MainActor func testCancelDuringLoading() {
        let app = open("p5"); defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Preparing proposal…"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.textFields.firstMatch.exists)
    }
    @MainActor func testPreparationRetryThenCancel() {
        let app = open("p6"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 10)); app.buttons["Retry"].tap()
        XCTAssertEqual(field(app).value as? String, "Proposal p6")
        app.buttons["Cancel"].tap()
    }
    @MainActor func testUnavailableModelNeverSaves() {
        let app = open("p7"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 10)); app.buttons["Retry"].tap()
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Save"].exists)
        app.buttons["Cancel"].tap()
    }
    @MainActor func testOrdinaryFormOnlySendsChangedKeys() {
        let app = open("p8", action: "Edit ordinary"); defer { app.terminate() }
        let input = field(app)
        XCTAssertEqual(input.value as? String, "Ordinary text")
        input.tap()
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap(); input.typeText(" changed")
        XCTAssertEqual(input.value as? String, "Ordinary text changed"); saved(app)
    }
    @MainActor private func pickOrdered(_ app: XCUIApplication, _ id: String) {
        let button = app.buttons[id]
        for _ in 0..<8 {
            if button.exists && button.isHittable { button.tap(); return }
            app.collectionViews["hm.items.list"].swipeUp()
        }
        XCTFail("Ordered choice is not reachable: " + id)
    }

    @MainActor func testAlbumStreamActions() {
        let app = open("p1", action: "Edit photos"); defer { app.terminate() }
        app.buttons["Cancel"].tap(); app.navigationBars.buttons.firstMatch.tap()
        for action in ["Add to album", "Remove from album"] {
            app.buttons["Select"].tap(); app.buttons["hm.gallery.item.p2"].tap()
            app.buttons[action].tap()
            let album = app.buttons["admin-field-album"]
            XCTAssertTrue(album.waitForExistence(timeout: 10)); album.tap()
            let choice = app.buttons["Stream album"]
            XCTAssertTrue(choice.waitForExistence(timeout: 10)); choice.tap(); saved(app)
        }
        app.buttons["Select"].tap(); app.buttons["hm.gallery.item.p2"].tap()
        app.buttons["Album from selection"].tap()
        let title = app.textFields["admin-field-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.tap(); title.typeText("Stream selection")
        saved(app)
    }

    @MainActor func testOrderedAlbumForm() {
        let app = open("p1", action: "Edit photos"); defer { app.terminate() }
        let picker = app.buttons["admin-field-items"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10)); picker.tap()
        XCTAssertTrue(app.buttons["hm.items.up.p3"].waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(app.buttons["hm.items.up.p3"].frame.height, 44)
        app.buttons["hm.items.up.p3"].tap()
        app.buttons["hm.items.remove.p2"].tap()
        pickOrdered(app, "hm.items.add.p4")
        let draft = XCTAttachment(screenshot: app.screenshot()); draft.name = "Ordered selection"; draft.lifetime = .keepAlways; add(draft)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 10))
        app.buttons["Edit photos"].tap(); app.buttons["admin-field-items"].tap()
        XCTAssertTrue(app.buttons["hm.items.up.p3"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["hm.items.up.p2"].exists)
        XCTAssertFalse(app.buttons["hm.items.up.p2"].isEnabled)
        app.buttons["hm.items.up.p3"].tap()
        app.buttons["hm.items.remove.p2"].tap(); pickOrdered(app, "hm.items.add.p4")
        app.navigationBars.buttons.firstMatch.tap()
        let chapters = app.textViews["admin-field-chapters"]
        XCTAssertTrue(chapters.waitForExistence(timeout: 10))
        XCTAssertEqual(chapters.value as? String, "1: Saturday")
        let form = XCTAttachment(screenshot: app.screenshot()); form.name = "Album editable form"; form.lifetime = .keepAlways; add(form)
        saved(app)
        app.buttons["Edit photos"].tap(); app.buttons["admin-field-items"].tap()
        XCTAssertTrue(app.buttons["hm.items.up.p3"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["hm.items.up.p3"].isEnabled)
        XCTAssertTrue(app.buttons["hm.items.up.p4"].exists)
        XCTAssertFalse(app.buttons["hm.items.up.p2"].exists)
        app.navigationBars.buttons.firstMatch.tap(); app.buttons["Cancel"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["New album"].waitForExistence(timeout: 10)); app.buttons["New album"].tap()
        let title = app.textFields["admin-field-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        // Without a photo there is nothing to save, and the form says so (hmobile#509).
        let empty = XCTAttachment(screenshot: app.screenshot()); empty.name = "Album empty form"; empty.lifetime = .keepAlways; add(empty)
        title.tap(); title.typeText("Invented new album")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        app.buttons["admin-field-items"].tap()
        pickOrdered(app, "hm.items.add.p2"); pickOrdered(app, "hm.items.add.p3")
        app.navigationBars.buttons.firstMatch.tap()
        let newChapters = app.textViews["admin-field-chapters"]
        newChapters.tap(); newChapters.typeText("1: Sunday")
        saved(app)
        let created = app.buttons["hm.gallery.item.p9"]
        if created.waitForExistence(timeout: 3) { created.tap() }
        XCTAssertTrue(app.buttons["Edit photos"].waitForExistence(timeout: 10)); app.buttons["Edit photos"].tap()
        XCTAssertEqual(app.textViews["admin-field-chapters"].value as? String, "1: Sunday")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Rename"].waitForExistence(timeout: 10)); app.buttons["Rename"].tap()
        XCTAssertEqual(title.value as? String, "Invented new album")
        title.tap(); title.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap(); title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Invented new album".count) + "Renamed album")
        XCTAssertEqual(title.value as? String, "Renamed album")
        saved(app)
        app.buttons["Delete album"].tap()
        let confirm = app.alerts["Delete album?"].buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10)); confirm.tap()
        XCTAssertTrue(app.buttons["hm.gallery.item.p1"].waitForExistence(timeout: 10))
    }

}
