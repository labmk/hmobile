import XCTest

final class HomePreferenceChecks: XCTestCase {
    @MainActor private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_HOME_PORT"]! }
    @MainActor private func control(_ route: String) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: origin + "/__home/" + route)!)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    @MainActor private func launch(_ mode: String) async throws -> XCUIApplication {
        continueAfterFailure = false
        _ = try await control("reset?mode=" + mode)
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_HOME_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        XCTAssertTrue(tile(app,"demo").waitForExistence(timeout: 20))
        return app
    }
    @MainActor private func tile(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.buttons["hm.home.app." + id] }
    @MainActor private func menu(_ app: XCUIApplication, _ title: String) {
        tile(app,"demo").press(forDuration: 1)
        XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5)); app.buttons[title].tap()
    }
    @MainActor private func settle(_ app: XCUIApplication) {
        let progress = app.descendants(matching:.any)["hm.home.preference-progress"].firstMatch
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"exists == false"), object:progress)], timeout:15), .completed)
    }
    @MainActor private func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot:app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    @MainActor private func waitOrder(_ app: XCUIApplication, _ first: String, _ second: String) {
        let a = tile(app,first), b = tile(app,second)
        let predicate = NSPredicate { _,_ in
            a.exists && b.exists && (a.frame.minY < b.frame.minY || (a.frame.minY == b.frame.minY && a.frame.minX < b.frame.minX))
        }
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:predicate,object:nil)],timeout:15),.completed)
    }
    @MainActor func testDragPersistsAndDefaultOnlyOpensOnColdLaunch() async throws {
        let app = try await launch("normal"); defer { app.terminate() }
        waitOrder(app,"demo","alpha")
        menu(app,"Rearrange")
        let done = app.buttons["hm.home.rearrange-done"]; XCTAssertTrue(done.waitForExistence(timeout:5))
        tile(app,"beta").press(forDuration:0.8, thenDragTo:tile(app,"demo"))
        waitOrder(app,"beta","demo"); settle(app)
        let stats = try await control("stats")
        XCTAssertEqual(stats["order"] as? [String], ["beta","demo","opaque:kept","link:9","alpha"])
        picture(app,"Rearranged native launcher")
        done.tap()
        let link = app.buttons["hm.home.link.https://example.invalid"]
        link.press(forDuration:1)
        XCTAssertFalse(app.buttons["Open first"].exists)
        XCTAssertTrue(app.buttons["Rearrange"].exists); app.buttons["Rearrange"].tap()
        link.press(forDuration:0.8, thenDragTo:tile(app,"beta"))
        settle(app)
        for _ in 0..<100 {
            if try await control("stats")["order"] as? [String] == ["link:9","beta","opaque:kept","demo","alpha"] { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        let mixed = try await control("stats")
        XCTAssertEqual(mixed["order"] as? [String],["link:9","beta","opaque:kept","demo","alpha"])
        picture(app,"Mixed app and link order")
        done.tap()
        menu(app,"Open first")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS 'Opens first'"),object:tile(app,"demo"))],timeout:15),.completed)
        XCTAssertTrue(tile(app,"demo").isHittable) // setting a default must not navigate now
        app.terminate(); app.launch()
        let item = app.descendants(matching:.any)["hm.gallery.item.p1"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:20))
        let home = app.buttons["HMC home"]; XCTAssertTrue(home.exists); home.tap()
        XCTAssertTrue(tile(app,"demo").waitForExistence(timeout:10))
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(tile(app,"demo").waitForExistence(timeout:10))
        waitOrder(app,"beta","demo")
        menu(app,"Stop opening first")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"NOT (value CONTAINS 'Opens first')"),object:tile(app,"demo"))],timeout:15),.completed)
        settle(app); app.terminate(); app.launch()
        XCTAssertTrue(tile(app,"demo").waitForExistence(timeout:20)); waitOrder(app,"beta","demo")
        picture(app,"Launcher after clearing default")
        let final = try await control("stats")
        XCTAssertTrue(final["default"] is NSNull)
        XCTAssertEqual(final["writes"] as? Int,4)
    }
    @MainActor func testRefusalRetainsLauncherAndOlderServerHasNoControls() async throws {
        let app = try await launch("refused"); defer { app.terminate() }
        menu(app,"Open first")
        XCTAssertTrue(app.staticTexts["hm.home.preference-error"].waitForExistence(timeout:10))
        XCTAssertFalse((tile(app,"demo").value as? String ?? "").contains("Opens first"))
        // A long accessibility-size refusal can push the second row outside
        // LazyVGrid's rendered viewport. Compare the visible first-row tiles;
        // the independent server oracle also requires the entire saved order.
        let link = app.buttons["hm.home.link.https://example.invalid"]
        XCTAssertTrue(link.exists)
        XCTAssertLessThan(tile(app,"demo").frame.minX, link.frame.minX)
        picture(app,"Refused preference remains actionable")
        let refused = try await control("stats")
        XCTAssertEqual(refused["writes"] as? Int,1)
        XCTAssertEqual(refused["order"] as? [String],["demo","link:9","opaque:kept","alpha","beta"])
        app.terminate()
        _ = try await control("reset?mode=older"); app.launch()
        XCTAssertTrue(tile(app,"demo").waitForExistence(timeout:20))
        tile(app,"demo").press(forDuration:1)
        XCTAssertFalse(app.buttons["Open first"].exists); XCTAssertFalse(app.buttons["Rearrange"].exists)
        let older = try await control("stats")
        XCTAssertEqual(older["writes"] as? Int,0)
    }
}
