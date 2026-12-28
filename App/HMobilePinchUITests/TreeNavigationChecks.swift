import XCTest

final class TreeNavigationChecks: XCTestCase {
    @MainActor private func mode(_ name: String) async throws {
        let port = ProcessInfo.processInfo.environment["HM_TREE_PORT"]!
        let (_, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/__tree-probe/mode?value=\(name)")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    @MainActor private func openTree(large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_TREE_PORT"]!,
            "-hmSignIn", "alice:alice-pass", "-choice.hmtree.person.tree", "north"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMtree'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["photo-section-tree"].waitForExistence(timeout: 15), app.debugDescription)
        return app
    }

    @MainActor private func tabs(_ app: XCUIApplication, at y: CGFloat? = nil) -> CGFloat {
        let bar = ["tree", "map", "timeline"].map { app.buttons["photo-section-" + $0] }
        XCTAssertEqual(bar.map(\.label), ["Tree", "Map", "Timeline"])
        XCTAssertTrue(bar.allSatisfy(\.isHittable))
        let rowY = bar[0].frame.minY
        XCTAssertGreaterThan(rowY, app.frame.maxY - 130, "The sections stand at the bottom")
        XCTAssertEqual(app.staticTexts["photo-title"].label, "HMTree")
        if let y { XCTAssertEqual(rowY, y, accuracy: 1) }
        for label in ["People", "Families", "Places"] {
            XCTAssertFalse(app.segmentedControls.buttons[label].exists, "No competing entity or layout navigation")
        }
        XCTAssertEqual(app.segmentedControls.count, 0)
        return rowY
    }

    @MainActor func testPrimaryTabsLoadingSelectionAndSettings() async throws {
        try await mode("normal")
        let app = openTree(); defer { app.terminate() }
        try await mode("wait")
        let y = tabs(app)
        let spinner = app.activityIndicators.firstMatch
        XCTAssertTrue(spinner.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertGreaterThan(spinner.frame.midY, app.frame.height / 3)
        _ = tabs(app, at: y)
        try await mode("release")
        XCTAssertTrue(spinner.waitForNonExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["Cannot load"].exists, app.debugDescription)
        _ = tabs(app, at: y)
        XCTAssertTrue(app.buttons["North"].isSelected)
        app.buttons["photo-section-map"].tap()
        XCTAssertTrue(app.maps.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["North"].isSelected)
        _ = tabs(app, at: y)
        app.buttons["photo-section-timeline"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.tree.lifespans"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Invented One"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["North"].isSelected)
        _ = tabs(app, at: y)
        app.buttons["photo-section-tree"].tap()
        XCTAssertFalse(app.activityIndicators["hm.tree.canvas.loading"].exists)
        _ = tabs(app, at: y)
        app.buttons["photo-tools"].tap(); app.buttons["Trees and families"].tap()
        for label in ["Trees", "Families", "Places"] { XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), app.debugDescription) }
        app.buttons["Families"].tap()
        XCTAssertTrue(app.staticTexts["Invented family"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Places"].tap()
        XCTAssertTrue(app.staticTexts["Invented place"].waitForExistence(timeout: 8), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
    }

    @MainActor func testReadablePersonSummary() async throws {
        let environment = ProcessInfo.processInfo.environment
        let large = environment["HM_TREE_SUMMARY_LARGE"] == "1"
        try await mode("normal")
        let app = openTree(large: large)
        defer { app.terminate() }
        try await mode("release")
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented Alexandria'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), app.debugDescription)
        let frame = card.frame
        card.tap()
        let title = app.staticTexts["hm.tree.person-summary.name"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(title.label, "Invented Alexandria Montgomery Wood-Sutherland Del Valle Constanza Ravenscroft")
        XCTAssertTrue(title.isHittable)
        if large { XCTAssertGreaterThan(title.frame.height, 85) }
        let life = app.staticTexts["hm.tree.person-summary.lifespan"]
        if environment["HM_TREE_SUMMARY"] == "complete" {
            XCTAssertTrue(life.exists)
            XCTAssertEqual(life.label, "1900–1980")
            if !life.isHittable { app.swipeUp() }
            XCTAssertTrue(life.isHittable)
        } else {
            XCTAssertFalse(life.exists)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Full person summary"
        shot.lifetime = .keepAlways
        add(shot)
        if !large {
            // A row of the sheet opens what it names, and back leads to the person (hmobile#521).
            for (row, page) in [("Invented Parent", "Invented Parent"), ("Invented family", "Invented family")] {
                let link = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", row)).firstMatch
                // The sheet opens half high: the rows are drawn once it is pulled up.
                for _ in 0..<6 where !link.waitForExistence(timeout: 2) || !link.isHittable { app.swipeUp(velocity: .slow) }
                XCTAssertTrue(link.exists, app.debugDescription)
                link.tap()
                XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(app.staticTexts[page].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
                // The opened page may have a summary of its own, with the other name.
                let left = app.staticTexts.matching(NSPredicate(format: "identifier == 'hm.tree.person-summary.name' AND label CONTAINS 'Alexandria'")).firstMatch
                XCTAssertTrue(!left.isHittable, app.debugDescription)
                let opened = XCTAttachment(screenshot: app.screenshot()); opened.name = "opened " + page; opened.lifetime = .keepAlways; add(opened)
                app.buttons["Back"].firstMatch.tap()
                XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10), app.debugDescription)
            }
        }
        app.buttons["Close"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(card.frame.minX, frame.minX, accuracy: 1)
        XCTAssertEqual(card.frame.minY, frame.minY, accuracy: 1)
        XCTAssertEqual(card.frame.width, frame.width, accuracy: 1)
    }

    @MainActor func testFailedAndEmptyLoadingKeepsPrimaryRow() async throws {
        try await mode("failure")
        var app = openTree(large: true)
        let y = tabs(app)
        XCTAssertTrue(app.staticTexts["Cannot load"].waitForExistence(timeout: 20), app.debugDescription)
        _ = tabs(app, at: y)
        app.buttons["photo-section-timeline"].tap()
        XCTAssertTrue(app.staticTexts["Invented One"].waitForExistence(timeout: 8))
        _ = tabs(app, at: y)
        app.terminate()
        try await mode("empty")
        app = openTree()
        defer { app.terminate() }
        let emptyY = tabs(app)
        XCTAssertTrue(app.staticTexts["Nothing yet"].waitForExistence(timeout: 10))
        _ = tabs(app, at: emptyY)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
    }
}
