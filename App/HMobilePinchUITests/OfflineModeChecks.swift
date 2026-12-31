import XCTest

final class OfflineModeChecks: XCTestCase {
    @MainActor func testRenamedCalendarColdOpen() async throws {
        continueAfterFailure = false
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_OFFLINE_ADDRESS"])
        let app = XCUIApplication()
        let arguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmcOrigin", "http://" + address,
                         "-calendar.demo.occurrence", "Year"]
        app.launchArguments = arguments + ["-hmSignIn", "alice:alice-pass"]
        app.launch()
        defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3), deny.isHittable { deny.tap() }
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 25))
        XCTAssertEqual(uploads.label, "Uploads, off")
        let namedInstall = app.buttons["hm.home.app.demo"]
        XCTAssertTrue(namedInstall.waitForExistence(timeout: 12))
        namedInstall.tap()
        tapTodayInYear(app)
        let event = app.buttons["hm.calendar.year-event.carried-calendar"]
        XCTAssertTrue(event.waitForExistence(timeout: 18))
        app.buttons["photo-account"].tap()
        app.buttons["hm.offline.settings"].tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20))
        app.terminate()

        try await link(address, "offline")
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(namedInstall.waitForExistence(timeout: 22))
        namedInstall.tap()
        XCTAssertTrue(app.scrollViews["hm.calendar.year"].waitForExistence(timeout: 12))
        tapTodayInYear(app)
        XCTAssertTrue(event.waitForExistence(timeout: 12))
        event.tap()
        let detail = app.navigationBars["Invented carried appointment"]
        if !detail.waitForExistence(timeout: 10) {
            captureCalendar(app, "renamed-calendar-offline-event")
            XCTFail("Opening the carried event did not show its detail")
        }
        let carriedField = app.descendants(matching: .any)["hm.field.description"].firstMatch
        XCTAssertTrue(carriedField.waitForExistence(timeout: 8))
    }

    @MainActor func testCalendarRangeAndTimedOfflineTap() async throws {
        continueAfterFailure = false
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_OFFLINE_ADDRESS"])
        let app = XCUIApplication()
        let args = ["-hmPinchProbe", "-hmCarriedProbe", "-hmcOrigin", "http://" + address,
                    "-calendar.demo.occurrence", "Day"]
        app.launchArguments = args + ["-hmSignIn", "alice:alice-pass"]
        app.launch()
        defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3), deny.isHittable { deny.tap() }

        let tile = app.buttons["hm.home.app.demo"]
        let long = app.buttons["hm.calendar.event.long-range"]
        let timed = app.buttons["hm.calendar.event.carried-calendar"]
        XCTAssertTrue(tile.waitForExistence(timeout: 22)); tile.tap()
        XCTAssertTrue(long.waitForExistence(timeout: 15))
        XCTAssertTrue(timed.waitForExistence(timeout: 10))
        tapTimedFixture(app)
        let detail = app.navigationBars["Invented carried appointment"]
        XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
        detail.buttons.firstMatch.tap()
        let grid = app.scrollViews["hm.calendar.grid"]
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)).press(forDuration: 0.05,
            thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)))
        XCTAssertTrue(long.waitForNonExistence(timeout: 10))
        app.buttons["hm.calendar.today"].tap()
        XCTAssertTrue(timed.waitForExistence(timeout: 10))
        app.buttons["photo-account"].tap()
        app.buttons["hm.offline.settings"].tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20))
        app.terminate()

        try await link(address, "offline")
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(tile.waitForExistence(timeout: 22)); tile.tap()
        XCTAssertTrue(timed.waitForExistence(timeout: 15))
        tapTimedFixture(app)
        XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
        let description = app.descendants(matching: .any)["hm.field.description"].firstMatch
        XCTAssertTrue(description.waitForExistence(timeout: 8))
    }

    @MainActor private func tapTodayInYear(_ app: XCUIApplication) {
        let year = app.scrollViews["hm.calendar.year"]
        XCTAssertTrue(year.waitForExistence(timeout: 12))
        let day = app.buttons.matching(NSPredicate(format: "identifier == 'hm.calendar.year-day' AND label ENDSWITH ', today'")).firstMatch
        for _ in 0..<6 where !(day.exists && day.isHittable && day.frame.maxY < app.frame.height - 170) { year.swipeUp(velocity: .slow) }
        day.tap()
    }

    @MainActor private func tapTimedFixture(_ app: XCUIApplication) {
        let hour = app.staticTexts["hm.calendar.hour.9"]
        XCTAssertTrue(hour.waitForExistence(timeout: 8))
        captureCalendar(app, "timed event before tap")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: hour.frame.minY + 16)).tap()
    }

    @MainActor func testCachedFirstAppBeforeLauncherRefresh() async throws {
        continueAfterFailure = false
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_OFFLINE_ADDRESS"])
        let app = XCUIApplication()
        let arguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmcOrigin", "http://" + address]
        let note = app.staticTexts["Fixture carried note"]
        app.launchArguments = arguments + ["-hmSignIn", "alice:alice-pass"]
        app.launch()
        XCTAssertTrue(note.waitForExistence(timeout: 20))
        app.buttons["HMdemo menu"].tap()
        app.buttons["hm.offline.settings"].tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20))
        app.terminate()

        try await link(address, "hold-home")
        app.launchArguments = arguments
        let start = ContinuousClock.now
        app.launch()
        let first = note.waitForExistence(timeout: 5)
        print("HM_COLD_FIRST_APP elapsed=\(start.duration(to: .now)) before_launcher=\(first)")
        try await link(address, "release-home")
        XCTAssertTrue(note.waitForExistence(timeout: 15))
        XCTAssertTrue(first, "The cached default app must open while the launcher response is held")
    }

    @MainActor private func captureCalendar(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testColdAirplaneMode() async throws {
        continueAfterFailure = false
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_OFFLINE_ADDRESS"])
        let app = XCUIApplication()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let arguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmcOrigin", "http://" + address]
        app.launchArguments = arguments + ["-hmSignIn", "alice:alice-pass"]
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3), deny.isHittable { deny.tap() }
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 25))
        XCTAssertEqual(uploads.label, "Uploads, off")
        let demo = app.buttons["hm.home.app.demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 12))
        demo.tap()
        let value = app.staticTexts["Fixture carried note"]
        XCTAssertTrue(value.waitForExistence(timeout: 18))
        XCTAssertTrue(app.buttons["hm.carried.pending"].waitForNonExistence(timeout: 20))
        app.buttons["HMdemo menu"].tap()
        let offline = app.buttons["hm.offline.settings"]
        XCTAssertTrue(offline.waitForExistence(timeout: 8))
        offline.tap()
        XCTAssertTrue(app.navigationBars.matching(NSPredicate(format: "identifier ENDSWITH ' offline'")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Originals"].exists)
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20))
        app.terminate()

        // Disconnect all app routes even when the Simulator's host loopback stays reachable.
        try await link(address, "offline")
        settings.launch()
        let radio = settings.switches.matching(NSPredicate(format: "label CONTAINS[c] 'Airplane'")).firstMatch
        let hasAirplaneMode = radio.waitForExistence(timeout: 3)
        if hasAirplaneMode, radio.value as? String != "1" { radio.tap() }
        if hasAirplaneMode {
            XCTAssertTrue(XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: radio)
                .waitForResult(timeout: 8))
        } else {
            print("This Simulator does not expose Airplane Mode. The app routes are disconnected at the socket.")
        }
        defer {
            if hasAirplaneMode {
                settings.activate()
                if radio.value as? String == "1" { radio.tap() }
            }
        }
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(demo.waitForExistence(timeout: 22))
        demo.tap()
        XCTAssertTrue(value.waitForExistence(timeout: 12))
        value.tap()
        let edit = app.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        let label = app.textFields["Label"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        label.tap()
        label.typeText(" updated offline")
        app.buttons["Save"].tap()
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        let pending = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Pending changes: 1'")).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription)

        if hasAirplaneMode {
            settings.activate()
            if radio.value as? String == "1" { radio.tap() }
            XCTAssertEqual(radio.value as? String, "0")
        }
        try await link(address, "online")
        app.activate()
        let updated = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'updated offline'")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 20))
        let replay = try XCTUnwrap(URL(string: "http://" + address + "/__offline/replayed"))
        // A server outage does not change the Simulator network path. The foreground
        // retry uses the normal 30-second throttle and checks every 10 seconds.
        let deadline = ContinuousClock.now + .seconds(50)
        while ContinuousClock.now < deadline {
            if let (_, reply) = try? await URLSession.shared.data(from: replay),
               (reply as? HTTPURLResponse)?.statusCode == 200 {
                XCTAssertTrue(app.buttons["hm.carried.pending"].waitForNonExistence(timeout: 20))
                XCTAssertFalse(app.buttons["hm.carried.quiet.demo"].exists)
                XCTAssertFalse(app.buttons["hm.carried.sync"].exists)
                return
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("The offline edit did not replay after reconnecting with the app open")
    }

    /// hmobile#467: the copy goes, the unsent change stays and is sent, and a new copy comes on request.
    @MainActor func testRemovedCopyKeepsAndSendsItsChange() async throws {
        continueAfterFailure = false
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_OFFLINE_ADDRESS"])
        let app = XCUIApplication()
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedSyncGap", "0", "-hmcOrigin", "http://" + address,
                               "-hmSignIn", "alice:alice-pass"]
        app.launch()
        defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3), deny.isHittable { deny.tap() }
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 25))
        XCTAssertEqual(uploads.label, "Uploads, off")
        let tile = app.buttons["hm.home.app.demo"], note = app.staticTexts["Fixture carried note"]
        XCTAssertTrue(tile.waitForExistence(timeout: 12)); tile.tap()
        XCTAssertTrue(note.waitForExistence(timeout: 18))
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func shot(_ name: String) {
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = name; picture.lifetime = .keepAlways; add(picture)
        }
        func back() { app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap() }
        func openOffline() {
            app.buttons["HMdemo menu"].tap()
            app.buttons["hm.offline.settings"].tap()
            XCTAssertTrue(element("hm.offline.changes").waitForExistence(timeout: 10), app.debugDescription)
        }
        openOffline()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["hm.offline.remove"].exists)
        shot("1 one app with its copy")
        back()

        try await link(address, "offline")
        XCTAssertTrue(note.waitForExistence(timeout: 10)); note.tap()
        let edit = app.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10)); edit.tap()
        let label = app.textFields["Label"].firstMatch
        // A tap while the page still slides in is lost.
        if !label.waitForExistence(timeout: 4) { edit.tap() }
        XCTAssertTrue(label.waitForExistence(timeout: 10)); label.tap(); label.typeText(" updated offline")
        app.buttons["Save"].tap()
        back()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Pending changes: 1'")).firstMatch
            .waitForExistence(timeout: 25), app.debugDescription)
        openOffline()
        app.buttons["hm.offline.remove"].tap()
        let confirm = app.alerts.firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        XCTAssertTrue(confirm.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 change is not sent yet'")).firstMatch.exists, app.debugDescription)
        XCTAssertTrue(confirm.buttons["Send changes first"].exists)
        shot("2 confirmation")
        confirm.buttons["Remove offline copy"].tap()
        XCTAssertTrue(element("hm.offline.off").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(element("hm.offline.changes").label.contains("1"), element("hm.offline.changes").label)
        XCTAssertFalse(app.buttons["hm.offline.remove"].exists)
        shot("3 copy removed, change kept")

        try await link(address, "online")
        let sent = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'None'"), object: element("hm.offline.changes"))
        XCTAssertTrue(sent.waitForResult(timeout: 50), app.debugDescription)
        let (_, reply) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: "http://" + address + "/__offline/replayed")))
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(element("hm.offline.off").exists, "Sending must not bring the copy back")
        back()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'updated offline'")).firstMatch
            .waitForExistence(timeout: 15), "The app reads online")
        openOffline()
        app.buttons["hm.offline.keep"].tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20), app.debugDescription)
        app.buttons["hm.offline.again"].tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 8)); confirm.buttons["Download again"].tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20), app.debugDescription)
        back()

        for _ in 0..<3 where !app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch.exists {
            app.buttons["HMC home"].tap()
        }
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch.tap()
        app.buttons["App settings"].tap()
        let storage = element("hm.storage.open")
        for _ in 0..<4 where !storage.isHittable { app.swipeUp() }
        shot("4 App settings"); storage.tap()
        let row = element("hm.storage.app.demo")
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        shot("5 all apps")
        let clear = app.buttons["hm.storage.clear"]
        if clear.isEnabled {
            clear.tap(); XCTAssertTrue(confirm.waitForExistence(timeout: 8)); confirm.buttons["Clear cached data"].tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        }
        let remove = app.buttons["hm.storage.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 8)); XCTAssertTrue(remove.isEnabled)
        remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 8)); confirm.buttons["Remove all offline copies"].tap()
        let empty = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == false"), object: remove)
        XCTAssertTrue(empty.waitForResult(timeout: 15), app.debugDescription)
        XCTAssertTrue(row.label.contains("Online only"), row.label)
        shot("6 all removed")
    }

    @MainActor func testOnlineOnlyAppReopensAfterLauncherRefusal() async throws {
        continueAfterFailure = false
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_OFFLINE_ADDRESS"])
        let app = XCUIApplication()
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedSyncGap", "0",
                               "-hmcOrigin", "http://" + address, "-hmSignIn", "alice:alice-pass"]
        app.launch()
        defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3), deny.isHittable { deny.tap() }

        let tile = app.buttons["hm.home.app.demo"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let menu = app.buttons["HMdemo menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        app.buttons["hm.offline.settings"].tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 20))
        app.buttons["hm.offline.remove"].tap()
        let remove = app.alerts.buttons["Remove offline copy"]
        XCTAssertTrue(remove.waitForExistence(timeout: 8))
        remove.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.offline.off"].firstMatch.waitForExistence(timeout: 12))

        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        app.buttons["HMC home"].tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 12))
        func refreshLauncher() {
            let scroll = app.scrollViews.firstMatch
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.22))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.77))
            start.press(forDuration: 0.15, thenDragTo: end)
        }
        try await link(address, "refuse-launcher")
        refreshLauncher()
        XCTAssertTrue(app.staticTexts["hm.home.error"].waitForExistence(timeout: 15))
        XCTAssertFalse(tile.exists)
        try await link(address, "allow-launcher")
        refreshLauncher()
        XCTAssertTrue(tile.waitForExistence(timeout: 15))

        tile.tap()
        XCTAssertTrue(app.staticTexts["Live note after access returns"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["hm.carried.home"].exists)
        menu.tap()
        app.buttons["hm.offline.settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.offline.off"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor private func link(_ address: String, _ path: String) async throws {
        let url = try XCTUnwrap(URL(string: "http://" + address + "/__offline/" + path))
        let (data, reply) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200, String(decoding: data, as: UTF8.self))
    }
}

private extension XCTNSPredicateExpectation {
    func waitForResult(timeout: TimeInterval) -> Bool {
        XCTWaiter.wait(for: [self], timeout: timeout) == .completed
    }
}
