import XCTest

final class GalleryLoadingChecks: XCTestCase {
    private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_GALLERY_PORT"]! }
    private func control(_ path: String) -> [String: Any] {
        let data = try! Data(contentsOf: URL(string: origin + "/__gallery/" + path)!)
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    @MainActor private func open(_ mode: String = "normal") -> XCUIApplication {
        continueAfterFailure = false
        _ = control("reset?mode=" + mode)
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmPinchGalleryKey", "grid.hmfoto.photo", "-hmcOrigin", origin,
            "-hmSignIn", "alice:alice-pass", "-grid.hmfoto.photo", "2", "-grid.hmfoto.photo.group", "none"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMFoto'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["photo-search"].waitForExistence(timeout: 10))
        return app
    }
    @MainActor private func wait(_ condition: @escaping () -> Bool, timeout: TimeInterval = 10) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)], timeout: timeout), .completed)
    }
    @MainActor private func visible(_ app: XCUIApplication) -> [Int] {
        let viewport = app.descendants(matching: .any)["hm.gallery.viewport"].firstMatch.frame
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'hm.gallery.item.p'")).allElementsBoundByIndex.compactMap {
            let r = $0.frame
            return r.intersects(viewport) && r.height > 0 ? Int($0.identifier.replacingOccurrences(of: "hm.gallery.item.p", with: "")) : nil
        }
    }
    @MainActor func testMetadataAheadAndDistantViewportQuality() {
        let app = open(); defer { app.terminate() }
        wait { (self.control("stats")["pageReads"] as? Int ?? 0) >= 3 }
        XCTAssertEqual(control("stats")["thumbFinished"] as? Int, 0)
        let placeholder = XCTAttachment(screenshot: app.screenshot()); placeholder.name = "metadata-placeholders"; placeholder.lifetime = .keepAlways; add(placeholder)
        _ = control("release")
        let scroll = app.descendants(matching: .any)["hm.gallery.viewport"].firstMatch
        // Qualified UI input, not a test-only scroll hook. Record actual viewport IDs.
        for target in [50, 110] {
            for _ in 0..<20 {
                if (visible(app).max() ?? 0) >= target { break }
                scroll.swipeUp(velocity: 3500)
            }
            let ids = visible(app)
            XCTAssertGreaterThanOrEqual(ids.max() ?? 0, target)
            _ = control("mark?ids=" + ids.map(String.init).joined(separator: ","))
            wait { self.control("stats")["markedSharpFinished"] as? Bool == true }
        }
        let loaded = XCTAttachment(screenshot: app.screenshot()); loaded.name = "distant-visible-quality"; loaded.lifetime = .keepAlways; add(loaded)
        _ = control("finish")
    }
    @MainActor func testLargeStreamWindowAndControls() {
        let app = open("archive"); defer { app.terminate() }
        wait { (self.control("stats")["pageReads"] as? Int ?? 0) >= 3 }
        // Repeated observations detect an idle archive walk without requiring image completion.
        for _ in 0..<10 {
            XCTAssertEqual(control("stats")["pageReads"] as? Int, 3)
            Thread.sleep(forTimeInterval: 0.2)
        }
        app.buttons["photo-search"].tap()
        XCTAssertTrue(app.textFields["photo-search-field"].waitForExistence(timeout: 3))
        _ = control("release")
        let scroll = app.descendants(matching: .any)["hm.gallery.viewport"].firstMatch
        // A drag on the pictures above the keyboard puts it away: it covers half of them.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        for _ in 0..<25 {
            if (visible(app).max() ?? 0) >= 55 { break }
            scroll.swipeUp(velocity: 3500)
        }
        XCTAssertGreaterThanOrEqual(visible(app).max() ?? 0, 55)
        wait { (self.control("stats")["pageReads"] as? Int ?? 0) > 3 }
        XCTAssertLessThan(control("stats")["pageReads"] as? Int ?? 400, 10)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Bounded invented large stream"; shot.lifetime = .keepAlways; add(shot)
        _ = control("finish")
    }
    @MainActor func testObsoleteQueryAndImageFailureRetry() {
        let app = open("query"); defer { app.terminate() }
        wait { (self.control("stats")["pageReads"] as? Int ?? 0) >= 3 }
        _ = control("release")
        app.buttons["photo-search"].tap()
        let field = app.textFields["photo-search-field"]
        field.tap(); field.typeText("slow\n")
        wait { self.control("stats")["slowStarted"] as? Bool == true }
        app.buttons["photo-search-clear"].tap(); field.tap(); field.typeText("latest\n")
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.latest"].firstMatch.waitForExistence(timeout: 10))
        _ = control("release-slow")
        wait { self.control("stats")["slowFinished"] as? Bool == true }
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.latest"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["hm.gallery.item.obsolete"].firstMatch.exists)
        XCTAssertGreaterThanOrEqual(control("stats")["failedThumbAttempts"] as? Int ?? 0, 1)
        _ = control("finish")
    }
    @MainActor func testListPublishesBeforeOptionalResources() {
        continueAfterFailure = false
        _ = control("reset?mode=optional")
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", "alice:alice-pass"]
        app.launch()
        defer { _ = control("release-histogram"); _ = control("release"); app.terminate() }
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        wait { self.control("stats")["histogramStarted"] as? Bool == true }
        let row = app.buttons["First result"]
        XCTAssertTrue(row.waitForExistence(timeout: 8), "Histogram and thumbnails are intentionally held")
        XCTAssertTrue(app.buttons["Next result"].waitForExistence(timeout: 8))
        XCTAssertFalse(control("stats")["histogramFinished"] as? Bool ?? false)
        XCTAssertEqual(control("stats")["thumbFinished"] as? Int, 0)
        let search = app.textFields["Search"]
        search.tap()
        search.typeText("Current")
        XCTAssertTrue(app.buttons["Current result"].waitForExistence(timeout: 10))
        _ = control("release-histogram")
        _ = control("release")
        XCTAssertTrue(app.buttons["Current result"].exists)
        XCTAssertFalse(row.exists)
    }

    @MainActor func testColdSnapshotKeepsAPageBoundary() {
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        for stage in ["paging-seed", "paging-reopen"] {
            app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmCacheProbe", stage]
            app.launch()
            let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Cache check '")).firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 20), stage)
            XCTAssertEqual(status.label, "Cache check passed", stage)
            app.terminate()
        }
    }

    /// The page outage is retried by read recovery (HMCClient, 502/503/504) without a tap; the
    /// repeated cursor that follows stops paging. Retry then refreshes from the newest page, once
    /// (hmobile#264: the old tap raced the automatic retry and counted the refresh as extra reads).
    @MainActor func testRepeatedCursorAndPartialPageRetry() {
        let app = open("failure"); defer { app.terminate() }
        let repeated = app.staticTexts["The gallery returned a repeated page. Refresh to try again."]
        wait { self.control("stats")["cycleReturned"] as? Bool == true }
        XCTAssertTrue(repeated.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.exists)
        XCTAssertEqual(control("stats")["pageReads"] as? Int, 3, "First page, the outage, its automatic retry")
        app.buttons["Retry"].tap()
        wait { self.control("stats")["pageReads"] as? Int ?? 0 >= 5 }
        XCTAssertTrue(repeated.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertEqual(control("stats")["pageReads"] as? Int, 5, "Retry reads the first page and the repeated one, nothing more")
        _ = control("release")
        _ = control("finish")
    }
}
