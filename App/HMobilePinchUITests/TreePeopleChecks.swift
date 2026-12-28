import XCTest

/// Trees and their people against HMTree itself (scripts/trees-probe), which starts a fresh one for each.
final class TreePeopleChecks: XCTestCase {
    @MainActor private func open(_ tree: String? = nil, bar: Bool = false, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_TREE_PORT"]!,
                               "-AppleLocale", "en_US", "-hmSignIn", "alice:alice-pass"] + (bar ? ["-showAppBar", "YES"] : [])
            + (large ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let tile = app.buttons["hm.home.app.hmtree"]
        sees(tile, app); tile.tap()
        sees(tab("Invented Harbour", app), app)
        if let tree { tab(tree, app).tap() }
        return app
    }
    @MainActor private func tab(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.subject.' AND label == %@", name)).firstMatch
    }
    @MainActor private func sees(_ e: XCUIElement, _ app: XCUIApplication, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: 15), app.debugDescription, line: line)
    }
    @MainActor private func text(_ words: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
    @MainActor private func shot(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }

    /// hmobile#495: the tab read the tree's number, and the other tabs changed places.
    @MainActor func test1ANewTreeKeepsItsNameAndPlace() {
        let app = open(); defer { app.terminate() }
        let before = tabs(app)
        XCTAssertEqual(before.suffix(3), ["Invented Harbour", "Invented Hill", "Invented Meadow"])
        app.buttons["Tools"].tap(); sees(app.buttons["Create a tree"], app); app.buttons["Create a tree"].tap()
        let name = app.descendants(matching: .any).matching(NSPredicate(format: "elementType IN {49, 52} AND label == 'Name'")).firstMatch
        sees(name, app); name.tap(); name.typeText("Invented Island"); app.buttons["Save"].tap()
        sees(tab("Invented Island", app), app)
        XCTAssertEqual(tabs(app), before + ["Invented Island"])
        shot("new-tree", app)
    }
    @MainActor private func tabs(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.subject.'")).allElementsBoundByIndex
            .sorted { $0.frame.minX < $1.frame.minX }.map(\.label)
    }

    /// hmobile#492 and #498.
    @MainActor func test2APersonIsChosenByTree() {
        let app = open("Invented Hill"); defer { app.terminate() }
        let dora = text("Dora", app); sees(dora, app); dora.tap()
        let more = app.buttons["hm.detail.more"]; sees(more, app)
        shot("person", app)
        more.tap()
        for words in ["Add a child", "Attach an existing spouse", "Remove a relation", "Set the place", "Social links"] { sees(app.buttons[words], app) }
        shot("more-actions", app)
        app.buttons["Attach an existing spouse"].tap()
        let person = app.buttons["admin-field-person"]; sees(person, app); person.tap()
        // Ids as tree-stand.py makes them: 1 is the Ada of the other tree, 5 this tree's.
        let near = app.buttons["hm.choice.5"], far = app.buttons["hm.choice.1"]
        sees(far, app); XCTAssertTrue(far.label.contains("1901, Invented Harbour"), far.label)
        XCTAssertTrue(near.label.contains("1955"), near.label); XCTAssertFalse(near.label.contains("Hill"), near.label)
        XCTAssertLessThan(near.frame.minY, far.frame.minY, "The open tree's people come first")
        XCTAssertFalse(app.buttons["Clear selection"].exists)
        shot("choose-person", app)
        near.tap()
        // The person's sheet below has a Save of its own.
        let save = app.buttons.matching(NSPredicate(format: "label == 'Save' AND enabled == true")).firstMatch
        sees(save, app); save.tap()
        sees(more, app); more.tap(); app.buttons["Remove a relation"].tap()
        let relation = app.buttons["admin-field-rel"].exists ? app.buttons["admin-field-rel"] : text("They are this person", app)
        sees(relation, app); shot("remove-relation", app)
        relation.tap()
        let spouse = app.buttons["Partner"].firstMatch
        sees(spouse, app); shot("remove-relation-choices", app); spouse.tap()
        sees(person, app); person.tap()
        // Only the one just attached is this person's partner.
        sees(app.buttons["Ada Sample"].firstMatch, app); shot("remove-relation-person", app)
        for other in ["Bruno Sample", "Clara Pattern", "Parent Hill"] { XCTAssertFalse(app.buttons[other].exists, other) }
    }

    /// hmobile#492: each of the ten, opened and left again; nothing is sent.
    @MainActor func test5EveryActionOpensItsForm() {
        let app = open("Invented Hill"); defer { app.terminate() }
        let dora = text("Dora", app); sees(dora, app); dora.tap()
        let more = app.buttons["hm.detail.more"]
        for words in Self.actions {
            sees(more, app); more.tap()
            let action = app.buttons[words]; sees(action, app); action.tap()
            let cancel = app.buttons["Cancel"].firstMatch
            sees(cancel, app); XCTAssertTrue(app.navigationBars[words].waitForExistence(timeout: 5), app.debugDescription)
            shot("form " + words, app); cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 10), words)
        }
    }
    private static let actions = ["Add a child", "Add a parent", "Add a spouse", "Attach an existing child", "Attach an existing parent",
                                  "Attach an existing spouse", "Remove a relation", "Set the place", "Add photos or media", "Social links"]

    @MainActor func test6TheActionsAtTheLargestText() {
        let app = open("Invented Hill", large: true); defer { app.terminate() }
        let dora = text("Dora", app); sees(dora, app); dora.tap()
        let more = app.buttons["hm.detail.more"]; sees(more, app); more.tap()
        sees(app.buttons["Add a child"], app); shot("largest-top", app)
        let last = app.buttons["Social links"]
        for _ in 0..<8 where !(last.exists && last.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        }
        shot("largest-end", app)
        XCTAssertTrue(last.isHittable, app.debugDescription)
        last.tap(); sees(app.buttons["Cancel"].firstMatch, app); shot("largest-form", app)
    }

    /// hmobile#499.
    @MainActor func test3TheTreesPage() {
        let app = open(); defer { app.terminate() }
        app.buttons["Tools"].tap(); sees(app.buttons["Trees and families"], app); app.buttons["Trees and families"].tap()
        sees(app.buttons["Trees"], app); shot("trees-and-families", app); app.buttons["Trees"].tap()
        let hill = text("3 people", app); sees(hill, app)
        let select = app.buttons["Select"]
        if select.exists { XCTAssertGreaterThanOrEqual(select.frame.height, 43.9); XCTAssertGreaterThanOrEqual(select.frame.width, 43.9) }
        shot("trees", app); hill.tap()
        sees(app.buttons["Archive"], app)
        XCTAssertFalse(app.buttons["Unarchive"].exists)
        shot("tree", app); app.buttons["Archive"].tap()
        sees(app.buttons["Unarchive"], app)
        XCTAssertFalse(app.buttons["Archive"].exists)
        app.buttons["Unarchive"].tap(); sees(app.buttons["Archive"], app)
        // One without people goes the same way, and keeps no tab.
        app.navigationBars.buttons.firstMatch.tap()
        let meadow = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented Meadow'")).firstMatch
        sees(meadow, app); shot("trees-empty", app); meadow.tap()
        sees(app.buttons["Archive"], app); app.buttons["Archive"].tap(); sees(app.buttons["Unarchive"], app)
        for _ in 0..<4 where !tab("Invented Harbour", app).exists { app.navigationBars.buttons.firstMatch.tap(); _ = tab("Invented Harbour", app).waitForExistence(timeout: 5) }
        sees(tab("Invented Harbour", app), app); sees(tab("Invented Hill", app), app)
        XCTAssertTrue(tab("Invented Meadow", app).waitForNonExistence(timeout: 10))
        shot("tabs-after-archive", app)
    }

    /// hmobile#501 and #504: this HMTree's web page stays empty, so the wait shows; the bar has pictures and names, no letters.
    @MainActor func test4AWebPageWaitsVisiblyAndTheBarHasIcons() {
        let app = open(bar: true); defer { app.terminate() }
        let bar = app.buttons.matching(NSPredicate(format: "label == 'HMTree' OR label == 'HMtree'")).firstMatch
        sees(bar, app); XCTAssertTrue(app.staticTexts["H"].waitForNonExistence(timeout: 10)); shot("app-bar", app)
        app.buttons["Tools"].tap(); sees(app.buttons["Check the data"], app); app.buttons["Check the data"].tap()
        let wait = app.descendants(matching: .any)["hm.web.loading"].firstMatch
        sees(wait, app); shot("web-loading", app)
        XCTAssertTrue(wait.waitForNonExistence(timeout: 15))
    }
}
