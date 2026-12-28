import HMSDK
import UniformTypeIdentifiers
import XCTest

final class DirectedShareChecks: XCTestCase {
    @MainActor private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_DIRECTED_PORT"]! }
    @MainActor private func control(_ route: String) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: origin + "/__share/" + route)!)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    @MainActor private func launch(_ mode: String, reset: Bool = true, account: String = "alice") async throws -> XCUIApplication {
        continueAfterFailure = false
        _ = try await control("reset?mode=" + mode)
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmDirectedShareProbe", "-hmcOrigin", origin, "-hmSignIn", "\(account):\(account)-pass"]
        if reset { app.launchArguments += ["-hmShareReset"] }
        if mode.hasPrefix("wallet") { app.launchArguments += ["-hmShareWallet"] }
        if mode == "wallet-mixed" { app.launchArguments += ["-hmShareWalletMixed"] }
        if ProcessInfo.processInfo.environment["HM_DIRECTED_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        XCTAssertTrue(app.buttons["share.destination.automatic"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["share.destination.imageonly"].exists)
        XCTAssertFalse(app.buttons["share.destination.itemonly"].exists)
        XCTAssertFalse(app.buttons["share.destination.tiny"].exists)
        let send = app.buttons["share.send"]
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(send.isHittable)
        let bar = app.navigationBars.firstMatch.frame
        XCTAssertLessThanOrEqual(send.frame.maxY, bar.maxY)
        XCTAssertGreaterThan(send.frame.midX, bar.midX)
        XCTAssertLessThan(app.buttons["Cancel"].frame.midX, bar.midX)
        app.swipeDown(); app.swipeDown()
        let stats = try await control("stats")
        XCTAssertEqual(stats["uploads"] as? Int, 0)
        XCTAssertEqual(stats["ingress"] as? Int, 0)
        return app
    }
    @MainActor private func visible(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<10 {
            let top = app.navigationBars.firstMatch.frame.maxY
            if element.exists && element.isHittable && element.frame.minY > top && element.frame.maxY < app.frame.maxY - 30 { return }
            if element.exists && element.frame.minY < top { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
    }
    @MainActor private func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    @MainActor func testCancelHasNoUpload() async throws {
        let app = try await launch("cancel"); defer { app.terminate() }
        picture(app, "Destination chooser before consent")
        app.buttons["share.destination.demo"].tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["share.closed"].waitForExistence(timeout: 5))
        let stats = try await control("stats")
        XCTAssertEqual(stats["uploads"] as? Int, 0)
        XCTAssertEqual(stats["ingress"] as? Int, 0)
    }
    @MainActor func testExplicitDestinationAndHint() async throws {
        let app = try await launch("explicit"); defer { app.terminate() }
        app.buttons["share.destination.demo"].tap()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'This is'")).firstMatch
        visible(app, picker); picker.tap()
        let note = app.buttons["Note"]; XCTAssertTrue(note.waitForExistence(timeout: 5)); note.tap()
        picture(app, "Explicit destination and declared hint")
        let send = app.buttons["share.send"]; XCTAssertTrue(send.isEnabled); send.tap()
        XCTAssertTrue(app.staticTexts["Handed to HMC"].waitForExistence(timeout: 10))
        for _ in 0..<100 {
            if try await control("stats")["uploads"] as? Int == 1 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let stats = try await control("stats")
        XCTAssertEqual(stats["uploads"] as? Int, 1)
        picture(app, "Directed background handoff result")
    }
    @MainActor func testAutomaticIsPrechecked() async throws {
        let app = try await launch("automatic"); defer { app.terminate() }
        XCTAssertTrue(app.buttons["share.destination.automatic"].isSelected)
        picture(app, "Automatic prechecked and toolbar Send")
        let send = app.buttons["share.send"]; XCTAssertTrue(send.isEnabled); send.tap()
        XCTAssertTrue(app.staticTexts["Handed to HMC"].waitForExistence(timeout: 10))
        for _ in 0..<100 {
            if try await control("stats")["uploads"] as? Int == 1 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let stats = try await control("stats")
        XCTAssertEqual(stats["uploads"] as? Int, 1)
    }

    @MainActor func testClosingAfterSendFinishesHandoff() async throws {
        let app = try await launch("closing"); defer { app.terminate() }
        app.buttons["share.destination.demo"].tap()
        _ = try await control("arm")
        defer { Task { _ = try? await self.control("release") } }
        let send = app.buttons["share.send"]; XCTAssertTrue(send.isEnabled); send.tap()
        let done = app.buttons["Done"]; XCTAssertTrue(done.waitForExistence(timeout: 5)); done.tap()
        XCTAssertTrue(app.staticTexts["share.closed"].waitForExistence(timeout: 5))
        _ = try await control("release")
        for _ in 0..<100 {
            if try await control("stats")["uploads"] as? Int == 1 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let stats = try await control("stats")
        XCTAssertEqual(stats["uploads"] as? Int, 1)
        XCTAssertEqual(stats["ingress"] as? Int, 1)
    }

    @MainActor func testPreferenceStore() {
        let suite = "invented-share-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShareDestinationPreference(defaults: defaults)
        XCTAssertEqual(store.selection(account: "alice", compatible: ["demo"]), "automatic")
        store.remember("demo", account: "alice")
        XCTAssertEqual(ShareDestinationPreference(defaults: defaults).selection(account: "alice", compatible: ["demo"]), "demo")
        XCTAssertEqual(store.selection(account: "bob", compatible: ["demo"]), "automatic")
        XCTAssertEqual(store.selection(account: "alice", compatible: []), "automatic")
        XCTAssertEqual(store.selection(account: "alice", compatible: ["demo"]), "demo")
        store.remember("automatic", account: "alice")
        XCTAssertEqual(store.selection(account: "alice", compatible: ["demo"]), "automatic")
    }

    @MainActor private func handedOff(_ app: XCUIApplication) async throws {
        app.buttons["share.send"].tap()
        XCTAssertTrue(app.staticTexts["Handed to HMC"].waitForExistence(timeout: 10))
        for _ in 0..<100 {
            if try await control("stats")["uploads"] as? Int == 1 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("No upload request")
    }

    @MainActor func testSystemShareSheetSendsText() async throws {
        continueAfterFailure = false
        _ = try await control("reset?mode=text-share")
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmDirectedShareProbe", "-hmShareText", "-hmShareReset",
                               "-hmcOrigin", origin, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_DIRECTED_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        defer { app.terminate() }
        let share = app.buttons["Share invented schedule"]
        XCTAssertTrue(share.waitForExistence(timeout: 20))
        for cancel in [true, false] {
            share.tap()
            let entries = app.descendants(matching: .any)
            let target = entries.matching(NSPredicate(format: "label == %@ OR identifier == %@", "HMC", "com.arzumani.hmobile.share")).firstMatch
            if !target.waitForExistence(timeout: 5) {
                let more = entries.matching(NSPredicate(format: "label == %@", "More")).firstMatch
                XCTAssertTrue(more.waitForExistence(timeout: 8))
                more.tap()
            }
            XCTAssertTrue(target.waitForExistence(timeout: 10))
            target.tap()
            let trip = app.buttons["share.destination.demo"]
            XCTAssertTrue(trip.waitForExistence(timeout: 20))
            for id in ["hmbi", "hmfin"] {
                let destination = app.buttons["share.destination." + id]
                visible(app, destination)
                XCTAssertTrue(destination.exists)
            }
            XCTAssertFalse(app.buttons["share.destination.imageonly"].exists)
            XCTAssertFalse(app.buttons["share.destination.tiny"].exists)
            XCTAssertFalse(app.buttons["share.destination.itemonly"].exists)
            let stats = try await control("stats")
            XCTAssertEqual(stats["ingress"] as? Int, 0)
            if cancel {
                app.buttons["Cancel"].tap()
                XCTAssertTrue(share.waitForExistence(timeout: 10))
            } else {
                app.swipeDown()
                app.swipeDown()
                visible(app, trip)
                trip.tap()
                XCTAssertTrue(trip.isSelected)
                try await handedOff(app)
            }
        }
    }

    @MainActor func testWalletFileRepresentation() async throws {
        let provider = NSItemProvider()
        let bytes = Data("Invented Wallet pass fixture".utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        provider.suggestedName = "Invented-boarding-pass"
        provider.registerFileRepresentation(forTypeIdentifier: "com.apple.pkpass", fileOptions: [], visibility: .all) { completion in
            completion(file, false, nil)
            return nil
        }
        let loaded = try await ShareResources.load(provider)
        let pass = try XCTUnwrap(loaded.files.first)
        defer { try? FileManager.default.removeItem(at: pass.url.deletingLastPathComponent()) }
        XCTAssertEqual(loaded.files.count, 1)
        XCTAssertEqual(pass.name, "Invented-boarding-pass.pkpass")
        XCTAssertEqual(pass.mime, "application/vnd.apple.pkpass")
        XCTAssertEqual(try Data(contentsOf: pass.url), bytes)
    }

    @MainActor func testWalletDestinationAndMixedSelection() async throws {
        var app = try await launch("wallet-first")
        XCTAssertTrue(app.buttons["share.destination.automatic"].isSelected)
        XCTAssertTrue(app.buttons["share.destination.passonly"].exists)
        app.buttons["share.destination.demo"].tap()
        try await handedOff(app)
        app.terminate()
        app = try await launch("wallet-repeat", reset: false)
        XCTAssertTrue(app.buttons["share.destination.demo"].isSelected)
        app.buttons["Cancel"].tap()
        app.terminate()
        app = try await launch("wallet-mixed", reset: false)
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["share.destination.demo"].isSelected)
        XCTAssertFalse(app.buttons["share.destination.passonly"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["share.closed"].waitForExistence(timeout: 5))
    }

    @MainActor func testRememberedDestinationAcrossShares() async throws {
        var app = try await launch("remember-demo")
        XCTAssertTrue(app.buttons["share.destination.automatic"].isSelected)
        app.buttons["share.destination.demo"].tap()
        try await handedOff(app); app.terminate()
        app = try await launch("remembered-demo", reset: false)
        XCTAssertTrue(app.buttons["share.destination.demo"].isSelected)
        // Hints from earlier shares never carry forward.
        try await handedOff(app); app.terminate()
        for mode in ["incompatible", "removed"] {
            app = try await launch(mode, reset: false)
            XCTAssertTrue(app.buttons["share.destination.automatic"].isSelected)
            XCTAssertFalse(app.buttons["share.destination.demo"].exists)
            app.buttons["Cancel"].tap(); app.terminate()
        }
        app = try await launch("remember-auto", reset: false)
        XCTAssertTrue(app.buttons["share.destination.demo"].isSelected)
        app.buttons["share.destination.automatic"].tap()
        try await handedOff(app); app.terminate()
        app = try await launch("next-auto", reset: false)
        XCTAssertTrue(app.buttons["share.destination.automatic"].isSelected)
        app.buttons["share.destination.demo"].tap()
        try await handedOff(app); app.terminate()
        app = try await launch("bob", reset: false, account: "bob")
        XCTAssertTrue(app.buttons["share.destination.automatic"].isSelected)
        try await handedOff(app); app.terminate()
    }

    @MainActor func testFailedCheckNamedAndRetry() async throws {
        let app = try await launch("failure"); defer { app.terminate() }
        let warning = app.staticTexts["Could not check HMImages invented. Retry to refresh the list."]
        visible(app, warning); XCTAssertTrue(warning.exists)
        picture(app, "Named failed destination")
        _ = try await control("fix")
        let retry = app.buttons["Retry destinations"]; visible(app, retry); retry.tap()
        XCTAssertTrue(warning.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["share.destination.automatic"].isSelected)
    }

    /// Native provider preparation and account changes use the production model without UIKit taps.
    @MainActor func testMixedFilesAndChangedAccountNeverSend() async throws {
        _ = try await control("reset?mode=mixed")
        let client = HMCClient(origin: URL(string: origin)!, store: MemoryCredentialStore())
        try await client.login(user: "alice", passphrase: "alice-pass")
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var current = true
        let model = ShareModel(transport: URLSessionTransport(identifier: nil))
        func provider(_ suffix: String, _ type: UTType) -> NSItemProvider {
            let f = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + suffix)
            try! Data("Invented \(suffix) bytes".utf8).write(to: f)
            let p = NSItemProvider(); p.suggestedName = f.lastPathComponent
            p.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { c in c(f, false, nil); return nil }
            return p
        }
        await model.prepare([provider("pdf", .pdf), provider("jpg", .jpeg)], client: client,
                            directory: directory, user: "alice", current: { current })
        XCTAssertEqual(model.phase, .choosing); XCTAssertEqual(model.files, 2)
        XCTAssertEqual(model.destinations.map(\.id), ["demo"])
        model.choose("demo"); current = false; await model.send()
        if case .stopped = model.phase { } else { XCTFail("Changed account must stop") }
        let stats = try await control("stats")
        XCTAssertEqual(stats["uploads"] as? Int, 0)
        XCTAssertEqual(stats["ingress"] as? Int, 0)
        model.cancel()
    }
}
