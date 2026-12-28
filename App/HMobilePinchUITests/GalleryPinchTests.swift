import XCTest

/// Uses the existing hmobile-test session. No credentials, item labels or identifiers enter
/// the exported attachment. All xcresult bundles (including automatic screenshots) stay local.
final class GalleryPinchTests: XCTestCase {
    private var fixture: Bool { ProcessInfo.processInfo.environment["HM_PINCH_PORT"] != nil }
    private var appName: String { fixture ? "HMdemo" : "HMFoto" }
    @MainActor private func appButton(_ app: XCUIApplication) -> XCUIElement {
        // A synthetic app's fallback monogram is included in the accessible button label.
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", appName)).firstMatch
    }
    private func arguments(start: Int? = nil) -> [String] {
        let entity = fixture ? "demo.photo" : "hmfoto.photograph"
        let origin = ProcessInfo.processInfo.environment["HM_PINCH_PORT"].map { "http://127.0.0.1:" + $0 } ?? "https://hmc.example.com"
        var args = ["-hmcOrigin", origin,
                    "-hmPinchProbe", "-hmPinchGalleryKey", "grid." + entity,
                    "-layout." + entity, "gallery", "-grid." + entity + ".group", "none"]
        if fixture { args += ["-hmSignIn", "alice:alice-pass"] }
        if let start { args += ["-hmPinchInitialColumns", String(start)] }
        return args
    }
    @MainActor func testHistoricalColumns() throws {
        try probe(full: false)
    }

    @MainActor func testAcceptance() throws {
        try probe(full: true)
    }

