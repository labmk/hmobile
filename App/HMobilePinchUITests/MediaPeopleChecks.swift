import XCTest

final class MediaPeopleChecks: XCTestCase {
    @MainActor private func wait(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 12))
    }
    @MainActor private func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        wait(button); button.tap()
    }
    @MainActor private func reveal(_ element: XCUIElement, _ app: XCUIApplication, bottom: CGFloat = 24) {
        for _ in 0..<10 {
            if element.exists && element.isHittable && element.frame.minY >= 110 && element.frame.maxY <= app.frame.maxY - bottom { return }
            if element.exists && element.frame.minY < 110 { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }
    @MainActor private func edit(_ field: XCUIElement, _ app: XCUIApplication, from old: String, to name: String) {
        reveal(field, app)
        wait(field); field.tap()
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
        if !old.isEmpty { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        field.typeText(name)
        XCTAssertEqual(field.value as? String, name)
        field.typeText("\n")
    }
    @MainActor private func openFixture() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmPinchGalleryKey", "grid.hmfoto.photo",
            "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PEOPLE_PORT"]!,
            "-hmSignIn", "alice:alice-pass", "-grid.hmfoto.photo.group", "none"]
        if ProcessInfo.processInfo.environment["HM_PEOPLE_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let uploads = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch
        wait(uploads)
        let photoApp = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMFoto'")).firstMatch
        wait(photoApp); photoApp.tap()
        return app
    }
    @MainActor func testExpiredPeopleSessionReturnsToSignIn() {
        let app = openFixture(); defer { app.terminate() }
        let people = app.buttons["photo-section-person"]
        wait(people); people.tap()
        wait(app.textFields["Username"])
        XCTAssertFalse(app.buttons["hm.person.open.a"].exists)
    }
    @MainActor func testNamesRefusalScopedPhotosAndViewerChips() {
        let app = openFixture(); defer { app.terminate() }
        // Photo chips must resolve names before anyone visits the People tab.
        let shared = app.descendants(matching: .any)["hm.gallery.item.p3"].firstMatch
        wait(shared); shared.tap()
        wait(app.buttons["Open the picture"])
        let named = app.buttons["hm.person.chip.a"]
        for _ in 0..<6 { if named.exists && named.isHittable { break }; app.swipeUp() }
        wait(named); XCTAssertTrue(named.label.contains("Alex"))
        let anonymous = app.buttons["hm.person.chip.c"]
        wait(anonymous); XCTAssertTrue(anonymous.label.contains("Unnamed person"))
        if ProcessInfo.processInfo.environment["HM_PEOPLE_LARGE"] == "1" {
            XCTAssertGreaterThanOrEqual(anonymous.frame.minY, named.frame.maxY)
            XCTAssertLessThanOrEqual(anonymous.frame.maxX, app.frame.maxX)
        }
        let initial = XCTAttachment(screenshot: app.screenshot()); initial.lifetime = .keepAlways; add(initial)
        back(app)
        let people = app.buttons["photo-section-person"]
        wait(people); people.tap()
        let face = app.buttons["hm.person.open.c"]
        reveal(face, app, bottom: 160)
        wait(face)
        XCTAssertEqual(face.frame.width, face.frame.height, accuracy: 1)
        let unnamed = app.descendants(matching: .any)["hm.person.name.c"].firstMatch
        edit(unnamed, app, from: "", to: "Rejected")
        reveal(app.buttons["hm.person.save.c"], app)
        app.buttons["hm.person.save.c"].tap()
        reveal(app.staticTexts["Invented name refused"], app)
        wait(app.staticTexts["Invented name refused"])
        XCTAssertEqual(unnamed.value as? String, "Rejected")
        edit(unnamed, app, from: "Rejected", to: "Mara")
        reveal(app.buttons["hm.person.save.c"], app)
        app.buttons["hm.person.save.c"].tap()
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Mara'"), object: face)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 12), .completed)
        reveal(face, app, bottom: 160)
        let grid = XCTAttachment(screenshot: app.screenshot()); grid.lifetime = .keepAlways; add(grid)
        face.tap()
        let photograph = app.descendants(matching: .any)["hm.gallery.item.p2"].firstMatch
        wait(photograph)
        XCTAssertFalse(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.exists)
        photograph.tap()
        let chip = app.buttons["hm.person.chip.c"]
        for _ in 0..<4 { if chip.exists && chip.isHittable { break }; app.swipeUp() }
        wait(chip); XCTAssertTrue(chip.label.contains("Mara"))
        // A row with one button is one element as wide as the page: the name itself is measured and tapped.
        let words = app.staticTexts["Mara"].firstMatch
        wait(words); XCTAssertGreaterThan(words.frame.width, words.frame.height, "The name stands in one line")
        words.tap(); wait(photograph)
        back(app); wait(chip)
        let picture = app.buttons["Open the picture"]
        for _ in 0..<4 { if picture.exists && picture.isHittable { break }; app.swipeDown() }
        wait(picture); picture.tap()
        wait(app.buttons["Close"])
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons.matching(identifier: "hm.person.chip.c").allElementsBoundByIndex.contains { $0.isHittable }
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed, app.debugDescription)
        let pictureChip = app.buttons.matching(identifier: "hm.person.chip.c").allElementsBoundByIndex.first { $0.isHittable }!
        XCTAssertGreaterThanOrEqual(pictureChip.frame.minY, app.frame.minY)
        XCTAssertLessThanOrEqual(pictureChip.frame.maxY, app.frame.maxY)
        let viewer = XCTAttachment(screenshot: app.screenshot()); viewer.lifetime = .keepAlways; add(viewer)
        pictureChip.tap(); wait(photograph)
        back(app); wait(picture)
        back(app); wait(photograph)
        back(app); wait(face)
        XCTAssertEqual(face.label, "Mara")
    }
    /// hmobile#268: search narrows the faces; a typed name suggests a person already so called,
    /// and picking it saves the name and asks to make them one person, which merges.
    @MainActor func testSearchSuggestionAndMerge() {
        let app = openFixture(); defer { app.terminate() }
        let people = app.buttons["photo-section-person"]
        wait(people); people.tap()
        wait(app.buttons["photo-search"]); app.buttons["photo-search"].tap()
        let search = app.textFields["photo-search-field"]
        wait(search); search.typeText("be")
        let bea = app.buttons["hm.person.open.b"]
        wait(bea)
        XCTAssertFalse(app.buttons["hm.person.open.a"].exists)
        XCTAssertFalse(app.buttons["hm.person.open.c"].exists)
        let searched = XCTAttachment(screenshot: app.screenshot()); searched.lifetime = .keepAlways; add(searched)
        app.buttons["photo-search-close"].tap()
        let face = app.buttons["hm.person.open.c"]
        reveal(face, app, bottom: 160)
        let unnamed = app.descendants(matching: .any)["hm.person.name.c"].firstMatch
        reveal(unnamed, app); unnamed.tap()
        unnamed.typeText("be")
        let suggestion = app.buttons["hm.person.suggest.c.b"]
        wait(suggestion)
        XCTAssertFalse(app.buttons["hm.person.suggest.c.a"].exists)
        let suggested = XCTAttachment(screenshot: app.screenshot()); suggested.lifetime = .keepAlways; add(suggested)
        suggestion.tap()
        let merge = app.buttons["hm.person.merge.c"].firstMatch
        wait(merge)
        let asked = XCTAttachment(screenshot: app.screenshot()); asked.lifetime = .keepAlways; add(asked)
        merge.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: face)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 12), .completed)
        wait(bea)
        XCTAssertTrue(app.staticTexts["3 photos"].exists)
    }
}
