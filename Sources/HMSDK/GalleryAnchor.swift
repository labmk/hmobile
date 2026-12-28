import Foundation

/// Focal-point corrections used while the gallery changes layout and settles.
public enum GalleryAnchor {
    /// A visible leading row must retain ordinary item order without empty phase cells.
    public static func needsFilledLeadingRow(frame: CGRect, viewportHeight: CGFloat, shift: Int) -> Bool {
        shift > 0 && frame.width > 0 && frame.height > 0 && viewportHeight > 0 &&
            frame.maxY > 0 && frame.minY < viewportHeight
    }

    public static func correction(frame: CGRect, within: CGPoint, finger: CGPoint) -> CGSize {
        guard frame.width > 0, frame.height > 0,
              [frame.minX, frame.minY, frame.width, frame.height, within.x, within.y, finger.x, finger.y].allSatisfy(\.isFinite) else { return .zero }
        return CGSize(width: finger.x - frame.minX - within.x * frame.width,
                      height: finger.y - frame.minY - within.y * frame.height)
    }

    /// Render geometry for an offset followed by a scale around a fixed viewport point.
    public static func presented(frame: CGRect, offset: CGSize, scale: CGFloat,
                                 pivot: CGPoint, travel: CGSize) -> CGRect {
        CGRect(x: pivot.x + (frame.minX + offset.width - pivot.x) * scale + travel.width,
               y: pivot.y + (frame.minY + offset.height - pivot.y) * scale + travel.height,
               width: frame.width * scale, height: frame.height * scale)
    }

    /// Refine a scroll proxy's alignment from the residual measured after reflow.
    public static func scrollAnchor(previous: CGFloat, correctionY: CGFloat,
                                    viewportHeight: CGFloat, tileHeight: CGFloat,
                                    measurementChanged: Bool = true) -> CGFloat {
        guard measurementChanged else { return previous }
        let room = viewportHeight - tileHeight
        return abs(room) > 1 ? previous + correctionY / room : previous
    }

    /// Put the held picture in the column nearest the centroid without shifting the filled grid.
    /// A leading content boundary keeps its ordinary first-row alignment.
    public static func columnShift(currentColumn: Int, count: Int, tileWidth: CGFloat, spacing: CGFloat,
                                   inset: CGFloat, fingerX: CGFloat, atLeadingBoundary: Bool = false) -> Int {
        guard !atLeadingBoundary, count > 1, (0..<count).contains(currentColumn), tileWidth > 0, spacing >= 0,
              [tileWidth, spacing, inset, fingerX].allSatisfy(\.isFinite) else { return 0 }
        func distance(_ column: Int) -> CGFloat {
            let left = inset + CGFloat(column) * (tileWidth + spacing)
            return max(left - fingerX, fingerX - left - tileWidth, 0)
        }
        let desired = (0..<count).min { distance($0) < distance($1) } ?? currentColumn
        return (desired - currentColumn + count) % count
    }
}