    @MainActor private func probe(full: Bool) throws {
        continueAfterFailure = true
        var modes = full ? ["mid", "top", "fast"] : ["mid"]
        let selection = ProcessInfo.processInfo.environment["HM_PINCH_FOCUS"]
        let initial = inspectStyle()
        if let data = try? JSONSerialization.data(withJSONObject: initial, options: [.sortedKeys]) {
            print("HM_PINCH_INITIAL " + String(decoding: data, as: UTF8.self))
        }
        let style = initial["style"] as? [String: Any] ?? [:]
        let lower = int(style, "minimumColumns"), upper = int(style, "maximumColumns")
        var pairs: [(Int, Int)] = []
        if lower >= 1 && upper <= 6 && lower < upper {
            // The operator's two-column start is checked before either boundary.
            for pair in [(2, 3), (2, 1), (1, 2), (3, 2)] where pair.0 >= lower && pair.0 <= upper && pair.1 >= lower && pair.1 <= upper {
                pairs.append(pair)
            }
            for n in lower..<upper {
                for pair in [(n, n + 1), (n + 1, n)] where !pairs.contains(where: { $0 == pair }) { pairs.append(pair) }
            }
            if full {
                for pair in [(lower, upper), (upper, lower)] where !pairs.contains(where: { $0 == pair }) { pairs.append(pair) }
                if upper >= 5 && lower <= 2 { pairs.append((2, 5)) }
            }
        }
        if let selection {
            let parts = selection.split(separator: ":").map(String.init)
            if parts.count == 3, ["mid", "top", "fast"].contains(parts[0]),
               let start = Int(parts[1]), let target = Int(parts[2]),
               start != target, lower <= upper, (lower...upper).contains(start), (lower...upper).contains(target) {
                modes = [parts[0]]; pairs = [(start, target)]
            } else { pairs = [] }
        }
        var rows: [[String: Any]] = []
        for mode in modes {
            for (start, target) in pairs {
                let row = run(mode: mode, start: start, target: target, scale: CGFloat(start) / CGFloat(target), capture: full)
                rows.append(row)
                var summary: [String: Any] = [:]
                for key in ["mode", "start", "target", "observedColumnsAfter", "pinchOpenedViewer", "validInput", "singleFingerScrollChanged", "tapOpened", "xcuiNominalOffsetX", "xcuiNominalOffsetY"] {
                    summary[key] = row[key] ?? NSNull()
                }
                let after = row["after"] as? [String: Any] ?? [:]
                for key in ["columns", "callbacks", "offsetX", "offsetY"] { summary[key] = after[key] ?? NSNull() }
                if let bytes = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]) {
                    print("HM_PINCH_ROW " + String(decoding: bytes, as: UTF8.self))
                }
            }
        }
        let validInput = !rows.isEmpty && initial["error"] == nil && rows.allSatisfy { $0["validInput"] as? Bool == true }
        let report: [String: Any] = ["schema": 3, "releasePolicy": "filled", "selection": selection as Any? ?? NSNull(), "source": fixture ? "loopback" : "live", "initial": initial, "rows": rows,
            "validInput": validInput,
            "columnsPassed": rows.allSatisfy { $0["columnsPassed"] as? Bool == true }]
        let bytes = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("HM_PINCH_METRICS " + String(decoding: bytes, as: UTF8.self))
        try bytes.write(to: URL.documentsDirectory.appendingPathComponent("hm-pinch-metrics.json"), options: [.atomic])
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.json")
        attachment.name = "hm-pinch-metrics.json"; attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(report["validInput"] as? Bool == true, "Probe could not verify two-finger delivery or startup preconditions")
        if report["validInput"] as? Bool == true {
            XCTAssertTrue(report["columnsPassed"] as? Bool == true, "Gallery column transition regression; see anonymous metrics attachment")
            if full {
                XCTAssertTrue(rows.allSatisfy(filledReleaseAccepted),
                              "Filled grid, anchor, viewer or scroll acceptance failed; see anonymous metrics")
            }
        }
    }

    @MainActor private func inspectStyle() -> [String: Any] {
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        app.launchArguments = arguments()
        app.launch()
        defer { app.terminate() }
        if fixture {
            let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
            let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            if deny.waitForExistence(timeout: 3) { deny.tap() }
        }
        let uploads = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Uploads' AND label CONTAINS[c] 'off'")).firstMatch
        guard uploads.waitForExistence(timeout: 20), appButton(app).waitForExistence(timeout: 20) else {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "fixture-startup"; image.lifetime = .keepAlways; add(image)
            return ["error": "safe_test_session_missing"]
        }
        appButton(app).tap()
        let hud = app.descendants(matching: .any).matching(identifier: "hm.pinch.probe").firstMatch
        guard hud.waitForExistence(timeout: 20), wait(10, until: { read(hud)["style"] != nil }) else {
            return ["error": "resolved_style_missing"]
        }
        return read(hud)
    }

    @MainActor private func run(mode: String, start: Int, target: Int, scale: CGFloat, capture: Bool = false) -> [String: Any] {
        var row: [String: Any] = ["mode": mode, "start": start, "target": target,
                                  "validInput": false, "columnsPassed": false]
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = arguments(start: start)
        app.launch()
        let uploads = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Uploads' AND label CONTAINS[c] 'off'")).firstMatch
        guard uploads.waitForExistence(timeout: 20) else {
            row["error"] = "uploads_off_not_verified"; return row
        }
        let foto = appButton(app)
        guard foto.waitForExistence(timeout: 20) else { row["error"] = "test_session_or_app_missing"; return row }
        foto.tap()
        let viewport = app.scrollViews.matching(identifier: "hm.gallery.viewport").firstMatch
        guard viewport.waitForExistence(timeout: 20) else { row["error"] = "viewport_missing"; return row }
        let hud = app.descendants(matching: .any).matching(identifier: "hm.pinch.probe").firstMatch
        guard hud.waitForExistence(timeout: 5) else { row["error"] = "diagnostic_metadata_missing"; return row }
        guard wait(10, until: { int(read(hud), "columns") == start && !tiles(viewport).isEmpty }) else {
            row["startupProbe"] = read(hud)
            row["startupTileCount"] = tiles(viewport).count
            row["startupGlobalItemCount"] = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.gallery.item.'")).count
            row["startupViewportType"] = viewport.elementType.rawValue
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "startup-\(start)-\(target)"; screenshot.lifetime = .keepAlways
            add(screenshot)
            row["error"] = "initial_columns_or_tiles_missing"; return row
        }
        if mode != "top" { viewport.swipeUp() }
        if mode == "fast" { for _ in 0..<3 { viewport.swipeUp(velocity: .fast) } }
        let before = read(hud)
        row["before"] = before
        let candidates = tiles(viewport)
        row["observedColumnsBefore"] = columnCount(candidates)
        row["gridBoundsBefore"] = horizontalBounds(candidates)
        row["targetSupported"] = int(before, "minimumColumns") <= min(start, target) && int(before, "maximumColumns") >= max(start, target)
        let targetMode = ProcessInfo.processInfo.environment["HM_PINCH_TARGET"] ?? "paths"
        var center = CGPoint(x: viewport.frame.midX, y: viewport.frame.midY)
        guard let held = candidates.min(by: { distance($0.frame, center) < distance($1.frame, center) }) else {
            row["error"] = "no_visible_anchor_tile"; return row
        }
        let visible = held.frame.intersection(viewport.frame).intersection(app.frame)
        guard visible.width > 20, visible.height > 20 else { row["error"] = "anchor_not_visible"; return row }
        if targetMode == "paths" {
            center.x = min(max(center.x, visible.minX + 8), visible.maxX - 8)
            center.y = min(max(center.y, visible.minY + 8), visible.maxY - 8)
        }
        row["inputTarget"] = targetMode
        let identity = held.element.identifier
        let oldFrame = held.frame
        row["nominalTileFrameBefore"] = [Double(oldFrame.minX), Double(oldFrame.minY), Double(oldFrame.width), Double(oldFrame.height)]
        let nominal = targetMode == "tile" ? CGPoint(x: oldFrame.midX, y: oldFrame.midY) : center
        let fraction = CGPoint(x: (nominal.x - oldFrame.minX) / oldFrame.width, y: (nominal.y - oldFrame.minY) / oldFrame.height)
        row["centroidHitTileBefore"] = oldFrame.contains(nominal)
        row["inputCentroid"] = [Double(nominal.x), Double(nominal.y)]
        let stepBefore = read(hud)
        let renderedBefore = columnCount(candidates)
        let input = targetMode == "tile" ? held.element : viewport
        let inputFrame = input.frame
        row["inputFrame"] = [Double(inputFrame.minX), Double(inputFrame.minY), Double(inputFrame.width), Double(inputFrame.height)]
        if targetMode == "paths" {
            let margin = min(center.x - viewport.frame.minX, viewport.frame.maxX - center.x) - 8
            let radius = min(scale > 1 ? 30 : 125, margin / max(scale, 1))
            guard radius >= 20 else { row["error"] = "insufficient_gesture_room"; return row }
            var synthesisError: NSError?
            guard HMPinchAt(center, radius, scale, &synthesisError) else {
                row["error"] = "event_synthesis_unavailable"; return row
            }
        } else {
            input.pinch(withScale: scale, velocity: scale > 1 ? 2 : -2)
        }
        _ = wait(3, until: { int(read(hud), "rawSerial") > int(stepBefore, "rawSerial") })
        Thread.sleep(forTimeInterval: 0.9)
        let viewer = app.descendants(matching: .any).matching(identifier: "hm.pinch.viewer").firstMatch
        let pinchOpenedViewer = viewer.exists
        let after = read(hud)
        let afterTiles = pinchOpenedViewer ? [] : tiles(viewport)
        let renderedAfter = columnCount(afterTiles)
        row["pinchOpenedViewer"] = pinchOpenedViewer
        let movement = scale > 1 ? (after["rawMaximumScale"] as? Double ?? 1) >= 1 + (Double(scale) - 1) * 0.9
                                : (after["rawMinimumScale"] as? Double ?? 1) <= 1 - (1 - Double(scale)) * 0.9
        let valid = int(after, "rawSerial") > int(stepBefore, "rawSerial") && int(after, "peakTouches") >= 2 &&
                    int(after, "rawStartTouchesInsideViewport") == 2 && movement
        let progressed = scale > 1 ? int(after, "columns") == target : int(after, "columns") > int(stepBefore, "columns")
        let steps: [[String: Any]] = [["before": stepBefore, "after": after, "observedColumnsBefore": renderedBefore,
                      "observedColumnsAfter": renderedAfter, "validInput": valid, "progressed": progressed]]
        let delivered = valid
        row["steps"] = steps
        row["after"] = after
        if capture {
            // Real-data screenshots remain inside the local xcresult, never in the report or PR.
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "pinch-\(mode)-\(start)-\(target)"; image.lifetime = .keepAlways
            add(image)
        }
        row["observedColumnsAfter"] = renderedAfter
        row["gridBoundsAfter"] = horizontalBounds(afterTiles)
        let minimumY = afterTiles.map { $0.frame.minY }.min() ?? -.infinity
        let leadingCount = afterTiles.filter { abs($0.frame.minY - minimumY) <= 2 }.count
        let atTop = abs((after["scrollOffsetY"] as? Double ?? .infinity) - (after["scrollMinimumY"] as? Double ?? 0)) <= 2
        let crops = (after["style"] as? [String: Any])?["crops"] as? Bool == true
        row["firstVisibleRowCount"] = leadingCount
        row["firstRowFilled"] = !crops || !atTop || leadingCount == target
        row["validInput"] = delivered && int(before, "columns") == start && row["targetSupported"] as? Bool == true
        row["columnsPassed"] = delivered && int(before, "columns") == start && int(after, "columns") == target &&
                               !pinchOpenedViewer && steps.allSatisfy { $0["progressed"] as? Bool == true }
        if pinchOpenedViewer {
            row["scrollCheck"] = "not_run_after_unexpected_navigation"
            row["tapCheck"] = "not_run_after_unexpected_navigation"
            app.terminate()
            return row
        }
        let retained = viewport.buttons.matching(identifier: identity).firstMatch
        let observedHeld = viewport.buttons.matching(NSPredicate(format: "value == 'hm.pinch.held'")).firstMatch
        row["heldMatchesNominalTile"] = observedHeld.exists && observedHeld.identifier == identity
        if retained.exists {
            let frame = retained.frame
            row["nominalTileFrameAfter"] = [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)]
            row["xcuiNominalOffsetX"] = Double(frame.minX + fraction.x * frame.width - nominal.x)
            row["xcuiNominalOffsetY"] = Double(frame.minY + fraction.y * frame.height - nominal.y)
            row["xcuiTileContainsNominalCentroid"] = frame.contains(nominal)
        } else { row["xcuiAnchorVisible"] = false }
        let firstBeforeScroll = afterTiles.first
        let beforeScroll = firstBeforeScroll?.frame.minY
        let beforeIdentity = firstBeforeScroll?.element.identifier
        viewport.swipeUp()
        let afterScrollTiles = tiles(viewport)
        let firstAfterScroll = afterScrollTiles.first
        row["singleFingerScrollChanged"] = beforeIdentity != firstAfterScroll?.element.identifier || beforeScroll != firstAfterScroll?.frame.minY
        let viewerBeforeTap = viewer.exists
        if let tile = afterScrollTiles.min(by: { distance($0.frame, center) < distance($1.frame, center) }) {
            let visible = tile.frame.intersection(viewport.frame).intersection(app.frame)
            let point = CGPoint(x: min(max(center.x, visible.minX + 4), visible.maxX - 4),
                                y: min(max(center.y, visible.minY + 4), visible.maxY - 4))
            row["tapPoint"] = [Double(point.x), Double(point.y)]
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
            row["tapOpened"] = !viewerBeforeTap && viewer.waitForExistence(timeout: 8)
        } else { row["tapOpened"] = false }
        app.terminate()
        return row
    }

    @MainActor private func read(_ element: XCUIElement) -> [String: Any] {
        guard element.exists, let data = element.label.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return value
    }
    private func int(_ value: [String: Any], _ key: String) -> Int { (value[key] as? NSNumber)?.intValue ?? -1 }
    private struct VisibleTile {
        let element: XCUIElement
        let frame: CGRect
    }
    @MainActor private func tiles(_ viewport: XCUIElement) -> [VisibleTile] {
        var result: [VisibleTile] = []
        let app = XCUIApplication(bundleIdentifier: "com.arzumani.hmobile")
        let hud = app.descendants(matching: .any).matching(identifier: "hm.pinch.probe").firstMatch
        guard let values = read(hud)["viewportFrame"] as? [Double], values.count == 4 else { return [] }
        let clip = CGRect(x: values[0], y: values[1], width: values[2], height: values[3]).intersection(app.frame)
        for element in viewport.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hm.gallery.item.'")).allElementsBoundByIndex {
            let frame = element.frame
            let visible = frame.intersection(clip)
            if frame.width > 30 && frame.height > 30 && visible.width > 4 && visible.height > 4 {
                result.append(VisibleTile(element: element, frame: frame))
            }
        }
        return result
    }
    private func horizontalBounds(_ tiles: [VisibleTile]) -> [Double] {
        guard let left = tiles.map({ $0.frame.minX }).min(), let right = tiles.map({ $0.frame.maxX }).max() else { return [] }
        return [Double(left), Double(right)]
    }

    private func filledReleaseAccepted(_ row: [String: Any]) -> Bool {
        let a = row["after"] as? [String: Any] ?? [:]
        guard row["firstRowFilled"] as? Bool != false,
              a["anchorObserved"] as? Bool == true, row["heldMatchesNominalTile"] as? Bool == true,
              row["tapOpened"] as? Bool == true, row["singleFingerScrollChanged"] as? Bool == true,
              let before = row["gridBoundsBefore"] as? [Double], before.count == 2,
              let after = row["gridBoundsAfter"] as? [Double], after.count == 2,
              zip(before, after).allSatisfy({ abs($0 - $1) <= 2 }),
              let frame = row["nominalTileFrameAfter"] as? [Double], frame.count == 4,
              let viewport = a["viewportFrame"] as? [Double], viewport.count == 4,
              let centroid = row["inputCentroid"] as? [Double], centroid.count == 2,
              let dx = a["offsetX"] as? Double, let dy = a["offsetY"] as? Double,
              let ux = row["xcuiNominalOffsetX"] as? Double, let uy = row["xcuiNominalOffsetY"] as? Double,
              abs(dx - ux) <= 8, abs(dy - uy) <= 8 else { return false }
        let visible = CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
            .intersection(CGRect(x: viewport[0], y: viewport[1], width: viewport[2], height: viewport[3]))
        guard visible.width > 4, visible.height > 4 else { return false }
        let offset = a["scrollOffsetY"] as? Double ?? .infinity
        let minimum = a["scrollMinimumY"] as? Double ?? -.infinity
        let maximum = a["scrollMaximumY"] as? Double ?? .infinity
        let bounded = abs((a["scrollViewportHeight"] as? Double ?? -999) - viewport[3]) <= 8
        let top = bounded && abs(offset - minimum) <= 2
        let bottom = bounded && abs(offset - maximum) <= 2
        let distanceX = max(frame[0] - centroid[0], centroid[0] - frame[0] - frame[2], 0)
        let xAligned = distanceX <= 8 ||
            (a["anchorLeadingBoundary"] as? Bool == true && (top || row["firstRowFilled"] as? Bool == true)) ||
            centroid[0] < after[0] || centroid[0] > after[1]
        let yAligned = (abs(dy) <= 8 && abs(uy) <= 8) || (top && max(dy, uy) <= 8) ||
            (bottom && min(dy, uy) >= -8)
        return xAligned && yAligned
    }

    private func columnCount(_ tiles: [VisibleTile]) -> Int {
        var centers: [CGFloat] = []
        for tile in tiles {
            let x = tile.frame.midX
            if !centers.contains(where: { abs($0-x) < 2 }) { centers.append(x) }
        }
        return centers.count
    }
    private func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        if r.contains(p) { return 0 }
        return hypot(r.midX-p.x, r.midY-p.y)
    }
    @MainActor private func wait(_ seconds: TimeInterval, until predicate: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if predicate() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return predicate()
    }
}
