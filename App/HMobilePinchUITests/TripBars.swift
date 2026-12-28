import XCTest

/// The trip's floating bars as the checks use them (refs #481).
extension XCUIApplication {
    /// One of `timeline`, `map`, `docs`. The bars step aside on scroll: the page goes up a little first.
    @MainActor func tripSection(_ id: String) {
        let tab = buttons["photo-section-" + id]
        showTripBars(tab)
        tab.tap()
    }

    @MainActor func openTripTools() {
        let timeline = buttons["photo-section-timeline"], tools = buttons["hm.trip.tools"]
        showTripBars(timeline)
        if !timeline.isSelected { timeline.tap() }
        showTripBars(tools)
        tools.tap()
    }

    /// A menu's items carry no identifier on screen, only what they are called.
    @MainActor private func tripItem(_ id: String) -> XCUIElement {
        let names = ["add": ["Start a trip"], "import": ["Add a document", "Add documents"], "ai": ["Tell the AI"], "manual": ["Add by hand"],
                     "archive": ["Archive trip", "Unarchive trip"]][id]!
        return buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
    }

    @MainActor func tripTool(_ id: String) {
        openTripTools()
        let item = tripItem(id)
        XCTAssertTrue(item.waitForExistence(timeout: 5), debugDescription)
        item.tap()
    }

    /// A booking of the open "Add by hand" menu. "Add a document" is also a tool and a button of an empty trip.
    @MainActor func tripBooking(_ label: String) {
        let beside = buttons["Add a wish"]
        XCTAssertTrue(beside.waitForExistence(timeout: 5), debugDescription)
        let row = beside.frame.midY
        buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
            .min { abs($0.frame.midY - row) < abs($1.frame.midY - row) }?.tap()
    }

    /// What the menu calls an item, with the menu closed again.
    @MainActor func tripToolLabel(_ id: String) -> String? {
        openTripTools()
        let item = tripItem(id), found = item.waitForExistence(timeout: 5)
        let label = found ? item.label : nil
        coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.3)).tap()
        _ = item.waitForNonExistence(timeout: 5)
        return label
    }

    @MainActor func searchTrip(_ text: String) {
        let open = buttons["photo-search"], field = textFields["photo-search-field"]
        XCTAssertTrue(open.waitForExistence(timeout: 10), debugDescription); open.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), debugDescription); field.typeText(text)
    }

    @MainActor private func showTripBars(_ element: XCUIElement) {
        for _ in 0..<6 {
            if element.waitForExistence(timeout: 2), element.isHittable { return }
            let middle = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 130)))
        }
        XCTAssertTrue(element.exists && element.isHittable, debugDescription)
    }
}
