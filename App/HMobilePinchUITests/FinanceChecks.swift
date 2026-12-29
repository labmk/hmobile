import XCTest

/// `scripts/finance-probe`: HMFin's Accounts and Investments with invented accounts.
final class FinanceChecks: XCTestCase {
    @MainActor private func start(_ user: String, language: String, large: Bool = false, region: String? = nil) throws -> XCUIApplication {
        continueAfterFailure = false
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_FINANCE_PORT"])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + port, "-hmSignIn", user + ":" + user + "-pass",
                               "-AppleLanguages", "(" + language + ")", "-hmLanguage", language]
            + (large ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
            + (region.map { ["-AppleLocale", $0] } ?? [])
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 0)
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMFin'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20), app.debugDescription)
        tile.tap()
        return app
    }

    @MainActor private func reach(_ element: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 20), app.debugDescription)
        for _ in 0..<12 where !element.isHittable || element.frame.maxY > app.frame.maxY - 60 { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    @MainActor private func says(_ text: String, _ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: 20), text + "\n" + app.debugDescription)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }

    @MainActor private func any(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    @MainActor private func labelled(_ label: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor private func top(_ app: XCUIApplication) {
        for _ in 0..<8 where !app.buttons["hm.fin.chip.1"].exists || !app.buttons["hm.fin.chip.1"].isHittable { app.swipeDown(velocity: .fast) }
    }

    @MainActor private func back(_ app: XCUIApplication) { app.buttons["Back"].firstMatch.tap() }

    @MainActor private func choose(_ range: String, _ app: XCUIApplication) {
        top(app); app.buttons["photo-options"].tap()
        let preset = app.buttons[range].firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !preset.isHittable { app.swipeUp(velocity: .slow) }
        preset.tap()
    }

    @MainActor func testAccounts() throws {
        let app = try start("alice", language: "en"); defer { app.terminate() }
        says("Balances", app)
        XCTAssertTrue(app.buttons["hm.fin.chip.3"].exists); XCTAssertFalse(app.buttons["hm.fin.chip.4"].exists)
        XCTAssertEqual(app.staticTexts["photo-date"].label, "Last 12 months")
        says("Dotted: no statement covers these days.", app)
        capture("accounts", app)

        // A tap shows the box, a sideways slide moves it, a tap elsewhere closes it.
        let lines = any("hm.fin.lines", app), before = lines.value as? String
        lines.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).tap()
        let tapped = lines.value as? String; XCTAssertNotEqual(before, tapped)
        lines.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).press(forDuration: 0.05, thenDragTo: lines.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)))
        let slid = try XCTUnwrap(lines.value as? String); XCTAssertNotEqual(tapped, slid); XCTAssertTrue(slid.contains("no statement"), slid)
        XCTAssertTrue(app.buttons["photo-options"].exists)
        capture("accounts-box", app)
        app.staticTexts["Balances"].firstMatch.tap(); XCTAssertEqual(lines.value as? String, before)
        // Up and down still scrolls, also when the finger starts on the chart.
        let place = lines.frame.minY
        lines.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).press(forDuration: 0.05, thenDragTo: lines.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.1)))
        XCTAssertLessThan(lines.frame.minY, place - 40); XCTAssertEqual(lines.value as? String, before)

        let bars = any("hm.fin.bars", app); reach(any("hm.fin.figures", app), app)
        bars.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        let money = any("hm.fin.bar.in", app); XCTAssertTrue(money.waitForExistence(timeout: 5), app.debugDescription)
        says("Left", app); capture("accounts-bars", app)
        money.tap(); says("Invented booking 1", app); capture("bookings", app)
        for _ in 0..<8 where !app.staticTexts["Invented booking 40"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Invented booking 40"].exists)
        back(app)

        reach(any("hm.fin.group.home", app), app); capture("accounts-groups", app)
        any("hm.fin.group.home", app).tap(); says("Invented booking 1", app); back(app)
        reach(any("hm.fin.watch.all", app), app); says("Invented rule about savings", app); says("Invented reminder: check the plan", app)
        let recent = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Recent documents'")).firstMatch
        reach(recent, app); XCTAssertTrue(recent.label.contains("8")); recent.tap()
        says("Invented paper 9", app); XCTAssertFalse(app.staticTexts["Invented paper 2"].exists); XCTAssertFalse(app.staticTexts["Invented paper 10"].exists)
        capture("accounts-lists", app)
        let full = any("hm.fin.completeness", app); reach(full, app); XCTAssertTrue(full.label.contains("2"), full.label); full.tap()
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        let earlier = any("hm.fin.years.1.back", app), later = any("hm.fin.years.1.next", app)
        reach(labelled("January \(year): complete", app), app); XCTAssertFalse(later.isEnabled); capture("accounts-completeness", app)
        XCTAssertGreaterThan(labelled("January \(year): complete", app).frame.width, 20)
        earlier.tap(); earlier.tap()
        XCTAssertTrue(labelled("July \(year - 2): missing", app).waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(labelled("January \(year - 2): not counted", app).exists); XCTAssertFalse(earlier.isEnabled)
        full.tap()

        // The range: quarters and years say so; From and To pin one; the arrows move by its length.
        choose("Last 5 years", app); reach(any("hm.fin.figures", app), app); says("One pair of bars per quarter.", app); capture("accounts-quarters", app)
        choose("Last 10 years", app); says("One pair of bars per year.", app); capture("accounts-years", app)
        choose("Last year", app); choose("Earlier", app)
        let pinned = NSPredicate(format: "label CONTAINS %@", "January \(year - 2) to December \(year - 2)")
        XCTAssertTrue(app.staticTexts.matching(pinned).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.staticTexts["photo-date"].swipeLeft(); XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Last year'")).firstMatch.waitForExistence(timeout: 10))
        choose("From, To…", app); reach(any("hm.fin.range.apply", app), app); capture("range", app); any("hm.fin.range.apply", app).tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Last year'")).firstMatch.waitForExistence(timeout: 10))

        // A chip left out narrows every figure; none at all is no account, not all of them.
        app.buttons["hm.fin.chip.2"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Spar'")).firstMatch.waitForNonExistence(timeout: 10))
        app.buttons["hm.fin.chip.1"].tap(); says("No statement with a closing balance yet.", app); says("Nothing booked in these months yet.", app)
        capture("accounts-none", app)
        app.buttons["hm.fin.chip.1"].tap(); XCTAssertTrue(lines.waitForExistence(timeout: 10))
        reach(any("hm.fin.need.short:1", app), app); any("hm.fin.need.short:1", app).tap(); says("Held", app)
    }

    @MainActor private func fold(_ title: String, _ app: XCUIApplication) {
        let fold = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        reach(fold, app); fold.tap()
    }

    @MainActor private func write(_ field: String, _ text: String, _ app: XCUIApplication) {
        let field = any("hm.fin.form." + field, app); reach(field, app); field.tap(); field.typeText(text)
    }

    @MainActor func testInvestmentsInGerman() throws {
        let app = try start("german", language: "de"); defer { app.terminate() }
        says("Salden", app); capture("german-accounts", app)
        app.buttons["photo-section-invest"].tap()
        says("Ohne Kurs, daher nicht im Wert enthalten: Invented Works.", app); capture("investments", app)
        says("Bestand", app); says("Noch nicht übertragen", app); XCTAssertFalse(app.staticTexts["Invented Sold"].exists)
        reach(app.staticTexts["Noch nicht übertragen"].firstMatch, app); says("noch kein Kurs", app); capture("investments-held", app)
        fold("Wertpapiere", app); reach(any("hm.fin.fetch", app), app); any("hm.fin.fetch", app).tap()
        says("Nicht erreicht: Invented exchange.", app); capture("investments-shares", app); fold("Wertpapiere", app)
        fold("Depotauszüge", app); says("geht nicht auf", app); XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Depot ..90 ·'")).firstMatch.exists); capture("investments-statements", app)
        fold("Pro Jahr", app); says("Einbehaltene Steuer", app)
        fold("Transaktionen", app); says("Dividende Invented World", app); capture("investments-trades", app)

        let add = any("hm.fin.trade.add", app); reach(add, app); add.tap()
        let send = any("hm.fin.form.add", app); XCTAssertTrue(send.waitForExistence(timeout: 10)); send.tap()
        says("ISIN ist keine gültige ISIN", app)
        write("isin", "US0378331005", app); write("name", "Invented World", app); write("quantity", "2,5", app); write("amount", "1.234,56", app); write("fees", "1,50", app)
        capture("trade-form", app); send.tap()
        says("Kauf Invented World", app)
        let remove = any("hm.fin.trade.remove.9", app); reach(remove, app); remove.tap()
        let sure = app.buttons.matching(NSPredicate(format: "label == 'Entfernen'"))
        XCTAssertTrue(app.staticTexts["Diese Transaktion entfernen?"].waitForExistence(timeout: 10), app.debugDescription)
        sure.element(boundBy: sure.count - 1).tap(); XCTAssertTrue(remove.waitForNonExistence(timeout: 10))
        reach(any("hm.fin.price.add", app), app); any("hm.fin.price.add", app).tap()
        write("price", "120,5", app); capture("price-form", app); any("hm.fin.form.add", app).tap()
        XCTAssertTrue(any("hm.fin.form.add", app).waitForNonExistence(timeout: 10))
        top(app); says("120,50", app)
    }

    @MainActor func testEuropeanAmountsAndRecordedValue() throws {
        let app = try start("formats", language: "en", region: "en_US")
        defer { app.terminate() }
        let chart = any("hm.fin.lines", app)
        XCTAssertTrue(chart.waitForExistence(timeout: 20), app.debugDescription)
        func amount(_ expected: String) {
            let text = (chart.value as? String ?? "").replacingOccurrences(of: "\u{00a0}", with: " ")
            XCTAssertTrue(text.contains(expected + " €"), text)
        }
        amount("10.112,34")
        app.buttons["photo-section-invest"].tap()
        says("A line can stay flat until a newer price is recorded.", app)
        amount("10.112,34")
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
        amount("6.624,66")
        capture("recorded-value", app)
    }

    /// hmobile#510: at the largest text an amount stood beside its name and broke inside the number. Looked at in the
    /// pictures; the check goes past every place that has one.
    @MainActor func testAmountsAtTheLargestText() throws {
        let app = try start("german", language: "de", large: true); defer { app.terminate() }
        says("Salden", app)
        for n in 1...7 { capture("large-accounts-" + String(UnicodeScalar(UInt8(96 + n))), app); app.swipeUp(velocity: .slow) }
        for _ in 0..<12 where !app.buttons["photo-section-invest"].isHittable { app.swipeDown() }
        app.buttons["photo-section-invest"].tap(); says("Bestand", app)
        fold("Wertpapiere", app); capture("large-shares", app); app.swipeUp(velocity: .slow); capture("large-shares-more", app)
        fold("Pro Jahr", app); app.swipeUp(velocity: .slow); capture("large-years", app)
        fold("Transaktionen", app); says("Dividende Invented World", app); capture("large-trades", app)
    }

    /// The web's page needs its own cookie: when HMC sends it to the form the app renews it (hmobile#514). The page's
    /// field is in the header the app hides, so the app has one (hmobile#515).
    @MainActor func testSearchAfterTheSignInEnded() throws {
        let app = try start("alice", language: "en"); defer { app.terminate() }
        says("Balances", app)
        app.buttons["Search"].firstMatch.tap()
        let field = app.textFields["hm.web.search"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.webViews.staticTexts["Sign in"].exists)
        field.tap(); field.typeText("invented")
        XCTAssertTrue(app.webViews.staticTexts["Found for invented"].waitForExistence(timeout: 10), app.debugDescription)
        capture("search", app)
    }

    @MainActor func testOlderServerKeepsTheLists() throws {
        let app = try start("older", language: "en"); defer { app.terminate() }
        says("December 2026", app); XCTAssertFalse(app.buttons["hm.fin.chip.1"].exists)
        app.buttons["photo-section-papers"].tap(); says("Invented paper 1", app)
        capture("older", app)
    }
}
