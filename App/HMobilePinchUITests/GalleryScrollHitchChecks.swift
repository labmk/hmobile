import XCTest

/// The gallery's scroll hitches (hmobile#270: "scrolling is dragging"): an
/// invented 2000-photo gallery from scripts/scroll-hitch-probe, flung up and down at two and four
/// columns, measured by XCTest's scroll signposts (hitch time ratio, frame rate). The numbers are
/// the baseline a change is compared with; the simulator's are not the phone's
/// (docs/development.md).
final class GalleryScrollHitchChecks: XCTestCase {
    private var origin: String { "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_GALLERY_PORT"]! }

    @MainActor private func open(columns: Int) -> (XCUIApplication, XCUIElement) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = ["-hmPinchProbe", "-hmPinchGalleryKey", "grid.hmfoto.photo", "-hmcOrigin", origin,
            "-hmSignIn", "alice:alice-pass", "-hmPinchInitialColumns", String(columns), "-grid.hmfoto.photo.group", "day"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uploads' AND label CONTAINS 'off'")).firstMatch.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'HMFoto'")).firstMatch.tap()
        let scroll = app.descendants(matching: .any)["hm.gallery.viewport"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        // Some pages in, as a person scrolling a library they opened a moment ago.
        for _ in 0..<4 { scroll.swipeUp(velocity: .fast) }
        return (app, scroll)
    }

    @MainActor private func measureScroll(columns: Int) {
        let (app, scroll) = open(columns: columns)
        defer { app.terminate() }
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric, XCTOSSignpostMetric.scrollDraggingMetric], options: options) {
            scroll.swipeUp(velocity: .fast)
            scroll.swipeUp(velocity: .fast)
            scroll.swipeDown(velocity: .fast)
            stopMeasuring()
        }
    }

    @MainActor func testDateRunsAndEdits() {
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let port = ProcessInfo.processInfo.environment["HM_GALLERY_PORT"]!
        app.launchArguments = ["-hmPinchProbe", "-hmcOrigin", "http://127.0.0.1:" + port, "-hmCacheProbe", "section-grouping"]
        app.launch()
        defer { app.terminate() }
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Cache check '")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        XCTAssertEqual(status.label, "Cache check passed")
    }

    @MainActor func testScrollTwoColumns() { measureScroll(columns: 2) }
    @MainActor func testScrollFourColumns() { measureScroll(columns: 4) }
}
