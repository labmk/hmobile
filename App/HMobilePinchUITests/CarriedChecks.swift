import XCTest

final class CarriedChecks: XCTestCase {
    @MainActor func testHomeCarriedFailureRecovery() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20))
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(complete)
        let tile = app.buttons["hm.home.app.hmtrip"]
        let unmarked = NSPredicate(format: "NOT (value CONTAINS 'Sync needs attention')")
        for attempt in 0..<2 {
            let before = try await control("state")["otherAppSyncsAfterFailure"] as? Int ?? 0
            _ = try await control("metadata-fail")
            if attempt == 0 { app.terminate(); app.launch() }
            else {
                let scroll = app.scrollViews.firstMatch
                scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.1, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
            }
            var otherFinished = false
            for _ in 0..<75 {
                let state = try await control("state")
                if (state["otherAppSyncsAfterFailure"] as? Int ?? 0) > before { otherFinished = true; break }
                try await Task.sleep(for: .milliseconds(200))
            }
            XCTAssertTrue(otherFinished)
            XCTAssertTrue(unmarked.evaluate(with: tile), app.debugDescription)
            XCTAssertFalse(app.staticTexts["hm.home.error"].exists)
            tile.tap()
            let status = app.buttons["hm.carried.quiet.hmtrip"]
            XCTAssertFalse(status.exists, app.debugDescription)
            XCTAssertFalse(app.staticTexts["hm.carried.error.hmtrip"].exists)
            _ = try await control("metadata-grant")
            _ = try await control("checkpoint-retry")
            let accountMenu = app.buttons.matching(NSPredicate(format: "label ENDSWITH ' menu'")).firstMatch
            accountMenu.tap()
            app.buttons["hm.offline.settings"].tap()
            let sync = app.buttons["hm.offline.sync"]
            XCTAssertTrue(sync.waitForExistence(timeout: 10))
            sync.tap()
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            XCTAssertFalse(status.exists, app.debugDescription)
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(tile.waitForExistence(timeout: 10))
        }
        let picture = XCTAttachment(screenshot: app.screenshot()); picture.name = "Carried recovery without relaunch"; picture.lifetime = .keepAlways; add(picture)
        // One dropped connection is retried silently on a fresh one: no mark (hmobile#252).
        _ = try await control("drop-once")
        let scroll = app.scrollViews.firstMatch
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.1, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
        let dropDeadline = Date().addingTimeInterval(30)
        var absorbed = false
        while Date() < dropDeadline {
            let state = try await control("state")
            if state["dropped"] as? Int == 1, (state["syncsAfterDrop"] as? Int ?? 0) > 0 { absorbed = true; break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(absorbed, "The dropped walk was retried")
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse((tile.value as? String ?? "").contains("Sync needs attention"), "A retried drop leaves no mark")
        try await assertWrites(0)
    }

    @MainActor func testPublishedTripRefresh() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20))
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete); openActionTrip(app)
        let booking = app.buttons["hm.trip.disclosure.r3"]
        for phase in ["one", "two"] {
            _ = try await control("remote-" + phase)
            openOfflineMode(app, title: "HMTrip")
            app.buttons["hm.offline.sync"].tap()
            app.navigationBars.firstMatch.buttons.firstMatch.tap()
            app.tripSection("timeline"); tapTripContent(booking, app)
            let title = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Remote booking " + phase), object: booking)
            XCTAssertEqual(XCTWaiter.wait(for: [title], timeout: 20), .completed, app.debugDescription)
            app.tripSection("docs")
            let note = app.buttons["hm.trip.note.n3"]
            tapTripContent(note, app, tap: false)
            let text = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Remote note " + phase), object: note)
            XCTAssertEqual(XCTWaiter.wait(for: [text], timeout: 20), .completed, app.debugDescription)
            tapTripContent(note, app)
            XCTAssertTrue(app.staticTexts["hm.field.body"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains("Remote note " + phase), app.debugDescription)
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        }
        app.terminate(); _ = try await control("offline"); app.launch(); openActionTrip(app)
        tapTripContent(booking, app)
        XCTAssertTrue(booking.label.contains("Remote booking two"), app.debugDescription)
        app.tripSection("docs")
        tapTripContent(app.buttons["hm.trip.note.n3"], app)
        XCTAssertTrue(app.staticTexts["hm.field.body"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains("Remote note two"), app.debugDescription)
        let final = XCTAttachment(screenshot: app.screenshot()); final.name = "carried-published-note-refresh"; final.lifetime = .keepAlways; add(final)
        try await assertWrites(0); _ = try await control("online")
    }

    @MainActor func testOfflineTripNoteManagement() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete)
        app.terminate(); _ = try await control("offline"); app.launch(); openActionTrip(app)
        app.tripSection("docs")
        tapTripContent(app.buttons["hm.trip.note.n3"], app)
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8)); edit.tap()
        replaceCarriedText(app, label: "Note", value: "Cancelled note change")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains("Invented retained note"), app.debugDescription)
        edit.tap(); replaceCarriedText(app, label: "Note", value: "Edited carried note")
        app.buttons["Save"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8)); app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        tapTripContent(app.buttons["hm.trip.note.n4"], app)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 8)); delete.tap(); cancelDelete(app)
        XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains("Invented removable note"), app.debugDescription)
        delete.tap(); app.alerts["Delete?"].buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["photo-title"].waitForExistence(timeout: 10), app.debugDescription)
        try await assertWrites(0)
        app.terminate(); app.launch(); openActionTrip(app)
        app.tripSection("docs")
        tapTripContent(app.buttons["hm.trip.note.n3"], app)
        XCTAssertTrue(app.staticTexts["hm.field.body"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains("Edited carried note"), app.debugDescription)
        let draft = XCTAttachment(screenshot: app.screenshot()); draft.name = "carried-note-edit"; draft.lifetime = .keepAlways; add(draft)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(app.buttons["hm.trip.note.n4"].exists)
        let pending = app.buttons["hm.carried.pending"]; pending.tap()
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap(); app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app); XCTAssertTrue(uncertain.waitForExistence(timeout: 15)); try await assertWrites(2) // The other note's delete does not wait for the edit, whose reply was lost
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap()
        settled(app, timeout: 30)
        try await assertWrites(2)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published)
        app.terminate(); _ = try await control("offline"); app.launch(); openActionTrip(app)
        app.tripSection("docs")
        tapTripContent(app.buttons["hm.trip.note.n3"], app)
        XCTAssertTrue(app.staticTexts["hm.field.body"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains("Edited carried note"), app.debugDescription)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(app.buttons["hm.trip.note.n4"].exists)
        try await assertWrites(2); _ = try await control("online")
    }

    @MainActor func testOfflineTripLifecycle() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete)
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap()
        XCTAssertTrue(app.buttons["hm.trip.tools"].waitForExistence(timeout: 10), app.debugDescription); app.tripTool("add")
        replaceCarriedText(app, label: "Name", value: "Cancelled native trip")
        app.buttons["Cancel"].tap(); try await assertWrites(0)
        app.tripTool("add"); replaceCarriedText(app, label: "Name", value: "Native carried trip")
        app.buttons["Save"].tap()
        let title = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Native carried trip")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        app.tripSection("docs")
        let note = app.buttons["hm.trip.note.add"]
        tapTripContent(note, app)
        replaceCarriedText(app, label: "Note", value: "Native dependent note")
        app.buttons["Save"].tap()
        let forms: [(String, [(String, String)])] = [
            ("Add a journey", [("Mode", "train"), ("From", "Native origin"), ("To", "Native destination")]),
            ("Add a stay", [("Place", "Native stay"), ("Access code", "Invented code")]),
            ("Add an activity", [("Place", "Native activity"), ("Phone", "Invented phone")]),
            ("Add a wish", [("Place", "Native wish"), ("Remark", "Invented wish")]),
            ("Add a document", [("Doc kind", "Invented permit"), ("Doc number", "Synthetic document"), ("Doc holder", "Invented traveller")])
        ]
        for (action, fields) in forms {
            app.tripTool("manual"); app.tripBooking(action)
            for (label, value) in fields { replaceCarriedText(app, label: label, value: value) }
            app.buttons["Save"].tap()
        }
        app.tripTool("ai")
        replaceCarriedText(app, label: "What and when", value: "Cancelled AI request")
        app.buttons["Cancel"].tap(); try await assertWrites(0)
        app.tripTool("ai")
        replaceCarriedText(app, label: "What and when", value: "Invented journey request")
        let draft = XCTAttachment(screenshot: app.screenshot())
        draft.name = "carried-trip-ai-draft"; draft.lifetime = .keepAlways; add(draft)
        app.buttons["Save"].tap()
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        let pending = app.buttons["hm.carried.pending"]
        pending.tap(); try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app); XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(1)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap(); let page = settled(app, timeout: 40)
        try await assertWrites(8)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published)
        if page { app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap() }
        let confirmed = app.buttons["hm.trip.choice.native-trip"]
        XCTAssertTrue(confirmed.waitForExistence(timeout: 10), app.debugDescription)
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.trip.choice.' AND label CONTAINS 'Native carried trip'"))
        XCTAssertEqual(choices.count, 1, "One confirmed trip, no stale local row")
        app.buttons["hm.trip.choice.native-trip"].tap()
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        for category in ["transport", "lodging", "activity", "wish", "docref"] {
            let disclosure = app.buttons["hm.trip.disclosure.native-" + category]
            tapTripContent(disclosure, app)
            tapTripContent(app.buttons["hm.trip.open.native-" + category], app)
            XCTAssertTrue(app.navigationBars["Native " + category].waitForExistence(timeout: 8), app.debugDescription)
            let fields = ["transport": ("Luggage", "Edited luggage"), "lodging": ("Wifi", "Edited wifi"), "activity": ("Price", "Edited price"), "wish": ("Place", "Edited wish"), "docref": ("Doc valid until", "Invented validity")]
            let (label, value) = fields[category]!
            let edit = app.buttons["hm.field." + label.lowercased().replacingOccurrences(of: " ", with: "_")]
            XCTAssertFalse(app.buttons["Edit"].exists, "A booking's fields are tapped")
            visible(edit, app); edit.tap()
            XCTAssertTrue(app.textFields[label].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(app.textFields.count, 1, "One field alone")
            replaceCarriedText(app, label: label, value: value)
            app.buttons["Save"].tap()
            XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout: 8), app.debugDescription)
            reveal(edit, app) // A filled field leaves "Not filled in" for the rows above
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        }
        app.tripSection("docs")
        for (id, text) in [("native-note", "Native dependent note"), ("native-ai-note", "Invented journey request")] {
            tapTripContent(app.buttons["hm.trip.note." + id], app)
            XCTAssertTrue(app.staticTexts["hm.field.body"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains(text), app.debugDescription)
            let final = XCTAttachment(screenshot: app.screenshot())
            final.name = "carried-trip-" + id; final.lifetime = .keepAlways; add(final)
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        }
        try await assertWrites(8)
        app.terminate(); _ = try await control("online"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap(); settled(app, timeout: 40)
        try await assertWrites(13)
        let categoryDeadline = Date().addingTimeInterval(20)
        var categoriesPublished = false
        while Date() < categoryDeadline {
            if try await control("state")["categorySnapshotAcknowledged"] as? Bool == true { categoriesPublished = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(categoriesPublished)
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap()
        XCTAssertTrue(app.buttons["hm.trip.choice.native-trip"].waitForExistence(timeout: 10), "The confirmed trip must remain selected after cold start: " + app.debugDescription)
        let finalFields = [("transport", "luggage", "Edited luggage"), ("lodging", "wifi", "Edited wifi"), ("activity", "price", "Edited price"), ("wish", "place", "Edited wish"), ("docref", "doc_valid_until", "Invented validity")]
        for (category, key, text) in finalFields {
            tapTripContent(app.buttons["hm.trip.disclosure.native-" + category], app)
            tapTripContent(app.buttons["hm.trip.open.native-" + category], app)
            let field = app.buttons["hm.field." + key]
            visible(field, app); XCTAssertTrue(field.label.contains(text), app.debugDescription)
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        }
        try await assertWrites(13); _ = try await control("online")
    }

    @MainActor func testOfflinePublicTreeCreation() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete)
        app.terminate(); _ = try await control("offline"); app.launch()
        openCarriedTreeSettings(app)
        let create = app.buttons["Create a tree"]
        XCTAssertTrue(create.waitForExistence(timeout: 8), app.debugDescription); create.tap()
        replaceCarriedText(app, label: "Name", value: "Cancelled managed tree")
        app.buttons["Cancel"].tap(); try await assertWrites(0)
        create.tap(); replaceCarriedText(app, label: "Name", value: "Native managed tree")
        app.buttons["Save"].tap()
        let managed = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Native managed tree")).firstMatch
        XCTAssertTrue(managed.waitForExistence(timeout: 10), app.debugDescription); managed.tap()
        let rename = app.buttons["Rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 8), app.debugDescription); rename.tap()
        replaceCarriedText(app, label: "Name", value: "Renamed managed tree")
        let linking = app.switches["Open to linking"]
        visibleFormInput(linking, app)
        let toggle = linking.switches.firstMatch
        if toggle.exists { toggle.tap() } else { linking.swipeRight() }
        XCTAssertEqual(linking.value as? String, "1", app.debugDescription)
        app.buttons["Save"].tap()
        for name in ["Archive", "Unarchive"] {
            let action = app.buttons[name]
            visible(action, app); XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription); action.tap()
            // Wait for the durable command to finish before starting its successor.
            try await Task.sleep(for: .milliseconds(500))
        }
        try await assertWrites(0)
        let draft = XCTAttachment(screenshot: app.screenshot())
        draft.name = "carried-tree-management-draft"; draft.lifetime = .keepAlways; add(draft)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtree"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 8), app.debugDescription); create.tap()
        replaceCarriedText(app, label: "Name", value: "Cancelled choice tree")
        app.buttons["Cancel"].tap(); try await assertWrites(0)
        create.tap(); replaceCarriedText(app, label: "Name", value: "Native choice tree")
        app.buttons["Save"].tap()
        let addPerson = app.buttons["Add a person"]
        XCTAssertTrue(addPerson.waitForExistence(timeout: 8), app.debugDescription); addPerson.tap()
        fillStandalonePerson(app); app.buttons["Save"].tap()
        // Membership is absent in the public declaration. Clear the choice instead
        // of pretending the remote selected-tree list can be derived locally.
        selectAllCarriedTrees(app)
        let local = app.buttons["Pending item"]
        XCTAssertTrue(local.waitForExistence(timeout: 10), app.debugDescription)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtree"].tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8)); pending.tap()
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app); XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        // The managed tree's answer is lost, so its rename, archive and unarchive wait. The choice tree and its
        // person do not depend on it and go through.
        try await assertWrites(3)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtree"].tap()
        // The start sends what waits; the row is gone when that is through before this looks.
        if pending.waitForExistence(timeout: 4) {
            pending.tap()
            let none = app.staticTexts["No pending changes"], retry = app.buttons["Retry"].firstMatch
            if !none.exists, retry.exists { visible(retry, app); if retry.exists { retry.tap() } }
            XCTAssertTrue(none.waitForExistence(timeout: 30), app.debugDescription)
        }
        try await assertWrites(6)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published)
        app.terminate(); _ = try await control("offline"); app.launch()
        openStandalonePerson(app, query: "Carried", title: "Server supplied individual")
        let birth = app.staticTexts["hm.field.birth"]
        visible(birth, app); XCTAssertTrue(birth.label.contains("03.1871"), app.debugDescription)
        app.terminate(); app.launch(); openCarriedTreeSettings(app)
        let renamed = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Renamed managed tree")).firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 10), app.debugDescription); renamed.tap()
        let name = app.staticTexts["hm.field.name"]
        visible(name, app); XCTAssertTrue(name.label.contains("Renamed managed tree"), app.debugDescription)
        let final = XCTAttachment(screenshot: app.screenshot())
        final.name = "carried-tree-management-resolved"; final.lifetime = .keepAlways; add(final)
        _ = try await control("online")
    }

    @MainActor private func openCarriedTreeSettings(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let tools = app.buttons["HMTree tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 8), app.debugDescription); tools.tap()
        app.buttons["Settings"].tap()
        let trees = app.buttons["Trees"]
        XCTAssertTrue(trees.waitForExistence(timeout: 8), app.debugDescription); trees.tap()
    }

    @MainActor private func selectAllCarriedTrees(_ app: XCUIApplication) {
        let all = app.segmentedControls.buttons["All"]
        if all.waitForExistence(timeout: 2) { all.press(forDuration: 0.15) }
        else {
            let choices = app.buttons["Trees"]
            XCTAssertTrue(choices.waitForExistence(timeout: 8), app.debugDescription); choices.tap()
            app.buttons["All"].tap()
        }
    }


    @MainActor func testOfflineRecordActions() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete)
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        tapTripContent(app.buttons["hm.trip.disclosure.r3"], app)
        tapTripContent(app.buttons["hm.trip.open.r3"], app)
        let note = app.buttons["hm.field.note.add"]
        visible(note, app); note.tap()
        replaceCarriedText(app, label: "Note", value: "Cancelled booking note")
        app.buttons["Cancel"].tap(); try await assertWrites(0)
        XCTAssertTrue(note.waitForExistence(timeout: 8)); note.tap()
        replaceCarriedText(app, label: "Note", value: "Invented booking note")
        app.buttons["Save"].tap()
        let edit = app.buttons["hm.field.place"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Edit"].exists || app.buttons["hm.field.access_code"].exists, "Only this category's fields")
        reveal(edit, app); edit.tap()
        XCTAssertTrue(app.textFields["Place"].waitForExistence(timeout: 8), app.debugDescription)
        replaceCarriedText(app, label: "Place", value: "Edited carried stop")
        let draft = XCTAttachment(screenshot: app.screenshot())
        draft.name = "carried-record-sparse-edit"; draft.lifetime = .keepAlways; add(draft)
        app.buttons["Save"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        tapTripContent(app.buttons["hm.trip.disclosure.rd"], app)
        tapTripContent(app.buttons["hm.trip.open.rd"], app)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 8)); delete.tap(); cancelDelete(app)
        XCTAssertTrue(app.navigationBars["Invented removable booking"].exists)
        try await assertWrites(0)
        delete.tap()
        let confirm = app.alerts["Delete?"].buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription); confirm.tap()
        XCTAssertTrue(app.buttons["hm.trip.tools"].waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        app.terminate(); app.launch()
        openActionTrip(app)
        XCTAssertFalse(app.buttons["hm.trip.disclosure.rd"].exists, "Queued deletion stays hidden after cold restart")
        tapTripContent(app.buttons["hm.trip.disclosure.r3"], app)
        tapTripContent(app.buttons["hm.trip.open.r3"], app)
        let place = app.buttons["hm.field.place"]
        visible(place, app); XCTAssertTrue(place.label.contains("Edited carried stop"), app.debugDescription)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        let pending = app.buttons["hm.carried.pending"]
        pending.tap(); try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app); XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(2) // The delete of another booking does not wait for the note, whose reply was lost
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12))
        app.buttons["hm.home.app.hmtrip"].tap(); settled(app, timeout: 25)
        try await assertWrites(3)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published)
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        XCTAssertFalse(app.buttons["hm.trip.disclosure.rd"].exists)
        tapTripContent(app.buttons["hm.trip.disclosure.r3"], app)
        tapTripContent(app.buttons["hm.trip.open.r3"], app)
        for (key, value) in [("place", "Edited carried stop"), ("address", "Invented lane"), ("remark", "Carried remark")] {
            let field = app.buttons["hm.field." + key]
            visible(field, app); XCTAssertTrue(field.label.contains(value), app.debugDescription)
        }
        let related = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented booking note'")).firstMatch
        visible(related, app); related.tap()
        let body = app.staticTexts["hm.field.body"]
        XCTAssertTrue(body.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(body.label.contains("Invented booking note"))
        let final = XCTAttachment(screenshot: app.screenshot())
        final.name = "carried-record-cold-note"; final.lifetime = .keepAlways; add(final)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        let restored = app.buttons["hm.field.place"]
        // Back preserves the booking's scroll position at its final Notes row.
        // The earlier Place field is above it at maximum text, not below it.
        let detail = app.collectionViews["hm.pinch.viewer"].firstMatch
        for _ in 0..<10 {
            if restored.exists && restored.isHittable { break }
            detail.swipeDown()
        }
        XCTAssertTrue(restored.exists && restored.isHittable, app.debugDescription)
        XCTAssertTrue(restored.label.contains("Edited carried stop"), app.debugDescription)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["photo-title"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.scrollViews["hm.trip.timeline"].exists, app.debugDescription)
        try await assertWrites(3)
        _ = try await control("online")
    }

    @MainActor func testOfflineGapRemedies() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Carry both unopened apps before remedying gaps")
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        let connect = app.buttons["hm.trip.answer.g3"]
        tapTripContent(connect, app); XCTAssertEqual(connect.exists ? connect.label : "Connect", "Connect")
        replaceCarriedText(app, label: "Taxi, tram, metro, walk", value: "Cancelled mode")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        tapTripContent(connect, app)
        replaceCarriedText(app, label: "Taxi, tram, metro, walk", value: "walk")
        app.buttons["Save"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 8), app.debugDescription)
        let stay = app.buttons["hm.trip.answer.g4"]
        tapTripContent(stay, app, tap: false); XCTAssertEqual(stay.label, "Add a stay")
        let conditional = XCTAttachment(screenshot: app.screenshot())
        conditional.name = "carried-gap-conditional-remedy"; conditional.lifetime = .keepAlways; add(conditional)
        stay.tap()
        replaceCarriedText(app, label: "Where did you sleep?", value: "Invented night stop")
        app.buttons["Save"].tap()
        XCTAssertTrue(stay.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription); pending.tap()
        visible(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Invented night stop'")).firstMatch, app)
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app); XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(2) // g4 does not wait for g3, whose reply was lost
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap(); settled(app, timeout: 25)
        try await assertWrites(2)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published, "Publish both bookings and gap tombstones before cold read")
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        for (id, title) in [("native-connect", "Invented gap connection"), ("native-stay", "Invented gap stay")] {
            tapTripContent(app.buttons["hm.trip.disclosure." + id], app)
            tapTripContent(app.buttons["hm.trip.open." + id], app)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
            if id == "native-stay" {
                let field = app.descendants(matching: .any)["hm.field.place"].firstMatch
                visible(field, app); XCTAssertTrue(field.label.contains("Invented night stop"), app.debugDescription)
            }
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        }
        XCTAssertFalse(app.descendants(matching: .any)["hm.trip.gap.g3"].exists, app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["hm.trip.gap.g4"].exists, app.debugDescription)
        let final = XCTAttachment(screenshot: app.screenshot())
        final.name = "carried-gap-resolved-bookings"; final.lifetime = .keepAlways; add(final)
        _ = try await control("online")
    }

    @MainActor func testOfflineStandalonePerson() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Carry both unopened apps before creating a person")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let create = app.buttons["Add a person"]
        XCTAssertTrue(create.waitForExistence(timeout: 8), app.debugDescription); create.tap()
        fillStandalonePerson(app)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        XCTAssertFalse(app.buttons["Pending changes: 1"].exists, app.debugDescription)
        create.tap(); fillStandalonePerson(app); app.buttons["Save"].tap()
        let localRow = app.buttons["Pending item"]
        XCTAssertTrue(localRow.waitForExistence(timeout: 10), app.debugDescription); localRow.tap()
        let localBar = app.navigationBars["Pending item"]
        XCTAssertTrue(localBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.navigationBars["Carried Individual"].exists, "Do not manufacture the server's computed name")
        app.buttons["Edit"].tap()
        replaceCarriedText(app, label: "Note", value: "Edited before reconnect")
        app.buttons["Save"].tap()
        XCTAssertTrue(localBar.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        app.terminate(); app.launch()
        openStandalonePerson(app, query: "Carried", title: "Pending item")
        let note = app.staticTexts["hm.field.note"]
        visible(note, app); XCTAssertTrue(note.label.contains("Edited before reconnect"), app.debugDescription)
        let retained = XCTAttachment(screenshot: app.screenshot())
        retained.name = "carried-standalone-local-draft"; retained.lifetime = .keepAlways; add(retained)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription); pending.tap()
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app)
        XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(1)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap(); pending.tap()
        if !app.staticTexts["No pending changes"].exists {
            let retry = app.buttons["Retry"].firstMatch
            visible(retry, app); retry.tap()
        }
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 25), app.debugDescription)
        try await assertWrites(2)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published, "Publish the created identity and its dependent edit before cold read")
        app.terminate(); _ = try await control("offline"); app.launch()
        openStandalonePerson(app, query: "Carried", title: "Server supplied individual")
        for (key, value) in [("given", "Carried"), ("surname", "Individual"), ("sex", "F"), ("birth", "03.1871"), ("note", "Edited before reconnect")] {
            let field = app.staticTexts["hm.field." + key]
            visible(field, app); XCTAssertTrue(field.label.contains(value), app.debugDescription)
        }
        let final = XCTAttachment(screenshot: app.screenshot())
        final.name = "carried-standalone-resolved-detail"; final.lifetime = .keepAlways; add(final)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(app.buttons["Pending item"].exists, "No duplicate local person survives reconciliation")
        _ = try await control("online")
    }

    @MainActor private func fillStandalonePerson(_ app: XCUIApplication) {
        for (label, value) in [("Given name", "Carried"), ("Surname", "Individual"), ("Birth", "03.1871")] {
            replaceCarriedText(app, label: label, value: value)
        }
        chooseCarriedSex(app, value: "F")
    }

    @MainActor private func openStandalonePerson(_ app: XCUIApplication, query: String, title: String) {
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        search.tap(); search.typeText(query + "\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription); row.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor func testOfflineTimedBooking() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Carry both unopened apps before preparing a timed booking")
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        let manual = app.buttons["hm.trip.tools"]
        app.tripTool("manual"); app.buttons["Add a journey"].tap()
        replaceCarriedText(app, label: "From", value: "Cancelled origin")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(manual.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        XCTAssertFalse(app.buttons["Pending changes: 1"].exists, app.debugDescription)
        app.tripTool("manual"); app.buttons["Add a journey"].tap()
        for (label, value) in [("Mode", "train"), ("From", "Invented origin"), ("To", "Invented destination")] {
            replaceCarriedText(app, label: label, value: value)
        }
        _ = try await control("booking-start")
        for key in ["starts", "ends"] {
            let set = app.buttons["admin-field-" + key]
            visibleFormInput(set, app); set.tap()
            XCTAssertTrue(app.datePickers["admin-field-" + key].waitForExistence(timeout: 8), app.debugDescription)
        }
        _ = try await control("booking-end")
        let form = XCTAttachment(screenshot: app.screenshot())
        form.name = "carried-timed-booking-form"; form.lifetime = .keepAlways; add(form)
        app.buttons["Save"].tap()
        XCTAssertTrue(manual.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["hm.trip.disclosure.native-timed"].exists, "Related commands do not invent confirmed bookings")
        try await assertWrites(0)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription); pending.tap()
        visible(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Invented origin'")).firstMatch, app)
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app)
        XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(1)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap(); pending.tap()
        if !app.staticTexts["No pending changes"].exists {
            let retry = app.buttons["Retry"].firstMatch
            visible(retry, app); retry.tap()
        }
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 25), app.debugDescription)
        try await assertWrites(1)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published, "Publish the accepted timed booking before cold read")
        let finalState = try await control("state")
        let times = try XCTUnwrap(finalState["selectedBookingTimes"] as? [String: String])
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        let disclosure = app.buttons["hm.trip.disclosure.native-timed"]
        tapTripContent(disclosure, app)
        let detail = app.buttons["hm.trip.open.native-timed"]
        tapTripContent(detail, app)
        XCTAssertTrue(app.navigationBars["Invented timed journey"].waitForExistence(timeout: 8), app.debugDescription)
        for (key, value) in [("from", "Invented origin"), ("to", "Invented destination")] {
            let field = app.descendants(matching: .any)["hm.field." + key].firstMatch
            visible(field, app); XCTAssertTrue(field.label.contains(value), app.debugDescription)
        }
        for key in ["starts", "ends"] {
            let field = app.descendants(matching: .any)["hm.field." + key].firstMatch
            visible(field, app)
            let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: try XCTUnwrap(times[key])))
            let clock = DateFormatter(); clock.locale = Locale(identifier: "en_GB"); clock.dateFormat = "HH:mm"
            XCTAssertTrue(field.label.contains(clock.string(from: instant)), app.debugDescription)
        }
        let final = XCTAttachment(screenshot: app.screenshot())
        final.name = "carried-timed-booking-cold-detail"; final.lifetime = .keepAlways; add(final)
        _ = try await control("online")
    }

    @MainActor private func tapTripContent(_ element: XCUIElement, _ app: XCUIApplication, tap: Bool = true) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<24 {
            let floating = app.buttons["photo-options"].exists, strip = app.descendants(matching: .any)["hm.trip.strip"].firstMatch
            let top = (!floating ? app.navigationBars.firstMatch.frame.maxY : strip.exists ? strip.frame.maxY : app.buttons["photo-options"].frame.maxY + 10) + 12
            let status = app.buttons["hm.carried.pending"], search = app.buttons["photo-search"]
            let bottom = min(status.exists ? status.frame.minY - 12 : .infinity, search.exists ? search.frame.minY - 12 : .infinity, app.frame.maxY - 40)
            if element.exists && element.frame.minY >= top && element.frame.maxY <= bottom {
                let frame = element.frame
                if tap { origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap() }; return
            }
            let forward = !element.exists || element.frame.minY >= top
            let start = forward ? bottom - 40 : top + 40
            let end = forward ? max(top + 30, start - 180) : min(bottom - 30, start + 180)
            origin.withOffset(CGVector(dx: app.frame.midX, dy: start))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: app.frame.midX, dy: end)))
        }
        XCTFail("Trip control did not enter the actual content viewport: " + app.debugDescription)
    }

    @MainActor func testOfflineTreeRelationshipAndLinks() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Carry both unopened apps before queuing the relationship")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        openPerson(app, name: "Person 057")
        let removing = ProcessInfo.processInfo.environment["HM_CARRIED_TREE_DETACH"] == "1"
        let creating = ProcessInfo.processInfo.environment["HM_CARRIED_TREE_CREATE"] == "1"
        let attach = app.buttons[creating ? "Add a child" : removing ? "Remove a relation" : "Attach an existing spouse"]
        XCTAssertTrue(attach.waitForExistence(timeout: 8), app.debugDescription); attach.tap()
        try chooseCarriedSpouse(app, checkBack: true)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        XCTAssertFalse(app.buttons["Pending changes: 1"].exists)
        attach.tap(); try chooseCarriedSpouse(app); app.buttons["Save"].tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons[creating ? "hm.field.children" : "hm.field.partners"].exists, removing, "Do not invent a confirmed relationship change before reconciliation")
        app.buttons[creating ? "Edit" : "Social links"].tap()
        if creating {
            try fillCarriedPersonEdit(app)
        } else {
            let telegram = app.textFields["Telegram"]
            XCTAssertTrue(telegram.waitForExistence(timeout: 8), app.debugDescription)
            telegram.tap(); telegram.typeText("invented-offline-contact")
        }
        if app.buttons["hm.form.keyboard.done"].exists { app.buttons["hm.form.keyboard.done"].tap() }
        app.buttons["Save"].tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        openPerson(app, name: "Person 057")
        let link = app.staticTexts[creating ? "hm.field.note" : "hm.field.telegram"]
        let editedValue = creating ? "Invented offline note" : "invented-offline-contact"
        visible(link, app); XCTAssertTrue(link.label.contains(editedValue), app.debugDescription)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription); pending.tap()
        visible(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", editedValue)).firstMatch, app)
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app)
        XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(1)
        // Recreate the reader before retry to qualify durable frozen item inputs.
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap(); pending.tap()
        let retry = app.buttons["Retry"].firstMatch
        if !app.staticTexts["No pending changes"].exists { visible(retry, app); retry.tap() }
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 25), app.debugDescription)
        try await assertWrites(2)
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published, "Publish both related people before cold read")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        openPerson(app, name: "Person 057")
        visible(link, app); XCTAssertTrue(link.label.contains(editedValue), app.debugDescription)
        if creating {
            for (key, value) in [("given", "Original"), ("surname", "Anchor"), ("sex", "U"), ("birth", "Invented undated season")] {
                let field = app.staticTexts["hm.field." + key]
                for _ in 0..<8 { if field.exists && field.isHittable { break }; app.swipeDown() }
                XCTAssertTrue(field.label.contains(value), app.debugDescription)
            }
        } else {
            let phone = app.staticTexts["hm.field.phone"]
            visible(phone, app); XCTAssertTrue(phone.label.contains("Invented unchanged phone"), app.debugDescription)
        }
        let contactScreen = XCTAttachment(screenshot: app.screenshot())
        contactScreen.name = "carried-tree-links"; contactScreen.lifetime = .keepAlways; add(contactScreen)
        if removing {
            XCTAssertFalse(app.buttons["hm.field.partners"].exists, app.debugDescription)
            returnHome(app)
            openPerson(app, name: "Person 060")
            // At maximum text the last relationship row may not be constructed
            // until the List scrolls. Inspect the bottom before asserting absence.
            app.swipeUp(); app.swipeUp()
            XCTAssertFalse(app.buttons["hm.field.partners"].exists, app.debugDescription)
        } else {
            let spouse = app.buttons[creating ? "hm.field.children" : "hm.field.partners"]
            let relatedName = creating ? "Carried Relative" : "Person 060"
            visible(spouse, app)
            XCTAssertTrue(spouse.label.contains(relatedName), app.debugDescription)
            for _ in 0..<8 { if spouse.isHittable { break }; app.swipeDown() }
            XCTAssertTrue(spouse.isHittable, app.debugDescription); spouse.tap()
            XCTAssertTrue(app.navigationBars[relatedName].waitForExistence(timeout: 10), app.debugDescription)
            if creating {
                let birth = app.staticTexts["hm.field.birth"]
                visible(birth, app); XCTAssertTrue(birth.label.contains("03.1871"), app.debugDescription)
            }
            let reciprocal = app.buttons[creating ? "hm.field.parents" : "hm.field.partners"]
            visible(reciprocal, app)
            XCTAssertTrue(reciprocal.label.contains("Person 057"), app.debugDescription)
        }
        let referenceScreen = XCTAttachment(screenshot: app.screenshot())
        referenceScreen.name = "carried-spouse-reference"; referenceScreen.lifetime = .keepAlways; add(referenceScreen)
        _ = try await control("online")
    }

    @MainActor private func chooseCarriedSpouse(_ app: XCUIApplication, checkBack: Bool = false) throws {
        if ProcessInfo.processInfo.environment["HM_CARRIED_TREE_CREATE"] == "1" {
            for (label, value) in [("Given name", "Carried"), ("Surname", "Relative"), ("Birth", "03.1871")] {
                replaceCarriedText(app, label: label, value: value)
            }
            chooseCarriedSex(app, value: "F")
            let screen = XCTAttachment(screenshot: app.screenshot())
            screen.name = "carried-relative-create-form"; screen.lifetime = .keepAlways; add(screen)
            return
        }
        let removing = ProcessInfo.processInfo.environment["HM_CARRIED_TREE_DETACH"] == "1"
        if removing {
            let relation = app.buttons["admin-field-rel"]
            XCTAssertTrue(relation.waitForExistence(timeout: 8), app.debugDescription); relation.tap()
            let spouse = app.buttons["spouse"]
            XCTAssertTrue(spouse.waitForExistence(timeout: 5), app.debugDescription); spouse.tap()
        }
        let picker = app.buttons["admin-field-person"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        let previous = picker.value as? String
        picker.tap()
        let search = app.searchFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        search.tap(); search.typeText("Person 060")
        if checkBack {
            let bar = app.navigationBars["Person"]
            if bar.buttons["Close"].exists { bar.buttons["Close"].tap() }
            bar.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(search.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(picker.value as? String, previous, "Back does not choose or clear an item")
            if removing { XCTAssertTrue(app.buttons["admin-field-rel"].label.contains("spouse"), app.debugDescription) }
            picker.tap()
            XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
            search.tap(); search.typeText("Person 060")
        }
        let choice = app.buttons["Person 060"]
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        let choicesScreen = XCTAttachment(screenshot: app.screenshot())
        choicesScreen.name = "typed-person-search"; choicesScreen.lifetime = .keepAlways; add(choicesScreen)
        choice.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(picker.value as? String, "Person 060", app.debugDescription)
        XCTAssertTrue(app.buttons["Save"].isEnabled, app.debugDescription)
    }

    @MainActor private func replaceCarriedText(_ app: XCUIApplication, label: String, value: String) {
        let field = app.textFields[label]
        visibleFormInput(field, app); field.tap()
        visibleFormInput(field, app)
        let previous = field.value as? String ?? ""
        if !previous.isEmpty, previous != field.placeholderValue {
            field.press(forDuration: 1.2)
            for _ in 0..<6 {
                if app.menuItems["Select All"].exists || app.buttons["Select All"].exists { break }
                let next = app.buttons["Next Page"]
                if next.exists && next.isHittable { next.tap() } else { break }
            }
            let all = app.menuItems["Select All"].exists ? app.menuItems["Select All"] : app.buttons["Select All"]
            XCTAssertTrue(all.waitForExistence(timeout: 5), app.debugDescription); all.tap()
        }
        field.typeText(value)
        XCTAssertEqual(field.value as? String, value, app.debugDescription)
        let done = app.buttons["hm.form.keyboard.done"]
        if done.exists { done.tap() }
        // A field alone on its page opens with the keyboard up and no Done key; Save stands above it.
        else if app.textFields.count > 1 {
            // Live frame queries on remote keyboard windows can carry a second
            // window offset. The frozen hierarchy uses the rendered screen space.
            var geometry = ""
            var settledAt = Date()
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let state = app.debugDescription
                let bars = self.hierarchyFrames("Toolbar", snapshot: state).filter {
                    $0.height >= 32 && $0.height <= 80 && $0.minY > app.frame.height * 0.3 && $0.maxY <= app.frame.maxY
                }
                let keyboards = self.hierarchyFrames("Keyboard", snapshot: state)
                let sample = bars.description + keyboards.description
                if sample != geometry { geometry = sample; settledAt = Date(); return false }
                return !bars.isEmpty && Date().timeIntervalSince(settledAt) >= 1.5
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, app.debugDescription)
            let snapshot = app.debugDescription
            let keyboardTop = hierarchyFrames("Keyboard", snapshot: snapshot)
                .filter { !$0.intersection(app.frame).isEmpty }.map(\.minY).min() ?? app.frame.maxY
            // A connected hardware keyboard leaves a visible Done accessory at
            // the screen bottom while the software keyboard stays offscreen.
            if snapshot.contains("Keyboard Focused") {
                guard let accessory = hierarchyFrames("Toolbar", snapshot: snapshot).last(where: {
                    $0.height >= 32 && $0.height <= 80 && $0.minY > app.frame.height * 0.3 && $0.maxY <= keyboardTop
                }) else { XCTFail("Expected the rendered keyboard accessory: " + snapshot); return }
                print("HM_FORM_ACCESSORY_SNAPSHOT " + accessory.debugDescription)
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: accessory.minX + accessory.width * 0.85, dy: accessory.midY)).tap()
                let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    let state = app.debugDescription
                    return !state.contains("Keyboard Focused") && self.hierarchyFrames("Keyboard", snapshot: state).allSatisfy { $0.intersection(app.frame).isEmpty }
                }, object: app)
                XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 8), .completed, app.debugDescription)
            }
        }
        XCTAssertEqual(field.value as? String, value, "Finishing input must not insert a newline")
    }

    private func hierarchyFrames(_ type: String, snapshot: String) -> [CGRect] {
        let pattern = type + #",[^\n]*?\{\{(-?[0-9.]+), (-?[0-9.]+)\}, \{([0-9.]+), ([0-9.]+)\}\}"#
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: snapshot, range: NSRange(snapshot.startIndex..., in: snapshot)).compactMap { match in
            let numbers = (1...4).compactMap { index -> Double? in
                guard let range = Range(match.range(at: index), in: snapshot) else { return nil }
                return Double(snapshot[range])
            }
            guard numbers.count == 4 else { return nil }
            return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
    }

    @MainActor private func visibleFormInput(_ element: XCUIElement, _ app: XCUIApplication) {
        guard let list = app.collectionViews.matching(identifier: "hm.form.fields").allElementsBoundByIndex.last else {
            XCTFail("Expected the presented form list: " + app.debugDescription); return
        }
        for _ in 0..<14 {
            let frame = list.frame.intersection(app.frame)
            var bottom = frame.maxY - 16
            if app.keyboards.firstMatch.exists {
                // The keyboard element excludes its prediction strip and accessory.
                // Start list drags above that entire rendered input region.
                let snapshot = app.debugDescription
                let keyboardTop = hierarchyFrames("Keyboard", snapshot: snapshot)
                    .filter { !$0.intersection(app.frame).isEmpty }.map(\.minY).min() ?? frame.maxY
                let accessoryTop = hierarchyFrames("Toolbar", snapshot: snapshot).filter {
                    $0.height >= 32 && $0.height <= 80 && $0.minY > app.frame.height * 0.3 && $0.maxY <= keyboardTop
                }.map(\.minY).min() ?? keyboardTop
                bottom = min(bottom, accessoryTop - 16)
            }
            if element.exists && element.isHittable && element.frame.maxY < bottom { return }
            // The full app's centre can hit the keyboard or underlying itinerary.
            // Drag the visible list gutter, outside its editable text controls.
            let startY = bottom - 12
            let endY = max(frame.minY + 20, startY - 180)
            XCTAssertGreaterThan(startY, endY, app.debugDescription)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: frame.minX + 22, dy: startY))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: frame.minX + 22, dy: endY)))
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }

    @MainActor private func chooseCarriedSex(_ app: XCUIApplication, value: String) {
        let sex = app.buttons["admin-field-sex"]
        for _ in 0..<8 { if sex.exists && sex.isHittable { break }; app.swipeDown() }
        XCTAssertTrue(sex.isHittable, app.debugDescription); sex.tap()
        let choice = app.buttons[value]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription); choice.tap()
        XCTAssertTrue(sex.label.contains(value), app.debugDescription)
    }

    @MainActor private func fillCarriedPersonEdit(_ app: XCUIApplication) throws {
        replaceCarriedText(app, label: "Birth", value: "Invented undated season")
        replaceCarriedText(app, label: "Note", value: "Invented offline note")
        chooseCarriedSex(app, value: "U")
    }

    @MainActor func testOfflineTripRelatedActions() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Carry both unopened apps before queuing the trip commands")
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        let manual = app.buttons["hm.trip.tools"]
        app.tripTool("manual"); app.buttons["Add a wish"].tap()
        let place = app.textFields["Place"]
        XCTAssertTrue(place.waitForExistence(timeout: 8), app.debugDescription)
        place.tap(); place.typeText("Cancelled wish")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(manual.waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(0)
        XCTAssertFalse(app.buttons["Pending changes: 1"].exists, app.debugDescription)
        app.tripTool("manual"); app.buttons["Add a wish"].tap()
        XCTAssertTrue(place.waitForExistence(timeout: 8), app.debugDescription)
        place.tap(); place.typeText("Invented offline wish")
        if app.buttons["hm.form.keyboard.done"].exists { app.buttons["hm.form.keyboard.done"].tap() }
        app.buttons["Save"].tap()
        XCTAssertTrue(manual.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["hm.trip.disclosure.native-wish"].exists, "Related records appear after reconciliation")
        app.tripSection("docs")
        let note = app.buttons["hm.trip.note.add"]
        visible(note, app); note.tap()
        let body = app.textFields["Note"]
        XCTAssertTrue(body.waitForExistence(timeout: 8), app.debugDescription)
        body.tap(); body.typeText("Invented offline note")
        if app.buttons["hm.form.keyboard.done"].exists { app.buttons["hm.form.keyboard.done"].tap() }
        app.buttons["Save"].tap()
        XCTAssertTrue(note.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["hm.trip.note.native-note"].exists)
        app.tripSection("timeline")
        let ignore = app.buttons["Ignore"].firstMatch
        tapTripContent(ignore, app)
        app.buttons["photo-options"].tap(); app.buttons["Ignored warnings"].tap()
        XCTAssertTrue(app.buttons["Unignore"].waitForExistence(timeout: 10), app.debugDescription)
        app.tripTool("archive")
        let archived = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'archived'"), object: app.staticTexts["photo-date"])
        app.tripSection("map")
        XCTAssertEqual(XCTWaiter.wait(for: [archived], timeout: 10), .completed, app.debugDescription)
        app.tripSection("timeline")
        XCTAssertEqual(app.tripToolLabel("archive"), "Unarchive trip")
        try await assertWrites(0)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription); pending.tap()
        for value in ["Invented offline wish", "Invented offline note"] {
            let draft = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
            visible(draft, app)
        }
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app)
        XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(2) // The warning is another record; note and archive wait for the wish on this trip
        let retry = app.buttons["Retry"].firstMatch
        visible(retry, app); retry.tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 25), app.debugDescription)
        try await assertWrites(4)
        // Sending the final command and publishing the following full delta are
        // separate boundaries. Wait for the client to read from that revision.
        let syncDeadline = Date().addingTimeInterval(20)
        var published = false
        while Date() < syncDeadline {
            if try await control("state")["finalSnapshotAcknowledged"] as? Bool == true { published = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(published, "Publish the reconciled related rows before cold restart")
        let final = try await control("state")
        XCTAssertEqual(final["lostReplies"] as? Int, 1)
        XCTAssertEqual(final["replays"] as? Int, 1)
        app.terminate(); _ = try await control("offline"); app.launch()
        openActionTrip(app)
        XCTAssertEqual(app.tripToolLabel("archive"), "Unarchive trip")
        app.buttons["photo-options"].tap(); app.buttons["Ignored warnings"].tap()
        let unignore = app.buttons["Unignore"]
        visible(unignore, app)
        let disclosure = app.buttons["hm.trip.disclosure.native-wish"]
        visible(disclosure, app); disclosure.tap()
        let details = app.buttons["hm.trip.open.native-wish"]
        visible(details, app); details.tap()
        let field = app.descendants(matching: .any)["hm.field.place"] // A button only where the wish can be edited
        visible(field, app); XCTAssertTrue(field.label.contains("Invented offline wish"), app.debugDescription)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.tripSection("docs")
        let related = app.buttons["hm.trip.note.native-note"]
        // XCTest can report a row hittable beneath the bars.
        // Scroll its full frame into the actual content viewport before tapping.
        for _ in 0..<10 {
            if related.exists && related.isHittable && related.frame.maxY < app.buttons["photo-section-docs"].frame.minY - 8 { break }
            app.scrollViews["hm.trip.docs"].swipeUp()
        }
        XCTAssertTrue(related.exists && related.isHittable, app.debugDescription)
        XCTAssertLessThan(related.frame.maxY, app.buttons["photo-section-docs"].frame.minY - 8)
        related.tap()
        XCTAssertTrue(app.staticTexts["hm.field.body"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["hm.field.body"].label.contains("Invented offline note"), app.debugDescription)
        try await assertWrites(4)
        _ = try await control("online")
    }

    @MainActor private func openActionTrip(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented trip'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 10), app.debugDescription)
        let third = app.buttons["Invented trip 3"].firstMatch
        if third.exists { third.tap() } // else it is archived and open already
        XCTAssertTrue(app.buttons["hm.trip.tools"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor func testColdOfflineGeographicMap() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(60)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Sync every unvisited map record before going offline")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let mapLayout = app.segmentedControls.buttons["map"]
        XCTAssertTrue(mapLayout.waitForExistence(timeout: 10), app.debugDescription)
        mapLayout.tap()
        let map = app.descendants(matching: .any)["hm.carried.map"]
        XCTAssertTrue(map.waitForExistence(timeout: 10), app.debugDescription)
        let all = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '2110 items'"), object: map)
        XCTAssertEqual(XCTWaiter.wait(for: [all], timeout: 40), .completed, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Offline country map"].exists, app.debugDescription)
        try await Task.sleep(for: .seconds(2))
        let image = XCTAttachment(screenshot: map.screenshot()); image.name = "carried-world-map"; image.lifetime = .keepAlways; add(image)
        let cluster = map.descendants(matching: .any).matching(NSPredicate(format: "label == '2109 items'")).firstMatch
        XCTAssertTrue(cluster.waitForExistence(timeout: 10), app.debugDescription); cluster.tap()
        let sheet = app.navigationBars["2109 People"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Person 001'")).firstMatch.exists, app.debugDescription)
        app.buttons["Done"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), app.debugDescription)
        let person = map.descendants(matching: .any).matching(NSPredicate(format: "label == 'Person 2110'")).firstMatch
        XCTAssertTrue(person.waitForExistence(timeout: 10), app.debugDescription); person.tap()
        XCTAssertTrue(app.staticTexts["hm.field.description"].waitForExistence(timeout: 10), app.debugDescription)
        // FieldRow scopes its descendants to the declared field identifier.
        // Its map is intentionally read-only, so visibility is a frame check.
        let preview = app.otherElements.matching(NSPredicate(format: "identifier == 'hm.field.at' AND value == '1 item'")).firstMatch
        for _ in 0..<8 {
            if preview.exists && preview.frame.minY >= app.navigationBars.firstMatch.frame.maxY && preview.frame.maxY < app.frame.maxY - 80 { break }
            app.swipeUp()
        }
        XCTAssertTrue(preview.exists, app.debugDescription)
        XCTAssertGreaterThan(preview.frame.intersection(app.frame.insetBy(dx: 0, dy: 116)).height, preview.frame.height * 0.95)
        try await Task.sleep(for: .seconds(2))
        let detailImage = XCTAttachment(screenshot: preview.screenshot()); detailImage.name = "carried-world-map-preview"; detailImage.lifetime = .keepAlways; add(detailImage)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(map.waitForExistence(timeout: 10), app.debugDescription)
        let start = map.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        let camera = app.staticTexts["hm.navigation.map"]
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'moved'"), object: camera)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 8), .completed, app.debugDescription)
        let before = try XCTUnwrap(Double(camera.value as? String ?? ""))
        var synthesisError: NSError?
        XCTAssertTrue(HMPinchAt(CGPoint(x: map.frame.midX, y: map.frame.midY), 55, 1.6, &synthesisError), synthesisError?.localizedDescription ?? "Pinch input")
        let zoomDeadline = Date().addingTimeInterval(8)
        var zoomed = false
        while Date() < zoomDeadline {
            if let after = Double(camera.value as? String ?? ""), after < before * 0.85 { zoomed = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(zoomed, "Native camera must zoom after the two-finger input")
        try await assertWrites(0)
        _ = try await control("online")
    }

    @MainActor func testOfflinePreparedBookingEdit() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Sync unopened apps before the offline booking edit")
        // Connected, a tapped field opens at once: the model that proposes values is not asked.
        openThirdBooking(app)
        app.buttons["hm.field.place"].tap()
        XCTAssertTrue(app.textFields["Place"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Cancel"].tap()
        try await assertWrites(0)
        app.terminate(); _ = try await control("offline"); app.launch()
        openThirdBooking(app)
        let edit = app.buttons["hm.field.place"]
        for (key, label, value) in [("remark", "Remark", "Carried remark"), ("address", "Address", "Invented lane"), ("place", "Place", "Invented stop")] {
            let row = app.buttons["hm.field." + key]
            reveal(row, app); row.tap()
            XCTAssertTrue(app.textFields[label].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(app.textFields[label].value as? String, value)
            XCTAssertEqual(app.textFields.count, 1, "One field alone")
            app.buttons["Cancel"].tap()
        }
        XCTAssertTrue(edit.waitForExistence(timeout: 10), app.debugDescription)
        try await assertWrites(0)
        XCTAssertFalse(app.buttons["Pending changes: 1"].exists, app.debugDescription)
        edit.tap()
        let place = app.textFields["Place"]
        XCTAssertTrue(place.waitForExistence(timeout: 5), app.debugDescription)
        place.tap()
        place.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        place.typeText("Offline ")
        XCTAssertEqual(place.value as? String, "Offline Invented stop")
        if app.buttons["hm.form.keyboard.done"].exists { app.buttons["hm.form.keyboard.done"].tap() }
        app.buttons["Save"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 10), app.debugDescription)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription); pending.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Offline Invented stop'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); pending.tap()
        let uncertain = app.staticTexts["The send may have reached the server. Retry reconciles the same operation."]
        visible(uncertain, app)
        XCTAssertTrue(uncertain.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(1)
        let retry = app.buttons["Retry"].firstMatch
        visible(retry, app); retry.tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 20), app.debugDescription)
        let final = try await control("state")
        XCTAssertEqual(final["lostReplies"] as? Int, 1)
        XCTAssertEqual(final["replays"] as? Int, 1)
        app.terminate(); _ = try await control("offline"); app.launch()
        openThirdBooking(app)
        for (key, value) in [("place", "Offline Invented stop"), ("address", "Invented lane"), ("remark", "Carried remark")] {
            let field = app.buttons["hm.field." + key]
            visible(field, app)
            XCTAssertTrue(field.label.contains(value), app.debugDescription)
        }
        try await assertWrites(1)
        _ = try await control("online")
    }

    @MainActor private func openThirdBooking(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented trip'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 10), app.debugDescription)
        let third = app.buttons["Invented trip 3"].firstMatch
        if third.exists { third.tap() } // else it is archived and open already
        let disclosure = app.buttons["hm.trip.disclosure.r3"]
        visible(disclosure, app); disclosure.tap()
        let details = app.buttons["hm.trip.open.r3"]
        visible(details, app); details.tap()
        XCTAssertTrue(app.buttons["hm.field.place"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor func testOfflineChoicePersonAndProviderFile() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 20), app.debugDescription)
        let synced = Date().addingTimeInterval(40)
        var complete = false
        while Date() < synced {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Both unopened apps must complete sync before disconnecting")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let newTree = app.buttons["New tree"]
        XCTAssertTrue(newTree.waitForExistence(timeout: 10), app.debugDescription); newTree.tap()
        setName(app, "Native carried tree"); app.buttons["Save"].tap()
        let newPerson = app.buttons["New person"]
        XCTAssertTrue(newPerson.waitForExistence(timeout: 10), app.debugDescription); newPerson.tap()
        setName(app, "Native file person"); app.buttons["Save"].tap()
        let created = app.buttons.matching(NSPredicate(format: "label == 'Native file person'")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 10), app.debugDescription); created.tap()
        let attach = app.buttons["Attach files"]
        XCTAssertTrue(attach.waitForExistence(timeout: 10), app.debugDescription); visible(attach, app); attach.tap()
        // The generic form owns the field's accessibility identifier.
        let pick = app.buttons["admin-field-files"]
        XCTAssertTrue(pick.waitForExistence(timeout: 10), app.debugDescription); pick.tap()
        let filename = "HMC-invented-attachment.txt"
        let browse = app.buttons["Browse"]
        if browse.waitForExistence(timeout: 3) { browse.tap() }
        let local = app.cells["DOC.sidebar.item.On My iPhone"]
        if local.waitForExistence(timeout: 3) { local.tap() }
        let document = app.cells.matching(identifier: "HMC-invented-attachment, txt").firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 10), app.debugDescription); document.tap()
        if app.buttons["Open"].waitForExistence(timeout: 3) { app.buttons["Open"].tap() }
        XCTAssertTrue(app.staticTexts[filename].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Save"].tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 10), app.debugDescription)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription); pending.tap()
        visible(app.buttons[filename], app)
        XCTAssertTrue(app.buttons[filename].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons[filename].tap()
        try await checkInventedOriginal(app)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        try await assertWrites(0)
        _ = try await control("online")
        // Socket recovery does not change the Simulator's Wi-Fi path. A foreground
        // launch triggers ordinary automatic sync; no private sync hook is used.
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription); pending.tap()
        let deadline = Date().addingTimeInterval(100)
        while Date() < deadline {
            let state = try await control("state")
            if state["attachReplays"] as? Int == 1 && (state["pickedDownloads"] as? Int ?? 0) > 0 { break }
            let retry = app.buttons["Retry"].firstMatch
            if retry.exists { visible(retry, app); retry.tap() }
            else { app.swipeUp() }
            try await Task.sleep(for: .seconds(1))
        }
        try await assertWrites(3)
        let final = try await control("state")
        XCTAssertEqual(final["attachReplays"] as? Int, 1)
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Native file person'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription); row.tap()
        visible(app.buttons[filename], app)
        XCTAssertTrue(app.buttons[filename].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons[filename].tap()
        try await checkInventedOriginal(app)
        _ = try await control("online")
    }

    @MainActor func testOfflineTripDocumentImport() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Sync both unopened apps before importing offline")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented trip 1'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Invented trip 3"].firstMatch.tap()
        let aiFiles = ProcessInfo.processInfo.environment["HM_CARRIED_AI_FILES"] == "1"
        let tool = aiFiles ? "ai" : "import", tools = app.buttons["hm.trip.tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 10), app.debugDescription); app.tripTool(tool)
        XCTAssertTrue(app.navigationBars[aiFiles ? "Tell the AI" : "Add documents"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(tools.waitForExistence(timeout: 10), app.debugDescription)
        try await assertWrites(0)
        app.tripTool(tool)
        if aiFiles { replaceCarriedText(app, label: "What and when", value: "Invented file-assisted request") }
        let pick = app.buttons[aiFiles ? "admin-field-file" : "admin-field-files"]
        XCTAssertTrue(pick.waitForExistence(timeout: 10), app.debugDescription); pick.tap()
        if app.buttons["Browse"].waitForExistence(timeout: 3) { app.buttons["Browse"].tap() }
        let local = app.cells["DOC.sidebar.item.On My iPhone"]
        if local.waitForExistence(timeout: 3) { local.tap() }
        let document = app.cells.matching(identifier: "HMC-invented-booking, pdf").firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 10), app.debugDescription); document.tap()
        if app.buttons["Open"].waitForExistence(timeout: 3) { app.buttons["Open"].tap() }
        let filename = "HMC-invented-booking.pdf"
        XCTAssertTrue(app.staticTexts[filename].waitForExistence(timeout: 10), app.debugDescription)
        // Cancel with selected bytes, then select them again for the explicit Save.
        app.buttons["Cancel"].tap(); try await assertWrites(0)
        app.tripTool(tool)
        if aiFiles { replaceCarriedText(app, label: "What and when", value: "Invented file-assisted request") }
        pick.tap()
        XCTAssertTrue(document.waitForExistence(timeout: 10), app.debugDescription); document.tap()
        if app.buttons["Open"].waitForExistence(timeout: 3) { app.buttons["Open"].tap() }
        XCTAssertTrue(app.staticTexts[filename].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Save"].tap()
        XCTAssertTrue(tools.waitForExistence(timeout: 10), app.debugDescription)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let pending = app.buttons["hm.carried.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription); pending.tap()
        visible(app.buttons[filename], app); app.buttons[filename].tap()
        try await checkInventedPDF(app)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        try await assertWrites(0)
        _ = try await control("online")
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription); pending.tap()
        let delivered = Date().addingTimeInterval(100)
        while Date() < delivered {
            let state = try await control("state")
            if state["attachReplays"] as? Int == 1 && (state["pickedDownloads"] as? Int ?? 0) > 0 { break }
            let retry = app.buttons["Retry"].firstMatch
            if retry.exists { visible(retry, app); retry.tap() }
            try await Task.sleep(for: .seconds(1))
        }
        try await assertWrites(1)
        let final = try await control("state")
        XCTAssertEqual(final["attachReplays"] as? Int, 1)
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        app.searchTrip(filename)
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", filename)).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription); result.tap()
        visible(app.buttons[filename], app); app.buttons[filename].tap()
        try await checkInventedPDF(app)
        if aiFiles {
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            let delete = app.buttons["Delete"]
            visible(delete, app); delete.tap(); cancelDelete(app)
            XCTAssertTrue(delete.waitForExistence(timeout: 8), app.debugDescription)
            try await assertWrites(1)
            delete.tap(); app.alerts["Delete?"].buttons["Delete"].tap()
            XCTAssertTrue(app.textFields["photo-search-field"].waitForExistence(timeout: 10), app.debugDescription)
            app.terminate(); _ = try await control("online"); app.launch()
            XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12)); app.buttons["hm.home.app.hmtrip"].tap(); pending.tap()
            XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 30), app.debugDescription)
            try await assertWrites(2)
            let deadline = Date().addingTimeInterval(20)
            var published = false
            while Date() < deadline {
                if try await control("state")["fileDeletionAcknowledged"] as? Bool == true { published = true; break }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertTrue(published)
            app.terminate(); _ = try await control("offline"); app.launch()
            openActionTrip(app)
            app.searchTrip(filename)
            XCTAssertTrue(app.staticTexts["No results"].waitForExistence(timeout: 12), app.debugDescription)
        }
        _ = try await control("online")
    }

    @MainActor func testColdOfflinePassCardsAndOriginals() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Passes must be carried before opening either app")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented trip 1'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Invented trip 3"].firstMatch.tap()
        app.tripSection("docs")
        let passes = app.buttons["hm.trip.passes"]
        XCTAssertTrue(passes.waitForExistence(timeout: 10), app.debugDescription); passes.tap()
        for (index, kind) in ["qr", "aztec", "pdf417"].enumerated() {
            XCTAssertTrue(app.staticTexts["\(index + 1) of 3"].waitForExistence(timeout: 10), app.debugDescription)
            let image = app.images["hm.pass.symbol"].firstMatch
            XCTAssertTrue(image.waitForExistence(timeout: 10), app.debugDescription)
            let page = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "hm.pass.page.")).firstMatch
            for _ in 0..<8 {
                let viewport = page.frame.intersection(app.frame).insetBy(dx: 0, dy: 24)
                let frame = image.frame
                if viewport.contains(frame) { break }
                let movement = frame.maxY > viewport.maxY ? min(180, frame.maxY - viewport.maxY + 8) : -min(180, viewport.minY - frame.minY + 8)
                let start = page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -movement)))
            }
            XCTAssertTrue(page.frame.intersection(app.frame).insetBy(dx: 0, dy: 8).contains(image.frame), "The entire rendered symbol must be visible")
            let sample = XCTAttachment(screenshot: image.screenshot())
            sample.name = "carried-symbol-" + kind; sample.lifetime = .keepAlways; add(sample)
            let original = app.buttons["hm.pass.original." + kind]
            visible(original, app); original.tap()
            XCTAssertTrue(app.staticTexts["Wallet pass"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.buttons["Share or save file"].waitForExistence(timeout: 10), app.debugDescription)
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.staticTexts["\(index + 1) of 3"].waitForExistence(timeout: 10), app.debugDescription)
            if index < 2 { app.buttons["hm.pass.next"].tap() }
        }
        try await assertWrites(0)
        let final = try await control("state")
        XCTAssertEqual(final["offlineBusinessReads"] as? Int, 0)
        _ = try await control("online")
    }

    @MainActor private func checkInventedPDF(_ app: XCUIApplication) async throws {
        // A document's page opens the file at once; a waiting change shows its Preview first.
        if app.buttons["Preview"].waitForExistence(timeout: 4) { app.buttons["Preview"].tap() }
        XCTAssertTrue(app.staticTexts["Invented trip doc, page 1"].waitForExistence(timeout: 10), app.debugDescription)
        let scroll = app.scrollViews.firstMatch
        if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Invented trip doc, page 2"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].tap()
    }

    @MainActor private func checkInventedOriginal(_ app: XCUIApplication) async throws {
        let preview = app.buttons["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        preview.tap()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "label CONTAINS 'Invented native provider attachment'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].tap()
    }

    @MainActor func testAccountBoundaryAndRetainedOfflineDraft() async throws {
        continueAfterFailure = false
        monitorSignInPrompts()
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        try await signIn(app, user: "alice")
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        openPerson(app, name: "Person 057")
        app.buttons["Edit"].tap(); setName(app, "Offline Person 057")
        app.buttons["admin-field-tree"].tap(); app.buttons["Invented North"].tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Offline Person 057"].waitForExistence(timeout: 8), app.debugDescription)
        signOut(app)
        app.terminate(); app.launch()
        XCTAssertTrue(app.textFields["Username"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["hm.home.app.hmtree"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline Person 057'")).firstMatch.exists)
        _ = try await control("online")
        try await signIn(app, user: "bob")
        openPerson(app, name: "Bob Person 057")
        XCTAssertEqual(app.staticTexts["hm.field.description"].label, "Description, Bob Never opened person detail")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline Person 057'")).firstMatch.exists)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        openOfflineMode(app, title: "HMTree")
        app.buttons["hm.offline.changes"].tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 8), app.debugDescription)
        returnHome(app)
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        openPerson(app, name: "Bob Person 057")
        XCTAssertEqual(app.staticTexts["hm.field.description"].label, "Description, Bob Never opened person detail")
        try await assertWrites(0)
        signOut(app)
        _ = try await control("online")
        try await signIn(app, user: "alice")
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if try await control("state")["businessWrites"] as? Int == 1 { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        try await assertWrites(1)
        app.terminate(); _ = try await control("offline"); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        openPerson(app, name: "Offline Person 057")
        XCTAssertEqual(app.staticTexts["hm.field.description"].label, "Description, Never opened person detail")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bob Person 057'")).firstMatch.exists)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        // Nothing waits any more, so the band below the app is gone; the count is in Offline mode.
        openOfflineMode(app, title: "HMTree")
        app.buttons["hm.offline.changes"].tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 8), app.debugDescription)
        _ = try await control("online")
    }

    @MainActor private func monitorSignInPrompts() {
        addUIInterruptionMonitor(withDescription: "Sign-in system prompts") { prompt in
            for label in ["Not Now", "Don’t Allow", "Don't Allow"] where prompt.buttons[label].exists {
                prompt.buttons[label].tap(); return true
            }
            return false
        }
    }

    @MainActor private func signIn(_ app: XCUIApplication, user: String) async throws {
        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 12), app.debugDescription)
        username.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        username.typeText(user)
        let password = app.secureTextFields["sign-in-passphrase"]
        XCTAssertTrue(password.waitForExistence(timeout: 5), app.debugDescription)
        password.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); password.typeText(user + "-pass")
        visible(app.buttons["Sign in"], app); app.buttons["Sign in"].tap()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        for _ in 0..<3 {
            if deny.waitForExistence(timeout: 2) { deny.tap() } else { break }
        }
        // Existence queries do not invoke interruption monitors. A neutral header tap
        // dismisses Save Password before the next tile tap can be consumed by it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            let accounts = try await control("state")["accountComplete"] as? [String: [String]] ?? [:]
            if Set(accounts[user] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Both unopened apps must carry the verified account")
    }

    @MainActor private func signOut(_ app: XCUIApplication) {
        returnHome(app)
        let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 10), app.debugDescription)
        account.tap(); app.buttons["Sign out"].tap(); app.alerts.buttons["Sign out"].tap()
        XCTAssertTrue(app.textFields["Username"].waitForExistence(timeout: 15), app.debugDescription)
    }

    @MainActor private func openOfflineMode(_ app: XCUIApplication, title: String) {
        app.buttons[title + " menu"].tap()
        app.buttons["hm.offline.settings"].tap()
        XCTAssertTrue(app.navigationBars.matching(NSPredicate(format: "identifier ENDSWITH ' offline'")).firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor private func returnHome(_ app: XCUIApplication) {
        for _ in 0..<4 {
            if app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch.exists { return }
            if app.buttons["HMC home"].exists { app.buttons["HMC home"].tap() }
            else { app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap() }
        }
        XCTFail("Expected the normal Back and Home path to reach the account menu")
    }

    @MainActor private func openPerson(_ app: XCUIApplication, name: String) {
        app.buttons["hm.home.app.hmtree"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap(); search.typeText(name + "\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription); row.tap()
        XCTAssertTrue(app.staticTexts["hm.field.description"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor func testDeleteCancellation() async throws {
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 20))
        let deadline = Date().addingTimeInterval(40)
        while Date() < deadline {
            if Set(try await control("state")["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        app.buttons["hm.home.app.hmtree"].tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("Person 057\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Person 057'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10)); row.tap()
        let delete = app.buttons.matching(NSPredicate(format: "label == 'Delete'")).firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10)); delete.tap()
        try await Task.sleep(for: .seconds(2))
        _ = try await control("capture")
        cancelDelete(app)
        try await assertWrites(0)
    }
    @MainActor private func control(_ value: String) async throws -> [String: Any] {
        let port = ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!
        let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/__carried/\(value)")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    @MainActor func testUnopenedAppsColdStartTripsPeopleAndFullPDFWithoutNetwork() async throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmCarriedProbe", "-hmCarriedMarkDelay", "0", "-hmcOrigin", "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_CARRIED_PORT"]!, "-hmSignIn", "alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_CARRIED_LARGE"] == "1" { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        let browser = ProcessInfo.processInfo.environment["HM_CARRIED_BROWSER"] == "1"
        if browser { app.launchArguments.removeLast(2) }
        if ProcessInfo.processInfo.environment["HM_CARRIED_UPGRADE"] == "1" {
            let baseline = try await control("baseline")
            XCTAssertNotNil(baseline["baselineVersion"])
        }
        app.launch()
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        if browser {
            XCTAssertTrue(app.buttons["hm.signin.passkey"].waitForExistence(timeout: 15), app.debugDescription)
            app.buttons["hm.signin.passkey"].tap()
            let consent = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Continue"]
            if consent.waitForExistence(timeout: 5) { consent.tap() }
        }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let deadline = Date().addingTimeInterval(40)
        var complete = false
        while Date() < deadline {
            let state = try await control("state")
            if Set(state["complete"] as? [String] ?? []) == Set(["hmtrip", "hmtree"]) { complete = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(complete, "Unopened apps must sync fully from Home")
        try await metadataFailureKeepsItsOwnNotice(app)
        app.terminate()
        _ = try await control("offline")
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented trip 1'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Invented trip 3"].firstMatch.tap()
        XCTAssertTrue(app.buttons["hm.trip.disclosure.r3"].waitForExistence(timeout: 8), app.debugDescription)
        app.tripSection("docs")
        XCTAssertTrue(app.buttons["hm.trip.map"].waitForExistence(timeout: 10), app.debugDescription); app.buttons["hm.trip.map"].tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Share or save map"].waitForExistence(timeout: 10), app.debugDescription)
        try await Task.sleep(for: .seconds(2))
        _ = try await control("map-capture")
        app.buttons["Share or save map"].tap()
        let closeShare = app.buttons["header.closeButton"]
        XCTAssertTrue(closeShare.waitForExistence(timeout: 8), app.debugDescription)
        // The remote system sheet exposes its button before its opening animation
        // accepts taps. Wait for that presentation, then require actual dismissal.
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(closeShare.isHittable, app.debugDescription)
        closeShare.tap()
        XCTAssertTrue(closeShare.waitForNonExistence(timeout: 10), app.debugDescription)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["hm.trip.kit"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["hm.trip.kit"].tap()
        let preview = app.buttons["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        preview.tap()
        XCTAssertTrue(app.staticTexts["Invented trip kit, page 1"].waitForExistence(timeout: 10), app.debugDescription)
        let scroll = app.scrollViews.firstMatch
        if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Invented trip kit, page 2"].waitForExistence(timeout: 10), app.debugDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Cold offline full PDF"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].tap()
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["HMC home"].tap()
        app.buttons["hm.home.app.hmtree"].tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap(); search.typeText("Person 057\n")
        let person = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Person 057'")).firstMatch
        XCTAssertTrue(person.waitForExistence(timeout: 10), app.debugDescription)
        person.tap()
        XCTAssertTrue(app.staticTexts["hm.field.description"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.staticTexts["hm.field.description"].label, "Description, Never opened person detail")
        let detail = XCTAttachment(screenshot: app.screenshot()); detail.name = "Cold offline unvisited tree person"; detail.lifetime = .keepAlways; add(detail)
        let state = try await control("state")
        XCTAssertEqual(state["businessWrites"] as? Int, 0)
        XCTAssertEqual(state["offlineBusinessReads"] as? Int, 0)
        app.buttons["Edit"].tap()
        let name = app.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), app.debugDescription)
        name.tap(); name.press(forDuration: 1.2)
        for _ in 0..<6 {
            if app.menuItems["Select All"].exists || app.buttons["Select All"].exists { break }
            let next = app.buttons["Next Page"]
            if next.exists && next.isHittable { next.tap() } else { break }
        }
        let selectAll = app.menuItems["Select All"].exists ? app.menuItems["Select All"] : app.buttons["Select All"]
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), app.debugDescription)
        selectAll.tap(); name.typeText("Offline Person 057")
        XCTAssertEqual(name.value as? String, "Offline Person 057")
        let done = app.buttons["hm.form.keyboard.done"]
        if done.exists { done.tap() }
        let picker = app.buttons["admin-field-tree"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
        picker.tap(); app.buttons["Invented North"].tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Offline Person 057"].waitForExistence(timeout: 8), app.debugDescription)
        app.terminate()
        if ProcessInfo.processInfo.environment["HM_CARRIED_UPGRADE"] == "1" {
            let upgraded = try await control("upgrade")
            XCTAssertEqual(upgraded["upgraded"] as? Bool, true)
        }
        app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 10), app.debugDescription)
        app.textFields["Search"].tap(); app.textFields["Search"].typeText("Offline Person 057\n")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline Person 057'")).firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Pending changes: 1"].waitForExistence(timeout: 5), app.debugDescription)
        _ = try await control("online")
        app.buttons["Sync now"].tap()
        if ProcessInfo.processInfo.environment["HM_CARRIED_RECOVERY"] == "1" {
            try await recoverAndDelete(app)
            return
        }
        if ProcessInfo.processInfo.environment["HM_CARRIED_CONFLICT"] == "1" {
            let pending = app.buttons["hm.carried.pending"]
            XCTAssertTrue(pending.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(pending.frame.height, 44)
            pending.tap()
            XCTAssertTrue(app.staticTexts["Current server values"].waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Concurrent Person 057'")).firstMatch.exists, app.debugDescription)
            let unresolved = try await control("state")
            XCTAssertEqual(unresolved["businessWrites"] as? Int, 0)
            app.terminate(); app.launch()
            XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
            app.buttons["hm.home.app.hmtree"].tap()
            XCTAssertTrue(app.buttons["Pending changes: 1"].waitForExistence(timeout: 10), app.debugDescription)
            app.buttons["Pending changes: 1"].tap()
            XCTAssertTrue(app.buttons["Keep my draft"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Offline Person 057'")).firstMatch.exists, app.debugDescription)
            let reopened = try await control("state")
            XCTAssertEqual(reopened["businessWrites"] as? Int, 0)
            app.buttons["Keep my draft"].tap()
            XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 15), app.debugDescription)
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        }
        let until = Date().addingTimeInterval(30)
        var delivered = false
        while Date() < until {
            if try await control("state")["businessWrites"] as? Int == 1 { delivered = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(delivered, "Exactly one queued change must reach the fixture")
        openOfflineMode(app, title: "HMTree")
        app.buttons["hm.offline.changes"].tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        _ = try await control("refuse")
        app.buttons["hm.offline.sync"].tap()
        XCTAssertTrue(app.staticTexts["Access needs verification"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline Person 057'")).firstMatch.exists)
        _ = try await control("grant")
        app.buttons["Retry connection"].tap()
        XCTAssertTrue(app.buttons["hm.carried.home"].waitForNonExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline Person 057'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor private func metadataFailureKeepsItsOwnNotice(_ app: XCUIApplication) async throws {
        _ = try await control("metadata-fail")
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let deadline = Date().addingTimeInterval(15)
        var otherFinished = false
        while Date() < deadline {
            let state = try await control("state")
            if (state["metadataFailures"] as? Int ?? 0) > 0 && (state["otherAppSyncsAfterFailure"] as? Int ?? 0) > 0 { otherFinished = true; break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(otherFinished, "Exercise another app's successful walk after the metadata failure")
        let unmarkedWhileOffline = NSPredicate(format: "NOT (value CONTAINS 'Sync needs attention')")
        XCTAssertTrue(unmarkedWhileOffline.evaluate(with: app.buttons["hm.home.app.hmtrip"]), app.debugDescription)
        app.buttons["hm.home.app.hmtrip"].tap()
        XCTAssertFalse(app.buttons["hm.carried.quiet.hmtrip"].exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["hm.carried.error.hmtrip"].exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented trip'")).firstMatch.exists, app.debugDescription)
        _ = try await control("metadata-grant")
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtrip"].waitForExistence(timeout: 20), app.debugDescription)
        let unmarked = NSPredicate(format: "NOT (value CONTAINS 'Sync needs attention')")
        XCTAssertTrue(XCTWaiter().wait(for: [expectation(for: unmarked, evaluatedWith: app.buttons["hm.home.app.hmtrip"])], timeout: 15) == .completed, app.debugDescription)
    }

    @MainActor private func setName(_ app: XCUIApplication, _ value: String) {
        let field = app.textFields["Name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        let existing = field.value as? String ?? ""
        if !existing.isEmpty, existing != field.placeholderValue {
            field.press(forDuration: 1.2)
            for _ in 0..<6 {
                if app.menuItems["Select All"].exists || app.buttons["Select All"].exists { break }
                let next = app.buttons["Next Page"]
                if next.exists && next.isHittable { next.tap() } else { break }
            }
            let all = app.menuItems["Select All"].exists ? app.menuItems["Select All"] : app.buttons["Select All"]
            XCTAssertTrue(all.waitForExistence(timeout: 5), app.debugDescription)
            all.tap()
        }
        field.typeText(value)
        XCTAssertEqual(field.value as? String, value)
        if app.buttons["hm.form.keyboard.done"].exists { app.buttons["hm.form.keyboard.done"].tap() }
    }

    @MainActor private func pendingAfterRestart(_ app: XCUIApplication) {
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        XCTAssertTrue(app.buttons["hm.carried.pending"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["hm.carried.pending"].tap()
    }

    /// Reopened online, the changes go at once, so the Pending changes row may be gone before it can
    /// be tapped. Returns whether its page is open.
    @MainActor @discardableResult
    private func settled(_ app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let row = app.buttons["hm.carried.pending"]
        XCTAssertTrue(app.staticTexts["photo-title"].waitForExistence(timeout: 10), app.debugDescription)
        if row.waitForNonExistence(timeout: 10) { return false }
        row.tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: timeout), app.debugDescription)
        return true
    }
    @MainActor private func assertWrites(_ expected: Int) async throws {
        // The words "may have reached the server" can stand from an attempt made while offline, so
        // they do not say that this send is through: wait for it, then count exactly.
        let deadline = Date().addingTimeInterval(20)
        var count = try await control("state")["businessWrites"] as? Int
        while let now = count, now < expected, Date() < deadline {
            try await Task.sleep(for: .milliseconds(250))
            count = try await control("state")["businessWrites"] as? Int
        }
        XCTAssertEqual(count, expected)
    }

    @MainActor private func cancelDelete(_ app: XCUIApplication) {
        let dialog = app.alerts["Delete?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 5), app.debugDescription)
        if dialog.buttons["Cancel"].exists { dialog.buttons["Cancel"].tap() }
        else { app.otherElements["PopoverDismissRegion"].tap() }
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    /// As `visible`, for a row that may stand above what is on screen.
    @MainActor private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<10 where !(element.exists && element.isHittable) { app.swipeUp() }
        for _ in 0..<14 where !(element.exists && element.isHittable) {
            // Below the bar and short: a pull past the top closes the page.
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }
    @MainActor private func visible(_ element: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<10 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }

    @MainActor private func recoverAndDelete(_ app: XCUIApplication) async throws {
        app.buttons["hm.carried.pending"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Invented validation refusal'")).firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(0)
        pendingAfterRestart(app)
        visible(app.buttons["Edit draft"], app)
        XCTAssertTrue(app.buttons["Edit draft"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Edit draft"].tap()
        XCTAssertEqual(app.textFields["Name"].value as? String, "Offline Person 057")
        app.buttons["Cancel"].tap()
        try await assertWrites(0)
        visible(app.buttons["Edit draft"], app); app.buttons["Edit draft"].tap()
        setName(app, "Corrected Person 057")
        app.buttons["Save"].tap()
        visible(app.staticTexts["The server item was deleted. Your draft is retained."], app)
        XCTAssertTrue(app.staticTexts["The server item was deleted. Your draft is retained."].waitForExistence(timeout: 15), app.debugDescription)
        _ = try await control("offline")
        pendingAfterRestart(app)
        let recreate = app.buttons["Recreate · New person"]
        visible(recreate, app)
        XCTAssertTrue(recreate.waitForExistence(timeout: 10), app.debugDescription)
        recreate.tap()
        XCTAssertEqual(app.textFields["Name"].value as? String, "Corrected Person 057")
        app.buttons["Cancel"].tap()
        try await assertWrites(0)
        visible(recreate, app); recreate.tap(); setName(app, "Recreated Person 057")
        app.buttons["Save"].tap()
        pendingAfterRestart(app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Recreated Person 057'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        try await assertWrites(0)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap()
        app.buttons["hm.carried.pending"].tap()
        visible(app.staticTexts["The send may have reached the server. Retry reconciles the same operation."], app)
        XCTAssertTrue(app.staticTexts["The send may have reached the server. Retry reconciles the same operation."].waitForExistence(timeout: 15), app.debugDescription)
        _ = try await control("offline")
        pendingAfterRestart(app)
        XCTAssertFalse(app.buttons["Discard draft"].exists, app.debugDescription)
        visible(app.buttons["Retry"], app)
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 8), app.debugDescription)
        _ = try await control("online")
        app.buttons["Retry"].tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(1)
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        _ = try await control("offline")
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap(); search.typeText("Recreated Person 057\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Recreated Person 057'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        // Before opening the dialog this is the detail's toolbar action.
        let delete = app.buttons.matching(NSPredicate(format: "label == 'Delete'")).firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 8), app.debugDescription)
        delete.tap()
        cancelDelete(app)
        try await assertWrites(1)
        delete.tap()
        let confirm = app.alerts["Delete?"].buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(app.buttons["Pending changes: 1"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(row.exists, app.debugDescription)
        pendingAfterRestart(app)
        XCTAssertTrue(app.staticTexts["native-created"].waitForExistence(timeout: 8), app.debugDescription)
        try await assertWrites(1)
        _ = try await control("online")
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        app.buttons["Sync now"].tap(); app.buttons["hm.carried.pending"].tap()
        XCTAssertTrue(app.staticTexts["No pending changes"].waitForExistence(timeout: 15), app.debugDescription)
        try await assertWrites(2)
        _ = try await control("offline")
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["hm.home.app.hmtree"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["hm.home.app.hmtree"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap(); search.typeText("Recreated Person 057\n")
        XCTAssertTrue(app.staticTexts["No match"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(row.exists, app.debugDescription)
        XCTAssertTrue(app.buttons["Offline changes"].exists, app.debugDescription)
        _ = try await control("online")
    }
}
