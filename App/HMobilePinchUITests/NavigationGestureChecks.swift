import XCTest

/// Simulator acceptance, with only anonymous booleans exported. Screenshots/logs stay local.
final class NavigationGestureChecks: XCTestCase {
    private var results: [[String: Any]] = []
    private var fixture: Bool { ProcessInfo.processInfo.environment["HM_NAV_PORT"] != nil }
    private var origin: String {
        ProcessInfo.processInfo.environment["HM_NAV_PORT"].map { "http://127.0.0.1:" + $0 } ?? "https://hmc.example.com"
    }

    @MainActor private func launch() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmcOrigin", origin, "-hmPinchProbe", "-layout.hmfoto.photograph", "gallery"]
        if fixture { app.launchArguments += ["-hmSignIn", "alice:alice-pass", "-hmPinchGalleryKey", "grid.demo.photo", "-grid.demo.photo.group", "none"] }
        app.launch()
        if fixture {
            let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.buttons
                .matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            if deny.waitForExistence(timeout: 3) { deny.tap() }
        }
        let uploads = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Uploads' AND label CONTAINS[c] 'off'"))
        XCTAssertTrue(uploads.firstMatch.waitForExistence(timeout: 20), "Uploads off must be verified before opening an app")
        return app
    }

    @MainActor private func captureHeader(_ name: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor private func home(_ app: XCUIApplication) -> Bool {
        let button = app.buttons["Search every app"]
        return button.exists && button.isHittable
    }
    @MainActor private func appButton(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", name)).firstMatch
    }
    @MainActor private func open(_ app: XCUIApplication, _ name: String) {
        let button = appButton(app, name)
        XCTAssertTrue(button.waitForExistence(timeout: 20)); button.tap()
        XCTAssertTrue(app.buttons["HMC home"].waitForExistence(timeout: 20))
    }
    @MainActor private func edge(_ app: XCUIApplication, cancel: Bool = false, fast: Bool = false) {
        let root = app.coordinate(withNormalizedOffset: .zero)
        let start = root.withOffset(CGVector(dx: 1, dy: app.frame.height * 0.52))
        let end = root.withOffset(CGVector(dx: app.frame.width * (cancel ? 0.12 : 0.85), dy: app.frame.height * 0.52))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: fast ? .fast : .slow, thenHoldForDuration: cancel ? 0.5 : 0)
    }
    @MainActor private func check(_ name: String, _ predicate: @escaping () -> Bool) {
        let until = Date().addingTimeInterval(8)
        while Date() < until && !predicate() { Thread.sleep(forTimeInterval: 0.1) }
        let passed = predicate()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        var state: [String: Any] = ["home": home(app), "pageOne": app.staticTexts["Navigation page one"].exists,
            "pageTwo": app.staticTexts["Navigation page two"].exists, "pageThree": app.staticTexts["Navigation page three"].exists]
        if app.webViews.firstMatch.exists {
            let r = app.webViews.firstMatch.frame
            state["webFrame"] = [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
        }
        results.append(["case": name, "passed": passed, "state": state])
        print("HM_NAV_CASE \(name) \(passed ? "passed" : "failed")")
        if !passed {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name.replacingOccurrences(of: ".", with: "-"); image.lifetime = .keepAlways; add(image)
        }
        XCTAssertTrue(passed, name)
    }
    private func report() throws {
        let data = try JSONSerialization.data(withJSONObject: ["source": fixture ? "loopback" : "live", "cases": results], options: [.sortedKeys])
        print("HM_NAV_METRICS " + String(decoding: data, as: UTF8.self))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "hm-navigation-metrics.json"; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testLiveNativeRoots() throws {
        let app = launch(); defer { app.terminate() }
        for name in ["HMFoto", "HMTree", "HMBI"] {
            open(app, name)
            check("native.\(name).loaded") { app.webViews.count == 0 && app.buttons["HMC home"].isHittable }
            edge(app)
            check("native.\(name).edgeHome") { self.home(app) }
        }
        open(app, "HMTree")
        let canvas = app.scrollViews.firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && app.staticTexts["Loading the whole tree"].exists { Thread.sleep(forTimeInterval: 0.2) }
        let card = canvas.buttons.firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let label = card.label, before = card.frame
        drag(app, in: canvas.frame, right: false)
        let sameCard = canvas.buttons[label].firstMatch
        let movedLeft = !sameCard.exists || abs(sameCard.frame.minX - before.minX) > 2 || abs(sameCard.frame.minY - before.minY) > 2
        drag(app, in: canvas.frame, right: true)
        let movedRight = !sameCard.exists || abs(sameCard.frame.minX - before.minX) > 2 || abs(sameCard.frame.minY - before.minY) > 2
        check("native.treePan") { (movedLeft || movedRight) && !self.home(app) && canvas.exists }
        app.buttons["HMC home"].tap()

        open(app, "HMFoto")
        XCTAssertTrue(app.buttons["map"].waitForExistence(timeout: 10)); app.buttons["map"].tap()
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        let camera = app.staticTexts["hm.navigation.map"]
        XCTAssertTrue(camera.waitForExistence(timeout: 10))
        XCTAssertEqual(camera.label, "stationary")
        drag(app, in: map.frame, right: true)
        check("native.mapPan") { camera.label == "moved" && map.exists && !self.home(app) }
        app.buttons["HMC home"].tap()

        open(app, "HMBI")
        let timeGrid = app.scrollViews.firstMatch
        XCTAssertTrue(timeGrid.waitForExistence(timeout: 20))
        let r = timeGrid.frame
        let point = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: r.minX + r.width * 0.8, dy: r.minY + min(180, r.height * 0.4)))
        point.press(forDuration: 0.65, thenDragTo: point.withOffset(CGVector(dx: 0, dy: 12)), withVelocity: .slow, thenHoldForDuration: 0.1)
        check("native.calendarLongPress") { app.buttons["Cancel"].exists && app.textFields.count > 0 && !self.home(app) }
        app.buttons["Cancel"].tap()
        check("native.calendarCancel") { !app.buttons["Cancel"].exists && app.buttons["HMC home"].isHittable }
        app.buttons["HMC home"].tap()
    }

    @MainActor private func drag(_ app: XCUIApplication, in frame: CGRect, right: Bool) {
        let root = app.coordinate(withNormalizedOffset: .zero)
        let start = root.withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        let end = root.withOffset(CGVector(dx: frame.midX + (right ? 80 : -80), dy: frame.midY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
    }

    @MainActor func testFixtureNativeAndWebHistory() throws {
        let app = launch(); defer { app.terminate() }
        open(app, "HMdemo")
        let viewport = app.scrollViews["hm.gallery.viewport"].firstMatch
        XCTAssertTrue(viewport.waitForExistence(timeout: 20))
        edge(app, cancel: true)
        check("native.cancelStays") { viewport.exists && !self.home(app) }
        let bar = app.navigationBars["HMdemo"]
        let mark = bar.buttons["HMC home"]
        XCTAssertTrue(mark.isHittable)
        XCTAssertTrue(bar.buttons["HMdemo tools"].isHittable)
        XCTAssertTrue(bar.buttons["HMdemo menu"].isHittable)
        captureHeader("Paper gallery", in: app)

        // Compare the same visible item before and after each return.
        viewport.swipeUp()
        let visible = viewport.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.gallery.item.'"))
            .allElementsBoundByIndex.first { $0.isHittable && viewport.frame.contains($0.frame) }
        let tile = try XCTUnwrap(visible)
        let item = viewport.buttons[tile.identifier]
        let before = item.frame.minY
        XCTAssertTrue(item.isHittable)
        item.tap()
        let viewer = app.descendants(matching: .any)["hm.pinch.viewer"].firstMatch
        let back = app.navigationBars.buttons["Back"].firstMatch
        XCTAssertTrue(viewer.waitForExistence(timeout: 10))
        XCTAssertTrue(back.isHittable)
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        captureHeader("Paper gallery detail", in: app)
        edge(app, cancel: true)
        check("native.detailCancelStays") { viewer.exists && back.isHittable }
        edge(app)
        check("native.detailOneLevel") { !viewer.exists && viewport.exists && !self.home(app) }
        XCTAssertEqual(item.frame.minY, before, accuracy: 3)
        item.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        check("native.detailBackButton") { !viewer.exists && item.isHittable && !self.home(app) }
        XCTAssertEqual(item.frame.minY, before, accuracy: 3)
        edge(app)
        check("native.rootThenHome") { self.home(app) }
        edge(app)
        check("native.homeEdgeNoOp") { self.home(app) }
        open(app, "HMdemo")
        app.buttons["HMC home"].tap()
        check("native.markHome") { self.home(app) }
        openWeb(app)
        nextPage(app, label: "Second navigation page", target: "Navigation page two")
        nextPage(app, label: "Third navigation page", target: "Navigation page three")
        edge(app, cancel: true)
        check("web.cancelKeepsHistory") { app.staticTexts["Navigation page three"].exists && !self.home(app) }
        edge(app, fast: true)
        check("web.thirdToSecond") { app.staticTexts["Navigation page two"].exists && !self.home(app) }
        edge(app, fast: true)
        check("web.secondToFirst") { app.staticTexts["Navigation page one"].exists && !self.home(app) }
        edge(app, fast: true)
        check("web.rootHome") { self.home(app) }
        openWeb(app)
        nextPage(app, label: "Second navigation page", target: "Navigation page two")
        app.buttons["HMC home"].tap()
        check("web.markHomeWithHistory") { self.home(app) }
        openWeb(app, expected: "Navigation page two")
        edge(app, fast: true)
        check("web.pooledHistoryFirst") { app.staticTexts["Navigation page one"].exists && !self.home(app) }
        edge(app, fast: true)
        check("web.pooledRootHome") { self.home(app) }
    }

    override func tearDownWithError() throws {
        try report()
        try super.tearDownWithError()
    }

    @MainActor private func openWeb(_ app: XCUIApplication, expected: String = "Navigation page one") {
        open(app, "HMdemo")
        let menu = app.buttons["HMdemo tools"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
        app.buttons["Open on the web"].tap()
        XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 15))
    }
    @MainActor private func nextPage(_ app: XCUIApplication, label: String, target: String) {
        app.links[label].tap()
        XCTAssertTrue(app.staticTexts[target].waitForExistence(timeout: 10))
    }
}
