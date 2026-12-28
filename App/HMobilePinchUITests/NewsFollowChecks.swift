import XCTest

/// HMNews's native Follow against HMNews itself (scripts/news-follow-probe). In order: each leaves what the next reads.
final class NewsFollowChecks: XCTestCase {
    private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_NEWS_PORT"]! }

    @MainActor private func open(_ who: String, carried: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-AppleLocale", "en_US", "-hmSignIn", who + ":" + who + "-pass"]
        if carried { app.launchArguments.append("-hmCarriedProbe") }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let news = app.buttons["hm.home.app.demo"]
        XCTAssertTrue(news.waitForExistence(timeout: 20), app.debugDescription); news.tap()
        return app
    }
    @MainActor private func follow(_ app: XCUIApplication) {
        let section = app.buttons["photo-section-follow"]
        XCTAssertTrue(section.waitForExistence(timeout: 15), app.debugDescription); section.tap()
    }
    @MainActor private func any(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func labelled(_ text: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
    @MainActor private func sees(_ e: XCUIElement, _ app: XCUIApplication, _ seconds: Double = 10, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: seconds), app.debugDescription, line: line)
    }
    /// A form makes its rows as they come near, so the row may not be there before the scroll.
    @MainActor private func reach(_ e: XCUIElement, _ app: XCUIApplication) {
        // A drag that starts high in the form: the keyboard and the matches take the lower half.
        for _ in 0..<8 where !(e.exists && e.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)))
        }
    }
    @MainActor private func shot(_ name: String, _ app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    @MainActor private func matches(_ text: String, _ app: XCUIApplication, line: UInt = #line) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", text), object: app.staticTexts["hm.news.matches"])
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 12), .completed, app.debugDescription, line: line)
    }
    @MainActor private func type(_ text: String, _ id: String, _ app: XCUIApplication) {
        let field = any(id, app); sees(field, app); field.tap(); field.typeText(text)
    }

    @MainActor func test1ThreadFromNewToRemoved() {
        let app = open("alice"); defer { app.terminate() }
        follow(app)
        sees(labelled("0 threads, 0 rules, 6 feeds", app), app); shot("empty", app)
        app.buttons["photo-create"].tap(); sees(app.buttons["Import and export"], app); shot("plus", app)
        app.buttons["New thread"].tap()
        let save = app.buttons["hm.news.save"]; sees(save, app)
        XCTAssertFalse(save.isEnabled, "A thread needs a name")
        type("Harbours", "hm.news.name", app); XCTAssertTrue(save.isEnabled)
        type("harbour\nrail\n", "hm.news.words.any", app); matches("2 matches now", app)
        shot("typing", app)
        // Out from under the matches: the drag starts in the form, not on them or the keyboard.
        any("hm.news.name", app).press(forDuration: 0.05, thenDragTo: app.navigationBars.firstMatch)
        // Not confirmed with Return: it counts as soon as the field is left, and Save takes it too.
        type("orchard", "hm.news.words.none", app); shot("thread", app)
        save.tap()
        let row = labelled("without orchard", app); sees(row, app); shot("list", app)
        XCTAssertTrue(row.label.contains("harbour, rail") && row.label.contains("7 days"), row.label)
        row.tap(); sees(app.buttons["Remove rail"], app)
        app.buttons["Remove rail"].tap(); matches("1 match now", app)
        app.buttons["Cancel"].tap(); sees(app.buttons["Discard"], app); app.buttons["Discard"].tap()
        sees(row, app); XCTAssertTrue(row.label.contains("harbour, rail"), "Nothing was saved")
        row.tap(); app.buttons["30 days"].tap(); save.tap()
        sees(labelled("30 days", app), app)
        app.buttons["photo-section-topic"].tap(); sees(app.buttons["Harbours"], app); follow(app)
        let kept = any("hm.news.thread.1", app); sees(kept, app); kept.tap(); sees(app.buttons["hm.news.save"], app)
        let remove = app.buttons["Remove thread"]; reach(remove, app)
        remove.tap(); sees(app.buttons["Remove"], app); shot("remove", app); app.buttons["Remove"].tap()
        sees(labelled("0 threads, 0 rules", app), app)
    }

    @MainActor func test2RuleAndATopicsOwnForms() {
        let app = open("alice"); defer { app.terminate() }
        follow(app)
        sees(app.buttons["photo-create"], app); app.buttons["photo-create"].tap(); app.buttons["New rule"].tap()
        type("Rail news", "hm.news.name", app); shot("name", app)
        let words = labelled("Words", app); reach(words, app)
        words.tap(); type("rail\n", "hm.news.words.any", app); app.navigationBars.buttons.element(boundBy: 0).tap()
        matches("1 match in 24 hours", app); shot("rule", app)
        app.buttons["hm.news.save"].tap(); sees(labelled("Alert · rail", app), app)
        app.buttons["photo-section-topic"].tap()
        let topic = any("hm.news.sources.1", app); sees(topic, app); topic.tap()
        let mute = app.buttons["hm.news.mute-topic"]; reach(mute, app)
        shot("topic", app); mute.tap()
        sees(app.buttons["hm.news.save"], app); shot("mute", app); XCTAssertTrue((any("hm.news.name", app).value as? String)?.hasPrefix("Mute: Harbour") == true)
        app.buttons["hm.news.save"].tap()
        let from = app.buttons["hm.news.follow-topic"]; sees(from, app); from.tap()
        sees(app.buttons["Remove Harbour"], app)
        let house = app.switches["For the household"]; reach(house, app); app.swipeUp()   // out from under the matches
        house.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(house.value as? String, "1", "The switch is on")
        app.buttons["hm.news.save"].tap(); sees(from, app)
        app.buttons["photo-back"].exists ? app.buttons["photo-back"].tap() : app.navigationBars.buttons.element(boundBy: 0).tap()
        follow(app); sees(labelled("1 thread, 2 rules, 6 feeds", app), app)
        shot("full", app)
    }

    @MainActor func test3AMemberReadsAndNothingIsSavedOffline() async throws {
        let app = open("bob", carried: true); defer { app.terminate() }
        follow(app)
        let row = labelled("Household", app); sees(row, app); shot("member", app)
        XCTAssertFalse(labelled("All feeds", app).exists, "Feeds are an administrator's")
        row.tap(); XCTAssertFalse(app.buttons["hm.news.save"].waitForExistence(timeout: 2), "Only an administrator changes it")
        app.buttons["photo-create"].tap(); sees(app.buttons["New rule"], app)
        XCTAssertFalse(app.buttons["Add a feed"].exists)
        app.buttons["New thread"].tap(); type("Mine", "hm.news.name", app); matches("3 matches now", app)
        _ = try await URLSession.shared.data(from: URL(string: origin + "/__stand/offline")!)
        app.buttons["hm.news.save"].tap()
        sees(labelled("There is no connection", app), app); shot("offline-save", app); app.buttons["OK"].tap()
        app.buttons["Cancel"].tap(); app.buttons["Discard"].tap()
        app.buttons["photo-section-topic"].tap(); follow(app)
        sees(labelled("Offline", app), app); sees(row, app); shot("offline", app)
        XCTAssertFalse(app.buttons["photo-create"].exists)
        _ = try await URLSession.shared.data(from: URL(string: origin + "/__stand/online")!)
    }
}
