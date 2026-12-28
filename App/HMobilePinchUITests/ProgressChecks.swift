import XCTest
import UIKit

final class ProgressChecks: XCTestCase {
    @MainActor private func launch(_ user: String = "alice", large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PROGRESS_PORT"]!,
                               "-hmSignIn", user + ":" + user + "-pass"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", "-hmProgressReduceMotion"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons["hm.home.uploads"].waitForExistence(timeout: 20))
        return app
    }
    @MainActor private func visible(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<8 { if element.exists && element.isHittable { return }; app.swipeUp() }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }
    @MainActor private func bar(_ app: XCUIApplication) -> XCUIElement {
        let bar = app.descendants(matching: .any).matching(identifier: "work-progress").firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertGreaterThanOrEqual(bar.frame.width, 44)
        XCTAssertGreaterThanOrEqual(bar.frame.height, 6)
        XCTAssertLessThanOrEqual(bar.frame.maxX, app.frame.maxX + 1)
        XCTAssertGreaterThanOrEqual(bar.frame.minX, app.frame.minX - 1)
        return bar
    }
    @MainActor private func snapshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor private func motion(_ app: XCUIApplication, moving: Bool) {
        let element = bar(app)
        var pixels = Set<Data>()
        for _ in 0..<3 {
            let shot = element.screenshot()
            if let data = shot.image.cgImage?.dataProvider?.data { pixels.insert(data as Data) }
            Thread.sleep(forTimeInterval: 0.2)
        }
        if moving { XCTAssertGreaterThan(pixels.count, 1, "The indeterminate bar must visibly move") }
        else { XCTAssertEqual(pixels.count, 1, "Reduce Motion must keep the bar stationary") }
    }
    @MainActor private func settings(_ app: XCUIApplication) {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch.tap()
        app.buttons["App settings"].tap()
        let advanced = app.switches["Advanced mode"]
        visible(app, advanced)
        if advanced.value as? String != "1" {
            let toggle = advanced.switches.firstMatch
            if toggle.exists { toggle.tap() } else { advanced.swipeRight() }
        }
        XCTAssertEqual(advanced.value as? String, "1")
    }
    @MainActor private func release(_ user: String, _ attempt: Int) async throws {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PROGRESS_PORT"]! + "/__progress/release")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["user": user, "attempt": attempt])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }
    @MainActor func testReportSuccessAndFailure() async throws {
        let app = launch(); defer { app.terminate() }; settings(app)
        let send = app.buttons["Send report to HMC"]
        visible(app, send); send.tap()
        XCTAssertTrue(app.staticTexts["Waiting for HMC"].waitForExistence(timeout: 15))
        _ = bar(app); snapshot(app, "report-waiting-for-receipt"); motion(app, moving: true)
        visible(app, send); XCTAssertFalse(send.isEnabled)
        try await release("alice", 1)
        let receipt = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Sent, receipt 9001' ")).firstMatch
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "work-progress").firstMatch.waitForNonExistence(timeout: 25))
        visible(app, receipt); XCTAssertTrue(receipt.exists)
        visible(app, send)
        send.tap()
        XCTAssertTrue(app.staticTexts["Waiting for HMC"].waitForExistence(timeout: 15)); _ = bar(app)
        try await release("alice", 2)
        let error = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Synthetic report refusal'")).firstMatch
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "work-progress").firstMatch.waitForNonExistence(timeout: 25))
        visible(app, error); XCTAssertTrue(error.exists)
        XCTAssertTrue(send.isEnabled)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "work-progress").firstMatch.exists)
        snapshot(app, "report-failed-bar-stopped")
    }
    @MainActor private func attention(_ app: XCUIApplication) {
        app.buttons["hm.home.status"].tap(); app.buttons["hm.status.attention"].tap()
        XCTAssertTrue(app.navigationBars["Attention"].waitForExistence(timeout: 10))
    }
    @MainActor func testHMCUpdateWaitsForVersionReadback() {
        let app = launch("hmc"); defer { app.terminate() }; attention(app)
        app.buttons["Update to v0003"].tap()
        XCTAssertTrue(app.navigationBars["Attention"].exists)
        XCTAssertFalse(app.sheets.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Sending request"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Waiting for HMC to restart"].waitForExistence(timeout: 8))
        _ = bar(app); snapshot(app, "hmc-restart-unmeasured-progress")
        let running = app.descendants(matching: .any).matching(identifier: "hmc-running-version").firstMatch
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0.00.3'"), object: running)], timeout: 25), .completed)
        XCTAssertTrue(app.staticTexts["Waiting for HMC to restart"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "work-progress").firstMatch.exists)
    }
    @MainActor func testManagedUpdateSuccessAndFailure() {
        for user in ["managed", "failed"] {
            let app = launch(user); attention(app)
            app.buttons["Update to v0002"].tap()
            XCTAssertTrue(app.staticTexts["Sending request"].waitForExistence(timeout: 8))
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "work-progress").count, 1,
                           "Unrelated Attention rows must stay idle")
            XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 10)); _ = bar(app)
            snapshot(app, user + "-update-bar")
            XCTAssertTrue(app.staticTexts[user == "managed" ? "Done" : "Failed"].waitForExistence(timeout: 20))
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "work-progress").firstMatch.waitForNonExistence(timeout: 5))
            app.terminate()
        }
    }
    @MainActor func testLargeTextReportProgress() async throws {
        let app = launch("large", large: true); defer { app.terminate() }; settings(app)
        let send = app.buttons["Send report to HMC"]
        visible(app, send); send.tap()
        let waiting = app.staticTexts["Waiting for HMC"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 15)); visible(app, waiting)
        _ = bar(app); snapshot(app, "large-text-report-progress"); motion(app, moving: false)
        try await release("large", 1)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "work-progress").firstMatch.waitForNonExistence(timeout: 25))
        let receipt = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Sent, receipt 9001'")).firstMatch
        visible(app, receipt); XCTAssertTrue(receipt.exists)
    }
}

