import XCTest

/// Events and tasks that repeat, against HMBI itself (scripts/calendar-repeats-probe), which starts a fresh one
/// for each and checks that a save sends the changed field alone.
final class CalendarRepeatsChecks: XCTestCase {
    @MainActor private func open() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CALENDAR_PORT"]!,
                               "-AppleLocale", "en_US", "-hmSignIn", "alice:alice-pass", "-calendar.hmbi.occurrence", "Day"]
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let calendar = app.buttons["hm.home.app.hmbi"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 20), app.debugDescription); calendar.tap()
        return app
    }
    @MainActor private func event(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'hm.calendar.event.' AND label CONTAINS %@", title)).firstMatch
    }
    @MainActor private func row(_ key: String, _ app: XCUIApplication) -> XCUIElement { app.buttons["hm.calendar.edit." + key] }
    @MainActor private func sees(_ e: XCUIElement, _ app: XCUIApplication, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: 12), app.debugDescription, line: line)
    }
    @MainActor private func becomes(_ e: XCUIElement, contains text: String, line: UInt = #line) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: e)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 10), .completed, "expected \(text), found \(e.label)", line: line)
    }
    @MainActor private func shot(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
    @MainActor private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

    /// hmbi#124: a save must not move the times nobody touched, nor the days already skipped.
    @MainActor func test1AnEditKeepsTheTimes() {
        let app = open(); defer { app.terminate() }
        let swim = event("Invented swimming", app); sees(swim, app)
        let place = swim.frame
        swim.tap()
        let start = row("start", app); sees(start, app)
        let (from, to) = (start.label, row("end", app).label)
        XCTAssertTrue(row("repeat", app).label.contains("Every day"), row("repeat", app).label)
        shot("repeating-event", app)
        row("title", app).tap()
        let field = app.textFields["Title"]; sees(field, app)
        field.tap(); field.typeText(" club"); app.buttons["Save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10))
        becomes(row("title", app), contains: "Invented swimming club")
        XCTAssertEqual(start.label, from); XCTAssertEqual(row("end", app).label, to)
        back(app)
        let again = event("Invented swimming club", app); sees(again, app)
        XCTAssertEqual(again.frame.minY, place.minY, accuracy: 1)
    }

    @MainActor func test2OneDateOfASeriesGoes() {
        let app = open(); defer { app.terminate() }
        let swim = event("Invented swimming", app); sees(swim, app); swim.tap()
        let delete = app.buttons["hm.detail.delete"]; sees(delete, app); delete.tap()
        let alert = app.alerts["Delete series?"]; sees(alert, app)
        shot("only-this-date", app)
        alert.buttons["Only this date"].tap()
        sees(event("Invented dentist", app), app)
        XCTAssertTrue(event("Invented swimming", app).waitForNonExistence(timeout: 10), app.debugDescription)
        // Tomorrow's is still there.
        let grid = app.scrollViews["hm.calendar.grid"]
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.4)).press(forDuration: 0.05, thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)))
        sees(event("Invented swimming", app), app)
    }

    @MainActor func test3DaysAreSkippedAndBack() {
        let app = open(); defer { app.terminate() }
        let swim = event("Invented swimming", app); sees(swim, app); swim.tap()
        let skipped = row("skipped", app); sees(skipped, app); skipped.tap()
        let removes = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.calendar.skip.remove.'"))
        sees(removes.firstMatch, app)
        XCTAssertEqual(removes.count, 1); XCTAssertFalse(app.buttons["Save"].isEnabled)
        let add = app.buttons["hm.calendar.skip.add"]
        add.tap()
        XCTAssertEqual(removes.count, 2); XCTAssertFalse(add.isEnabled)
        shot("days-to-skip", app)
        app.buttons["Save"].tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 10))
        skipped.tap(); sees(add, app)
        XCTAssertEqual(removes.count, 2)
        removes.element(boundBy: 1).tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 10))
        back(app)
        sees(event("Invented swimming", app), app)
    }

    @MainActor func test4ATaskRepeats() {
        let app = open(); defer { app.terminate() }
        let tasks = app.buttons["photo-section-task"]; sees(tasks, app); tasks.tap()
        let plants = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Water the invented plants'")).firstMatch
        sees(plants, app)
        let due = plants.label
        plants.tap()
        let repeats = row("repeat", app); sees(repeats, app)
        XCTAssertTrue(repeats.label.contains("Does not repeat")); XCTAssertFalse(row("skipped", app).exists)
        repeats.tap()
        let choice = app.buttons["hm.calendar.repeat.choice"]; sees(choice, app); choice.tap()
        app.buttons["Every week"].tap(); app.buttons["Save"].tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 10))
        becomes(repeats, contains: "Every week")
        let skipped = row("skipped", app); sees(skipped, app); skipped.tap()
        let add = app.buttons["hm.calendar.skip.add"]; sees(add, app); add.tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 10))
        shot("repeating-task", app)
        back(app)
        sees(plants, app)
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.task.tick.' AND value CONTAINS 'plants'")).firstMatch.tap()
        // Done with this week's: it stays, due a week later.
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", due), object: plants)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 10), .completed, plants.label)
        shot("next-week", app)
        sees(plants, app)
    }
}
