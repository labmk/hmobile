import Foundation
import HMSDK
import Photos
import XCTest

final class CollectionAlbumChecks: XCTestCase {
    private var usesBoard: Bool { ProcessInfo.processInfo.environment["HM_ALBUMS_BOARD"] == "1" }
    @MainActor private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_ALBUMS_PORT"]! }
    @MainActor private func control(_ value: String, body: [String:String]? = nil) async throws -> [String:Any] {
        var r = URLRequest(url: URL(string:origin + "/__albums/" + value)!)
        if let body { r.httpMethod = "POST"; r.httpBody = try JSONSerialization.data(withJSONObject:body) }
        let (data,response) = try await URLSession.shared.data(for:r)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
        return try JSONSerialization.jsonObject(with:data) as! [String:Any]
    }
    private func ids() -> Set<String> {
        var ids:Set<String> = []
        PHAsset.fetchAssets(with:nil).enumerateObjects { a,_,_ in ids.insert(a.localIdentifier) }
        return ids
    }
    private func album(_ id:String) -> PHAssetCollection? { PHAssetCollection.fetchAssetCollections(withLocalIdentifiers:[id],options:nil).firstObject }
    private func members(_ id:String) -> [String] {
        guard let album = album(id) else { return [] }
        var ids:[String] = []; PHAsset.fetchAssets(in:album,options:nil).enumerateObjects { a,_,_ in ids.append(a.localIdentifier) };return ids
    }
    private func named(_ title:String) -> [String] {
        var result:[String] = []
        PHAssetCollection.fetchAssetCollections(with:.album,subtype:.albumRegular,options:nil).enumerateObjects { a,_,_ in if a.localizedTitle == title { result.append(a.localIdentifier) } }
        return result
    }
    @MainActor private func visible(_ app:XCUIApplication,_ element:XCUIElement) {
        for _ in 0..<12 {
            if element.isHittable { return }
            if element.exists && element.frame.maxY < 150 { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable,app.debugDescription)
    }
    @MainActor private func original(_ id:String) async throws -> Data {
        let asset = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers:[id],options:nil).firstObject)
        let resource = try XCTUnwrap(PHAssetResource.assetResources(for:asset).first{$0.type == .photo})
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:file)}
        try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,any Error>) in
            PHAssetResourceManager.default().writeData(for:resource,toFile:file,options:nil) { error in
                if let error {c.resume(throwing:error)} else {c.resume()}
            }
        }
        return try Data(contentsOf:file)
    }
    @MainActor private func settings(_ app:XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format:"label IN %@",["Don’t Allow","Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout:2) { deny.tap() }
        let account = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Account:'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout:20));account.tap();app.buttons["App settings"].firstMatch.tap()
        if usesBoard {
            visible(app, app.staticTexts["Photos albums"].firstMatch)
            XCTAssertFalse(app.switches["hm.albums.enabled"].exists)
        } else {
            let toggle=app.switches["hm.albums.enabled"];visible(app,toggle);XCTAssertTrue(toggle.exists)
        }
    }
    @MainActor private func wait(_ app:XCUIApplication,_ text:String) {
        let status = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",text)).firstMatch
        // The large-text List may not materialize this row until it is scrolled into view.
        for _ in 0..<18 {
            if status.waitForExistence(timeout:1) { visible(app,status); return }
            app.swipeUp()
        }
        XCTFail("Expected result was not rendered: " + text + "\n" + app.debugDescription)
    }
    @MainActor private func sync(_ app:XCUIApplication) {
        let button=app.buttons["hm.albums.sync"];visible(app,button);XCTAssertTrue(button.isEnabled);button.tap()
    }
    @MainActor private func shot(_ app:XCUIApplication,_ title:String) { let a=XCTAttachment(screenshot:app.screenshot());a.name=title;a.lifetime = .keepAlways;add(a) }
    @MainActor func testDeviceAlbumOnlyPublishesProspectiveChanges() async throws {
        continueAfterFailure = false
        let library = OwnedPhotoLibrary()
        let files = ["seed.png", "foreign.png"]
        var originals: [String] = []
        for name in files {
            let (bytes, _) = try await URLSession.shared.data(from: URL(string: origin + "/__albums/" + name)!)
            let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: file) }
            try bytes.write(to: file)
            originals.append(try await library.create(.asset(file, "image/png"), reserve: { _ in }))
        }
        let older = try await library.create(.album("Preexisting device album"), reserve: { _ in })
        _ = try await control("assets", body: ["one": originals[0], "two": originals[1]])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin, "-hmSignIn", "alice:alice-pass"]
        app.launch(); defer { app.terminate() }
        settings(app)
        wait(app, "Album sync complete.")
        let all = ids()
        let initial = try await control("stats")
        XCTAssertTrue((initial["outgoing"] as? [[String: Any]])?.isEmpty == true)
        let historyBaseline = try await library.albumHistory(since: nil)
        try await library.replaceAlbum(older, title: "Preexisting album renamed", assets: [originals[0]])
        let owned = try await library.create(.album("Prospective device album"), reserve: { _ in })
        try await library.replaceAlbum(owned, title: "Prospective device album", assets: [originals[0]])
        let history = try await library.albumHistory(since: historyBaseline.token)
        XCTAssertFalse(history.baseline)
        XCTAssertTrue(history.inserted.contains(owned), "Photos inserted IDs: \(history.inserted)")
        XCTAssertEqual(history.current[owned]?.assets, [originals[0]])
        _ = try await control("phase?value=lost-reply")
        sync(app); wait(app, "Albums were not fully synced:")
        app.terminate()
        app.launch()
        settings(app)
        wait(app, "Album sync complete.")
        let remote = try await control("stats")["remote"] as? [String: Any]
        XCTAssertEqual(remote?["title"] as? String, "Prospective device album")
        try await library.replaceAlbum(owned, title: "Prospective device album", assets: [originals[1]])
        sync(app); wait(app, "Album sync complete.")
        let updated = try await control("stats")["remote"] as? [String: Any]
        XCTAssertEqual(updated?["items"] as? [String], ["hm://hmfoto/photograph/1"])
        try await library.replaceAlbum(owned, title: "Device album renamed", assets: [originals[1]])
        sync(app); wait(app, "Album sync complete.")
        let renamed = try await control("stats")["remote"] as? [String: Any]
        XCTAssertEqual(renamed?["title"] as? String, "Device album renamed")
        _ = try await control("phase?value=conflict")
        try await library.replaceAlbum(owned, title: "Stale edit", assets: [originals[1]])
        sync(app); wait(app, "Photo sync settings changed.")
        sync(app); wait(app, "Album sync complete.")
        let unchanged = try await control("stats")["remote"] as? [String: Any]
        XCTAssertEqual(unchanged?["title"] as? String, "Device album renamed")
        let deletion = Task.detached { try await library.deleteAlbum(owned) }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirmation = springboard.alerts.firstMatch
        guard confirmation.waitForExistence(timeout: 10) else {
            XCTFail("Photos did not show the synthetic album deletion prompt")
            return
        }
        XCTAssertTrue(confirmation.staticTexts.allElementsBoundByIndex.map(\.label).joined().contains("Stale edit"))
        confirmation.buttons["Delete"].tap()
        try await deletion.value
        sync(app); wait(app, "Album sync complete.")
        XCTAssertEqual(ids(), all)
        XCTAssertEqual(members(older), [originals[0]])
        let final = try await control("stats")
        XCTAssertTrue(final["remote"] is NSNull)
        shot(app, "Prospective album sync complete")
    }
    @MainActor func testExplicitConsentCompleteSyncReorderRetryScopeAndTombstone() async throws {
        continueAfterFailure=false
        addUIInterruptionMonitor(withDescription:"Invented owned-album removal") { alert in
            if alert.label.contains("Notifications") {
                let deny=alert.buttons.matching(NSPredicate(format:"label IN %@",["Don’t Allow","Don't Allow"])).firstMatch
                guard deny.exists else {return false};deny.tap();return true
            }
            guard alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator:" ").lowercased().contains("album") else { return false }
            let button=alert.buttons.matching(NSPredicate(format:"label IN %@",["Delete","Delete Album"])).firstMatch
            guard button.exists else {return false}; button.tap();return true
        }
        let authorized = await OwnedPhotoLibrary().authorized(); XCTAssertTrue(authorized)
        let (bytes,_) = try await URLSession.shared.data(from:URL(string:origin + "/__albums/seed.png")!)
        let file=URL.temporaryDirectory.appendingPathComponent(UUID().uuidString+".png");try bytes.write(to:file)
        defer { try? FileManager.default.removeItem(at:file) }
        let library=OwnedPhotoLibrary()
        let seed=try await library.create(.asset(file,"image/png"),reserve:{_ in})
        let unrelated=try await library.create(.album("Invented collection"),reserve:{_ in})
        try await library.replaceAlbum(unrelated,title:"Invented collection",assets:[seed])
        let before=ids();_ = try await control("seed",body:["id":seed])
        let app=XCUIApplication(bundleIdentifier:"com.arzumani.hmobile")
        app.launchArguments=["-hmPinchProbe","-hmcOrigin",origin,"-hmSignIn","alice:alice-pass"]
        if ProcessInfo.processInfo.environment["HM_ALBUMS_LARGE"] == "1" {app.launchArguments += ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]}
        app.launch();defer {app.terminate()};settings(app)
        XCTAssertEqual(ids(),before);XCTAssertEqual(named("Invented collection"),[unrelated])
        let toggle=app.switches["hm.albums.enabled"]
        if !usesBoard {
            XCTAssertEqual(toggle.value as? String,"0")
            shot(app,"Album sync off by default")
            toggle.switches.firstMatch.tap()
            let enable=app.buttons["Enable album sync"];XCTAssertTrue(enable.waitForExistence(timeout:5));enable.tap()
        }
        let progress = app.descendants(matching:.any)["hm.albums.progress"].firstMatch
        for _ in 0..<10 {
            if progress.exists && progress.frame.minY >= 116 && progress.frame.maxY < app.frame.maxY - 20 { break }
            app.swipeUp()
        }
        XCTAssertTrue(progress.waitForExistence(timeout:20))
        XCTAssertGreaterThanOrEqual(progress.frame.minY,116)
        XCTAssertLessThan(progress.frame.maxY,app.frame.maxY-20)
        let busyButton = app.buttons["hm.albums.sync"]; XCTAssertTrue(busyButton.exists); XCTAssertFalse(busyButton.isEnabled)
        let busyFrame = busyButton.frame
        XCTAssertEqual(ids(),before) // Transfer still held: no premature library mutation.
        shot(app,"Visible original transfer progress")
        _ = try await control("release")
        wait(app,"Albums are up to date.")
        XCTAssertEqual(busyButton.frame.minY,busyFrame.minY,accuracy:1)
        let result = app.staticTexts["Albums are up to date."]
        let completed = app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH 'Last complete sync:'")).firstMatch
        visible(app,completed)
        let maxGap:CGFloat = ProcessInfo.processInfo.environment["HM_ALBUMS_LARGE"] == "1" ? 180 : 80
        XCTAssertLessThan(completed.frame.minY-result.frame.maxY,maxGap,"Progress reservation must remain compact after completion")
        let owned=try XCTUnwrap(named("Invented collection").first{$0 != unrelated})
        let first=members(owned);XCTAssertEqual(first.count,2);XCTAssertEqual(first.first,seed)
        let foreign=try XCTUnwrap(first.last);XCTAssertNotEqual(foreign,seed)
        let (foreignBytes,_) = try await URLSession.shared.data(from:URL(string:origin + "/__albums/foreign.png")!)
        let heldOriginal = try await original(foreign); XCTAssertEqual(heldOriginal,foreignBytes)
        let heldSeed = try await original(seed); XCTAssertEqual(heldSeed,bytes)
        XCTAssertEqual(ids().subtracting(before),[foreign]);XCTAssertEqual(members(unrelated),[seed])
        XCTAssertTrue(named("Shared collection").isEmpty)
        let all=ids();shot(app,"Complete owned album sync")
        _ = try await control("phase?value=reorder");sync(app);wait(app,"Albums are up to date.")
        XCTAssertEqual(album(owned)?.localizedTitle,"Renamed collection");XCTAssertEqual(members(owned),[foreign,seed])
        // A second page fails after metadata for a different order/title. No partial replacement.
        _ = try await control("phase?value=partial");sync(app);wait(app,"Albums were not fully synced:")
        XCTAssertEqual(album(owned)?.localizedTitle,"Renamed collection");XCTAssertEqual(members(owned),[foreign,seed]);XCTAssertEqual(ids(),all)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:"label CONTAINS 'HMSDK.'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS 'Invented interrupted walk'")).firstMatch.exists)
        shot(app,"Interrupted sync preserves owned album")
        _ = try await control("phase?value=reorder");sync(app);wait(app,"Albums are up to date.")
        app.terminate();app.launch();settings(app)
        wait(app,"Albums are up to date.")
        XCTAssertEqual(named("Renamed collection"),[owned]);XCTAssertEqual(ids(),all)
        // A changed scope causes a new full snapshot, reducing only the owned membership.
        _ = try await control("phase?value=scope");sync(app);wait(app,"Albums are up to date.")
        XCTAssertEqual(members(owned),[foreign]);XCTAssertEqual(ids(),all)
        _ = try await control("phase?value=delete");sync(app)
        let springboard = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        let deletion = springboard.alerts.firstMatch
        if deletion.waitForExistence(timeout:5) {
            let diagnostic = XCTAttachment(screenshot:XCUIScreen.main.screenshot());diagnostic.name="Photos album removal confirmation";diagnostic.lifetime = .keepAlways;add(diagnostic)
            XCTAssertTrue(deletion.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator:" ").lowercased().contains("album"),deletion.debugDescription)
            let allow = deletion.buttons.matching(NSPredicate(format:"label IN %@",["Delete","Delete Album"])).firstMatch
            XCTAssertTrue(allow.exists,deletion.debugDescription);allow.tap()
        }
        let removalShot=XCTAttachment(screenshot:XCUIScreen.main.screenshot());removalShot.name="System screen during album removal";removalShot.lifetime = .keepAlways;add(removalShot)
        app.navigationBars.firstMatch.staticTexts["App settings"].tap() // permits the guarded system interruption monitor
        wait(app,"Albums are up to date.")
        XCTAssertNil(album(owned));XCTAssertEqual(members(unrelated),[seed]);XCTAssertEqual(ids(),all)
        if !usesBoard {
            visible(app,toggle);toggle.switches.firstMatch.swipeLeft()
            XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == '0'"),object:toggle)],timeout:5),.completed)
            wait(app,"Sync is off.");shot(app,"Album sync disabled, photos retained")
        }
        let stats=try await control("stats")
        XCTAssertEqual(stats["originalDownloads"] as? Int,1)
        XCTAssertEqual(stats["writes"] as? Int,0)
        let proof:[String:Any] = ["seed":seed,"foreign":foreign,"owned":owned,"unrelated":unrelated,"allAssetsRetained":ids()==all,"sameTitleUntouched":members(unrelated)==[seed]]
        let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:proof,options:[.sortedKeys]),uniformTypeIdentifier:"public.json");attachment.name="Independent Photos identity proof";attachment.lifetime = .keepAlways;add(attachment)
    }
}