final class UploadPauseChecks: XCTestCase {
    @MainActor private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PAUSE_PORT"]! }
    private var homeStatus: Bool { ProcessInfo.processInfo.environment["HM_PAUSE_HOME_STATUS"] == "1" }

    @MainActor private func pauseControl(_ app: XCUIApplication) -> XCUIElement {
        let control = app.buttons["hm.uploads.pause"]
        XCTAssertTrue(app.navigationBars["Uploads"].waitForExistence(timeout: 10))
        for _ in 0..<8 where !control.isHittable { app.swipeUp() }
        XCTAssertTrue(control.isHittable)
        return control
    }

    @MainActor private func uploadsLabel(_ button: XCUIElement, _ label: String) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label), object: button)], timeout: 15), .completed)
    }

    @MainActor private func checkQueueBars(_ app: XCUIApplication) {
        let rows = app.descendants(matching: .any).matching(identifier: "hm.uploads.entry")
        let waiting = rows.matching(NSPredicate(format: "label CONTAINS[c] 'Waiting'")).firstMatch
        let sending = rows.matching(NSPredicate(format: "label CONTAINS[c] 'Sending'")).firstMatch
        var heights: [CGFloat] = []
        for (row, percent) in [(sending, "100 percent"), (waiting, "0 percent")] {
            for _ in 0..<6 where !row.exists { app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            let value = NSPredicate(format: "value == %@", percent)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: value, object: row)],
                                          timeout: 10), .completed, row.debugDescription)
            heights.append(row.frame.height)
        }
        XCTAssertEqual(heights[0], heights[1], accuracy: 1)
        let pause = app.buttons["hm.uploads.pause"]
        for _ in 0..<6 where !pause.isHittable { app.swipeDown() }
        XCTAssertTrue(pause.isHittable)
    }

    @MainActor private func request(_ path: String, post: Bool = false) async throws -> [String: Int] {
        var request = URLRequest(url: URL(string: origin + path)!)
        request.httpMethod = post ? "POST" : "GET"
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode([String: Int].self, from: data)
    }
    @MainActor private func unchanged(_ expected: Int) async throws {
        let state = try await request("/__pause/state")
        XCTAssertEqual(state["started"], expected)
    }
    @MainActor private func count(_ expected: Int) async throws {
        for _ in 0..<80 {
            if try await request("/__pause/state")["started"] == expected { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("Upload start count did not reach \(expected)")
    }
    @MainActor func testPauseFinishesRunningAndResumeDoesNotDuplicate() async throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let user = ProcessInfo.processInfo.environment["HM_PAUSE_USER"]!
        // Resolve notification permission with an empty queue. The system dialog
        // can make the scene inactive and legitimately hand pending files to iOS.
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", user + ":" + user + "-pass"]
        if ProcessInfo.processInfo.environment["HM_PAUSE_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch(); defer { app.terminate() }
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 20))
        let restingFrame = uploads.frame
        let summary = app.staticTexts["hm.home.badge-total"]
        let initialSummary = summary.exists ? summary.label : nil
        if homeStatus {
            uploadsLabel(uploads, "Uploads, off")
            let light = app.buttons["hm.home.status"]
            XCTAssertTrue(light.isHittable)
            XCTAssertFalse(light.frame.intersects(restingFrame))
            light.tap()
            XCTAssertTrue(app.descendants(matching: .any)["hm.status.attention"].firstMatch.waitForExistence(timeout: 10))
            XCTAssertTrue(app.descendants(matching: .any)["hm.status.connection"].firstMatch.exists)
            XCTAssertFalse(app.navigationBars["Uploads"].exists)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        }
        uploads.tap()
        _ = pauseControl(app)
        app.terminate()
        app.launchArguments += ["-hmSeedUploads", "5"]
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons["hm.home.uploads"].waitForExistence(timeout: 20))
        try await count(3)
        if homeStatus { uploadsLabel(uploads, "Uploads, 5 waiting") }
        app.buttons["hm.home.uploads"].tap()
        let control = pauseControl(app)
        XCTAssertEqual(control.label, "Pause uploads")
        if homeStatus { checkQueueBars(app) }
        control.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Resume uploads'"), object: control)], timeout: 5), .completed)
        _ = try await request("/__pause/release", post: true)
        let waiting = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] '2 waiting'")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 20))
        try await unchanged(3)
        if homeStatus {
            app.navigationBars.buttons.firstMatch.tap()
            uploadsLabel(uploads, "Uploads, paused, 1 failed, 2 waiting")
            XCTAssertEqual(uploads.frame, restingFrame)
            XCTAssertEqual(summary.exists ? summary.label : nil, initialSummary)
            let homeShot = XCTAttachment(screenshot: app.screenshot())
            homeShot.name = "Paused and failed cues on Home"
            homeShot.lifetime = .keepAlways
            add(homeShot)
            uploads.tap()
            XCTAssertTrue(app.navigationBars["Uploads"].waitForExistence(timeout: 10))
            let failedActions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for '")).firstMatch
            XCTAssertTrue(failedActions.waitForExistence(timeout: 10))
            XCTAssertTrue(failedActions.isHittable, "Failed action should be in the first screen")
            let autoUpload = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Auto upload'")).firstMatch
            if autoUpload.exists { XCTAssertLessThan(failedActions.frame.midY, autoUpload.frame.minY) }
            failedActions.tap()
            app.buttons["Dismiss"].tap()
            app.navigationBars.buttons.firstMatch.tap()
            uploadsLabel(uploads, "Uploads, paused, 2 waiting")
            XCTAssertEqual(uploads.frame, restingFrame)
            uploads.tap()
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Uploads paused with remaining queue"; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launchArguments.removeLast(2); app.launch()
        XCTAssertTrue(app.buttons["hm.home.uploads"].waitForExistence(timeout: 20)); app.buttons["hm.home.uploads"].tap()
        XCTAssertEqual(pauseControl(app).label, "Resume uploads")
        try await unchanged(3)
        control.tap(); try await count(5)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Recent'")).firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(control.label, "Pause uploads")
        try await unchanged(5)
        if homeStatus {
            app.navigationBars.buttons.firstMatch.tap()
            uploadsLabel(uploads, "Uploads, off")
            XCTAssertEqual(uploads.frame, restingFrame)
            XCTAssertEqual(summary.exists ? summary.label : nil, initialSummary)
        }
    }
    @MainActor func testPhotoBacklogCountsBeyondTheStagedBatch() async throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let user = try XCTUnwrap(ProcessInfo.processInfo.environment["HM_PAUSE_USER"])
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", user + ":" + user + "-pass"]
        if ProcessInfo.processInfo.environment["HM_PAUSE_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        defer { app.terminate() }
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 20))
        uploads.tap()
        let control = pauseControl(app)
        control.tap()
        uploadsLabel(control, "Resume uploads")
        app.terminate()
        app.launchArguments += ["-hmSyncLibrary"]
        app.launch()
        XCTAssertTrue(uploads.waitForExistence(timeout: 20))
        uploads.tap()
        _ = pauseControl(app)
        let title = app.staticTexts["hm.uploads.queue-title"]
        // A newly created iOS Simulator may already have the stock sample photos.
        let hasBacklog = NSPredicate(format: "label MATCHES %@", #"0 waiting \([0-9]+ left\)"#)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hasBacklog, object: title)],
                                      timeout: 15), .completed)
        let total = try XCTUnwrap(title.label.split { !$0.isNumber }.last.flatMap { Int($0) })
        XCTAssertGreaterThanOrEqual(total, 25)
        print("HM_PHOTOS_BACKLOG_TOTAL \(total)")
        try await unchanged(0)
        control.tap()
        try await count(3)
        uploadsLabel(title, "20 waiting (\(total - 20) left)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Staged uploads and remaining Photos items"
        shot.lifetime = .keepAlways
        add(shot)
        _ = try await request("/__pause/release", post: true)
        try await count(total)
        uploadsLabel(title, "Recent")
        try await unchanged(total)
    }

    @MainActor func testTransientUploadRecoversWithoutRetryOrRelaunch() async throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let user = ProcessInfo.processInfo.environment["HM_PAUSE_USER"]!
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", user + ":" + user + "-pass", "-hmSeedUploads", "5"]
        app.launch(); defer { app.terminate() }
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons["hm.home.uploads"].waitForExistence(timeout: 20)); app.buttons["hm.home.uploads"].tap()
        try await count(6)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Recent'")).firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Already in demo'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Retry"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Transient upload recovered as duplicate"; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launchArguments.removeLast(2); app.launch()
        XCTAssertTrue(app.buttons["hm.home.uploads"].waitForExistence(timeout: 20)); app.buttons["hm.home.uploads"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Recent'")).firstMatch.waitForExistence(timeout: 20))
        try await unchanged(6)
    }
}
