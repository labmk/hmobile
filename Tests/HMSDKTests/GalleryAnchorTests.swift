import Foundation
import Testing
@testable import HMSDK

struct GalleryAnchorTests {
    @Test func aStaleProxyResponseCannotAccumulateScrollCorrections() {
        var anchor: CGFloat = 0.384
        for _ in 0..<20 {
            anchor = GalleryAnchor.scrollAnchor(previous: anchor, correctionY: -290,
                viewportHeight: 685, tileHeight: 79.6, measurementChanged: false)
        }
        #expect(abs(anchor - 0.384) < 0.001)
        #expect(GalleryAnchor.scrollAnchor(previous: anchor, correctionY: -20,
            viewportHeight: 685, tileHeight: 79.6, measurementChanged: true) < anchor)
    }
    @Test func aVisibleFirstRowCannotRetainEmptyLeadingCells() {
        for count in [4, 5] {
            let side = (380 - CGFloat(count - 1)) / CGFloat(count)
            let row = CGRect(x: side * 3, y: 40, width: side, height: side)
            #expect(GalleryAnchor.needsFilledLeadingRow(frame: row, viewportHeight: 685, shift: 3))
            #expect(GalleryAnchor.needsFilledLeadingRow(frame: row.offsetBy(dx: 0, dy: -10_000), viewportHeight: 685, shift: 3) == false)
            #expect(GalleryAnchor.needsFilledLeadingRow(frame: row, viewportHeight: 685, shift: 0) == false)
        }
    }

    @Test func everyFiveColumnReflowKeepsTheHeldPointAndFilledBounds() {
        let width: CGFloat = 380, spacing: CGFloat = 1
        let finger = CGPoint(x: 201, y: 290), within = CGPoint(x: 0.31, y: 0.67)
        for count in 1...5 {
            let side = (width - CGFloat(count - 1) * spacing) / CGFloat(count)
            for column in 0..<count {
                let shift = GalleryAnchor.columnShift(currentColumn: column, count: count, tileWidth: side,
                    spacing: spacing, inset: 0, fingerX: finger.x)
                let placed = (column + shift) % count
                let frame = CGRect(x: CGFloat(placed) * (side + spacing), y: 200, width: side, height: side)
                #expect(frame.minX <= finger.x && frame.maxX >= finger.x)
                #expect(frame.minX >= 0 && frame.maxX <= width)
                #expect(GalleryAnchor.columnShift(currentColumn: column, count: count, tileWidth: side,
                    spacing: spacing, inset: 0, fingerX: finger.x, atLeadingBoundary: true) == 0)
                let offset = GalleryAnchor.correction(frame: frame, within: within, finger: finger)
                for previous in 1...5 {
                    let rendered = GalleryAnchor.presented(frame: frame, offset: offset,
                        scale: CGFloat(count) / CGFloat(previous), pivot: finger, travel: .zero)
                    #expect(abs(rendered.minX + within.x * rendered.width - finger.x) < 0.01)
                    #expect(abs(rendered.minY + within.y * rendered.height - finger.y) < 0.01)
                }
            }
        }
    }

    @Test func resizingKeepsTheSamePointOfThePictureUnderTheCentroid() {
        // Reflow changes both the tile's width and its vertical position.
        let frame = CGRect(x: 8, y: 60, width: 386, height: 200)
        let within = CGPoint(x: 0.55, y: 0.4)
        let finger = CGPoint(x: 201, y: 190)
        let offset = GalleryAnchor.correction(frame: frame, within: within, finger: finger)
        #expect(abs(frame.minX + within.x * frame.width + offset.width - finger.x) < 0.01)
        #expect(abs(frame.minY + within.y * frame.height + offset.height - finger.y) < 0.01)
    }

    @Test func correctionReportsWhatAClampedTopWouldNeed() {
        let frame = CGRect(x: 8, y: 8, width: 122, height: 184)
        let finger = CGPoint(x: 201, y: 190)
        let offset = GalleryAnchor.correction(frame: frame, within: CGPoint(x: 0.5, y: 0.5), finger: finger)
        #expect(abs(frame.midX + offset.width - finger.x) < 0.01)
        #expect(abs(frame.midY + offset.height - finger.y) < 0.01)
    }

    @Test func anchoredTransformKeepsTheHeldPointAtEveryScale() {
        let frame = CGRect(x: 8, y: 60, width: 386, height: 200)
        let within = CGPoint(x: 0.55, y: 0.4), finger = CGPoint(x: 201, y: 190)
        let offset = GalleryAnchor.correction(frame: frame, within: within, finger: finger)
        for scale: CGFloat in [0.25, 0.75, 1, 2, 3] {
            let r = GalleryAnchor.presented(frame: frame, offset: offset, scale: scale, pivot: finger, travel: .zero)
            #expect(abs(r.minX + within.x * r.width - finger.x) < 0.01)
            #expect(abs(r.minY + within.y * r.height - finger.y) < 0.01)
        }
    }

    @Test func measuredRefinementConvergesWhenScrollInsetsChangeTheEffectiveViewport() {
        let finger = CGPoint(x: 200, y: 190), within = CGPoint(x: 0.5, y: 0.4)
        var anchor: CGFloat = 0
        var correction = CGSize.zero
        for _ in 0..<6 {
            let frame = CGRect(x: 8, y: anchor * (500 - 200), width: 386, height: 200)
            correction = GalleryAnchor.correction(frame: frame, within: within, finger: finger)
            anchor = GalleryAnchor.scrollAnchor(previous: anchor, correctionY: correction.height,
                                               viewportHeight: 593, tileHeight: 200)
        }
        #expect(abs(correction.height) < 1)
    }

    @Test func reflowDoesNotTranslateAnEntireColumnOutOfView() {
        let within = CGPoint(x: 0.0554, y: 0.5), finger = CGPoint(x: 201, y: 190)
        let oldSlot = CGRect(x: 0, y: 100, width: 126, height: 126)
        let oldOffset = GalleryAnchor.correction(frame: oldSlot, within: within, finger: finger)
        #expect(oldOffset.width > oldSlot.width) // The current fixed-column layout loses a column.
        let shift = GalleryAnchor.columnShift(currentColumn: 0, count: 3, tileWidth: 126, spacing: 1,
                                             inset: 0, fingerX: finger.x)
        let placed = oldSlot.offsetBy(dx: CGFloat(shift) * 127, dy: 0)
        let offset = GalleryAnchor.correction(frame: placed, within: within, finger: finger)
        #expect(abs(offset.width) < placed.width)
        #expect(placed.minX <= finger.x && placed.maxX >= finger.x)
        #expect(GalleryAnchor.columnShift(currentColumn: 0, count: 2, tileWidth: 189.5, spacing: 1,
                                         inset: 0, fingerX: 201, atLeadingBoundary: true) == 0)
        for column in 0..<3 {
            let r = CGRect(x: CGFloat(column) * 127 + offset.width, y: 0, width: 126, height: 126)
            #expect(r.maxX > 0 && r.minX < 380)
        }
        #expect(abs(placed.minX + within.x * placed.width + offset.width - finger.x) < 0.01)
    }
}
