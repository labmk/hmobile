import XCTest

final class WebInteractionChecks: XCTestCase {
    @MainActor private func launch(_ extra: [String] = [], tools: String = "HMdemo tools", web: String = "Open on the web") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_WEB_PORT"]!,
            "-hmSignIn", "alice:alice-pass"] + extra
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let off = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch
        if extra.isEmpty { XCTAssertTrue(off.waitForExistence(timeout: 20)) }
        open(app, tools: tools, web: web)
        return app
    }
    @MainActor private func open(_ app: XCUIApplication, tools: String = "HMdemo tools", web: String = "Open on the web") {
        let demo = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 20)); demo.tap()
        app.buttons[tools].tap(); app.buttons[web].tap()
        XCTAssertTrue(app.webViews.staticTexts["Web interaction fixture"].waitForExistence(timeout: 20))
    }
    @MainActor func testDialogsAndPooledNewWindow() {
        let app = launch(); defer { app.terminate() }
        app.webViews.buttons["Alert"].tap()
        XCTAssertTrue(app.alerts.staticTexts["Fixture alert"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.webViews.staticTexts["alert done"].waitForExistence(timeout: 5))
        app.webViews.buttons["Sequential dialogs"].tap()
        XCTAssertTrue(app.alerts.staticTexts["First sequential dialog"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.alerts.staticTexts["Second sequential dialog"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.webViews.staticTexts["sequence done"].waitForExistence(timeout: 5))
        app.webViews.buttons["Confirm"].tap(); app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.webViews.staticTexts["confirm false"].waitForExistence(timeout: 5))
        app.webViews.buttons["Confirm"].tap(); app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.webViews.staticTexts["confirm true"].waitForExistence(timeout: 5))
        app.webViews.buttons["Prompt"].tap(); app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.webViews.staticTexts["prompt null"].waitForExistence(timeout: 5))
        app.webViews.buttons["Prompt"].tap()
        let input = app.alerts.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5)); XCTAssertEqual(input.value as? String, "seed")
        // At the trailing edge, so the caret follows the default text (hmobile#264).
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap(); input.typeText(" accepted")
        XCTAssertEqual(input.value as? String, "seed accepted")
        // The alert moves up for the keyboard; a tap during that move lands beside OK (hmobile#264).
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let ok = app.alerts.buttons["OK"]
        var settled = ok.frame
        for _ in 0..<20 { usleep(150_000); if ok.frame == settled { break }; settled = ok.frame }
        ok.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5), "OK closes the prompt")
        XCTAssertTrue(app.webViews.staticTexts["prompt seed accepted"].waitForExistence(timeout: 5))
        app.buttons["HMC home"].tap(); open(app)
        app.webViews.buttons["Confirm"].tap(); app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.webViews.staticTexts["confirm false"].waitForExistence(timeout: 5))
        app.webViews.links["New window"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Opened in the existing web view"].waitForExistence(timeout: 10))
    }
    @MainActor func testMountedPaletteFollowsDevice() {
        let app = launch(); defer { app.terminate() }
        let web = app.webViews.firstMatch
        web.links["Palette settings"].tap()
        XCTAssertTrue(web.staticTexts["Palette: light"].waitForExistence(timeout: 5))
        web.buttons["Device dark"].tap()
        XCTAssertTrue(web.staticTexts["Palette: dark"].waitForExistence(timeout: 8))
        web.buttons["Try legacy palette"].tap()
        XCTAssertTrue(web.staticTexts["Legacy palette requested"].waitForExistence(timeout: 5))
        XCTAssertTrue(web.staticTexts["Palette: dark"].waitForExistence(timeout: 5))
        web.buttons["Device light"].tap()
        XCTAssertTrue(web.staticTexts["Device appearance: light"].waitForExistence(timeout: 8))
        XCTAssertTrue(web.staticTexts["Palette: light"].waitForExistence(timeout: 5))
    }
    /// The simulator is English; the household is made German by the debug argument (hmobile#518).
    @MainActor func testPagesAskForTheHouseholdLanguage() {
        let app = launch(["-hmLanguage", "de"], tools: "Werkzeuge von HMdemo", web: "Im Web öffnen"); defer { app.terminate() }
        let web = app.webViews.firstMatch
        web.links["Language"].tap()
        func reads(_ page: String) {
            for text in ["Script de de", "Fetch de, page " + page, "XHR de"] {
                XCTAssertTrue(web.staticTexts[text].waitForExistence(timeout: 8), text)
            }
        }
        reads("de")
        web.links["Second page"].tap(); reads("de second")
        web.buttons["Load again"].tap(); reads("de second")
        // One step back for one step made: asking again adds no page to the history.
        let edge = web.coordinate(withNormalizedOffset: CGVector(dx: 0.001, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        reads("de")
        edge.press(forDuration: 0.05, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        XCTAssertTrue(web.staticTexts["Web interaction fixture"].waitForExistence(timeout: 8))
    }
    @MainActor func testBlobDownload() { download("Blob download", "blob.txt") }
    @MainActor func testGeneratedBlobDownload() { download("Generated blob", "generated.txt", button: true) }
    @MainActor func testLinkDownload() { download("Link download", "link.txt") }
    @MainActor func testResponseDownload() { download("Response download", "response.bin") }
    @MainActor private func download(_ control: String, _ filename: String, button: Bool = false) {
        let app = launch(); defer { app.terminate() }
            if button { app.webViews.buttons[control].tap() } else { app.webViews.links[control].tap() }
            let sheet = app.otherElements["ShareSheet.RemoteContainerView"].firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 15), "Native share sheet must appear for \(filename)")
            print("HM_WEB_SHARE " + app.debugDescription)
            let caption = app.otherElements["LP.CaptionBar.TopCaption"].firstMatch
            XCTAssertTrue(caption.waitForExistence(timeout: 5))
            XCTAssertTrue(caption.label.contains(String(filename.split(separator: ".")[0])))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.15)).tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
            XCTAssertTrue(app.webViews.staticTexts["Web interaction fixture"].waitForExistence(timeout: 10))
    }
}
