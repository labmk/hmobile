import HMSDK
import CoreText
import HMSDK
import SwiftUI

/// One line of words on a meme, in the drawing's own measure (`MemeDrawing.width` across), so
/// the preview and the saved picture are the same drawing at two scales.
struct MemeLine: Identifiable, Equatable, Sendable {
    let id = UUID()
    var text = ""
    /// Its center, as a share of the picture.
    var at = CGPoint(x: 0.5, y: 0.5)
    var size: CGFloat = 56
    var color = 0
    /// Radians.
    var turn: CGFloat = 0

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static let sizes: ClosedRange<CGFloat> = 24...96
    /// The web's ten, in its order.
    static let colors: [(name: String, rgb: UInt32)] = [
        (translated("White"), 0xffffff), (translated("Black"), 0x000000), (translated("Red"), 0xe53935), (translated("Orange"), 0xfb8c00), (translated("Yellow"), 0xfdd835),
        (translated("Green"), 0x43a047), (translated("Teal"), 0x00acc1), (translated("Blue"), 0x1e88e5), (translated("Purple"), 0x5e35b1), (translated("Pink"), 0xd81b60)]
    /// Three at most, as on the web. It opens with the first two.
    static let most = 3
    static let start = [MemeLine(at: CGPoint(x: 0.5, y: 0.1)), MemeLine(at: CGPoint(x: 0.5, y: 0.9))]

    /// Level and upright are what a hand means when it is nearly there.
    static func snapped(_ turn: CGFloat) -> CGFloat {
        let near = (turn / (.pi / 2)).rounded() * (.pi / 2)
        return abs(turn - near) < 0.07 ? near : turn
    }
}

/// Draws the words the web's way: capitals in a heavy narrow face, each letter outlined in black,
/// since white words on a light picture cannot be read otherwise.
enum MemeDrawing {
    static let width: CGFloat = 800
    private static let leading: CGFloat = 1.1

    static func height(of picture: CGSize) -> CGFloat {
        guard picture.width > 0 else { return width }
        return max(1, (width * picture.height / picture.width).rounded())
    }

    /// iOS has no Impact, and its narrow faces lack Cyrillic; the system's condensed one has both.
    private static func font(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .black, width: .condensed) }

    private static func set(_ text: String, _ size: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font(size), NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
    }

    private static func across(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

    /// Wrapped against the level width, or a turn would rearrange the words.
    static func rows(_ line: MemeLine) -> [String] {
        var rows: [String] = [], row = ""
        for word in line.text.uppercased().split(whereSeparator: \.isWhitespace) {
            let next = row.isEmpty ? String(word) : row + " " + word
            if !row.isEmpty, across(set(next, line.size)) > width - 40 { rows.append(row); row = String(word) } else { row = next }
        }
        return row.isEmpty ? rows : rows + [row]
    }

    /// What a line covers before it is turned.
    static func box(_ line: MemeLine) -> CGSize {
        let rows = rows(line)
        let wide = rows.map { across(set($0, line.size)) }.max() ?? 0
        return CGSize(width: wide + line.size * 0.4, height: CGFloat(rows.count) * line.size * leading + line.size * 0.3)
    }

    /// Into a context `width` across, y down.
    static func draw(_ lines: [MemeLine], in cg: CGContext, height: CGFloat) {
        for line in lines where !line.isEmpty {
            let rows = rows(line)
            cg.saveGState()
            cg.translateBy(x: line.at.x * width, y: line.at.y * height)
            cg.rotate(by: line.turn)
            cg.setLineJoin(.round)
            cg.setLineWidth(max(3, line.size / 6))
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setFillColor(Theme.rgb(MemeLine.colors[line.color].rgb).cgColor)
            var y = -CGFloat(rows.count - 1) * line.size * leading / 2 + font(line.size).capHeight / 2
            for row in rows {
                let set = set(row, line.size), x = -across(set) / 2
                for mode in [CGTextDrawingMode.stroke, .fill] {
                    cg.setTextDrawingMode(mode)
                    cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                    cg.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(set, cg)
                }
                y += line.size * leading
            }
            cg.restoreGState()
        }
    }

    /// The words alone, for the preview. A bitmap, as the finished picture is: a SwiftUI Canvas
    /// strokes letters by another scale than it draws them at, so its outlines were thicker.
    static func words(_ lines: [MemeLine], height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.5
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image {
            draw(lines, in: $0.cgContext, height: height)
        }
    }

    /// The finished picture: at the web's size, or up to half as large again where the picture has it.
    static func png(_ picture: UIImage, _ lines: [MemeLine]) -> Data {
        let size = CGSize(width: width, height: height(of: picture.size))
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(max(picture.size.width * picture.scale / width, 1), 1.5)
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            picture.draw(in: CGRect(origin: .zero, size: size))
            draw(lines, in: context.cgContext, height: size.height)
        }
    }
}

/// A finished meme for the share sheet, drawn when a target asks for it.
struct SharedMeme: Transferable {
    let picture: UIImage
    let lines: [MemeLine]
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { MemeDrawing.png($0.picture, $0.lines) }
    }
}
