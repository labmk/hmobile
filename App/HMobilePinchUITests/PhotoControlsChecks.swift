import XCTest

final class PhotoControlsChecks: XCTestCase {
    private let noun = "Photographs"
    @MainActor private func section(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'photo-section-' AND label == %@", name)).firstMatch
    }
    @MainActor private func option(_ app: XCUIApplication, _ names: String...) {
        app.buttons["photo-options"].tap()
        for name in names {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), name + app.debugDescription); row.tap()
        }
    }
    @MainActor private func openPhotos(large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmPinchGalleryKey", "grid.hmfoto.photo",
            "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_PHOTO_PORT"]!,
            "-hmSignIn", "alice:alice-pass", "-layout.hmfoto.photo", "hmobile.random",
            "-grid.hmfoto.photo.group", "none"]
        if large || ProcessInfo.processInfo.environment["HM_ORDER_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "HMFoto")).firstMatch.tap()
        XCTAssertTrue(app.buttons["photo-search"].waitForExistence(timeout: 15), app.debugDescription)
        let initial = ProcessInfo.processInfo.environment["HM_DATE_ORDER"] == "1" ? "p12" : "p1"
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item." + initial].firstMatch.waitForExistence(timeout: 15))
        return app
    }
    @MainActor func testOperationalAccent() {
        let bases: [UInt32] = [0x2f5d8f, 0xff543a, 0x00e5ff, 0x000000, 0xffffff]
        for base in bases {
            for surface: UInt32 in [0xffffff, 0xf7f8f9, 0xe3e6e9, 0xd8dcdf] {
                XCTAssertGreaterThanOrEqual(AccentContrast.ratio(AccentContrast.ink(base, dark: false), surface), 4.5)
            }
            for surface: UInt32 in [0x141414, 0x1c1c1c, 0x404140, 0x484848] {
                XCTAssertGreaterThanOrEqual(AccentContrast.ratio(AccentContrast.ink(base, dark: true), surface), 4.5)
            }
            XCTAssertGreaterThanOrEqual(AccentContrast.ratio(base, AccentContrast.wantsBlack(base) ? 0 : 0xffffff), 4.5)
        }

        let app = openPhotos(large: ProcessInfo.processInfo.environment["HM_ACCENT_LARGE"] == "1")
        defer { app.terminate() }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let menu = app.buttons["photo-tools"], person = app.buttons["photo-account"]
        XCTAssertTrue(menu.isHittable && person.isHittable)
        capture("gallery")
        menu.tap()
        let upload = app.buttons["Upload"]
        XCTAssertTrue(upload.waitForExistence(timeout: 5))
        // The largest text makes the menu longer than the screen: it scrolls.
        @MainActor func reveal(_ row: XCUIElement) {
            // A row half in view counts as hittable.
            for _ in 0..<4 where !(row.isHittable && app.frame.contains(row.frame)) { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        }
        for button in [upload, app.buttons["Open on the web"], app.buttons["Describe a photo"], app.buttons["Remove dust and glare"]] {
            reveal(button)
            XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), button.label)
        }
        XCTAssertFalse(app.buttons["Sign out"].exists)
        capture("tools")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.12)).tap()
        XCTAssertTrue(upload.waitForNonExistence(timeout: 5))
        person.tap()
        XCTAssertTrue(app.buttons["Reload"].waitForExistence(timeout: 5))
        let names = ["Account", "About", "Reload", "Sign out"]
        let items = names.map { app.buttons[$0] }
        for item in items { reveal(item); XCTAssertTrue(item.isHittable, item.label) }
        XCTAssertEqual(items.sorted { $0.frame.minY < $1.frame.minY }.map(\.label), names)
        capture("menu")
        app.buttons["Account"].tap()
        let account = app.navigationBars["Account"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.buttons.firstMatch.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        XCTAssertTrue(upload.waitForExistence(timeout: 5))
        upload.tap()
        let close = app.buttons["Done"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        let photo = app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch
        XCTAssertTrue(photo.isHittable)
        photo.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.pinch.viewer"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Show in gallery"].exists)
        capture("viewer")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
    }

    @MainActor func testViewerActions() async throws {
        let environment = ProcessInfo.processInfo.environment
        let app = openPhotos(large: environment["HM_ACCENT_LARGE"] == "1")
        defer { app.terminate() }
        let tile = app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch
        tile.tap()
        let labels = ["Show in gallery", "Favourites", "Share", "Save to Photos", "Describe"]
            + (environment["HM_VIEWER_ACTIONS"] == "crowded" ? (1...6).map { "Fixture action \($0)" } + ["Delete options"] : [])
        let controls = labels.map { app.buttons[$0] }
        for button in controls {
            XCTAssertTrue(button.waitForExistence(timeout: 10), button.identifier)
            XCTAssertTrue(button.isHittable, button.label)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.5, button.label)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.5, button.label)
        }
        for (index, control) in controls.enumerated() {
            for other in controls.dropFirst(index + 1) {
                XCTAssertFalse(control.frame.intersects(other.frame), "\(control.label), \(other.label)")
            }
        }
        let favorite = app.buttons["Favourites"]
        XCTAssertEqual(favorite.value as? String, "On")
        favorite.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.15)).tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == 'Off'"), object: favorite)], timeout: 10), .completed)
        let describe = app.buttons["Describe"]
        describe.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.viewer.action-progress"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(describe.isEnabled)
        XCTAssertFalse(favorite.isEnabled)
        let origin = "http://127.0.0.1:" + environment["HM_PHOTO_PORT"]!
        let (_, response) = try await URLSession.shared.data(from: URL(string: origin + "/__viewer/release")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let problem = app.descendants(matching: .any)["hm.viewer.action-error"].firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["hm.viewer.action-success"].firstMatch.exists)
        XCTAssertTrue(describe.isEnabled)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Viewer actions and failure"
        attachment.lifetime = .keepAlways
        add(attachment)

        let share = app.buttons["Share"]
        share.tap()
        let shareSheet = app.descendants(matching: .any)["ShareSheet.RemoteContainerView"].firstMatch
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 10))
        let close = app.buttons["header.closeButton"]
        if close.exists && close.isHittable { close.tap() }
        else { app.navigationBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.48)).tap() }
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: 10), app.debugDescription)

        let delete = app.buttons["Delete options"]
        if delete.exists {
            delete.tap()
            app.buttons["Delete original"].tap()
            let confirmation = app.staticTexts["Delete original?"]
            XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
            let cancel = app.alerts.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5)); cancel.tap()
            XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        }
        let gallery = app.buttons["Show in gallery"]
        gallery.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        XCTAssertTrue(tile.isHittable)
    }

    @MainActor func testGenericFilterTargets() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let port = ProcessInfo.processInfo.environment["HM_PHOTO_PORT"]!
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + port, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_ACCENT_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        defer { app.terminate() }
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMdemo'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let favorites = app.buttons["filter-favorite"], review = app.buttons["filter-review"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 10))
        for control in [favorites, review] {
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
            XCTAssertTrue(app.frame.contains(control.frame))
        }
        XCTAssertFalse(favorites.frame.intersects(review.frame))
        favorites.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)).tap()
        XCTAssertEqual(favorites.value as? String, "On")
        review.tap()
        app.buttons["Needs further review"].tap()
        XCTAssertEqual(review.value as? String, "Needs further review")
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.waitForExistence(timeout: 8))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "generic-filters"
        shot.lifetime = .keepAlways
        add(shot)
        review.tap()
        app.buttons["All"].tap()
        XCTAssertEqual(review.value as? String, "All")
        favorites.tap()
        XCTAssertEqual(favorites.value as? String, "Off")
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.p2"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testSnapshotStorage() {
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let port = ProcessInfo.processInfo.environment["HM_PHOTO_PORT"]!
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + port, "-hmCacheProbe", "snapshot-storage"]
        app.launch()
        defer { app.terminate() }
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Cache check '")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        XCTAssertEqual(status.label, "Cache check passed")
    }

    @MainActor private func floatingGeometry(_ app: XCUIApplication) {
        let screen = app.windows.firstMatch.frame
        let home = app.buttons["HMC home"], options = app.buttons["photo-options"], select = app.buttons["photo-select"]
        let account = app.buttons["photo-account"], tools = app.buttons["photo-tools"]
        let title = app.staticTexts["photo-title"].firstMatch, search = app.buttons["photo-search"]
        for c in [home, options, select, account, tools, search] {
            XCTAssertTrue(c.isHittable, c.label)
            XCTAssertGreaterThanOrEqual(c.frame.width, 43.5, c.label)
            XCTAssertGreaterThanOrEqual(c.frame.height, 43.5, c.label)
            XCTAssertTrue(screen.contains(c.frame), c.label)
        }
        XCTAssertEqual(title.label, "HMFoto")
        // Tools stand on Search, apart from it.
        XCTAssertEqual(tools.frame.midX, search.frame.midX, accuracy: 1)
        XCTAssertLessThanOrEqual(tools.frame.maxY, search.frame.minY)
        // The mark, the app's name, the options, Select and the account, in that order and apart.
        let row = [home, title, options, select, account].map(\.frame)
        for i in 1..<row.count { XCTAssertGreaterThanOrEqual(row[i].minX, row[i - 1].maxX) }
        XCTAssertTrue(app.staticTexts["photo-date"].exists)
        XCTAssertEqual(app.segmentedControls.count, 0)
        XCTAssertFalse(app.textFields["photo-search-field"].exists)
        let viewport = app.descendants(matching: .any)["hm.gallery.viewport"].firstMatch.frame
        XCTAssertEqual(viewport.minY, screen.minY, accuracy: 1)
        XCTAssertEqual(viewport.maxY, screen.maxY, accuracy: 1)
        XCTAssertEqual(viewport.width, screen.width, accuracy: 1)
        // At rest the newest picture is clear of the header.
        XCTAssertGreaterThanOrEqual(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.frame.minY, home.frame.maxY)
        for name in [noun, "Places"] {
            XCTAssertTrue(section(app, name).isHittable, name)
            XCTAssertGreaterThanOrEqual(section(app, name).frame.height, 41.5)
            XCTAssertLessThanOrEqual(section(app, name).frame.maxX, search.frame.minX)
        }
        XCTAssertTrue(section(app, noun).isSelected)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor func testCompactControlsAndViewport() {
        let app = openPhotos(); defer { app.terminate() }
        floatingGeometry(app)
        XCTAssertFalse(app.staticTexts["January 2026"].exists)
        option(app, "Headings", "By month")
        XCTAssertTrue(app.staticTexts["January 2026"].waitForExistence(timeout: 5), app.debugDescription)
        section(app, "Places").tap()
        XCTAssertFalse(app.buttons["photo-search"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["hm.navigation.map"].firstMatch.waitForExistence(timeout: 10))
        // Map-only Places (0.99.0, hmobile#268): the pins, no place list; the map fills the
        // whole screen under the bars (hmobile#270).
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label ENDSWITH ' items'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented place'")).firstMatch.exists)
        let map = app.maps.firstMatch.frame, window = app.windows.firstMatch.frame
        XCTAssertEqual(map.minY, window.minY, accuracy: 1)
        XCTAssertEqual(map.maxY, window.maxY, accuracy: 1)
        let full = XCTAttachment(screenshot: app.screenshot()); full.name = "places-full-screen"; full.lifetime = .keepAlways; add(full)
        // Pins are selected by the map, not a Button (a Button took a pinch's finger; checked
        // by hand with a two-finger path, XCTest's pinch starts both fingers on the pin and
        // passed either way). A tap on any cluster opens its whole list, never a zoom.
        app.buttons.matching(NSPredicate(format: "label ENDSWITH ' items'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        section(app, noun).tap()
        // A second visit draws the kept index and asks with its tag (the probe sees the 304).
        section(app, "Places").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label ENDSWITH ' items'")).firstMatch.waitForExistence(timeout: 3))
        section(app, noun).tap()
        XCTAssertTrue(app.buttons["photo-search"].waitForExistence(timeout: 5))
    }
    @MainActor func testSearchFavoriteSelectionAndViewer() {
        let app = openPhotos(); defer { app.terminate() }
        app.buttons["photo-search"].tap()
        let field = app.textFields["photo-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText("Pattern 1\n")
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.waitForExistence(timeout: 10))
        app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.pinch.viewer"].firstMatch.waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Pattern 1")
        app.buttons["photo-search-clear"].tap()
        XCTAssertEqual(field.value as? String, "Search " + noun.lowercased())
        app.buttons["photo-search-close"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        option(app, "Favorites only")
        let third = app.descendants(matching: .any)["hm.gallery.item.p3"].firstMatch
        XCTAssertTrue(third.waitForExistence(timeout: 10))
        let absent = app.descendants(matching: .any)["hm.gallery.item.p2"].firstMatch
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: absent)], timeout: 10), .completed)
        app.buttons["photo-select"].tap()
        app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForExistence(timeout: 5))
        app.buttons["photo-select"].tap()
        XCTAssertFalse(app.staticTexts["1 selected"].exists)
        app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hm.pinch.viewer"].firstMatch.waitForExistence(timeout: 10))
    }
    /// Several photos: every action is in reach, none lies on another, and Share gets a file for
    /// each (hmobile#523).
    @MainActor func testSeveralPhotos() {
        let app = openPhotos(); defer { app.terminate() }
        app.buttons["photo-select"].tap()
        for id in ["p1", "p2"] { app.descendants(matching: .any)["hm.gallery.item." + id].firstMatch.tap() }
        XCTAssertTrue(app.staticTexts["2 selected"].waitForExistence(timeout: 5))
        let share = app.buttons["photo-select-share"], more = app.buttons["photo-select-more"]
        XCTAssertTrue(share.isHittable); XCTAssertTrue(more.isHittable)
        let names = ["Change date", "Add to album", "Album from selection", "Edit", "Report a problem", "Describe"]
        let words = names.map { app.buttons[$0] }.filter(\.exists)
        XCTAssertFalse(words.isEmpty)
        let row = ([share] + words + [more, app.buttons["Delete"]]).map(\.frame)
        for (a, b) in zip(row, row.dropFirst()) { XCTAssertLessThanOrEqual(a.maxX, b.minX, "\(row)") }
        XCTAssertLessThanOrEqual(row.last!.maxX, app.frame.maxX)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "several"; shot.lifetime = .keepAlways; add(shot)
        more.tap()
        for n in names.dropFirst(words.count) { XCTAssertTrue(app.buttons[n].waitForExistence(timeout: 5), n) }
        app.buttons["Add to album"].tap()
        XCTAssertTrue(app.textFields["admin-field-title"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(share.waitForExistence(timeout: 5)); share.tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 15), app.debugDescription)
        // The sheet itself, drawn and usable, and its own words for what it holds.
        let copy = app.cells["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 15), app.debugDescription)
        let holds = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES '2 (Images|Photos|Documents|Items).*'")).firstMatch
        let seen = holds.waitForExistence(timeout: 10)
        let open = XCTAttachment(screenshot: app.screenshot()); open.name = "several-share"; open.lifetime = .keepAlways; add(open)
        XCTAssertTrue(seen, app.debugDescription)
        XCTAssertTrue(copy.isHittable)
        copy.tap()
        // Taken by something: select mode is over.
        XCTAssertTrue(app.staticTexts["2 selected"].waitForNonExistence(timeout: 10))
    }
    /// One grid for every section: the same control is at the same place in each, and each has
    /// the control it needs above Search (hmobile#466).
    @MainActor func testSectionsShareOneGrid() throws {
        let app = openPhotos(); defer { app.terminate() }
        func shot(_ name: String) {
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        }
        let ids = ["HMC home", "photo-title", "photo-account", "photo-select", "photo-search", "photo-section-place"]
        func frames() -> [String: CGRect] {
            Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                let e = app.descendants(matching: .any)[id].firstMatch
                return e.exists ? (id, e.frame) : nil
            })
        }
        let photos = frames(), corner = app.buttons["photo-tools"].frame
        XCTAssertEqual(photos.count, ids.count)
        func same(_ expected: [String]) {
            let now = frames()
            XCTAssertEqual(Set(now.keys), Set(expected))
            for (id, f) in now {
                XCTAssertEqual(f.minX, photos[id]!.minX, accuracy: 1, id); XCTAssertEqual(f.minY, photos[id]!.minY, accuracy: 1, id)
            }
        }
        // A shelf is chosen in the options, one at a time, and the button says so.
        option(app, "Food")
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["photo-options"].value as? String, "Filtered")
        option(app, "Food")
        XCTAssertTrue(app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch.waitForExistence(timeout: 5))

        section(app, "Albums").tap()
        let create = app.buttons["photo-create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(create.frame.midX, corner.midX, accuracy: 1); XCTAssertEqual(create.frame.midY, corner.midY, accuracy: 1)
        same(ids); shot("albums")
        let one = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Invented album 1'")).firstMatch
        let two = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Invented album 2'")).firstMatch
        app.buttons["photo-search"].tap()
        let field = app.textFields["photo-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.typeText("ALBUM 2")
        XCTAssertTrue(one.waitForNonExistence(timeout: 5)); XCTAssertTrue(two.exists)
        app.buttons["photo-search-close"].tap()
        XCTAssertTrue(one.waitForExistence(timeout: 5))
        app.buttons["photo-select"].tap(); one.tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["Rename"].isEnabled)
        shot("albums-select")
        app.buttons["photo-select"].tap()

        section(app, "Places").tap()
        let locate = app.buttons["photo-locate"]
        XCTAssertTrue(locate.waitForExistence(timeout: 10))
        XCTAssertEqual(locate.frame.midX, corner.midX, accuracy: 1); XCTAssertEqual(locate.frame.midY, corner.midY, accuracy: 1)
        same(["HMC home", "photo-title", "photo-account", "photo-section-place"])
    }
    /// Scrolling down leaves the date and Search; scrolling up brings the sections back; the
    /// swipe from the edge still goes home (hmobile#466).
    @MainActor func testBarsStepAsideWhileScrolling() throws {
        let app = openPhotos(); defer { app.terminate() }
        let viewport = app.descendants(matching: .any)["hm.gallery.viewport"].firstMatch
        let title = app.staticTexts["photo-title"].firstMatch, places = section(app, "Places")
        viewport.swipeUp()
        XCTAssertTrue(places.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(title.exists)
        XCTAssertTrue(app.buttons["photo-search"].isHittable)
        XCTAssertTrue(app.staticTexts["photo-date"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "scrolled"; shot.lifetime = .keepAlways; add(shot)
        let from = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        from.press(forDuration: 0.05, thenDragTo: viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        XCTAssertTrue(places.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.buttons["Settings menu"].waitForExistence(timeout: 5), app.debugDescription)
    }
    @MainActor func testLargeTextControls() {
        let app = openPhotos(large: true); defer { app.terminate() }
        floatingGeometry(app)
    }
    @MainActor func testDateDirectionPaging() throws {
        guard ProcessInfo.processInfo.environment["HM_DATE_ORDER"] == "1" else {
            throw XCTSkip("Requires the declared date-order fixture")
        }
        let app = openPhotos(); defer { app.terminate() }
        let date = app.staticTexts["photo-date"]
        XCTAssertEqual(date.label, "12 Jan 2026")
        option(app, "Order", "Oldest first")
        let first = app.descendants(matching: .any)["hm.gallery.item.p1"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == '1 Jan 2026'"), object: date)], timeout: 5), .completed)
        let beyond = app.descendants(matching: .any)["hm.gallery.item.p8"].firstMatch
        for _ in 0..<5 {
            if beyond.exists && beyond.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(beyond.isHittable, app.debugDescription)
        option(app, "Order", "Newest first")
        let newest = app.descendants(matching: .any)["hm.gallery.item.p12"].firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 10))
        option(app, "Order", "Oldest first")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        // Collection albums have a separate screen. The compact photograph
        // toolbar intentionally does not display legacy inline album choices.
        XCTAssertFalse(app.buttons["Invented album"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
    }
}
