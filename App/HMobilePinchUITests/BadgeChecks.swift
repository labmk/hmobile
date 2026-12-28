import XCTest

final class BadgeChecks: XCTestCase {
    @MainActor private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_BADGE_PORT"]! }
    @MainActor private func control(_ route: String) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: origin + "/__badge/" + route)!)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    @MainActor private func launch(_ mode: String) async throws -> XCUIApplication {
        continueAfterFailure = false
        _ = try await control("reset?mode=" + mode)
        addUIInterruptionMonitor(withDescription: "Invented badge permission") { alert in
            let deny = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don' AND label CONTAINS 'Allow'")).firstMatch
            if deny.exists { deny.tap(); return true }; return false
        }
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmBadgePrompt", "-hmcOrigin", origin, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_BADGE_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 20)); app.buttons["Home"].tap()
        return app
    }
    @MainActor private func badge(_ app: XCUIApplication, _ count: String, _ total: String?) {
        let tile = app.buttons["hm.home.app.demo"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", count), object: tile)], timeout: 15), .completed)
        let summary = app.staticTexts["hm.home.badge-total"]
        if let total {
            XCTAssertTrue(summary.waitForExistence(timeout: 15)); XCTAssertEqual(summary.label, total)
        } else {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: summary)], timeout: 15), .completed)
        }
    }
    @MainActor private func inactiveCounts(_ app: XCUIApplication, _ total: String) {
        badge(app, "", nil)
        let light = app.buttons["hm.home.status"]
        light.tap()
        let summary = app.staticTexts["hm.status.badge-total"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertEqual(summary.label, total)
        // Beside the panel, under the tiles. The bar's own middle lies behind the Dynamic Island: a tap there
        // left the panel open, and the next tap on the light closed it (hmobile#485).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        XCTAssertTrue(summary.waitForNonExistence(timeout: 5), "The panel stays open")
    }

    @MainActor private func foreground(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home); app.activate()
    }
    @MainActor private func nextRead(after n: Int) async throws {
        for _ in 0..<150 {
            let state = try await control("stats")
            if (state["badgeReads"] as! Int) > n { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("No badge refresh followed the successful write")
    }
    @MainActor private func writes(_ expected: Int) async throws {
        let state = try await control("stats"); XCTAssertEqual(state["writes"] as? Int, expected)
    }
    @MainActor private func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    @MainActor func testUpdateArrowAndAttentionCount() async throws {
        let app = try await launch("updateonly"); defer { app.terminate() }
        badge(app, "Update available, 1 waiting", "2 waiting in apps and HMC")
        let light = app.buttons["hm.home.status"]
        XCTAssertTrue(light.label.contains("2 need attention"))
        picture(app, "Update arrow and attention count")
        _ = try await control("mode?value=updatemixed"); foreground(app)
        badge(app, "Update available, 3 waiting", "4 waiting in apps and HMC")
        picture(app, "Update arrow with incoming count")
        _ = try await control("mode?value=updateonly"); foreground(app)
        badge(app, "Update available, 1 waiting", "2 waiting in apps and HMC")
        light.tap(); app.buttons["hm.status.attention"].tap()
        let ack = app.buttons["attention-ack-review:a"]
        XCTAssertTrue(ack.waitForExistence(timeout: 10))
        XCTAssertEqual(app.images["attention-severity-review:a"].firstMatch.label, "Yellow")
        ack.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        badge(app, "", "1 waiting in apps and HMC")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '1 needs attention'"), object: light)], timeout: 10), .completed)
        picture(app, "Acknowledgement clears update arrow")
        try await writes(1)
    }
    @MainActor func testCountsFreshnessAndPermissionRefusal() async throws {
        let app = try await launch("positive"); defer { app.terminate() }
        badge(app, "4 waiting", "5 waiting in apps and HMC")
        XCTAssertTrue(app.staticTexts["hm.home.badge-permission"].waitForExistence(timeout: 10))
        picture(app, "Current badge counts")
        for (mode, total) in [("stale", "5 waiting in apps and HMC · not current"),
                              ("failed0", "App and HMC waiting count unavailable"),
                              ("malformed", "App and HMC counts unavailable")] {
            _ = try await control("mode?value=" + mode); foreground(app); inactiveCounts(app, total)
        }
        picture(app, "Unknown count is not zero")
        _ = try await control("mode?value=zero"); foreground(app); badge(app,"",nil)
        _ = try await control("mode?value=positive"); foreground(app); badge(app,"4 waiting","5 waiting in apps and HMC")
        try await writes(0)
    }
    @MainActor func testWritesAndAcknowledgementRefreshBeforeReturningHome() async throws {
        let app = try await launch("positive"); defer { app.terminate() }
        badge(app,"4 waiting","5 waiting in apps and HMC")
        app.buttons["hm.home.app.demo"].tap()
        let item = app.descendants(matching:.any)["hm.gallery.item.p1"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15)); item.tap()
        let accept = app.buttons["Accept incoming"]
        for _ in 0..<8 { if accept.exists && accept.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(accept.exists && accept.isHittable)
        let before = try await control("stats")["badgeReads"] as! Int
        let attentionBefore = try await control("stats")["attentionReads"] as! Int
        accept.tap(); try await nextRead(after: before)
        // Let the applied incoming-only snapshot settle before checking absence of a follow-up read.
        try await Task.sleep(for: .milliseconds(400))
        let attentionAfter = try await control("stats")["attentionReads"] as! Int
        XCTAssertEqual(attentionAfter, attentionBefore,
                       "Incoming-only badge changes must not refetch unchanged Attention")
        // The server saw the refresh while the detail was still open.
        try await writes(1)
        for _ in 0..<3 {
            if app.staticTexts["HMC"].exists { break }
            if app.buttons["HMC home"].exists { app.buttons["HMC home"].tap() }
            else { app.navigationBars.buttons.element(boundBy:0).tap() }
        }
        badge(app,"3 waiting","4 waiting in apps and HMC")
        app.buttons["hm.home.status"].tap()
        let attention = app.buttons["hm.status.attention"]; XCTAssertTrue(attention.waitForExistence(timeout: 5)); attention.tap()
        let ack = app.buttons["attention-ack-review:a"]; XCTAssertTrue(ack.waitForExistence(timeout: 10))
        let beforeAck = try await control("stats")["badgeReads"] as! Int
        ack.tap(); try await nextRead(after: beforeAck)
        try await writes(2)
        app.navigationBars.buttons.element(boundBy:0).tap()
        badge(app,"2 waiting","3 waiting in apps and HMC")
        foreground(app); badge(app,"2 waiting","3 waiting in apps and HMC")
        try await writes(2)
    }
    @MainActor func testTransportRetentionRemovalAndOlderServer() async throws {
        let app = try await launch("positive"); defer { app.terminate() }
        badge(app,"4 waiting","5 waiting in apps and HMC")
        _ = try await control("mode?value=error"); foreground(app)
        inactiveCounts(app, "5 waiting in apps and HMC · not current")
        _ = try await control("mode?value=removed"); foreground(app)
        XCTAssertTrue(app.staticTexts["hm.home.badge-total"].waitForExistence(timeout: 15))
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == '3 waiting in apps and HMC'"),object:app.staticTexts["hm.home.badge-total"])],timeout:15),.completed)
        XCTAssertFalse(app.buttons["hm.home.app.demo"].exists)
        app.terminate()
        let old = try await launch("older"); defer { old.terminate() }
        badge(old,"",nil)
        let oldState = try await control("stats"); XCTAssertEqual(oldState["badgeReads"] as? Int,0)
    }
    @MainActor func testWebWritesRefreshWhileTheWebPageRemainsOpen() async throws {
        let app = try await launch("web"); defer { app.terminate() }
        badge(app,"4 waiting","5 waiting in apps and HMC")
        app.buttons["hm.home.app.demo"].tap()
        let menu = app.buttons["HMInbox tools"]; XCTAssertTrue(menu.waitForExistence(timeout:15)); menu.tap()
        app.buttons["Open on the web"].tap()
        let fetch = app.webViews.buttons["Accept via fetch"]
        XCTAssertTrue(fetch.waitForExistence(timeout:15))
        let before = try await control("stats")["badgeReads"] as! Int
        fetch.tap(); XCTAssertTrue(app.webViews.staticTexts["Fetch finished: p1"].waitForExistence(timeout:10))
        try await nextRead(after:before)
        let beforeXHR = try await control("stats")["badgeReads"] as! Int
        app.webViews.buttons["Accept via XHR"].tap()
        XCTAssertTrue(app.webViews.staticTexts["XHR finished: p1"].waitForExistence(timeout:10))
        try await nextRead(after:beforeXHR)
        let unchanged = try await control("stats")["badgeReads"] as! Int
        app.webViews.buttons["Refused fetch"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Refusal finished: 400"].waitForExistence(timeout:10))
        app.webViews.buttons["Probe frame"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Frame sent"].waitForExistence(timeout:10))
        try await Task.sleep(for:.milliseconds(600))
        let ignored = try await control("stats"); XCTAssertEqual(ignored["badgeReads"] as? Int,unchanged)
        let beforeForm = ignored["badgeReads"] as! Int
        app.webViews.buttons["Accept via form"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Form finished"].waitForExistence(timeout:10))
        try await nextRead(after:beforeForm)
        app.buttons["HMC home"].tap(); badge(app,"2 waiting","3 waiting in apps and HMC")
        try await writes(3)
    }
    @MainActor private func stationary(_ element: XCUIElement, at resting: CGRect) {
        let frame = element.frame
        // SpringBoard's foreground transition can leave sub-point presentation offsets.
        // A point still detects any inserted progress row or content jump.
        XCTAssertEqual(frame.minX, resting.minX, accuracy: 1)
        XCTAssertEqual(frame.minY, resting.minY, accuracy: 1)
        XCTAssertEqual(frame.width, resting.width, accuracy: 1)
        XCTAssertEqual(frame.height, resting.height, accuracy: 1)
    }
    @MainActor func testRepeatedRefreshDoesNotMoveLauncherControls() async throws {
        let app = try await launch("positive"); defer { app.terminate() }
        badge(app,"4 waiting","5 waiting in apps and HMC")
        let tile = app.buttons["hm.home.app.demo"]
        // Indeterminate linear SwiftUI progress is an ActivityIndicator on iOS.
        let progress = app.descendants(matching: .any)["hm.home.badge-progress"].firstMatch
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: progress)], timeout: 15), .completed)
        let restingFrame = tile.frame
        for cycle in 0..<2 {
            _ = try await control("hold"); foreground(app)
            for _ in 0..<100 {
                if (try await control("stats")["held"] as! Int) > cycle { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let held = try await control("stats")["held"] as! Int
            XCTAssertGreaterThan(held, cycle)
            XCTAssertFalse(progress.exists, "A routine refresh must not flash progress over current counts")
            stationary(tile, at: restingFrame)
            XCTAssertTrue(tile.isHittable)
            picture(app, "Stable launcher during refresh \(cycle)")
            _ = try await control("release")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: progress)], timeout: 15), .completed)
            badge(app,"4 waiting","5 waiting in apps and HMC")
            stationary(tile, at: restingFrame)
        }
        try await writes(0)
    }
    @MainActor func testAccountSwitchRejectsLatePriorCounts() async throws {
        let app = try await launch("account"); defer { app.terminate() }
        badge(app,"4 waiting","5 waiting in apps and HMC")
        _ = try await control("hold"); foreground(app)
        for _ in 0..<100 {
            let state = try await control("stats")
            if (state["held"] as! Int) > 0 { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        let held = try await control("stats"); XCTAssertGreaterThan(held["held"] as! Int,0)
        _ = try await control("prepare-bob")
        let account = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Account:'")).firstMatch
        account.tap(); app.buttons["Sign out"].tap()
        XCTAssertTrue(app.alerts.buttons["Cancel"].waitForExistence(timeout: 5), "Sign out asks first")
        let asks = XCTAttachment(screenshot: app.screenshot()); asks.name = "sign-out"; asks.lifetime = .keepAlways; add(asks)
        app.alerts.buttons["Sign out"].tap()
        let username = app.textFields["Username"]; XCTAssertTrue(username.waitForExistence(timeout:15))
        XCTAssertFalse(app.staticTexts["hm.home.badge-total"].exists)
        username.tap(); username.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:40)+"bob")
        let password = app.secureTextFields["Passphrase"]; password.tap(); password.typeText("bob-pass")
        app.buttons["Sign in"].tap()
        badge(app,"1 waiting","1 waiting in apps and HMC")
        _ = try await control("release"); try await Task.sleep(for:.milliseconds(600))
        badge(app,"1 waiting","1 waiting in apps and HMC")
        picture(app,"New account keeps only its own count")
    }
}
