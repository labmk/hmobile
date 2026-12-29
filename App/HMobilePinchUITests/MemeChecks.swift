import XCTest

/// HMeme's two sections and its maker, against invented memes (scripts/media-trip-probe --app hmeme).
final class MemeChecks: XCTestCase {
    private var large: Bool { ProcessInfo.processInfo.environment["HM_MEME_LARGE"] == "1" }
    @MainActor private func open() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmPinchGalleryKey", ProcessInfo.processInfo.environment["HM_MEME_CARRIED"] == "1" ? "grid.demo.meme" : "grid.hmeme.meme",
            "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PHOTO_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMeme'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20)); tile.tap()
        XCTAssertTrue(item(app, 1).waitForExistence(timeout: 15), app.debugDescription)
        return app
    }
    @MainActor private func item(_ app: XCUIApplication, _ i: Int) -> XCUIElement { app.descendants(matching: .any)["hm.gallery.item.p\(i)"].firstMatch }
    @MainActor private func random(_ app: XCUIApplication) -> XCUIElement { app.buttons["photo-section-hmobile.random.tab"] }
    @MainActor private func memes(_ app: XCUIApplication) -> XCUIElement { app.buttons["photo-section-meme"] }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    @MainActor private func choose(_ app: XCUIApplication, _ menu: String, _ name: String) {
        app.buttons[menu].tap()
        let row = app.buttons[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), name)
        for _ in 0..<4 where !(row.isHittable && app.frame.contains(row.frame)) { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        row.tap()
    }

    @MainActor func testRandomAndMemesShareOneGrid() {
        let app = open(); defer { app.terminate() }
        let ids = ["HMC home", "photo-title", "photo-account", "photo-search", "photo-tools", "photo-section-hmobile.random.tab", "photo-section-meme"]
        func frames() -> [CGRect] { ids.map { app.descendants(matching: .any)[$0].firstMatch.frame } }
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(memes(app).isSelected)
        XCTAssertEqual(app.segmentedControls.count, 0)
        XCTAssertFalse(app.buttons["photo-section-place"].exists)
        XCTAssertEqual(app.staticTexts["photo-title"].label, "HMeme")
        XCTAssertTrue(app.buttons["photo-select"].isHittable)
        // Two columns, each picture whole.
        XCTAssertGreaterThan(item(app, 2).frame.minX, item(app, 1).frame.midX)
        XCTAssertNotEqual(item(app, 1).frame.height, item(app, 2).frame.height)
        let there = frames()
        shot(app, "memes")
        // Its page shows the picture once, not again under File (hmobile#511).
        item(app, 1).tap()
        let back = app.buttons.matching(NSPredicate(format: "label IN {'Back', 'Close'}")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription); Thread.sleep(forTimeInterval: 1)
        shot(app, "meme-page")
        XCTAssertFalse(app.descendants(matching: .any)["hm.field.file"].exists, app.debugDescription)
        back.tap(); XCTAssertTrue(item(app, 1).waitForExistence(timeout: 10))

        random(app).tap()
        let dice = app.buttons["random-dice"]
        XCTAssertTrue(dice.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["random-share"].waitForExistence(timeout: 10))
        for (a, b) in zip(there, frames()) {
            XCTAssertEqual(a.midX, b.midX, accuracy: 1); XCTAssertEqual(a.midY, b.midY, accuracy: 1)
        }
        XCTAssertEqual(app.staticTexts["photo-date"].label, "Random")
        XCTAssertFalse(app.buttons["photo-select"].exists)
        XCTAssertEqual(dice.frame.midX, screen.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(dice.frame.width, 80)
        XCTAssertEqual(dice.value as? String, "5")
        let row = ["random-previous", "random-favorite", "random-dice", "random-share", "photo-tools"].map { app.buttons[$0] }
        for (i, b) in row.enumerated() {
            XCTAssertTrue(screen.contains(b.frame), b.label)
            if i > 0 { XCTAssertGreaterThan(b.frame.minX, row[i - 1].frame.maxX) }
            XCTAssertLessThanOrEqual(b.frame.maxY, memes(app).frame.minY, b.label)
        }
        shot(app, "random")
        XCTAssertFalse(row[0].isEnabled)
        var last = "5"
        for _ in 0..<4 {
            dice.tap()
            let now = dice.value as? String ?? ""
            XCTAssertNotEqual(now, last); XCTAssertNotNil(Int(now)); last = now
        }
        XCTAssertTrue(row[0].isEnabled); row[0].tap()
        let was = row[1].value as? String
        row[1].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", was ?? ""), object: row[1])], timeout: 10), .completed)
        shot(app, "rolled")

        app.buttons["photo-tools"].tap()
        XCTAssertTrue(app.buttons["Make a meme"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Upload"].exists)
        shot(app, "tools")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.12)).tap()
        XCTAssertTrue(app.buttons["Make a meme"].waitForNonExistence(timeout: 5))

        // Search on Random is Memes with its field, ready to type.
        app.buttons["photo-search"].tap()
        let field = app.textFields["photo-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("Pattern 1\n")
        XCTAssertTrue(item(app, 1).waitForExistence(timeout: 10))
        XCTAssertTrue(item(app, 2).waitForNonExistence(timeout: 10))
        app.buttons["photo-search-close"].tap()
        XCTAssertTrue(item(app, 2).waitForExistence(timeout: 10))
        // Not again on the next visit.
        random(app).tap(); XCTAssertTrue(dice.waitForExistence(timeout: 5)); memes(app).tap()
        XCTAssertTrue(app.buttons["photo-search"].waitForExistence(timeout: 5))
        XCTAssertFalse(field.exists)
    }

    @MainActor func testCarriedOnlineHeartStaysInPlace() {
        let app = open(); defer { app.terminate() }
        random(app).tap()
        let heart = app.buttons["random-favorite"]
        XCTAssertTrue(heart.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(heart.value as? String, "On")
        let controls = ["random-favorite", "random-dice", "random-share", "photo-tools"].map { app.buttons[$0] }
        XCTAssertTrue(controls.allSatisfy(\.isHittable))
        let frames = controls.map(\.frame)
        let tap = heart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Record a screen coordinate so the second tap cannot follow a moving element.
        let point = tap.screenPoint
        let samePoint = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: point.x - app.frame.minX, dy: point.y - app.frame.minY))
        func stationary() {
            XCTAssertFalse(app.descendants(matching: .any)["hm.carried.pending"].firstMatch.exists)
            XCTAssertFalse(app.buttons["hm.carried.sync"].exists)
            for (control, frame) in zip(controls, frames) {
                XCTAssertEqual(control.frame.midX, frame.midX, accuracy: 1)
                XCTAssertEqual(control.frame.midY, frame.midY, accuracy: 1)
            }
        }
        samePoint.tap()
        stationary()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == 'Off'"), object: heart)], timeout: 8), .completed)
        stationary()
        samePoint.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == 'On'"), object: heart)], timeout: 8), .completed)
        stationary()
    }

    @MainActor func testFiltersReachTheDice() {
        let app = open(); defer { app.terminate() }
        choose(app, "photo-options", "Month headings")
        XCTAssertTrue(app.staticTexts["December 2026"].waitForExistence(timeout: 5), app.debugDescription)
        choose(app, "photo-options", "Month headings")
        random(app).tap()
        XCTAssertTrue(app.buttons["random-dice"].waitForExistence(timeout: 10))
        app.buttons["photo-options"].tap()
        XCTAssertTrue(app.buttons["Favorites only"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Month headings"].exists)
        for name in ["All languages", "Russian", "English"] { XCTAssertTrue(app.buttons[name].exists, name) }
        shot(app, "options")
        app.buttons["Favorites only"].tap()
        XCTAssertEqual(app.buttons["photo-options"].value as? String, "Filtered")
        choose(app, "photo-options", "Russian")
        memes(app).tap()
        XCTAssertTrue(item(app, 3).waitForExistence(timeout: 10))
        XCTAssertTrue(item(app, 2).waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["photo-options"].value as? String, "Filtered")
        app.buttons["photo-select"].tap(); item(app, 1).tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Change date"].exists)
        shot(app, "select")
        app.buttons["photo-select"].tap()
    }

    @MainActor func testMakeAMeme() {
        let app = open(); defer { app.terminate() }
        choose(app, "photo-tools", "Make a meme")
        let first = app.buttons["Invented template 1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Our own"].exists)
        XCTAssertTrue(app.buttons["Invented photo, BY-SA · Nobody"].exists)
        shot(app, "picture")
        app.buttons["meme-link"].tap()
        let link = app.alerts.textFields.firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5)); link.typeText("https://pictures.invalid/")
        app.alerts.buttons["Get picture"].tap()
        XCTAssertTrue(app.staticTexts["That link is not an image."].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["meme-saved"].tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5)); XCTAssertTrue(app.buttons["Our own"].waitForExistence(timeout: 5))
        app.buttons["meme-saved"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()

        let stage = app.descendants(matching: .any)["meme-stage"].firstMatch, save = app.buttons["meme-save"]
        XCTAssertTrue(stage.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(save.isEnabled)
        let one = app.textFields["meme-line-1"], two = app.textFields["meme-line-2"]
        one.tap(); one.typeText("Who ate the cake\n")
        // Typed Cyrillic needs its keyboard; pasted text does not.
        UIPasteboard.general.string = "Кто съел торт"
        two.tap(); two.press(forDuration: 1.2)
        let paste = app.menuItems["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), app.debugDescription); paste.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow Paste"]
        if allow.waitForExistence(timeout: 2) { allow.tap() }
        two.typeText("\n")
        shot(app, "words")
        // The first line follows the finger, then turns and grows from the sliders.
        stage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).press(forDuration: 0.1, thenDragTo: stage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        @MainActor func reveal(_ e: XCUIElement) {
            for _ in 0..<5 where !(e.exists && e.isHittable && app.frame.contains(e.frame)) { app.scrollViews.firstMatch.swipeUp(velocity: .slow) }
            XCTAssertTrue(e.isHittable, e.debugDescription)
        }
        let turn = app.sliders["meme-turn"]; reveal(turn)
        turn.adjust(toNormalizedSliderPosition: 0.55)
        let yellow = app.buttons["Yellow"]; reveal(yellow); yellow.tap()
        XCTAssertTrue(yellow.isSelected)
        shot(app, "turned")
        // Back keeps the words for another picture.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()
        XCTAssertTrue(stage.waitForExistence(timeout: 10))
        XCTAssertEqual(stage.value as? String, "Who ate the cake, Кто съел торт")
        save.tap()
        XCTAssertTrue(stage.waitForNonExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(item(app, 1).waitForExistence(timeout: 15))

        choose(app, "photo-tools", "Make a meme")
        XCTAssertTrue(app.buttons["meme-color"].waitForExistence(timeout: 10)); app.buttons["meme-color"].tap()
        app.buttons["meme-color-blue"].tap()
        XCTAssertTrue(one.waitForExistence(timeout: 10)); one.tap(); one.typeText("Plain\n")
        let add = app.buttons["meme-add-line"]; reveal(add); add.tap()
        XCTAssertTrue(app.textFields["meme-line-3"].waitForExistence(timeout: 5)); app.typeText("\n")
        let share = app.buttons["meme-share"]; reveal(share); share.tap()
        let sheet = app.descendants(matching: .any)["ShareSheet.RemoteContainerView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10)); shot(app, "share")
        let close = app.buttons["header.closeButton"]
        if close.exists && close.isHittable { close.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap() }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
        save.tap()
        XCTAssertTrue(stage.waitForNonExistence(timeout: 15))
    }
}
