import XCTest

final class ReadRecoveryChecks: XCTestCase {
    private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_READ_PORT"]! }
    private func control(_ path: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(string: origin + "/__read/" + path)!)) as! [String: Any]
    }
    @MainActor private func launch(_ mode: String) -> XCUIApplication {
        continueAfterFailure = false
        _ = control("reset?mode=" + mode)
        addUIInterruptionMonitor(withDescription: "Invented badge notification permission") { alert in
            let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            if deny.exists { deny.tap(); return true }; return false
        }
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_READ_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let home = app.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15)); home.tap()
        return app
    }
    @MainActor private func wait(_ e: XCUIElement, timeout: TimeInterval = 15) {
        XCTAssertTrue(e.waitForExistence(timeout: timeout))
    }
    @MainActor private func cleared(_ app: XCUIApplication) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts["Reconnecting"])], timeout: 15), .completed)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Cannot reach HMC'")).firstMatch.exists)
    }
    @MainActor private func pull(_ app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            .press(forDuration: 0.1, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80)))
    }
    @MainActor private func nextHome(_ app: XCUIApplication, after before: Int) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if (control("stats")["homeReads"] as! Int) > before { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let picture = XCTAttachment(screenshot: app.screenshot()); picture.name = "Home after pull with no request"; picture.lifetime = .keepAlways; add(picture)
        XCTFail("Pull did not start a Home read: " + app.debugDescription)
    }
    private func waitForRead(_ key: String, after n: Int) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if (control("stats")[key] as! Int) > n { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTFail("No background retry for " + key)
    }

    @MainActor private func noHomeFailure(_ app: XCUIApplication) {
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'using carried apps' OR label CONTAINS 'request did not complete'")).firstMatch.exists,
                       "A successful/cancelled Home refresh must not leave an offline warning: " + app.debugDescription)
    }
    @MainActor func testHealthyPullRefreshAndFailureRecoveryWithoutRelaunch() {
        let app = launch("refresh"); defer { app.terminate() }
        wait(app.buttons["hm.home.app.demo"])
        for _ in 0..<3 {
            let before = control("stats")["homeReads"] as! Int
            pull(app); nextHome(app, after: before)
            wait(app.buttons["hm.home.app.demo"]); noHomeFailure(app)
        }
        _ = control("hold-home")
        let heldBefore = control("stats")["homeReads"] as! Int
        pull(app); nextHome(app, after: heldBefore)
        let progress = app.descendants(matching: .any)["hm.home.refresh-progress"].firstMatch
        wait(progress)
        XCTAssertLessThanOrEqual(progress.frame.maxY, app.buttons["Settings menu"].frame.minY,
                                 "Explicit progress must not cover the Settings controls")
        XCTAssertTrue(app.buttons["hm.home.app.demo"].isEnabled, "Carried apps must remain usable during a read")
        let busy = XCTAttachment(screenshot: app.screenshot()); busy.name = "Explicit Home refresh keeps usable tiles"; busy.lifetime = .keepAlways; add(busy)
        _ = control("release")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 10))
        _ = control("home-failure")
        let before = control("stats")["homeReads"] as! Int
        pull(app); nextHome(app, after: before)
        let warning = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'using carried apps'")).firstMatch
        wait(warning)
        _ = control("release")
        let retry = control("stats")["homeReads"] as! Int
        pull(app); nextHome(app, after: retry)
        XCTAssertTrue(warning.waitForNonExistence(timeout: 10))
        noHomeFailure(app)
        let picture = XCTAttachment(screenshot: app.screenshot()); picture.name = "Home recovers after explicit refresh"; picture.lifetime = .keepAlways; add(picture)
    }
    @MainActor func testPullSurvivesForegroundTaskCancellation() {
        let app = launch("refresh"); defer { app.terminate() }
        wait(app.buttons["hm.home.app.demo"])
        _ = control("hold-home")
        let before = control("stats")["homeReads"] as! Int
        pull(app); nextHome(app, after: before)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertEqual(control("stats")["homeReads"] as! Int, before + 1, "Foreground must join the held Home read")
        _ = control("release")
        let progress = app.descendants(matching: .any)["hm.home.refresh-progress"].firstMatch
        XCTAssertTrue(progress.waitForNonExistence(timeout: 10))
        wait(app.buttons["hm.home.app.demo"])
        noHomeFailure(app)
        let retry = control("stats")["homeReads"] as! Int
        pull(app); nextHome(app, after: retry)
        noHomeFailure(app)
    }
    @MainActor func testLauncherRecoversWithoutRetryAndForegroundRefetches() {
        let app = launch("home"); defer { app.terminate() }
        let light = app.buttons["hm.home.status"]
        wait(light); XCTAssertTrue(light.isHittable)
        XCTAssertTrue(app.buttons["Home"].isHittable)
        waitForRead("homeReads", after: 1)
        XCTAssertFalse(app.staticTexts["Reconnecting"].exists)
        _ = control("release")
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        wait(tile); cleared(app)
        XCTAssertGreaterThanOrEqual(control("stats")["homeReads"] as! Int, 3)
        XCUIDevice.shared.press(.home)
        let baseline = control("stats")["homeReads"] as! Int
        app.activate()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline && (control("stats")["homeReads"] as! Int) <= baseline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertGreaterThan(control("stats")["homeReads"] as! Int, baseline)
        cleared(app)
    }
    @MainActor func testMountedReadUsesSharedRecoveryAndSurvivesForegroundReturn() {
        let app = launch("mounted"); defer { app.terminate() }
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        wait(tile); tile.tap()
        waitForRead("viewsReads", after: 1)
        XCTAssertFalse(app.staticTexts["Reconnecting"].exists)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 0.4)
        let paused = control("stats")["viewsReads"] as! Int
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(control("stats")["viewsReads"] as! Int, paused)
        _ = control("release")
        app.activate()
        wait(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch)
        cleared(app)
        XCTAssertGreaterThan(control("stats")["viewsReads"] as! Int, paused)
        let home = app.buttons["HMC home"]; wait(home); home.tap()
        wait(tile)
    }
    @MainActor func testMountedGatewayAndResetRecoverWithoutRelaunch() {
        let app = launch("reset"); defer { app.terminate() }
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        wait(tile); tile.tap()
        waitForRead("viewsReads", after: 1)
        XCTAssertFalse(app.staticTexts["Reconnecting"].exists)
        wait(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch)
        cleared(app)
        XCTAssertGreaterThanOrEqual(control("stats")["viewsReads"] as! Int, 3)
    }
}
