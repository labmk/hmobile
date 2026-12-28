import Photos
import XCTest

final class MediaCleanupChecks: XCTestCase {
    private var origin: URL { URL(string: "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_MEDIA_PORT"]!)! }
    @MainActor private func mode(_ value: String) async throws {
        var request = URLRequest(url: origin.appendingPathComponent("_media/mode"))
        request.httpMethod = "POST"; request.httpBody = Data(value.utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }
    @MainActor private func visible(_ app: XCUIApplication, _ item: XCUIElement) {
        for _ in 0..<8 {
            if item.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(item.isHittable, app.debugDescription)
    }
    @MainActor private func scan(_ app: XCUIApplication, expected: Int) {
        let check = app.buttons["Check"]
        visible(app, check); check.tap()
        let result = app.buttons["Delete \(expected) from this phone"]
        XCTAssertTrue(result.waitForExistence(timeout: 30), app.debugDescription)
        visible(app, result)
        XCTAssertEqual(result.isEnabled, expected > 0)
    }
    @MainActor func testContentFiltersCompletePartsAndDeletion() async throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin.absoluteString, "-hmSignIn", "alice:alice-pass"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format:"label IN %@",["Don’t Allow","Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
        let account = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Account:'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 20)); account.tap()
        app.buttons["App settings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Free up space"].waitForExistence(timeout: 10)); app.buttons["Free up space"].tap()
        scan(app, expected: 13) // Thirteen ordinary photos plus one Live Photo, minus one favourite.
        let warning = app.staticTexts.matching(NSPredicate(format:"label CONTAINS 'original HEIC files are not retained'")).firstMatch
        visible(app, warning); XCTAssertTrue(warning.isHittable)
        for (value, expected) in [("missing-motion",12),("missing-edit",12),("wrong-size",0),("wrong-hash",0),("undone",0),("full",13)] {
            try await mode(value)
            // Return to the filters before each scan, avoiding stale review elements.
            app.swipeDown(); app.swipeDown()
            scan(app, expected: expected)
        }
        app.swipeDown(); app.swipeDown()
        let keep = app.buttons["Invented keep"]
        visible(app, keep); keep.tap(); scan(app, expected: 12)
        let button = app.buttons["Delete 12 from this phone"]
        visible(app, button); button.tap()
        let alert = springboard.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let cancel = alert.buttons.matching(NSPredicate(format:"label IN %@",["Don’t Allow","Don't Allow","Cancel"])).firstMatch
        XCTAssertTrue(cancel.exists, springboard.debugDescription); cancel.tap()
        let cancelled = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Nothing deleted'")).firstMatch
        visible(app, cancelled); XCTAssertEqual(cancelled.label, "Nothing deleted.")
        try await mode("after-decline")
        app.swipeDown(); app.swipeDown()
        visible(app, button); button.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let approve = alert.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Delete'")).firstMatch
        XCTAssertTrue(approve.exists, springboard.debugDescription); approve.tap()
        let completed = app.staticTexts["Deleted 12. They stay in Recently Deleted for 30 days."]
        visible(app, completed); XCTAssertTrue(completed.isHittable, app.debugDescription)
        XCTAssertFalse(alert.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.lifetime = .keepAlways; add(screenshot)
        app.terminate()
    }

    @MainActor func testBoardDeleteChecksCurrentPolicyAndConfirmsExactlyOnePhoto() async throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let originalIDs = activeAssetIDs()
        XCTAssertEqual(originalIDs.count, 2)
        let photos = OwnedPhotoLibrary()
        let album = try await photos.create(.album("Invented board verification"), reserve: { _ in })
        try await photos.replaceAlbum(album, title: "Invented board verification", assets: originalIDs.sorted())
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin.absoluteString, "-hmSignIn", "alice:alice-pass",
                               "-hmPhotoAlbums", "(\"\(album)\")"]
        app.launch(); defer { app.terminate() }
        func uploads() {
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            if deny.waitForExistence(timeout: 2) { deny.tap() }
            let button = app.buttons["hm.home.uploads"]
            XCTAssertTrue(button.waitForExistence(timeout: 20), app.debugDescription)
            button.tap()
        }
        uploads()
        let review = app.buttons["Review HMFoto deletions (1)"]
        XCTAssertTrue(review.waitForExistence(timeout: 55), app.debugDescription)
        visible(app, review); review.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirmation = springboard.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10), springboard.debugDescription)
        let cancel = confirmation.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "Cancel"])).firstMatch
        XCTAssertTrue(cancel.exists, springboard.debugDescription); cancel.tap()
        XCTAssertEqual(activeAssetIDs(), originalIDs)
        app.terminate()
        app.launch()
        uploads()
        XCTAssertTrue(review.waitForExistence(timeout: 20))
        try await mode("off")
        visible(app, review); review.tap()
        XCTAssertTrue(review.waitForNonExistence(timeout: 15))
        XCTAssertFalse(confirmation.exists)
        XCTAssertEqual(activeAssetIDs(), originalIDs)
        try await mode("reactivated")
        XCTAssertTrue(review.waitForExistence(timeout: 55), app.debugDescription)
        visible(app, review); review.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10), springboard.debugDescription)
        confirmation.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch.tap()
        XCTAssertTrue(review.waitForNonExistence(timeout: 15))
        let remaining = activeAssetIDs()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining.isSubset(of: originalIDs))
        let file = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: Array(remaining), options: nil).firstObject)
        XCTAssertTrue(PHAssetResource.assetResources(for: file).contains { $0.originalFilename.contains("Invented-Keep") })
    }

    @MainActor func testGalleryOffersBothDeleteActionsAndConfirmsOnlySelectedOriginals() async throws {
        continueAfterFailure = false
        let originals = activeAssetIDs()
        XCTAssertEqual(originals.count, 5)
        let detail = try XCTUnwrap(fixtureAsset(named: "Invented-Detail.png"))
        let one = try XCTUnwrap(fixtureAsset(named: "Invented-One.png"))
        let two = try XCTUnwrap(fixtureAsset(named: "Invented-Two.png"))
        let photos = OwnedPhotoLibrary()
        let album = try await photos.create(.album("Invented gallery verification"), reserve: { _ in })
        try await photos.replaceAlbum(album, title: "Invented gallery verification", assets: originals.sorted())

        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin.absoluteString, "-hmSignIn", "alice:alice-pass",
                               "-hmPhotoAlbums", "(\"\(album)\")"]
        app.launch(); defer { app.terminate() }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        let fixture = origin.appendingPathComponent("_media/stats")
        for _ in 0..<90 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            if (state["uploads"] as? [String])?.count == originals.count { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let hmfoto = app.buttons["hm.home.app.hmfoto"]
        XCTAssertTrue(hmfoto.waitForExistence(timeout: 15)); hmfoto.tap()
        let system = springboard.alerts.firstMatch
        let archive = "Delete in HMFoto"
        let both = "Delete in HMFoto and on device"
        func chooseDetail(_ title: String, action: String) {
            let photo = app.buttons[title].firstMatch
            XCTAssertTrue(photo.waitForExistence(timeout: 20), app.debugDescription); photo.tap()
            let menu = app.buttons["Delete options"]
            XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription); menu.tap()
            app.buttons[action].firstMatch.tap()
            let confirm = app.buttons[action].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription); confirm.tap()
        }
        chooseDetail("Keep", action: archive)
        XCTAssertTrue(app.buttons["Detail"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(system.exists)
        XCTAssertEqual(activeAssetIDs(), originals)

        chooseDetail("Detail", action: both)
        XCTAssertTrue(system.waitForExistence(timeout: 15), app.debugDescription)
        system.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch.tap()
        let select = app.buttons["photo-select"]
        XCTAssertTrue(select.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(activeAssetIDs(), originals.subtracting([detail]))

        select.tap()
        app.buttons["One"].firstMatch.tap()
        app.buttons["Two"].firstMatch.tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons[archive].exists, app.debugDescription)
        XCTAssertTrue(app.buttons[both].exists, app.debugDescription)
        app.buttons[both].tap()
        XCTAssertTrue(system.waitForExistence(timeout: 15), app.debugDescription)
        system.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch.tap()
        for _ in 0..<25 {
            if activeAssetIDs() == originals.subtracting([detail, one, two]) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(activeAssetIDs(), originals.subtracting([detail, one, two]))
    }

    @MainActor func testDeviceDeleteReviewsBurstAndBinsOnlyExactOriginal() async throws {
        continueAfterFailure = false
        let photos = OwnedPhotoLibrary()
        let originalIDs = activeAssetIDs()
        XCTAssertEqual(originalIDs.count, 3)
        let random = try XCTUnwrap(fixtureAsset(named: "Invented-Unknown.png"))
        let owned = try XCTUnwrap(fixtureAsset(named: "Invented-Delete.png"))
        let album = try await photos.create(.album("Invented outbound deletes"), reserve: { _ in })
        try await photos.replaceAlbum(album, title: "Invented outbound deletes", assets: originalIDs.subtracting([random]).sorted())
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin.absoluteString, "-hmSignIn", "alice:alice-pass",
                               "-hmPhotoAlbums", "(\"\(album)\")"]
        app.launch(); defer { app.terminate() }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 20), app.debugDescription)
        uploads.tap()
        let baseline = origin.appendingPathComponent("_media/stats")
        for _ in 0..<90 {
            let (data, _) = try await URLSession.shared.data(from: baseline)
            let value = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            if value["proofRead"] as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let (proof, _) = try await URLSession.shared.data(from: baseline)
        let verified = try JSONSerialization.jsonObject(with: proof) as! [String: Any]
        XCTAssertEqual(verified["proofRead"] as? Bool, true)
        try await Task.sleep(for: .seconds(2))
        let deleting = Task.detached { try await photos.deleteAssets([random, owned]) }
        let alert = springboard.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), springboard.debugDescription)
        alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch.tap()
        let deleted = try await deleting.value
        XCTAssertEqual(deleted, [random, owned])
        let review = app.buttons["Review HMFoto bin (1)"]
        XCTAssertTrue(review.waitForExistence(timeout: 55), app.debugDescription)
        visible(app, review); review.tap()
        let approve = app.buttons["Move 1 to Bin"]
        XCTAssertTrue(approve.waitForExistence(timeout: 8), app.debugDescription)
        approve.tap()
        XCTAssertTrue(review.waitForNonExistence(timeout: 15))
        XCTAssertEqual(activeAssetIDs(), originalIDs.subtracting([random, owned]))
    }

    @MainActor func testAutomaticCleanupUsesAgeLiveProofAndPhotosConfirmation() async throws {
        continueAfterFailure = false
        let photoLibrary = OwnedPhotoLibrary()
        let photos = activeAssetIDs()
        XCTAssertEqual(photos.count, 4)
        let favorite = try XCTUnwrap(fixtureAsset(named: "Invented-Favorite.png"))
        let old = try XCTUnwrap(fixtureAsset(named: "Invented-Eligible.png"))
        try await Task.detached {
            try await PHPhotoLibrary.shared().performChanges {
                if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [favorite], options: nil).firstObject {
                    PHAssetChangeRequest(for: asset).isFavorite = true
                }
            }
        }.value
        let album = try await photoLibrary.create(.album("Invented automatic cleanup"), reserve: { _ in })
        try await photoLibrary.replaceAlbum(album, title: "Invented automatic cleanup", assets: photos.sorted())
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin.absoluteString, "-hmSignIn", "alice:alice-pass",
                               "-hmPhotoAlbums", "(\"\(album)\")"]
        app.launch(); defer { app.terminate() }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        let uploads = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploads.waitForExistence(timeout: 20), app.debugDescription)
        uploads.tap()
        let alert = springboard.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 110), app.debugDescription)
        XCTAssertEqual(activeAssetIDs(), photos)
        let approve = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch
        XCTAssertTrue(approve.exists, alert.debugDescription)
        approve.tap()
        let result = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Last run freed 1 photo'")).firstMatch
        visible(app, result)
        XCTAssertEqual(activeAssetIDs(), photos.subtracting([old]))
        app.navigationBars.buttons.firstMatch.tap()
        let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Account:'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 10)); account.tap()
        app.buttons["App settings"].firstMatch.tap()
        let receipts = app.buttons["Receipts"]
        visible(app, receipts); receipts.tap()
        let status = app.buttons.matching(NSPredicate(format: "label CONTAINS 'All statuses'")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 15)); status.tap()
        app.buttons["Freed from this iPhone"].tap()
        app.buttons["Apply filters"].tap()
        XCTAssertTrue(app.staticTexts["Invented-Eligible.png"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Freed from iPhone"].exists)
        XCTAssertFalse(app.staticTexts["Invented-Favorite.png"].exists)
        app.buttons["Clear filters"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 15)); status.tap()
        app.buttons["In the HMFoto bin"].tap()
        app.buttons["Apply filters"].tap()
        let binned = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invented-Binned.png'")).firstMatch
        XCTAssertTrue(binned.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Invented-Eligible.png"].exists)
        visible(app, binned); binned.swipeLeft()
        let restore = app.buttons["Restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 8)); restore.tap()
        XCTAssertTrue(app.staticTexts["No matching receipts"].waitForExistence(timeout: 15))

    }

    @MainActor func testCorrectionEditsOriginalAndRevertsWithoutUploading() async throws {
        continueAfterFailure = false
        let photoLibrary = OwnedPhotoLibrary()
        let id = try XCTUnwrap(fixtureAsset(named: "Invented-Correction.png"))
        let originalPixels = try await photoImageData(id)
        let album = try await photoLibrary.create(.album("Invented correction"), reserve: { _ in })
        try await photoLibrary.replaceAlbum(album, title: "Invented correction", assets: [id])
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", origin.absoluteString, "-hmSignIn", "alice:alice-pass",
                               "-hmPhotoAlbums", "(\"\(album)\")"]
        app.launch()
        defer { app.terminate() }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        let uploadButton = app.buttons["hm.home.uploads"]
        XCTAssertTrue(uploadButton.waitForExistence(timeout: 20), app.debugDescription)
        uploadButton.tap()
        let corrections = app.descendants(matching: .any)["hm.uploads.corrections"].firstMatch
        XCTAssertTrue(corrections.waitForExistence(timeout: 60), app.debugDescription)
        visible(app, corrections)
        corrections.tap()
        let finding = app.descendants(matching: .any)["hm.corrections.finding.1"].firstMatch
        if !finding.waitForExistence(timeout: 8) { app.swipeDown() }
        XCTAssertTrue(finding.waitForExistence(timeout: 25), app.debugDescription)
        finding.tap()
        XCTAssertTrue(app.images["Original detail"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["Accept"].isEnabled)
        app.segmentedControls.buttons["After"].tap()
        XCTAssertTrue(app.images["Corrected detail"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["Accept"].tap()
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 5) { alert.buttons["Allow"].tap() }
        XCTAssertTrue(app.staticTexts["Applied in Photos: 1"].waitForExistence(timeout: 20), app.debugDescription)
        let edited = try await photoLibrary.correctionEdit(id)
        guard case .correction(let mark) = edited else { return XCTFail("Correction marker was absent") }
        XCTAssertEqual(mark.uri, "hm://hmfoto/photograph/correction")
        let updatedPixels = try await photoImageData(id)
        XCTAssertNotEqual(updatedPixels, originalPixels)
        XCTAssertEqual(activeAssetIDs(), [id])
        // Give the Photos change observer a chance to run with the edit still present.
        try await Task.sleep(for: .seconds(4))

        let revert = Task.detached {
            try await photoLibrary.revertCorrection(id, matching: mark, allowWrite: { true })
        }
        if alert.waitForExistence(timeout: 5) { alert.buttons["Allow"].tap() }
        let reverted = try await revert.value
        XCTAssertTrue(reverted)
        let original = try await photoLibrary.correctionEdit(id)
        XCTAssertEqual(original, .original)
        let revertedPixels = try await photoImageData(id)
        XCTAssertEqual(revertedPixels, originalPixels)
        XCTAssertEqual(activeAssetIDs(), [id])
        try await Task.sleep(for: .seconds(3))
    }

    @MainActor private func photoImageData(_ id: String) async throws -> Data {
        let photo = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject)
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        let image = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            PHImageManager.default().requestImageDataAndOrientation(for: photo, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
        return try XCTUnwrap(image)
    }

    private func fixtureAsset(named name: String) -> String? {
        var match: String?
        PHAsset.fetchAssets(with: nil).enumerateObjects { asset, _, stop in
            if PHAssetResource.assetResources(for: asset).contains(where: { $0.originalFilename == name }) {
                match = asset.localIdentifier
                stop.pointee = true
            }
        }
        return match
    }

    private func activeAssetIDs() -> Set<String> {
        var ids: Set<String> = []
        PHAsset.fetchAssets(with: nil).enumerateObjects { asset, _, _ in
            if PHAssetResource.assetResources(for: asset).contains(where: { $0.originalFilename.hasPrefix("Invented-") }) {
                ids.insert(asset.localIdentifier)
            }
        }
        return ids
    }

}
