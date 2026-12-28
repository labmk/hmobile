import UIKit
import XCTest

final class NativeDetailChecks: XCTestCase {
    let environment = ProcessInfo.processInfo.environment

    @MainActor private func launch(carried: Bool = false, extra: [String] = []) async throws -> XCUIApplication {
        continueAfterFailure = false
        let address = try XCTUnwrap(environment["HM_DETAIL_ADDRESS"])
        let origin = (environment["HM_DETAIL_LOCAL"] == "1" ? "http://" : "https://") + address
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-AppleLocale", "en_US"]
        app.launchArguments += extra
        if carried { app.launchArguments.append("-hmCarriedProbe") }
        if environment["HM_DETAIL_LARGE"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        let bridge = environment["HM_DETAIL_LOGIN_BRIDGE"]
        if bridge == nil {
            app.launchArguments += ["-hmSignIn", "alice:alice-pass"]
        }
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if let bridge, let url = URL(string: "http://" + bridge) {
            let (data, reply) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200)
            let login = try JSONDecoder().decode([String: String].self, from: data)
            let username = app.textFields["Username"]
            XCTAssertTrue(username.waitForExistence(timeout: 12))
            username.tap()
            username.typeText(try XCTUnwrap(login["user"]))
            let passphrase = app.secureTextFields["sign-in-passphrase"]
            passphrase.tap()
            defer { UIPasteboard.general.items = [] }
            UIPasteboard.general.setItems([["public.utf8-plain-text": try XCTUnwrap(login["passphrase"])]],
                                          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
            passphrase.press(forDuration: 0.9)
            let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Paste'")).firstMatch
            XCTAssertTrue(paste.waitForExistence(timeout: 8))
            paste.tap()
            let allowPaste = springboard.alerts.buttons["Allow Paste"]
            if allowPaste.waitForExistence(timeout: 2), allowPaste.isHittable { allowPaste.tap() }
            UIPasteboard.general.items = []
            app.buttons["Sign in"].tap()
        }

        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 35))
        XCTAssertEqual(uploads.label, "Uploads, off")
        let notNow = app.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 2), notNow.isHittable { notNow.tap() }
        else if springboard.buttons["Not Now"].isHittable { springboard.buttons["Not Now"].tap() }
        if !uploads.isHittable, !app.navigationBars.buttons["Home"].isHittable, bridge != nil {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.31, dy: 0.626)).tap()
        }
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3), deny.isHittable { deny.tap() }
        let lobby = app.navigationBars.buttons["Home"].firstMatch
        if lobby.isHittable { lobby.tap() }
        return app
    }

    @MainActor private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, element.identifier)
    }

    private func identifier(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor func testFinance() async throws {
        let app = try await launch()
        let finance = app.buttons["hm.home.app.hmfin"]
        reach(finance, in: app)
        finance.tap()
        let month = app.staticTexts["2026-10"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 16))
        month.tap()
        let income = identifier("hm.fin.drill.in", in: app)
        XCTAssertTrue(income.waitForExistence(timeout: 12))
        let figures = app.debugDescription
        XCTAssertTrue(figures.contains("3,200.00") || figures.contains("3200.00"), income.label)
        income.tap()
        if environment["HM_DETAIL_FALLBACK"] == "1" {
            let search = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "bookings")).firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 25))
            app.navigationBars.buttons["Back"].firstMatch.tap()
            XCTAssertTrue(income.waitForExistence(timeout: 12))
            return
        }

        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'hm.fin.booking.'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        first.tap()
        XCTAssertTrue(identifier("hm.field.amount", in: app).waitForExistence(timeout: 15))
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(income.waitForExistence(timeout: 10))

        let group = identifier("hm.fin.drill.out_living", in: app)
        reach(group, in: app)
        group.tap()
        let groupBooking = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'hm.fin.booking.'")).firstMatch
        XCTAssertTrue(groupBooking.waitForExistence(timeout: 10))
        if environment["HM_DETAIL_LOCAL"] == "1" {
            let more = identifier("hm.related.more", in: app)
            reach(more, in: app)
            more.tap()
            let last = identifier("hm.fin.booking.living-7", in: app)
            reach(last, in: app)
            XCTAssertTrue(last.waitForExistence(timeout: 10))
        }

        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        let net = identifier("hm.fin.month.net_end", in: app)
        reach(net, in: app)
        XCTAssertEqual(net.value as? String, "Unavailable")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(month.waitForExistence(timeout: 10))
    }

    /// Documents and Watch at HMFin's root, and a booking's category, online and from the carried copy.
    @MainActor func testFinanceRecords() async throws {
        let carried = environment["HM_DETAIL_CARRIED"] == "1"
        let app = try await launch(carried: carried)
        defer { app.terminate() }
        let finance = app.buttons[carried ? "hm.home.app.demo" : "hm.home.app.hmfin"]
        func open() { reach(finance, in: app); finance.tap() }
        func back() { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        func shot(_ name: String) {
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = name; picture.lifetime = .keepAlways
            add(picture)
        }
        func signal(_ path: String) async throws {
            let address = try XCTUnwrap(environment["HM_DETAIL_ADDRESS"])
            let (_, reply) = try await URLSession.shared.data(from: XCTUnwrap(URL(string: "http://\(address)/__fin/\(path)")))
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200, path)
        }
        func text(_ part: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
        }
        func changeCategory(_ booking: String) {
            let row = identifier("hm.fin.booking." + booking, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 12))
            row.tap()
            XCTAssertTrue(identifier("hm.field.amount", in: app).waitForExistence(timeout: 12))
            XCTAssertFalse(app.buttons["Share"].exists, "Finance records stay out of the share sheet")
            app.buttons["Change category"].tap()
            let choice = app.descendants(matching: .any).matching(NSPredicate(
                format: "label BEGINSWITH 'Category' AND (elementType == 9 OR elementType == 39)")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
            choice.tap()
            let food = app.buttons["Fixture Food"].firstMatch
            XCTAssertTrue(food.waitForExistence(timeout: 8))
            food.tap()
            app.buttons["Save"].tap()
            XCTAssertTrue(text("Fixture Food").waitForExistence(timeout: 12))
            XCTAssertTrue(app.buttons["Change category"].waitForExistence(timeout: 8))
        }

        open()
        let month = app.staticTexts["2026-10"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Bookings"].exists)

        app.buttons["photo-section-papers"].tap()
        let notice = text("Fixture notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 12))
        XCTAssertTrue(text("Tax notice").exists)
        XCTAssertTrue(text("Proposed").exists)
        app.buttons["photo-tools"].tap()
        XCTAssertTrue(app.buttons["New document"].waitForExistence(timeout: 5), app.debugDescription)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        shot("documents")
        notice.tap()
        let amount = identifier("hm.field.amount", in: app)
        XCTAssertTrue(amount.waitForExistence(timeout: 12))
        XCTAssertTrue(app.debugDescription.contains("CHF"), "An amount keeps its own currency")
        XCTAssertTrue(app.buttons["hm.detail.delete"].exists)
        shot("document")
        back()

        app.buttons["photo-section-invest"].tap()
        let note = text("Fixture rate change")
        XCTAssertTrue(note.waitForExistence(timeout: 12))
        shot("watch")
        note.tap()
        XCTAssertTrue(text("example.org").waitForExistence(timeout: 12))
        XCTAssertTrue(identifier("hm.field.topic", in: app).exists)
        shot("watch-note")

        // The category moves the booking out of the group it was opened from, and the month follows.
        back()
        app.buttons["photo-section-accounts"].tap()
        XCTAssertTrue(month.waitForExistence(timeout: 12))
        month.tap()
        let living = identifier("hm.fin.drill.out_living", in: app)
        reach(living, in: app)
        living.tap()
        changeCategory("living-1")
        shot("booking")
        back()
        XCTAssertTrue(identifier("hm.fin.booking.living-2", in: app).waitForExistence(timeout: 12))
        XCTAssertTrue(identifier("hm.fin.booking.living-1", in: app).waitForNonExistence(timeout: 12))
        back()
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS '6.00'"),
                                              object: identifier("hm.fin.month.out_living", in: app))
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 12), .completed)
        back()

        app.buttons["photo-section-invest"].tap()
        XCTAssertTrue(note.waitForExistence(timeout: 12))
        note.tap()
        let delete = app.buttons["Delete"].firstMatch // the DEBUG viewer probe renames a single page's bar
        XCTAssertTrue(delete.waitForExistence(timeout: 12))
        delete.tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(delete.waitForNonExistence(timeout: 12))
        XCTAssertTrue(note.waitForNonExistence(timeout: 12))
        guard carried else { return }

        app.buttons["photo-account"].tap()
        let offline = app.buttons["hm.offline.settings"]
        XCTAssertTrue(offline.waitForExistence(timeout: 8))
        offline.tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 25))
        app.terminate()
        try await signal("offline")
        app.launchArguments.removeAll { $0 == "-hmSignIn" || $0 == "alice:alice-pass" }
        app.launch()
        XCTAssertTrue(finance.waitForExistence(timeout: 22))
        open()
        app.buttons["photo-section-papers"].tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "Documents list from the carried copy")
        app.buttons["photo-section-accounts"].tap()
        XCTAssertTrue(month.waitForExistence(timeout: 12))
        month.tap()
        reach(living, in: app)
        living.tap()
        changeCategory("living-2")
        shot("booking-offline")
        app.terminate()
        try await signal("online")
        app.launch()
        XCTAssertTrue(finance.waitForExistence(timeout: 22))
        try await signal("sent")
    }

    /// A document picked from Files is staged and becomes an item of the list.
    @MainActor func testFinanceNewDocument() async throws {
        let app = try await launch(carried: true)
        defer { app.terminate() }
        let finance = app.buttons["hm.home.app.demo"]
        reach(finance, in: app)
        finance.tap()
        XCTAssertTrue(app.staticTexts["2026-10"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["photo-section-papers"].tap()
        app.buttons["photo-tools"].tap(); app.buttons["New document"].tap()
        let pick = app.buttons["admin-field-file"].firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 8))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: pick)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        pick.tap()
        if app.buttons["Browse"].waitForExistence(timeout: 3) { app.buttons["Browse"].tap() }
        let local = app.cells["DOC.sidebar.item.On My iPhone"]
        if local.waitForExistence(timeout: 3) { local.tap() }
        let file = app.cells.matching(identifier: "hm-fixture, pdf").firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
        file.tap()
        let openFile = app.buttons["Open"].firstMatch
        if openFile.waitForExistence(timeout: 3), openFile.isHittable { openFile.tap() }
        XCTAssertTrue(app.buttons["Remove"].waitForExistence(timeout: 12))
        app.buttons["Save"].tap()
        XCTAssertTrue(pick.waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'hm-fixture.pdf'")).firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testNews() async throws {
        let app = try await launch()
        let news = app.buttons["hm.home.app.hmnews"]
        reach(news, in: app)
        news.tap()
        let harbour = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Harbour'")).firstMatch
        XCTAssertTrue(harbour.waitForExistence(timeout: 20))
        let harbourSources = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sources for ' AND label CONTAINS[c] 'Harbour'")).firstMatch
        reach(harbourSources, in: app)
        harbourSources.tap()
        let digest = identifier("hm.news.digest", in: app)
        XCTAssertTrue(digest.waitForExistence(timeout: 12))
        XCTAssertTrue(app.debugDescription.contains("Digest (machine-written)"))

        if environment["HM_DETAIL_FALLBACK"] == "1" {
            reach(identifier("hm.news.first-source", in: app), in: app)
            let mounted = identifier("hm.news.mounted-topic", in: app)
            reach(mounted, in: app)
            mounted.tap()
            XCTAssertTrue(app.webViews.staticTexts["Fixture mounted topic"].waitForExistence(timeout: 15))
            return
        }

        let more = identifier("hm.related.more", in: app)
        reach(more, in: app)
        more.tap()
        let article = identifier("hm.news.article.6", in: app)
        reach(article, in: app)
        XCTAssertTrue(article.waitForExistence(timeout: 12))
        article.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
        let welcome = safari.buttons["Continue"].firstMatch
        if welcome.isHittable { welcome.tap() }
        let browse = safari.buttons["Start Browsing"].firstMatch
        if browse.isHittable { browse.tap() }
        let address = safari.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'URL' OR label == 'Address' OR label == 'Address and Search'"
        )).firstMatch
        if address.waitForExistence(timeout: 8), address.isHittable { address.tap() }
        let url = "https://example.com/hmnews-fixture/harbour/6"
        let publisher = safari.descendants(matching: .any).matching(NSPredicate(
            format: "value CONTAINS %@ OR label CONTAINS %@", url, url
        )).firstMatch
        XCTAssertTrue(publisher.waitForExistence(timeout: 15), "Safari should show the selected article URL")

        app.activate()
        XCTAssertTrue(article.waitForExistence(timeout: 12))
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(harbour.waitForExistence(timeout: 12))
        let orchard = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Orchard'")).firstMatch
        reach(orchard, in: app)
        let orchardSources = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sources for ' AND label CONTAINS[c] 'Orchard'")).firstMatch
        reach(orchardSources, in: app)
        orchardSources.tap()
        let source = identifier("hm.news.article.10", in: app)
        reach(source, in: app)
        XCTAssertFalse(digest.exists)
    }

    @MainActor func testNewsArticleAndSearch() async throws {
        let app = try await launch()
        defer { app.terminate() }
        let news = app.buttons["hm.home.app.hmnews"]
        reach(news, in: app)
        news.tap()
        let harbour = app.buttons["Harbour"]
        XCTAssertTrue(harbour.waitForExistence(timeout: 12))
        harbour.tap()
        let invalid = identifier("hm.news.topic.1-1", in: app)
        XCTAssertTrue(invalid.waitForExistence(timeout: 12))
        invalid.tap()
        let digest = identifier("hm.news.digest", in: app)
        XCTAssertTrue(digest.waitForExistence(timeout: 12), "An invalid publisher link opens the topic")
        let page = XCTAttachment(screenshot: app.screenshot()); page.name = "story-page"; page.lifetime = .keepAlways; add(page)
        app.navigationBars.firstMatch.buttons.firstMatch.tap()

        let row = identifier("hm.news.topic.1-8", in: app)
        reach(row, in: app)
        let before = row.frame.minY
        row.tap()
        let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Done"])).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 15), "The first tap presents the publisher in Safari")
        let address = try XCTUnwrap(environment["HM_DETAIL_ADDRESS"])
        let ready = try XCTUnwrap(URL(string: "http://" + address + "/__news/publisher-ready"))
        let (_, reply) = try await URLSession.shared.data(from: ready)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200, "The publisher received the direct request")
        let read = try XCTUnwrap(URL(string: "http://" + address + "/__news/read-sent"))
        let (_, mark) = try await URLSession.shared.data(from: read)
        XCTAssertEqual((mark as? HTTPURLResponse)?.statusCode, 200, "Opening the publisher marked the topic read")
        close.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        XCTAssertTrue(row.isHittable)
        XCTAssertEqual(row.frame.minY, before, accuracy: 10)

        row.press(forDuration: 0.6)
        let topic = app.buttons["Topic and sources"]
        XCTAssertTrue(topic.waitForExistence(timeout: 5))
        topic.tap()
        XCTAssertTrue(app.staticTexts["Harbour story 8"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Harbour story 8"].exists, "The headline stands on the page, once")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertEqual(row.frame.minY, before, accuracy: 10)

        app.buttons["photo-search"].tap()
        let field = app.textFields["photo-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("cafe")
        app.keyboards.buttons["Search"].firstMatch.tap()
        XCTAssertTrue(identifier("hm.news.topic.1-1", in: app).waitForExistence(timeout: 15))
        XCTAssertFalse(identifier("hm.news.topic.2-1", in: app).exists)
        app.buttons["hm.news.sources.1-1"].tap()
        XCTAssertTrue(digest.waitForExistence(timeout: 10))
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        let allNews = app.switches["hm.news.search-all"]
        allNews.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(allNews.value as? String, "1")
        XCTAssertTrue(identifier("hm.news.topic.2-1", in: app).waitForExistence(timeout: 15))
        app.buttons["photo-search-close"].tap()
        XCTAssertTrue(harbour.isSelected)
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        XCTAssertEqual(row.frame.minY, before, accuracy: 10)
    }

    @MainActor func testNewsThreads() async throws {
        let app = try await launch()
        let news = app.buttons["hm.home.app.hmnews"]
        reach(news, in: app)
        news.tap()

        let tabs = app.scrollViews["hm.subjects"]
        let now = app.buttons["Now"]
        let harbour = app.buttons["Harbour"]
        func row(_ id: String) -> XCUIElement { identifier("hm.news.topic." + id, in: app) }
        let first = row("1-1")
        let other = row("2-1")
        let bulletin = row("now")
        XCTAssertTrue(now.waitForExistence(timeout: 15))
        XCTAssertTrue(now.isSelected)
        XCTAssertTrue(bulletin.waitForExistence(timeout: 15))
        XCTAssertTrue(harbour.waitForExistence(timeout: 15))
        if !harbour.isHittable { tabs.swipeLeft() }
        harbour.tap()
        XCTAssertTrue(bulletin.waitForNonExistence(timeout: 15))
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        XCTAssertTrue(harbour.isSelected)

        let stories = (2...20).map { row("1-\($0)") }
        for _ in 0..<4 {
            if !first.isHittable, stories.contains(where: { $0.isHittable }) { break }
            app.swipeUp()
        }
        XCTAssertFalse(first.isHittable)
        let anchor = try XCTUnwrap(stories.first { $0.isHittable })
        let offset = anchor.frame.minY

        app.swipeLeft()
        XCTAssertTrue(other.waitForExistence(timeout: 15))
        XCTAssertTrue(other.isHittable)
        app.swipeRight()
        XCTAssertTrue(anchor.waitForExistence(timeout: 15))
        XCTAssertTrue(anchor.isHittable)
        XCTAssertEqual(anchor.frame.minY, offset, accuracy: 10)

        app.buttons["photo-section-follow"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Fixture thread editor"].waitForExistence(timeout: 15))
        app.buttons["photo-section-topic"].tap()
        XCTAssertTrue(anchor.waitForExistence(timeout: 10))
        XCTAssertTrue(anchor.isHittable)
    }

    @MainActor func testCarriedNewsThreads() async throws {
        let app = try await launch(carried: true)
        let news = app.buttons["hm.home.app.demo"]
        reach(news, in: app)
        news.tap()

        let latest = app.buttons["Latest"]
        let harbour = app.buttons["Harbour"]
        let orchard = app.buttons["Orchard"]
        func row(_ id: String) -> XCUIElement { identifier("hm.news.topic." + id, in: app) }
        let bulletin = row("now")
        XCTAssertTrue(bulletin.waitForExistence(timeout: 20))
        XCTAssertTrue(harbour.waitForExistence(timeout: 20))
        XCTAssertEqual(harbour.value as? String, "3 new")
        XCTAssertEqual(orchard.value as? String, "1 new")
        let latestCleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "5 new"), object: latest)
        XCTAssertEqual(XCTWaiter.wait(for: [latestCleared], timeout: 10), .completed)
        harbour.tap()
        XCTAssertTrue(row("1-1").waitForExistence(timeout: 12))
        XCTAssertTrue(bulletin.waitForNonExistence(timeout: 5))
        let harbourCleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "3 new"), object: harbour)
        XCTAssertEqual(XCTWaiter.wait(for: [harbourCleared], timeout: 10), .completed)
        XCTAssertEqual(orchard.value as? String, "1 new")

        app.buttons["photo-account"].tap()
        let offline = app.buttons["hm.offline.settings"]
        XCTAssertTrue(offline.waitForExistence(timeout: 8))
        offline.tap()
        XCTAssertTrue(app.staticTexts["Last synced"].waitForExistence(timeout: 25))
        app.terminate()
        let address = try XCTUnwrap(environment["HM_DETAIL_ADDRESS"])
        let url = try XCTUnwrap(URL(string: "http://" + address + "/__news/offline"))
        let (_, reply) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200)

        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmcOrigin", "http://" + address, "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(news.waitForExistence(timeout: 22))
        news.tap()
        XCTAssertTrue(bulletin.waitForExistence(timeout: 25))
        XCTAssertTrue(harbour.waitForExistence(timeout: 25))
        XCTAssertLessThan(harbour.frame.minX, orchard.frame.minX)
        XCTAssertNotEqual(orchard.value as? String, "1 new")
        harbour.tap()
        XCTAssertTrue(row("1-1").waitForExistence(timeout: 15))
        XCTAssertFalse(bulletin.exists)
        XCTAssertFalse(row("2-1").exists)
        orchard.tap()
        XCTAssertTrue(row("2-1").waitForExistence(timeout: 15))
        XCTAssertFalse(row("1-1").exists)
        identifier("hm.news.topic.2-1", in: app).tap()
        let digest = identifier("hm.news.digest", in: app)
        XCTAssertTrue(digest.waitForExistence(timeout: 12), "A carried topic opens its digest offline")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        app.buttons["photo-search"].tap()
        let field = app.textFields["photo-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.typeText("cafe")
        app.keyboards.buttons["Search"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["hm.news.search-downloaded"].exists)
        XCTAssertTrue(identifier("hm.news.topic.2-1", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(identifier("hm.news.topic.1-1", in: app).exists)
        XCTAssertFalse(identifier("hm.news.topic.2-2", in: app).exists)
        let allNews = app.switches["hm.news.search-all"]
        allNews.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(allNews.value as? String, "1")
        XCTAssertTrue(identifier("hm.news.topic.1-1", in: app).waitForExistence(timeout: 10))

        // Reconnect only after the offline reader and its process have gone away.
        // The next launch must send the stored operation without another headline tap.
        app.terminate()
        let online = try XCTUnwrap(URL(string: "http://" + address + "/__news/online"))
        let (_, reconnected) = try await URLSession.shared.data(from: online)
        XCTAssertEqual((reconnected as? HTTPURLResponse)?.statusCode, 200)
        app.launch()
        XCTAssertTrue(news.waitForExistence(timeout: 22))
        let read = try XCTUnwrap(URL(string: "http://" + address + "/__news/read-sent"))
        let (_, replay) = try await URLSession.shared.data(from: read)
        XCTAssertEqual((replay as? HTTPURLResponse)?.statusCode, 200, "The queued read replayed after relaunch")
    }

    @MainActor func testSlideSelection() async throws {
        let app = try await launch(extra: [
            "-hmPinchGalleryKey", "grid.demo.photo", "-hmPinchInitialColumns", "3",
            "-layout.demo.photo", "gallery", "-grid.demo.photo.group", "none"
        ])
        defer { app.terminate() }
        let demo = app.buttons["hm.home.app.demo"]
        reach(demo, in: app)
        demo.tap()
        let first = app.buttons["hm.gallery.item.p1"]
        let second = app.buttons["hm.gallery.item.p2"]
        let third = app.buttons["hm.gallery.item.p3"]
        let fourth = app.buttons["hm.gallery.item.p4"]
        XCTAssertTrue(first.waitForExistence(timeout: 12))

        func center(_ element: XCUIElement) -> CGPoint {
            CGPoint(x: element.frame.midX, y: element.frame.midY)
        }
        func trace(_ points: [CGPoint], hold: Double = 0) throws {
            var error: NSError?
            XCTAssertTrue(HMDragPath(points.map { NSValue(cgPoint: $0) }, hold, &error), error?.localizedDescription ?? "")
        }
        func count(_ value: Int) -> XCUIElement { app.staticTexts["\(value) selected"] }

        app.buttons["Select"].tap()
        XCTAssertTrue(count(0).waitForExistence(timeout: 8))
        second.tap()
        fourth.tap()
        XCTAssertTrue(count(2).waitForExistence(timeout: 6))
        func dragAcross() {
            first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: third.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        }
        dragAcross()
        XCTAssertTrue(count(4).waitForExistence(timeout: 8), app.debugDescription)
        dragAcross()
        XCTAssertTrue(count(1).waitForExistence(timeout: 8), app.debugDescription)
        second.tap()
        try trace([center(first), center(third), center(second)])
        XCTAssertTrue(count(3).waitForExistence(timeout: 8))
        XCTAssertTrue(first.isSelected && second.isSelected && fourth.isSelected)
        XCTAssertFalse(third.isSelected)

        try trace([center(first), center(third)])
        XCTAssertTrue(count(1).waitForExistence(timeout: 8))
        XCTAssertTrue(fourth.isSelected)
        XCTAssertFalse(first.isSelected || second.isSelected || third.isSelected)
        let probe = app.staticTexts["hm.pinch.probe"]
        func galleryState() -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(probe.label.utf8))) as? [String: Any] ?? [:]
        }
        let offset = try XCTUnwrap(galleryState()["scrollOffsetY"] as? Double)
        let bounds = try XCTUnwrap(galleryState()["viewportFrame"] as? [Double])
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bounds[0] + bounds[2] * 0.53, dy: bounds[1] + bounds[3] * 0.78))
        let stop = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bounds[0] + bounds[2] * 0.53, dy: bounds[1] + bounds[3] * 0.30))
        start.press(forDuration: 0.08, thenDragTo: stop)
        let offsetAfter = try XCTUnwrap(galleryState()["scrollOffsetY"] as? Double)
        XCTAssertGreaterThan(offsetAfter, offset + 12, "Gallery scroll offset \(offset) → \(offsetAfter), viewport \(bounds)")
        XCTAssertTrue(count(1).exists)
        stop.press(forDuration: 0.08, thenDragTo: start)
        let returned = NSPredicate { _, _ in fourth.isHittable }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: returned, object: fourth)], timeout: 8), .completed)

        let before = fourth.frame
        var error: NSError?
        XCTAssertTrue(HMPinchAt(center(fourth), 30, 1.6, &error), error?.localizedDescription ?? "")
        let wider = NSPredicate { _, _ in fourth.frame.width > before.width * 1.25 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: wider, object: fourth)], timeout: 8), .completed)
        XCTAssertTrue(count(1).exists)

        app.buttons["Done"].tap()
        app.buttons.matching(NSPredicate(format: "label ==[c] 'list'")).firstMatch.tap()
        let list = identifier("hm.entity.list.active", in: app)
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        app.buttons["Select"].tap()
        let row1 = app.buttons["hm.list.selection.p1"]
        let row3 = app.buttons["hm.list.selection.p3"]
        XCTAssertTrue(row1.waitForExistence(timeout: 10))
        XCTAssertTrue(row3.exists)
        func checkPoint(_ row: XCUIElement) -> CGPoint {
            let icon = row.images.matching(NSPredicate(format: "identifier IN %@", ["circle", "checkmark.circle.fill"])).firstMatch
            return center(icon)
        }
        let one = checkPoint(row1), three = checkPoint(row3)
        let base = app.coordinate(withNormalizedOffset: .zero)
        base.withOffset(CGVector(dx: one.x, dy: one.y))
            .press(forDuration: 0.1, thenDragTo: base.withOffset(CGVector(dx: three.x, dy: three.y)))
        XCTAssertTrue(count(3).waitForExistence(timeout: 8))
        XCTAssertTrue(row1.isSelected && row3.isSelected)

        let edge = min(list.frame.maxY, count(3).frame.minY) - 18
        try trace([checkPoint(row1), CGPoint(x: checkPoint(row1).x, y: edge)], hold: 0.8)
        XCTAssertFalse(row1.isHittable)
        XCTAssertTrue(count(0).exists)
        list.swipeUp()
        XCTAssertTrue(count(0).exists)
        XCTAssertTrue(app.buttons["Done"].exists)
    }
}
