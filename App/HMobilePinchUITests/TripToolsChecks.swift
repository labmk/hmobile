import XCTest
import Vision

final class TripToolsChecks: XCTestCase {
    @MainActor private func start(_ user: String, large: Bool = false, trip: String = "t1") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_TRIP_TOOLS_PORT"]!,
                               "-hmSignIn", user + ":" + user + "-pass", "-itinerary.hmtrip.trip", trip]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMTrip'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["hm.trip.tools"].waitForExistence(timeout: 15), app.debugDescription)
        if trip == "t1" { XCTAssertTrue(app.buttons["hm.trip.disclosure.r1"].waitForExistence(timeout: 15)) }
        return app
    }
    @MainActor private func visible(_ element: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<16 {
            if element.exists && element.isHittable && element.frame.minY >= 116 && element.frame.maxY <= app.frame.maxY - 35 { return }
            if element.exists && element.frame.minY < 116 { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }
    @MainActor private func fill(_ field: XCUIElement, _ value: String, _ app: XCUIApplication) {
        // At the trailing edge: a centre tap can leave the caret before the text, and the
        // deletes then remove nothing (hmobile#264: the fixture got "INV305INV204").
        visible(field, app); field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        let previous = field.value as? String ?? ""
        if !previous.isEmpty { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count)) }
        field.typeText(value)
        let done = app.buttons["hm.form.keyboard.done"]
        if done.exists && done.isHittable { done.tap() }
    }
    @MainActor private func back(_ app: XCUIApplication) { app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap() }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
    @MainActor func testToolsFilesAndBack() {
        let app = start("tools"); defer { app.terminate() }
        let tools = app.buttons["hm.trip.tools"].frame, search = app.buttons["photo-search"].frame, mark = app.staticTexts["photo-title"].frame
        XCTAssertLessThan(tools.maxY, search.minY); XCTAssertEqual(tools.midX, search.midX, accuracy: 1)
        XCTAssertEqual(app.staticTexts["photo-title"].label, "HMTrip")
        XCTAssertFalse(app.staticTexts["Available offline"].exists)
        // The bars stand in the same place in all three sections (hmkit design/maui.md).
        func places() -> [CGRect] {
            [app.staticTexts["photo-title"].frame, app.buttons["photo-options"].frame, app.buttons["photo-account"].frame, app.buttons["photo-search"].frame]
                + ["timeline", "map", "docs"].map { app.buttons["photo-section-" + $0].frame }
        }
        let first = places(); XCTAssertEqual(first[0], mark)
        app.tripSection("map")
        XCTAssertTrue(app.buttons["hm.trip.fit"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(places(), first); XCTAssertEqual(app.buttons["hm.trip.fit"].frame, tools)
        XCTAssertTrue(app.descendants(matching: .any)["hm.trip.stop.1"].waitForExistence(timeout: 10), app.debugDescription)
        capture(app, "Trip map section")
        app.tripSection("docs")
        XCTAssertTrue(app.buttons["hm.trip.docs.add"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(places(), first); XCTAssertEqual(app.buttons["hm.trip.docs.add"].frame, tools)
        let kit = app.buttons["hm.trip.kit"], calendar = app.buttons["hm.trip.calendar"], passes = app.buttons["hm.trip.passes"]
        XCTAssertTrue(kit.waitForExistence(timeout: 10), app.debugDescription); XCTAssertTrue(calendar.exists); XCTAssertTrue(passes.exists)
        for button in [kit, calendar, passes] { XCTAssertGreaterThanOrEqual(button.frame.height, 44) }
        XCTAssertTrue(app.buttons["hm.trip.file.d1"].waitForExistence(timeout: 10), app.debugDescription)
        capture(app, "Trip documents section")
        kit.tap()
        XCTAssertTrue(app.navigationBars["File"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Invented-trip-kit.pdf"].exists)
        XCTAssertTrue(app.staticTexts["PDF document"].exists)
        app.buttons["Preview"].tap()
        let done = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Invented trip kit, page 1"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Invented trip kit, page 2"].waitForExistence(timeout: 10), app.debugDescription)
        capture(app, "Native original PDF preview")
        done.tap()
        XCTAssertTrue(app.buttons["Share or save file"].waitForExistence(timeout: 5)); app.buttons["Share or save file"].tap()
        XCTAssertTrue(app.cells["Save to Files"].waitForExistence(timeout: 10), app.debugDescription)
        let close = app.buttons["header.closeButton"]
        // The system sheet shows its button before its opening animation takes taps.
        _ = close.waitForExistence(timeout: 5); Thread.sleep(forTimeInterval: 1.5)
        if close.exists { close.tap() } else { app.swipeDown() }
        XCTAssertTrue(app.navigationBars["File"].waitForExistence(timeout: 5)); back(app)
        calendar.tap(); XCTAssertTrue(app.staticTexts["Calendar"].waitForExistence(timeout: 10)); XCTAssertTrue(app.buttons["Share or save file"].waitForExistence(timeout: 10)); back(app)
        passes.tap(); XCTAssertTrue(app.staticTexts["Wallet pass"].waitForExistence(timeout: 10)); XCTAssertTrue(app.buttons["Share or save file"].waitForExistence(timeout: 10)); back(app)
        app.tripSection("timeline")
        app.tripTool("import"); XCTAssertTrue(app.buttons["Choose from Files"].waitForExistence(timeout: 5)); app.buttons["Choose from Files"].tap()
        let cancelPicker = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelPicker.waitForExistence(timeout: 10)); cancelPicker.tap()
        XCTAssertTrue(cancelPicker.waitForNonExistence(timeout: 10), app.debugDescription)
        let doneImport = app.navigationBars.buttons["Done"].firstMatch
        XCTAssertTrue(doneImport.waitForExistence(timeout: 10), app.debugDescription)
        let ready = expectation(for: NSPredicate { _, _ in doneImport.isHittable }, evaluatedWith: doneImport)
        wait(for: [ready], timeout: 10)
        doneImport.tap()
        XCTAssertTrue(app.buttons["Choose from Files"].waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r1"].waitForExistence(timeout: 5))
        app.buttons["hm.trip.disclosure.r1"].tap()
        XCTAssertTrue(app.staticTexts["Operator, Invented Air"].waitForExistence(timeout: 5))
        capture(app, "Structured booking fields and independent originals")
    }
    @MainActor func testScopedDocumentSearch() {
        let app = start("search"); defer { app.terminate() }
        app.searchTrip("kiwi")
        XCTAssertTrue(app.staticTexts["Documents"].waitForExistence(timeout: 10), app.debugDescription)
        let hit = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented boarding pass.pdf'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10)); XCTAssertFalse(app.buttons["Other-trip kiwi.pdf"].exists)
        capture(app, "Search in the open trip")
        hit.tap(); XCTAssertTrue(app.navigationBars["Invented boarding pass.pdf"].waitForExistence(timeout: 10)); back(app)
        XCTAssertTrue(app.textFields["photo-search-field"].waitForExistence(timeout: 5)); XCTAssertEqual(app.textFields["photo-search-field"].value as? String, "kiwi")
        XCTAssertTrue(hit.exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "A keyboard over the field would hide it")
        app.buttons["photo-search-close"].tap()
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r1"].waitForExistence(timeout: 5))
    }
    @MainActor func testConditionalEditRefusalAndDraft() {
        let app = start("edit"); defer { app.terminate() }
        app.buttons["hm.trip.disclosure.r1"].tap()
        let details = app.buttons["hm.trip.open.r1"]; visible(details, app); details.tap()
        let row = app.buttons["hm.field.number"]
        XCTAssertTrue(app.buttons["hm.detail.delete"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Edit"].exists || app.buttons["Add a note"].exists, "Notes and fields are on the page, not in the bar")
        XCTAssertFalse(app.descendants(matching: .any)["hm.field.day"].exists, "Starts says the day")
        capture(app, "Booking fields to tap")
        let note = app.buttons["hm.field.note.add"]; visible(note, app)
        let empty = app.buttons["hm.field.luggage"]; visible(empty, app); XCTAssertTrue(empty.label.contains("Add"), empty.label)
        capture(app, "Booking notes and empty fields")
        XCTAssertFalse(app.buttons["hm.field.access_code"].exists, "Not a journey's field")
        visible(row, app); row.tap()
        let number = app.textFields["Number"]
        XCTAssertTrue(number.waitForExistence(timeout: 5)); XCTAssertEqual(number.value as? String, "INV204")
        XCTAssertEqual(app.textFields.count, 1, "One field alone")
        capture(app, "One field alone")
        fill(number, "INV305", app)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Invented save refusal'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(number.value as? String, "INV305"); app.buttons["Save"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10)); XCTAssertTrue(row.label.contains("INV305"), row.label)
        back(app)
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r1"].waitForExistence(timeout: 10)); XCTAssertEqual(app.buttons["hm.trip.disclosure.r1"].value as? String, "Expanded")
    }
    @MainActor func testNotesCreateEditDelete() {
        let app = start("notes"); defer { app.terminate() }
        app.tripSection("docs")
        let add = app.buttons["hm.trip.note.add"]; visible(add, app); add.tap()
        XCTAssertTrue(app.textFields["Note"].waitForExistence(timeout: 5)); fill(app.textFields["Note"], "Invented new note", app); app.buttons["Save"].tap()
        let note = app.buttons["hm.trip.note.n2"]; visible(note, app); note.tap()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 10)); app.buttons["Edit"].tap()
        fill(app.textFields["Note"], "Edited invented note", app); app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 10)); app.buttons["Delete"].tap()
        let remove = app.alerts.buttons["Delete"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5)); remove.tap()
        XCTAssertTrue(app.buttons["hm.trip.note.add"].waitForExistence(timeout: 10)); XCTAssertFalse(note.exists)
        capture(app, "Notes return after exact create edit delete")
    }
    @MainActor func testManualCreateDeleteAndCancel() {
        let app = start("create"); defer { app.terminate() }
        app.tripTool("add")
        XCTAssertTrue(app.navigationBars["Start a trip"].waitForExistence(timeout: 5)); app.buttons["Cancel"].tap()
        app.tripTool("manual")
        app.buttons["Add a wish"].tap()
        fill(app.textFields["Place"], "Discard this draft", app); app.buttons["Cancel"].tap()
        app.tripTool("manual"); app.buttons["Add a wish"].tap(); fill(app.textFields["Place"], "Invented garden", app); app.buttons["Save"].tap()
        let created = app.buttons["hm.trip.disclosure.created-1"]; visible(created, app); created.tap()
        let details = app.buttons["hm.trip.open.created-1"]; visible(details, app); details.tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 10)); app.buttons["Delete"].tap()
        let remove = app.alerts.buttons["Delete"].firstMatch; XCTAssertTrue(remove.waitForExistence(timeout: 5)); remove.tap()
        XCTAssertTrue(app.scrollViews["hm.trip.timeline"].waitForExistence(timeout: 10)); XCTAssertFalse(created.exists)
    }
    /// hmobile#510: a trip with nothing in it offers Add a document on the accent.
    @MainActor func testEmptyTripOffersADocument() {
        let app = start("empty", trip: "t2"); defer { app.terminate() }
        let add = app.buttons["Add a document"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription); capture(app, "Empty trip timeline")
        app.tripSection("docs"); XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription); capture(app, "Empty trip documents")
    }
    @MainActor func testMissingFilesAndRefusedArchive() {
        let app = start("missing")
        XCTAssertEqual(app.tripToolLabel("archive"), "Archive trip")
        XCTAssertFalse(app.buttons["Tell the AI"].exists)
        app.tripSection("docs")
        for id in ["kit", "calendar", "passes", "map"] { XCTAssertFalse(app.buttons["hm.trip." + id].exists) }
        app.tripSection("map"); XCTAssertTrue(app.staticTexts["No booking has a place on the map yet. A journey typed in by hand has only the names of its places."].waitForExistence(timeout: 5))
        app.terminate()
        let member = start("member"); defer { member.terminate() }
        member.tripTool("archive")
        XCTAssertTrue(member.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Invented permission refusal'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(member.tripToolLabel("archive"), "Archive trip")
    }
    @MainActor func testLargeTools() throws {
        let app = start("large", large: true); defer { app.terminate() }
        for id in ["photo-options", "photo-account", "photo-search", "hm.trip.tools", "photo-section-timeline", "photo-section-map", "photo-section-docs"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.isHittable, id); XCTAssertGreaterThanOrEqual(button.frame.width, 41, id); XCTAssertGreaterThanOrEqual(button.frame.height, 41, id)
            XCTAssertGreaterThanOrEqual(button.frame.minX, 0); XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX)
        }
        capture(app, "Largest text timeline")
        app.tripTool("add")
        XCTAssertTrue(app.navigationBars["Start a trip"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        app.tripSection("docs")
        let kit = app.buttons["hm.trip.kit"]; visible(kit, app)
        XCTAssertLessThanOrEqual(kit.frame.maxX, app.frame.maxX)
        capture(app, "Largest text documents")
    }
    @MainActor func testExpandedFieldsWrapFully() throws {
        let app = start("wrap"); defer { app.terminate() }
        app.buttons["hm.trip.disclosure.r1"].tap()
        let value = app.staticTexts["Travellers, Invented traveller, seat 4A"]
        visible(value, app)
        let screenshot = value.screenshot()
        let crop = try XCTUnwrap(screenshot.image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])
        let rendered = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ").uppercased()
        let attachment = XCTAttachment(screenshot: screenshot); attachment.name = "Travellers rendered text"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertTrue(rendered.contains("4A"), "Actual text must show its final word: \(rendered)")
        capture(app, "Full traveller value in expanded booking")
    }

}
