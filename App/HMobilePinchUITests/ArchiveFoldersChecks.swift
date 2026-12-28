import XCTest

/// HMArchive's native Folders and Review against HMArchive itself (scripts/archive-folders-probe), which
/// starts a fresh archive for each.
final class ArchiveFoldersChecks: XCTestCase {
    private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_ARCHIVE_PORT"]! }

    @MainActor private func open(_ who: String, _ more: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-AppleLocale", "en_US", "-hmSignIn", who + ":" + who + "-pass"] + more
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let archive = app.buttons["hm.home.app.hmarchivist"]
        XCTAssertTrue(archive.waitForExistence(timeout: 20), app.debugDescription); archive.tap()
        return app
    }
    @MainActor private func any(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["hm.archive." + id].firstMatch }
    @MainActor private func labelled(_ text: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
    @MainActor private func sees(_ e: XCUIElement, _ app: XCUIApplication, _ seconds: Double = 10, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: seconds), app.debugDescription, line: line)
    }
    @MainActor private func tap(_ id: String, _ app: XCUIApplication, line: UInt = #line) {
        let e = any(id, app); sees(e, app, line: line)
        for _ in 0..<5 where !e.isHittable { app.swipeUp(velocity: .slow) }
        e.tap()
    }
    @MainActor private func section(_ id: String, _ app: XCUIApplication, line: UInt = #line) {
        let s = app.buttons["photo-section-" + id]; sees(s, app, 15, line: line); s.tap()
    }
    @MainActor private func context(_ text: String, _ app: XCUIApplication, line: UInt = #line) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", text), object: app.staticTexts["photo-date"])
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 12), .completed, app.debugDescription, line: line)
    }
    @MainActor private func shot(_ name: String, _ app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    @MainActor func test1ReviewIsAnswered() {
        let app = open("alice"); defer { app.terminate() }
        sees(any("folder.Home", app), app); shot("top", app)
        XCTAssertEqual(app.buttons["photo-section-review"].label, "Review 5")
        section("review", app); context("5 to answer", app)
        sees(app.buttons["Into Home / Bills"].firstMatch, app); shot("review", app)
        app.buttons["Into Home / Bills"].firstMatch.tap(); sees(labelled("Now in Home / Bills.", app), app); context("4 to answer", app)
        app.buttons["Into Home / Bills"].firstMatch.tap()
        sees(labelled("The next one from City water goes there by itself.", app), app); shot("answered", app)
        app.buttons["Choose a folder"].tap()
        sees(any("to.Taxes", app), app); shot("choose", app)
        XCTAssertFalse(app.buttons["hm.archive.move.go"].isEnabled, "Nothing is chosen yet")
        tap("to.Home", app); sees(app.buttons["Move to Home"], app); tap("to.Home/Contracts", app); sees(app.buttons["Move to Home / Contracts"], app); shot("inside", app)
        tap("move.up", app); tap("move.new", app)
        sees(app.alerts.firstMatch, app); app.alerts.textFields.firstMatch.typeText("Old papers"); shot("name", app); app.alerts.buttons["Make"].tap()
        sees(app.buttons["Move to Home / Old papers"], app); app.buttons["Move to Home / Old papers"].tap()
        sees(labelled("Now in Home / Old papers.", app), app); context("2 to answer", app)
        // Answered wrongly: the same page again, with its search.
        let change = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.archive.change.'")).firstMatch
        sees(change, app); change.tap()
        let find = any("find", app); sees(find, app); find.tap(); find.typeText("contr"); tap("to.Home/Contracts", app)
        app.buttons["Move to Home / Contracts"].tap(); sees(labelled("Now in Home / Contracts.", app), app)
        let text = any("text.Garden", app); sees(text, app); shot("garden", app)
        tap("use.Garden", app); sees(labelled("Documents that fit the text go there from now on.", app), app); context("1 to answer", app); shot("last", app)
    }

    @MainActor func test2FoldersSelectAndSearch() {
        let app = open("alice"); defer { app.terminate() }
        tap("folder.Home", app); context("11 documents", app); sees(any("folder.Home/Bills", app), app); shot("home", app)
        tap("folder.Home/Bills", app); context("3 documents · Home", app); shot("bills", app)
        app.buttons["photo-back"].tap(); context("11 documents", app)
        app.buttons["photo-options"].tap(); sees(app.buttons["By date"], app); shot("options", app); app.buttons["By date"].tap()
        app.buttons["photo-select"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.archive.document.'"))
        sees(rows.element(boundBy: 0), app); rows.element(boundBy: 0).tap(); sees(app.buttons["hm.archive.send"], app); shot("one", app)
        rows.element(boundBy: 1).tap(); XCTAssertFalse(app.buttons["hm.archive.send"].exists, "One document is sent at a time")
        app.buttons["hm.archive.move"].tap(); tap("to.Insurance", app); app.buttons["Move to Insurance"].tap()
        context("9 documents", app); shot("moved", app)
        app.buttons["photo-select"].tap(); sees(rows.element(boundBy: 0), app); rows.element(boundBy: 0).tap()
        app.buttons["hm.archive.delete"].tap(); sees(labelled("trash for 30 days", app), app); shot("delete", app)
        app.buttons.matching(NSPredicate(format: "label == 'Delete' AND identifier != 'hm.archive.delete'")).firstMatch.tap(); context("8 documents", app)
        // A new folder where one stands.
        app.buttons["photo-tools"].tap(); sees(app.buttons["New folder"], app); shot("tools", app); app.buttons["New folder"].tap()
        sees(app.alerts.firstMatch, app); app.alerts.textFields.firstMatch.typeText("Letters"); app.alerts.buttons["Make"].tap()
        context("0 documents · Home", app); app.buttons["photo-back"].tap()
        app.buttons["photo-back"].tap(); context("All folders", app)
        app.buttons["photo-search"].tap(); let field = any0("photo-search-field", app); sees(field, app); field.typeText("repairs")
        sees(any("folder.Home/Repairs", app), app); field.typeText("\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}winter"); sees(labelled("City water · Unsorted", app), app)
        field.typeText("\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}chimney"); sees(labelled("Names and senders", app), app); shot("search", app)
        // A document's own page moves it with the same folders to tap.
        rows.element(boundBy: 0).tap(); let move = app.buttons["Move"].firstMatch; sees(move, app); shot("document", app); move.tap()
        sees(any("to.Taxes", app), app); shot("document-move", app); tap("to.Taxes", app); app.buttons["Move to Taxes"].tap()
        sees(labelled("Taxes", app), app); XCTAssertFalse(app.buttons["Move to Taxes"].waitForExistence(timeout: 1))
    }

    @MainActor func test3WithoutTheConnection() async throws {
        let app = open("bob", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]); defer { app.terminate() }
        tap("folder.Home", app); sees(any("folder.Home/Bills", app), app); shot("large-folder", app); app.buttons["photo-back"].tap()
        tap("folder.Taxes", app); context("70 documents", app)
        // By name the newest is last, on the second page.
        let last = labelled("5 Dec 2025", app)
        for _ in 0..<14 where !last.exists { app.swipeUp(velocity: 4000) }
        sees(last, app)
        app.buttons["photo-back"].tap()
        section("review", app); context("5 to answer", app); shot("large-review", app); section("folders", app); context("All folders", app)
        _ = try await URLSession.shared.data(from: URL(string: origin + "/__stand/offline")!)
        tap("folder.Home", app); context("Offline, what was here last", app); sees(any("folder.Home/Bills", app), app)
        XCTAssertFalse(app.buttons["photo-tools"].exists); XCTAssertFalse(app.buttons["photo-select"].exists)
        shot("offline", app); app.buttons["photo-back"].tap()
        section("review", app); sees(labelled("Review waits for the connection", app), app); shot("offline-review", app)
        _ = try await URLSession.shared.data(from: URL(string: origin + "/__stand/online")!)
    }
    /// A search begun in Newest stays there and is applied (hmobile#516 saw it ignored).
    @MainActor func test4NewestSearches() {
        let app = open("bob"); defer { app.terminate() }
        section("newest", app); sees(labelled("Tax", app), app)
        app.buttons["photo-search"].tap(); let field = any0("photo-search-field", app); sees(field, app); field.typeText("xyzzy")
        shot("newest-search", app); sees(labelled("No match", app), app)
    }
    @MainActor private func any0(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
}
