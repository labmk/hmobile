import XCTest

final class CalendarScrollChecks: XCTestCase {
    @MainActor private func launch(_ user: String = "alice", large: Bool = false, mode initialView: String = "Week") -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CALENDAR_PORT"]!, "-hmSignIn", user + ":" + user + "-pass"]
        app.launchArguments += ["-calendar.demo.occurrence", initialView]
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMbi'")).firstMatch.tap()
        let mode = options(app)
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        XCTAssertEqual(mode.value as? String, initialView)
        let surface = ["Month", "Year"].contains(initialView) ? initialView.lowercased() : "grid"
        XCTAssertTrue(app.scrollViews["hm.calendar." + surface].waitForExistence(timeout: 15))
        return app
    }

    /// The options button; its value is the view that is shown.
    @MainActor private func options(_ app: XCUIApplication) -> XCUIElement { app.buttons["photo-options"] }
    /// The days on screen, under the app's name.
    @MainActor private func shownDays(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["photo-date"] }

    /// Pulls the strip by some days. XCTest lets go with speed whatever it is told, so the strip
    /// can run on for a few more; with one day on screen it is always one.
    @MainActor private func pull(_ app: XCUIApplication, days: Int, of visible: Int) {
        let grid = app.scrollViews["hm.calendar.grid"].frame, width = grid.width / CGFloat(visible)
        let by = -CGFloat(days) * width, x = grid.midX - by / 2
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: grid.minY + grid.height * 0.4))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: by, dy: 0)), withVelocity: 500, thenHoldForDuration: 0.3)
    }
    @MainActor private func expect(_ element: XCUIElement, _ label: String, _ why: String = "") {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 5), .completed, why + " expected \(label), found \(element.label)")
    }

    @MainActor func testEditAndMoveExistingTimedEvent() throws {
        continueAfterFailure = false
        let app = launch(mode: "Day")
        defer { app.terminate() }
        func point(x: CGFloat, hour: String, below: CGFloat = 16) -> XCUICoordinate {
            let time = app.staticTexts["hm.calendar.hour." + hour]
            XCTAssertTrue(time.waitForExistence(timeout: 10))
            return app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: time.frame.minY + below))
        }
        let center = app.frame.midX
        point(x: center, hour: "9").tap()
        let location = app.buttons["hm.calendar.edit.location"]
        XCTAssertTrue(location.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Edit"].exists)
        location.tap()
        let field = app.textFields["Location"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("Invented meeting room")
        app.buttons["Save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()

        point(x: center, hour: "9").press(forDuration: 0.6)
        XCTAssertFalse(app.navigationBars["New event"].exists)
        point(x: center, hour: "9").press(forDuration: 0.65,
                                         thenDragTo: point(x: center, hour: "10", below: 40))
        point(x: center, hour: "10", below: 40).tap()
        XCTAssertTrue(location.waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        selectMode(calendar.isDateInWeekend(Date()) ? "Week" : "Work week", in: app)
        XCTAssertTrue(app.staticTexts.matching(identifier: "hm.calendar.column-date").element(boundBy: 4).waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        let columns = app.staticTexts.matching(identifier: "hm.calendar.column-date").allElementsBoundByIndex
        let chosen = try XCTUnwrap(columns.firstIndex(where: { $0.isSelected }))
        let neighbor = chosen == columns.count - 1 ? chosen - 1 : chosen + 1
        let source = point(x: columns[chosen].frame.midX, hour: "10", below: 40)
        let destination = point(x: columns[neighbor].frame.midX, hour: "11", below: 40)
        source.press(forDuration: 0.65, thenDragTo: destination)
        destination.tap()
        XCTAssertTrue(location.waitForExistence(timeout: 10))

        let delete = app.buttons["hm.detail.delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 8))
        delete.tap()
        let confirm = app.alerts["Delete event?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(location.exists)
        delete.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.buttons["Delete event"].tap()
        XCTAssertTrue(app.scrollViews["hm.calendar.grid"].waitForExistence(timeout: 10))
        XCTAssertTrue(location.waitForNonExistence(timeout: 8))
    }

    @MainActor func testEditAllDayAndRecurrenceFromOccurrence() throws {
        let app = launch(mode: "Day")
        defer { app.terminate() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let day = (calendar.component(.weekday, from: Date()) + 5) % 7
        let eventID = "hm.calendar.event.d\(day)h9"
        let event = app.descendants(matching: .any)[eventID].firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 12))
        let timedPosition = event.frame.minY
        event.tap()
        let allDay = app.buttons["hm.calendar.edit.all_day"]
        let repeats = app.buttons["hm.calendar.edit.repeat"]
        XCTAssertTrue(allDay.waitForExistence(timeout: 10))
        XCTAssertTrue(repeats.exists)
        XCTAssertFalse(app.buttons["hm.calendar.edit.rule"].exists)
        XCTAssertFalse(app.buttons["Edit"].exists)

        func setAllDay(_ expected: String) {
            allDay.tap()
            let toggle = app.switches["admin-field-all_day"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 8))
            let header = app.navigationBars["Edit All day"]
            XCTAssertTrue(header.waitForExistence(timeout: 8))
            for title in ["Cancel", "Save"] {
                let button = header.buttons[title]
                XCTAssertTrue(button.exists)
                XCTAssertGreaterThanOrEqual(button.frame.width, 44)
                XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            }
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "Paper calendar edit sheet"
            image.lifetime = .keepAlways
            add(image)
            let contact = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
            contact.tap()
            if toggle.value as? String != expected {
                let delta: CGFloat = expected == "1" ? 22 : -22
                contact.press(forDuration: 0.05, thenDragTo: contact.withOffset(CGVector(dx: delta, dy: 0)))
            }
            XCTAssertEqual(toggle.value as? String, expected)
            app.buttons["Save"].tap()
            XCTAssertTrue(toggle.waitForNonExistence(timeout: 8))
        }

        setAllDay("1")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(event.waitForExistence(timeout: 10))
        XCTAssertLessThan(event.frame.minY, timedPosition)
        event.tap()
        XCTAssertTrue(allDay.waitForExistence(timeout: 8))
        setAllDay("0")

        func openRepeats() -> XCUIElement {
            repeats.tap()
            let picker = app.buttons["hm.calendar.repeat.choice"]
            XCTAssertTrue(picker.waitForExistence(timeout: 8))
            return picker
        }

        var picker = openRepeats()
        XCTAssertTrue(picker.label.contains("Does not repeat") || picker.value as? String == "Does not repeat")
        picker.tap()
        app.buttons["Every week"].tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
        XCTAssertTrue(repeats.label.contains("Every week"))

        picker = openRepeats()
        XCTAssertTrue(app.staticTexts["Changes apply to the entire series."].exists)
        picker.tap()
        app.buttons["Custom"].tap()
        let rule = app.textFields["hm.calendar.repeat.rule"]
        XCTAssertTrue(rule.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        rule.tap()
        rule.typeText("FREQ=WEEKLY;BYDAY=TU,TH")
        app.buttons["Save"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
        XCTAssertTrue(repeats.label.contains("Custom"))

        picker = openRepeats()
        XCTAssertEqual(rule.value as? String, "FREQ=WEEKLY;BYDAY=TU,TH")
        picker.tap()
        app.buttons["Does not repeat"].tap()
        XCTAssertFalse(rule.exists)
        app.buttons["Save"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
        XCTAssertTrue(repeats.label.contains("Does not repeat"))
    }

    @MainActor private func selectMode(_ name: String, in app: XCUIApplication) {
        let mode = options(app)
        guard mode.value as? String != name else { return }
        mode.tap()
        let choice = app.buttons[name]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), name)
        choice.tap()
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", name), object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 5), .completed, name)
    }

    @MainActor func testCancelledReadStaysSilentAndCalendarCanRetry() {
        let app = launch(mode: "Day")
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["work-progress"].firstMatch.waitForExistence(timeout: 4))
        // Year reads nothing until a day is picked, so this drops the read; the next view asks anew.
        selectMode("Year", in: app)
        selectMode("Work week", in: app)
        let cancellation = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'CancellationError' OR label CONTAINS 'For a change'")).firstMatch
        XCTAssertFalse(cancellation.waitForExistence(timeout: 1))
        XCTAssertTrue(app.staticTexts["Invented calendar read failed"].waitForExistence(timeout: 10))
        app.buttons["Retry"].tap()
        XCTAssertTrue(app.buttons["hm.calendar.event.d0h9"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertFalse(cancellation.exists)
    }

    @MainActor func testYearScheduleShowsShortOverlapsAtLargestText() {
        let app = launch(large: true)
        defer { app.terminate() }
        selectMode("Year", in: app)
        tapTodayInYear(app)
        let first = app.buttons["hm.calendar.year-event.overlap-0"]
        let second = app.buttons["hm.calendar.year-event.overlap-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(second.exists)
        XCTAssertTrue(first.label.contains("Short overlapping planning meeting with a long title"))
        XCTAssertTrue(first.label.contains("09:00"))
        XCTAssertGreaterThanOrEqual(first.frame.height, 44)
        XCTAssertGreaterThanOrEqual(second.frame.height, 44)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "calendar-year-schedule-large-text"
        shot.lifetime = .keepAlways
        add(shot)
        first.tap()
        XCTAssertTrue(app.navigationBars["Short overlapping planning meeting with a long title"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
    }

    @MainActor private func pan(_ app: XCUIApplication, x: CGFloat = 0.65, down: Bool = false) {
        let frame = app.scrollViews["hm.calendar.grid"].frame
        let root = app.coordinate(withNormalizedOffset: .zero)
        let start = root.withOffset(CGVector(dx: frame.minX + frame.width * x, dy: frame.midY + (down ? -60 : 60)))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: down ? 180 : -180)), withVelocity: .slow, thenHoldForDuration: 0)
    }
    @MainActor private func verifyBothDirections(_ app: XCUIApplication, _ mode: String) {
        let marker = app.staticTexts["hm.calendar.hour.12"]
        XCTAssertTrue(marker.waitForExistence(timeout: 10))
        let before = marker.frame.minY
        pan(app)
        let up = marker.frame.minY
        print("HM_CALENDAR_METRIC \(mode) before=\(before) up=\(up)")
        XCTAssertLessThan(up, before - 80, "\(mode): a vertical drag inside the day must scroll toward later hours")
        XCTAssertFalse(app.buttons["Cancel"].exists)
        pan(app, down: true)
        let back = marker.frame.minY
        print("HM_CALENDAR_METRIC \(mode) down=\(back)")
        XCTAssertGreaterThan(back, up + 80, "\(mode): reverse drag must scroll toward earlier hours")
        XCTAssertFalse(app.buttons["Cancel"].exists)
    }
    @MainActor func testEmptyCalendarStillScrollsAndOffersHeldTime() {
        let app = launch("empty"); defer { app.terminate() }
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.calendar.event.'")).firstMatch.exists)
        verifyBothDirections(app, "empty")
        let grid = app.scrollViews["hm.calendar.grid"].frame
        let marker = app.staticTexts["hm.calendar.hour.12"].frame
        let point = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: grid.minX + grid.width * 0.65, dy: marker.minY + 24))
        point.press(forDuration: 0.65, thenDragTo: point.withOffset(CGVector(dx: 0, dy: 12)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["Nothing yet"].exists)
    }
    @MainActor func testWeekWorkWeekAndDayScrollBothWays() {
        let app = launch(); defer { app.terminate() }
        for mode in ["Week", "Work week", "3 days", "Day"] {
            selectMode(mode, in: app)
            verifyBothDirections(app, mode)
        }
    }
    @MainActor func testCalendarHeaderAndScopedSearchKeepSelectedDay() {
        let app = launch(large: true, mode: "3 days"); defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["hm.calendar.weekday"].firstMatch.exists)
        selectMode("Day", in: app)
        for gone in ["list", "custom:hmbi.calendar", "Previous", "Next", "Inbox"] { XCTAssertFalse(app.buttons[gone].exists, gone) }
        let days = shownDays(app), today = days.label
        let mode = options(app), todayButton = app.buttons["hm.calendar.today"], search = app.buttons["photo-search"]
        let tools = app.buttons["hm.calendar.tools"], account = app.buttons["photo-account"]
        let grid = app.scrollViews["hm.calendar.grid"]
        XCTAssertEqual(app.staticTexts["photo-title"].label, "HMBI")
        XCTAssertFalse(todayButton.exists, "Today is offered only while it is out of sight")
        XCTAssertLessThan(mode.frame.midX, account.frame.midX)
        XCTAssertLessThan(tools.frame.midY, search.frame.midY)
        for control in [mode, account, tools, search, app.buttons["photo-section-event"].exists ? app.buttons["photo-section-event"] : app.buttons["photo-section-review"]] {
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
            XCTAssertGreaterThanOrEqual(control.frame.height, 42)
        }
        capture("calendar-bars-large-text", app)
        pull(app, days: -1, of: 1)
        XCTAssertTrue(todayButton.waitForExistence(timeout: 5))
        let yesterday = days.label
        XCTAssertNotEqual(yesterday, today)
        todayButton.tap()
        expect(days, today)
        XCTAssertTrue(todayButton.waitForNonExistence(timeout: 5))
        pull(app, days: -1, of: 1)
        expect(days, yesterday)
        search.tap()
        let query = app.textFields["photo-search-field"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.typeText("planning")
        let result = app.buttons["Invented planning meeting"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        capture("calendar-search-large-text", app)
        result.tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        XCTAssertFalse(app.keyboards.firstMatch.exists, "The keyboard stays away and does not cover the field")
        app.buttons["photo-search-close"].tap()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(grid.waitForExistence(timeout: 10))
        expect(days, yesterday)
        XCTAssertEqual(mode.value as? String, "Day")
        app.buttons["photo-section-review"].tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 15))
        app.buttons["photo-section-calendar"].tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 10))
        expect(days, yesterday, "Another section keeps the days")
    }
    @MainActor func testEventStartScrollAndTapStillOpensDetail() {
        let app = launch(); defer { app.terminate() }
        let event = app.buttons["hm.calendar.event.d0h9"]
        XCTAssertTrue(event.waitForExistence(timeout: 10))
        let marker = app.staticTexts["hm.calendar.hour.12"], before = app.staticTexts["hm.calendar.hour.12"].frame.minY
        let start = event.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertLessThan(marker.frame.minY, before - 60, "Dragging from an event must still scroll")
        XCTAssertTrue(app.scrollViews["hm.calendar.grid"].exists)
        let later = app.buttons["hm.calendar.event.d0h14"]
        XCTAssertTrue(later.isHittable)
        let reverse = later.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let scrolled = marker.frame.minY
        reverse.press(forDuration: 0.05, thenDragTo: reverse.withOffset(CGVector(dx: 0, dy: 150)), withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertGreaterThan(marker.frame.minY, scrolled + 60, "A reverse drag starting on an event must scroll")
        XCTAssertTrue(event.isHittable); event.tap()
        XCTAssertFalse(app.scrollViews["hm.calendar.grid"].exists)
        XCTAssertTrue(app.staticTexts["Marker 0 9"].waitForExistence(timeout: 10))
    }

    @MainActor func testPinchChangesOneViewAndKeepsSelectedDate() throws {
        let app = launch()
        defer { app.terminate() }
        selectMode("Year", in: app)
        let mode = options(app)
        let year = app.scrollViews["hm.calendar.year"]
        let month = app.scrollViews["hm.calendar.month"]
        let grid = app.scrollViews["hm.calendar.grid"]
        let today = Date()
        let monday = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: today)).start
        let wednesday = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: monday))
        let dayIndex = calendar.isDate(today, inSameDayAs: wednesday) ? 3 : 2
        let date = try XCTUnwrap(calendar.date(byAdding: .day, value: dayIndex, to: monday))
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE d MMM"
        let label = formatter.string(from: date)
        let yearDay = app.buttons.matching(identifier: "hm.calendar.year-day").matching(NSPredicate(format: "label == %@", label)).firstMatch
        let monthDay = app.buttons.matching(identifier: "hm.calendar.month-day").matching(NSPredicate(format: "label == %@", label)).firstMatch

        // The selected weekday may be in the adjacent month or year.
        let yearDelta = calendar.component(.year, from: date) - calendar.component(.year, from: today)
        if yearDelta != 0 { swipeSideways(app, year, next: yearDelta > 0) }
        if !isVisible(yearDay, in: year) {
            if date < today { year.swipeDown() } else { year.swipeUp() }
        }
        XCTAssertTrue(isVisible(yearDay, in: year))
        yearDay.tap()
        let yearEvent = app.buttons["hm.calendar.year-event.d\(dayIndex)h9"]
        XCTAssertTrue(yearEvent.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["hm.calendar.year-selection"].label, label)

        // At Year a large inward pinch stays put, even over two date buttons.
        try pinch(app, at: yearDay.frame.center, radius: 36, scale: 0.3, expecting: "Year")
        XCTAssertEqual(app.staticTexts["hm.calendar.year-selection"].label, label)
        try pinch(app, at: yearDay.frame.center, radius: 28, scale: 2.4, expecting: "Month")
        XCTAssertTrue(isVisible(monthDay, in: month))

        // Start on a live event button and keep the detail closed after the pinch.
        let band = app.buttons["hm.calendar.month-event.d\(dayIndex)h9"]
        XCTAssertTrue(band.waitForExistence(timeout: 10))
        XCTAssertTrue(band.isHittable)
        try pinch(app, at: band.frame.center, radius: 28, scale: 2.4, expecting: "Week")
        let column = app.staticTexts.matching(identifier: "hm.calendar.column-date").matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(column.exists)
        func here() -> CGPoint { CGPoint(x: min(max(column.frame.midX, 115), app.frame.width - 115), y: app.frame.height * 0.45) }
        try pinch(app, at: here(), radius: 38, scale: 2.7, expecting: "3 days")
        XCTAssertTrue(column.exists)
        try pinch(app, at: here(), radius: 38, scale: 2.7, expecting: "Day")
        XCTAssertTrue(column.exists)

        try pinch(app, at: here(), radius: 38, scale: 2.7, expecting: "Day")
        try pinch(app, at: here(), radius: 38, scale: 0.94, expecting: "Day")
        let event = app.buttons["hm.calendar.event.d\(dayIndex)h9"]
        XCTAssertTrue(event.waitForExistence(timeout: 10))
        event.tap()
        XCTAssertTrue(app.navigationBars["Marker \(dayIndex) 9"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        verifyBothDirections(app, "after-pinch")

        try pinch(app, at: here(), radius: 90, scale: 0.4, expecting: "3 days")
        XCTAssertTrue(column.exists)
        try pinch(app, at: here(), radius: 90, scale: 0.4, expecting: "Week")
        XCTAssertTrue(column.exists)
        try pinch(app, at: here(), radius: 90, scale: 0.3, expecting: "Month")
        XCTAssertTrue(isVisible(monthDay, in: month))
        try pinch(app, at: monthDay.frame.center, radius: 36, scale: 0.3, expecting: "Year")
        XCTAssertTrue(isVisible(yearDay, in: year))
        XCTAssertFalse(app.staticTexts["hm.calendar.year-selection"].exists)

        let before = yearDay.frame.midY
        if calendar.component(.month, from: date) == 1 { year.swipeUp() } else { year.swipeDown() }
        XCTAssertTrue(!yearDay.exists || abs(yearDay.frame.midY - before) > 60)
        XCTAssertEqual(mode.value as? String, "Year")
    }

    @MainActor private func pinch(_ app: XCUIApplication, at center: CGPoint, radius: CGFloat, scale: CGFloat,
                                 expecting view: String) throws {
        XCTAssertTrue(app.frame.insetBy(dx: 1, dy: 1).contains(CGPoint(x: center.x - radius * max(1, scale), y: center.y)))
        XCTAssertTrue(app.frame.insetBy(dx: 1, dy: 1).contains(CGPoint(x: center.x + radius * max(1, scale), y: center.y)))
        var error: NSError?
        guard HMPinchAt(center, radius, scale, &error) else {
            throw try XCTUnwrap(error)
        }
        let mode = options(app)
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", view), object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "Expected \(view), found \(mode.value ?? "")")
        XCTAssertFalse(app.buttons["Cancel"].exists)
    }

    @MainActor private func swipeSideways(_ app: XCUIApplication, _ surface: XCUIElement, next: Bool) {
        let left = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.21, dy: 0.45))
        let right = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.79, dy: 0.45))
        let (start, end) = next ? (right, left) : (left, right)
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    @MainActor private func isVisible(_ element: XCUIElement, in scroll: XCUIElement) -> Bool {
        guard element.exists, scroll.exists else { return false }
        let bounds = scroll.frame.insetBy(dx: -1, dy: -1)
        return bounds.contains(element.frame)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testWarmPagesStayPopulatedDuringSwipes() async throws {
        let environment = ProcessInfo.processInfo.environment
        let view = try XCTUnwrap(environment["HM_CALENDAR_PAGING_MODE"])
        let month = view == "Month"
        let app = launch(mode: view)
        defer { app.terminate() }
        func marker(_ offset: Int) -> XCUIElement {
            app.buttons.matching(identifier: "hm.calendar." + (month ? "month-" : "") + "event.cached-\(offset)").firstMatch
        }
        let surface = app.scrollViews[month ? "hm.calendar.month" : "hm.calendar.grid"]
        let first = marker(0)
        XCTAssertTrue(first.waitForExistence(timeout: 5), "The foreground event renders while prefetch is blocked")
        let port = try XCTUnwrap(environment["HM_CALENDAR_PORT"])
        let ready = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/calendar-fixture/ready")!)
        XCTAssertEqual((ready.1 as? HTTPURLResponse)?.statusCode, 200)
        // Let the final background response enter the cache before moving the visible window.
        try await Task.sleep(for: .milliseconds(300))
        let hour = app.staticTexts["hm.calendar.hour.12"]
        if !month { surface.swipeUp(velocity: .slow) }
        let before = month ? 0 : hour.frame.minY
        func warmed(_ offset: Int) {
            XCTAssertTrue(marker(offset).exists, "Period \(offset) has its own warmed event without waiting")
            XCTAssertTrue(app.buttons.matching(identifier: "hm.calendar." + (month ? "month-" : "")
                                                 + "event.crossing-\(offset)").firstMatch.exists)
        }
        if month {
            for offset in 1...6 { swipeSideways(app, surface, next: true); warmed(offset) }
            for offset in (-6...5).reversed() { swipeSideways(app, surface, next: false); warmed(offset) }
        } else {
            // Any seven days hold one Tuesday, and each week's own event is on it.
            func shownWeek() throws -> Int {
                let label = app.staticTexts.matching(identifier: "hm.calendar.column-date")
                    .matching(NSPredicate(format: "label BEGINSWITH 'Tuesday'")).firstMatch.label
                let formatter = DateFormatter()
                formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
                formatter.locale = Locale(identifier: "en_GB"); formatter.dateFormat = "EEEE d MMM"
                let monday = calendar.dateInterval(of: .weekOfYear, for: Date())!.start
                return try XCTUnwrap((-60...60).first {
                    let day = calendar.date(byAdding: .day, value: $0 * 7 + 1, to: monday)!
                    return label.replacingOccurrences(of: ", today", with: "") == formatter.string(from: day)
                }, label)
            }
            var seen: Set<Int> = []
            for step in [1, -1] {
                for _ in 0..<20 {
                    pull(app, days: 3 * step, of: 7)
                    let week = try shownWeek()
                    guard abs(week) <= 6 else { break }
                    warmed(week); seen.insert(week)
                    if week == 6 * step { break }
                }
            }
            XCTAssertGreaterThan(seen.count, 8, "\(seen.sorted())")
        }
        if !month { XCTAssertEqual(hour.frame.minY, before, accuracy: 5, "A slide retains the vertical time position") }
    }

    @MainActor func testSwipeRunsOverDaysInEveryView() {
        let app = launch(mode: "Day")
        defer { app.terminate() }
        let days = shownDays(app), mode = options(app), today = app.buttons["hm.calendar.today"]
        for (view, visible) in [("Day", 1), ("3 days", 3), ("Work week", 5), ("Week", 7)] {
            selectMode(view, in: app)
            if today.waitForExistence(timeout: 1) { today.tap() }
            Thread.sleep(forTimeInterval: 0.6)
            let current = days.label, hour = app.staticTexts["hm.calendar.hour.12"], height = hour.frame.minY
            let step = max(1, visible / 2)
            pull(app, days: step, of: visible)
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertNotEqual(days.label, current, view)
            print("HM_CALENDAR_METRIC \(view) \(current) pulled \(step) -> \(days.label)")
            // The strip rests on a whole day, wherever that is.
            let grid = app.scrollViews["hm.calendar.grid"].frame
            let first = app.staticTexts.matching(identifier: "hm.calendar.column-date").firstMatch.frame
            XCTAssertEqual(first.minX, grid.minX, accuracy: 1, view)
            XCTAssertEqual(first.width, grid.width / CGFloat(visible), accuracy: 1, view)
            pull(app, days: -step, of: visible)
            expect(days, current, view)
            // One flick runs over several days, except where a single one is shown.
            swipeSideways(app, app.scrollViews["hm.calendar.grid"], next: true)
            Thread.sleep(forTimeInterval: 1.2)
            XCTAssertNotEqual(days.label, current, view)
            XCTAssertTrue(today.waitForExistence(timeout: 5), view)
            if view == "3 days" { capture("Calendar strip", app) }
            today.tap()
            expect(days, current, view)
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertEqual(hour.frame.minY, height, accuracy: 1, "\(view): the hours stay where they are")
            XCTAssertEqual(mode.value as? String, view)
            XCTAssertFalse(app.buttons["Cancel"].exists)
        }
        for (view, scroller) in [("Month", "month"), ("Year", "year")] {
            selectMode(view, in: app)
            let current = days.label, surface = app.scrollViews["hm.calendar." + scroller]
            XCTAssertTrue(surface.waitForExistence(timeout: 10))
            swipeSideways(app, surface, next: true)
            Thread.sleep(forTimeInterval: 0.6)
            XCTAssertNotEqual(days.label, current, view)
            swipeSideways(app, surface, next: false)
            expect(days, current, view)
            XCTAssertEqual(mode.value as? String, view)
        }

        // A drag through the strip moves the days. Starting from the physical edge instead must
        // use interactive Back.
        selectMode("3 days", in: app)
        Thread.sleep(forTimeInterval: 0.6)
        let root = app.coordinate(withNormalizedOffset: .zero)
        let y = app.frame.height * 0.52
        let edge = root.withOffset(CGVector(dx: 1, dy: y))
        let far = root.withOffset(CGVector(dx: app.frame.width * 0.85, dy: y))
        edge.press(forDuration: 0.05, thenDragTo: far, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["Search every app"].waitForExistence(timeout: 10))
    }

    @MainActor func testTasksGroupTickAndCreate() {
        let app = launch(mode: "3 days"); defer { app.terminate() }
        app.buttons["photo-section-task"].tap()
        for title in ["Overdue", "Today", "Later", "No date"] {
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10), title)
        }
        XCTAssertFalse(app.staticTexts["Finished"].exists)
        XCTAssertFalse(app.staticTexts["Invented finished task"].exists)
        capture("tasks", app)
        let tick = app.buttons["hm.task.tick.t-late"]
        XCTAssertGreaterThanOrEqual(tick.frame.width, 44)
        tick.tap()
        XCTAssertTrue(tick.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Overdue"].waitForNonExistence(timeout: 5))
        options(app).tap()
        app.buttons["Show finished"].tap()
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 5))
        XCTAssertTrue(tick.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Invented finished task"].exists)
        app.buttons["photo-section-calendar"].tap()
        let tools = app.buttons["hm.calendar.tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 10))
        tools.tap()
        XCTAssertTrue(app.buttons["New event"].waitForExistence(timeout: 5))
        app.buttons["New task"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
    }

    @MainActor func testHoldDatesKeepsMonthAndYearAndSavesOnHeldDay() {
        let app = launch("empty", mode: "Month")
        defer { app.terminate() }
        let mode = options(app)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE d MMM"
        let first = calendar.dateInterval(of: .month, for: Date())!.start
        for (view, scroller, offset) in [("Month", "month", 13), ("Year", "year", 15)] {
            selectMode(view, in: app)
            let date = calendar.date(byAdding: .day, value: offset, to: first)!
            let label = formatter.string(from: date)
            // After a sheet, XCTest can classify a date with a custom action as a pop-up button.
            let day = app.descendants(matching: .any).matching(identifier: "hm.calendar.\(scroller)-day")
                .matching(NSPredicate(format: "label == %@ OR label == %@", label, label + ", today")).firstMatch
            let surface = app.scrollViews["hm.calendar." + scroller]
            if !isVisible(day, in: surface) {
                if date < Date() { surface.swipeDown() } else { surface.swipeUp() }
            }
            XCTAssertTrue(isVisible(day, in: surface), "\(view): \(label) must be visible before the hold")
            day.press(forDuration: 0.65)
            let title = app.textFields["admin-field-title"]
            XCTAssertTrue(title.waitForExistence(timeout: 10), view)
            title.tap()
            title.typeText("Invented \(view) hold")
            app.buttons["Save"].tap()
            XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 10))
            XCTAssertEqual(mode.value as? String, view)
            XCTAssertFalse(app.staticTexts["hm.calendar.year-selection"].exists)
            let visible = isVisible(day, in: surface)
            if !visible { capture("calendar-\(scroller)-after-saving", app) }
            XCTAssertTrue(visible, "\(view): \(label) must be visible after saving")
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: day.frame.midX, dy: day.frame.midY)).tap()
            if view == "Month" {
                XCTAssertEqual(mode.value as? String, "Day")
                let column = app.staticTexts.matching(identifier: "hm.calendar.column-date")
                    .matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
                XCTAssertTrue(column.waitForExistence(timeout: 5), label)
            } else {
                XCTAssertEqual(app.staticTexts["hm.calendar.year-selection"].label, label)
            }
        }
    }

    @MainActor func testMonthLayoutAndDayNavigation() throws {
        for large in [false, true] {
            let app = launch(large: large)
            defer { app.terminate() }
            selectMode("Month", in: app)
            let days = app.buttons.matching(identifier: "hm.calendar.month-day")
            let holidays = app.buttons.matching(identifier: "hm.calendar.month-event.ferien")
            let firstBand = holidays.firstMatch
            XCTAssertTrue(firstBand.waitForExistence(timeout: 10))
            let weekdays = app.staticTexts.matching(identifier: "hm.calendar.month-weekday")
            XCTAssertEqual(weekdays.count, 7)
            let firstDay = days.firstMatch
            let start = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())).start
            let column = (calendar.component(.weekday, from: start) + 5) % 7
            XCTAssertEqual(firstDay.frame.midX, weekdays.element(boundBy: column).frame.midX, accuracy: 1)
            XCTAssertGreaterThanOrEqual(firstDay.frame.width, 43.99)
            XCTAssertGreaterThanOrEqual(firstDay.frame.height, 43.99)
            XCTAssertGreaterThanOrEqual(holidays.count, 2)
            XCTAssertGreaterThanOrEqual(firstBand.frame.width, firstDay.frame.width - 0.01)
            XCTAssertGreaterThan(holidays.element(boundBy: 1).frame.width, firstDay.frame.width * 4)
            XCTAssertTrue(firstBand.label.contains("Ferien"))
            let overflow = days.matching(NSPredicate(format: "value == '4 events' OR value == '7 events'")).firstMatch
            XCTAssertTrue(overflow.exists)
            capture(large ? "calendar-month-large-text" : "calendar-month", app)
            let month = app.scrollViews["hm.calendar.month"]
            if !isVisible(firstBand, in: month) { month.swipeDown() }
            firstBand.tap()
            XCTAssertTrue(app.navigationBars["Ferien"].waitForExistence(timeout: 10))
            app.navigationBars.buttons.firstMatch.tap()

            let title = shownDays(app)
            let current = title.label
            swipeSideways(app, month, next: false)
            Thread.sleep(forTimeInterval: 0.6)
            XCTAssertNotEqual(title.label, current)
            swipeSideways(app, month, next: true)
            expect(title, current)
            swipeSideways(app, month, next: true)
            Thread.sleep(forTimeInterval: 0.6)
            XCTAssertNotEqual(title.label, current)
            app.buttons["hm.calendar.today"].tap()
            expect(title, current)
            XCTAssertTrue(overflow.waitForExistence(timeout: 10))
            if !isVisible(overflow, in: month) { month.swipeDown() }
            overflow.tap()
            XCTAssertTrue(app.scrollViews["hm.calendar.grid"].waitForExistence(timeout: 10))
            XCTAssertEqual(options(app).value as? String, "Day")
        }
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }

    @MainActor private func tapTodayInYear(_ app: XCUIApplication) {
        let day = app.buttons.matching(NSPredicate(format: "identifier == 'hm.calendar.year-day' AND label ENDSWITH ', today'")).firstMatch
        let year = app.scrollViews["hm.calendar.year"]
        for _ in 0..<6 where !(day.exists && day.isHittable && day.frame.maxY < app.frame.height - 170) { year.swipeUp(velocity: .slow) }
        day.tap()
        let picked = app.staticTexts["hm.calendar.year-selection"]
        XCTAssertTrue(picked.waitForExistence(timeout: 10))
    }

    @MainActor func testYearViewsScrollSelectAndReview() throws {
        let app = launch()
        defer { app.terminate() }
        let mode = options(app)
        for view in ["Month", "Year", "Day", "3 days", "Work week", "Week", "Month", "Year"] { selectMode(view, in: app) }
        let year = app.scrollViews["hm.calendar.year"]
        XCTAssertTrue(year.waitForExistence(timeout: 10))
        let dateHeader = shownDays(app)
        let currentYear = String(calendar.component(.year, from: Date()))
        XCTAssertEqual(dateHeader.label, currentYear)
        swipeSideways(app, year, next: false)
        expect(dateHeader, String(Int(currentYear)! - 1))
        app.buttons["hm.calendar.today"].tap()
        expect(dateHeader, currentYear)
        if app.buttons["Close day schedule"].waitForExistence(timeout: 5) { app.buttons["Close day schedule"].tap() }
        year.swipeDown(); year.swipeDown()
        let topName = app.staticTexts.matching(identifier: "hm.calendar.year-month").firstMatch.label
        let topMonth = app.staticTexts.matching(identifier: "hm.calendar.year-month").matching(NSPredicate(format: "label == %@", topName)).firstMatch
        XCTAssertTrue(topMonth.waitForExistence(timeout: 10))
        let before = topMonth.frame.minY
        year.swipeUp()
        let visibleMonths = app.staticTexts.matching(identifier: "hm.calendar.year-month").allElementsBoundByIndex
        XCTAssertTrue(visibleMonths.contains { $0.frame.midY >= year.frame.minY && $0.frame.midY <= year.frame.maxY })
        XCTAssertTrue(!topMonth.exists || topMonth.frame.minY < before - 70)
        XCTAssertFalse(app.staticTexts["hm.calendar.year-selection"].exists)
        capture("calendar-year-scrolled", app)

        tapTodayInYear(app)
        let todayEvents = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.calendar.year-event.d'")).firstMatch
        XCTAssertTrue(todayEvents.waitForExistence(timeout: 10))
        let selection = app.staticTexts["hm.calendar.year-selection"]
        let today = selection.label
        let todayButton = app.buttons.matching(NSPredicate(format: "identifier == 'hm.calendar.year-day' AND label ENDSWITH ', today'")).firstMatch
        XCTAssertTrue(todayButton.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(todayButton.frame.minY, year.frame.minY - 1)
        XCTAssertLessThanOrEqual(todayButton.frame.maxY, year.frame.maxY + 1)
        app.buttons["Close day schedule"].tap()
        XCTAssertFalse(selection.exists)
        todayButton.tap()
        XCTAssertTrue(selection.waitForExistence(timeout: 10))
        XCTAssertEqual(selection.label, today)
        XCTAssertTrue(todayEvents.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(todayButton.frame.minY, year.frame.minY - 1)
        XCTAssertLessThanOrEqual(todayButton.frame.maxY, year.frame.maxY + 1)
        capture("calendar-year-selection", app)
        app.buttons["photo-section-review"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Invented pending event review"].waitForExistence(timeout: 15))
        app.buttons["photo-section-calendar"].tap()
        XCTAssertTrue(selection.waitForExistence(timeout: 10))
        XCTAssertEqual(selection.label, today)
        XCTAssertEqual(mode.value as? String, "Year")
    }

    @MainActor func testHoldTimeCancelAndScrollThenMonth() {
        let app = launch(); defer { app.terminate() }
        let grid = app.scrollViews["hm.calendar.grid"].frame
        let hour = app.staticTexts["hm.calendar.hour.12"].frame
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: grid.minX + grid.width * 0.65, dy: hour.minY + 24))
        start.press(forDuration: 0.65, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 12)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["Title"].exists || app.textFields.firstMatch.exists)
        // The held point is near noon; the form must carry a quarter-hour time, not the current clock.
        let noon = app.buttons.matching(NSPredicate(format: "label CONTAINS '12:15' OR label CONTAINS '12:00' OR label CONTAINS '12:30'"))
        XCTAssertTrue(noon.firstMatch.waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.scrollViews["hm.calendar.grid"].waitForExistence(timeout: 10))
        verifyBothDirections(app, "after-cancel")
        selectMode("Month", in: app)
        XCTAssertFalse(app.scrollViews["hm.calendar.grid"].exists)
        let busyDay = app.buttons.matching(NSPredicate(format: "identifier == 'hm.calendar.month-day' AND value == '3 events'")).firstMatch
        XCTAssertTrue(busyDay.waitForExistence(timeout: 10))
        busyDay.tap()
        XCTAssertTrue(app.scrollViews["hm.calendar.grid"].waitForExistence(timeout: 10))
        XCTAssertEqual(options(app).value as? String, "Day")
    }

    @MainActor func testHoldTimeSaveKeepsPrefilledDates() {
        let app = launch("empty"); defer { app.terminate() }
        let grid = app.scrollViews["hm.calendar.grid"].frame
        let hour = app.staticTexts["hm.calendar.hour.12"].frame
        let point = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: grid.minX + grid.width * 0.65, dy: hour.minY + 24))
        point.press(forDuration: 0.65, thenDragTo: point.withOffset(CGVector(dx: 0, dy: 12)),
                    withVelocity: .slow, thenHoldForDuration: 0.1)
        let title = app.textFields["admin-field-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Invented held-time event")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.scrollViews["hm.calendar.grid"].waitForExistence(timeout: 10))
    }
}


private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
