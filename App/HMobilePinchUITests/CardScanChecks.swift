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
        pickPhoto(0, app)
    }

    /// The newest picture of the library is 0.
    @MainActor private func pickPhoto(_ index: Int, _ app: XCUIApplication) {
        let photo = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).element(boundBy: index)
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

    @MainActor func testScanPickAndCollect() throws {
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

        // One tap is the whole answer: language and variant come filled in, and no question is left.
        says("€12.30", app); says("An invented note.", app); says("Invented set · 2/99", app)
        XCTAssertFalse(app.buttons["Confirm"].exists)
        XCTAssertTrue(app.images["Invented Fox star"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(app.images["Invented Fox star"].frame.minY, app.staticTexts["€12.30"].frame.minY)
        let fact = app.staticTexts["Types: Fire"]
        XCTAssertFalse(fact.exists); XCTAssertFalse(app.buttons["Picture"].exists)
        capture("value", app)
        change("language", to: "English", app); change("variant", to: "Reverse holo", app)
        says("€14.50", app)
        capture("changed", app)
        let about = app.buttons["About this card"]
        reach(about, app); about.tap()
        XCTAssertTrue(fact.waitForExistence(timeout: 5), app.debugDescription)
        capture("about", app)
        about.tap()
        XCTAssertTrue(fact.waitForNonExistence(timeout: 5), app.debugDescription)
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

    /// The first answer of HMCards is the card itself; another one is two taps away.
    @MainActor func testACertainCardAsksNothing() throws {
        let app = try start("carol", language: "en"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["photo-section-scans"].waitForExistence(timeout: 10)); app.buttons["photo-section-scans"].tap()
        choosePhoto("Choose", app)
        says("€12.30", app); says("Invented set · 1/99", app)
        XCTAssertFalse(app.staticTexts["Which one is it?"].exists)
        capture("certain", app)
        let other = app.buttons["Another card"]
        reach(other, app); other.tap()
        says("Which one is it?", app)
        capture("another", app)
        let back = app.buttons["Back"].firstMatch
        XCTAssertTrue(back.exists, app.debugDescription)
        let star = row("Invented Fox star", app)
        XCTAssertTrue(star.waitForExistence(timeout: 10), app.debugDescription); star.tap()
        says("Invented set · 2/99", app)
    }

    /// Most photos an iPhone takes are Live Photos: a picture and a film in one bundle.
    @MainActor func testALivePhotoFromTheCorner() throws {
        let app = try start("erin", language: "en"); defer { app.terminate() }
        let corner = app.buttons["hm.cards.camera"]
        XCTAssertTrue(corner.waitForExistence(timeout: 10), app.debugDescription); corner.tap()
        let library = app.buttons["Choose"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5), app.debugDescription); library.tap()
        let first = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20), app.debugDescription)
        capture("library", app)
        pickPhoto(1, app)
        says("€12.30", app)
        capture("live-photo", app)
    }

    /// A photo of five cards: one list of all of them, and Back from a card leads to it, not out of it.
    @MainActor func testSeveralCardsAreOneList() throws {
        let app = try start("dave", language: "en"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["photo-section-scans"].waitForExistence(timeout: 10)); app.buttons["photo-section-scans"].tap()
        choosePhoto("Choose", app)
        let title = { (n: Int) in app.navigationBars.staticTexts["\(n) cards"].firstMatch }
        let rows = app.buttons.matching(identifier: "hm.cards.photo.row")
        XCTAssertTrue(title(5).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(rows.count, 5, app.debugDescription)
        // Name and value only; the late value comes by itself.
        XCTAssertTrue(row("Invented Fox star, €12.30", app).waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(row("Invented Wolf, Not sure. Tap to compare.", app).exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Invented set'")).firstMatch.exists)
        capture("several", app)

        let back = app.navigationBars.buttons.element(boundBy: 0)
        row("Invented Fox star", app).tap()
        says("Invented set · 2/99", app)
        capture("several-card", app)
        back.tap()
        XCTAssertTrue(title(5).waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(rows.count, 5)

        // A card ended on its page leaves the other four.
        rows.element(boundBy: 0).tap()
        let end = app.buttons["End"]
        reach(end, app); end.tap()
        XCTAssertTrue(title(4).waitForExistence(timeout: 10), app.debugDescription)

        // The uncertain one gets its value from the choice.
        row("Invented Wolf", app).tap()
        says("Which one is it?", app)
        row("Invented Fox", app).tap()
        says("Invented set · 1/99", app)
        back.tap()
        XCTAssertTrue(title(4).waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(row("Invented Wolf", app).waitForNonExistence(timeout: 10), app.debugDescription)
        capture("several-after", app)
        back.tap()
        says("Last scans", app)
    }

    @MainActor private func change(_ key: String, to word: String, _ app: XCUIApplication) {
        let menu = app.buttons["hm.cards." + key].firstMatch
        reach(menu, app); menu.tap()
        let choice = app.buttons[word].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        if key == "variant" { XCTAssertFalse(app.buttons["First edition"].exists); capture("variants", app) }
        choice.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@", "hm.cards." + key, word)).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor func testGermanWordsAndAnOlderHMCards() throws {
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
        says("Invented set · 1/99 · Deutsch · Erste Edition", app)
        XCTAssertTrue(app.staticTexts["€12.30"].exists, app.debugDescription)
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
