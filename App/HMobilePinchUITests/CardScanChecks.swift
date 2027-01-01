import XCTest

/// `scripts/card-scan-probe`: HMCards' first screen with invented cards. Every photo comes from the
/// Simulator's own sample library; the camera is checked on a phone.
final class CardScanChecks: XCTestCase {
    @MainActor private func start(_ user: String, language: String) throws -> XCUIApplication {
        continueAfterFailure = false
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_CARDS_PORT"])
        let app = XCUIApplication()
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + port, "-hmSignIn", user + ":" + user + "-pass",
                               "-AppleLanguages", "(" + language + ")", "-hmLanguage", language]
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMCards'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20), app.debugDescription)
        tile.tap()
        return app
    }

    @MainActor private func choosePhoto(_ button: String, _ app: XCUIApplication) {
        let library = app.buttons[button].firstMatch
        reach(library, app)
        library.tap()
        let photo = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20), app.debugDescription)
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    @MainActor private func reach(_ element: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 20), app.debugDescription)
        for _ in 0..<8 where !element.isHittable || element.frame.maxY > app.frame.maxY - 40 { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    @MainActor private func says(_ text: String, _ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }

    @MainActor private func row(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    @MainActor func testScanConfirmAndCollect() throws {
        let app = try start("alice", language: "en"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.cards.camera"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Invented Ben"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Invented Anna"].exists)
        for gone in ["Matches", "Everyone", "Collections", "Children"] { XCTAssertFalse(app.buttons[gone].exists, gone) }
        app.buttons["photo-section-scans"].tap()
        says("Photograph the front of a card. An angle is fine and keeps reflections away.", app)
        // Two squares side by side, over most of the screen's width.
        let scan = app.buttons.matching(identifier: "Scan").allElementsBoundByIndex.map { $0.frame }.max { $0.height < $1.height } ?? .zero, choose = app.buttons["Choose"].firstMatch.frame
        XCTAssertEqual(scan.width, scan.height, accuracy: 2); XCTAssertEqual(scan.size.width, choose.size.width, accuracy: 2)
        XCTAssertEqual(scan.minY, choose.minY, accuracy: 2); XCTAssertGreaterThan(scan.width + choose.width, app.frame.width * 0.85)
        capture("first", app)

        choosePhoto("Choose", app)
        says("The invented photo is too dark.", app)
        capture("retake", app)
        choosePhoto("Choose", app)
        says("Which one is it?", app); says("Invented lead: check the number.", app)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '€'")).firstMatch.exists)
        capture("matches", app)

        let search = app.textFields["Name or number"]
        reach(search, app); search.tap(); search.typeText("otter\n")
        XCTAssertTrue(row("Invented Otter", app).waitForExistence(timeout: 10), app.debugDescription)
        reach(search, app); search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "\n")
        let star = row("Invented Fox star", app)
        XCTAssertTrue(star.waitForExistence(timeout: 10), app.debugDescription)
        app.swipeDown(); star.tap()

        let confirm = app.buttons["Confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["German"].isSelected)
        XCTAssertFalse(confirm.isEnabled)
        reach(app.buttons["English"], app); app.buttons["English"].tap()
        reach(app.buttons["Holo"], app); app.buttons["Holo"].tap()
        capture("confirm", app)
        reach(confirm, app); confirm.tap()

        says("about €12.30, 2026-12-23", app); says("An approximate value from an invented source.", app)
        says("Invented set · 2/99 · English · Holo", app)
        // The picture and the facts wait in closed folds, and nothing asks for the next card.
        let fact = app.staticTexts["Types: Fire"]
        XCTAssertFalse(fact.exists); XCTAssertFalse(app.staticTexts["Scan the next card"].exists)
        capture("value", app)
        let about = app.buttons["About this card"]
        reach(about, app); about.tap()
        XCTAssertTrue(fact.waitForExistence(timeout: 5), app.debugDescription)
        capture("about", app)
        about.tap()
        XCTAssertTrue(fact.waitForNonExistence(timeout: 5), app.debugDescription)
        let art = app.buttons["Picture"]
        reach(art, app); art.tap()
        XCTAssertTrue(app.images["Invented Fox star"].waitForExistence(timeout: 10), app.debugDescription)
        capture("picture", app)
        art.tap()
        // The children's names stand under the confirmed card; no collection is typed here.
        reach(app.buttons["Invented Anna"], app)
        XCTAssertTrue(app.staticTexts["Add to a collection"].exists, app.debugDescription)
        XCTAssertFalse(app.textFields["New collection"].exists)
        reach(app.buttons["Invented Ben"], app)
        capture("collection", app)
        app.buttons["Invented Ben"].tap()
        let open = app.buttons["Open in the collection"]
        XCTAssertTrue(open.waitForExistence(timeout: 15), app.debugDescription)
        capture("saved", app)
        reach(open, app); open.tap()
        XCTAssertTrue(open.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Child, Invented Ben"].exists || app.buttons["Child, Invented Ben"].waitForExistence(timeout: 10), app.debugDescription)
        let place = app.descendants(matching: .any)["-1.5000, 2.2500"].firstMatch
        for _ in 0..<8 where !place.exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(place.exists, app.debugDescription)
        capture("card", app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(open.waitForExistence(timeout: 10), app.debugDescription)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        says("Last scans", app)
        XCTAssertTrue(row("Invented Fox star", app).waitForExistence(timeout: 10), app.debugDescription)
        capture("last-scans", app)
        let refused = app.buttons.matching(NSPredicate(format: "label CONTAINS 'The invented photo is too dark.'")).firstMatch
        reach(refused, app); refused.tap()
        let end = app.buttons["End"]
        reach(end, app); end.tap()
        says("Last scans", app)
        XCTAssertTrue(refused.waitForNonExistence(timeout: 10), app.debugDescription)

        app.buttons["photo-section-cards"].tap(); app.buttons["Invented Ben"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Invented Fox star'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        capture("child", app)
        app.buttons["Invented Anna"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Invented Fox star'")).firstMatch.waitForNonExistence(timeout: 10), app.debugDescription)
    }

    @MainActor func testGermanWords() throws {
        let app = try start("german", language: "de"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["photo-section-scans"].waitForExistence(timeout: 10)); app.buttons["photo-section-scans"].tap()
        says("Fotografiere die Vorderseite einer Karte. Schräg ist gut, dann spiegelt nichts.", app)
        choosePhoto("Auswählen", app)
        says("Welche ist es?", app)
        let fox = row("Invented Fox", app)
        XCTAssertTrue(fox.waitForExistence(timeout: 10), app.debugDescription); fox.tap()
        let confirm = app.buttons["Bestätigen"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Deutsch"].isSelected)
        reach(app.buttons["Erste Edition"], app); app.buttons["Erste Edition"].tap()
        capture("german-confirm", app)
        reach(confirm, app); confirm.tap()
        says("Invented set · 2/99 · Deutsch · Erste Edition", app)
        capture("german-value", app)
        // One child to choose from: no question whose collection it is.
        let mine = app.buttons["Zu meiner Sammlung"]
        reach(mine, app); mine.tap()
        XCTAssertTrue(app.buttons["In der Sammlung öffnen"].waitForExistence(timeout: 15), app.debugDescription)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        says("Letzte Scans", app)
        capture("german-first", app)
    }
}
