import AppKit
import Foundation

// Independent raster evidence: an empty WKWebView or a placeholder must fail.
guard [2, 3].contains(CommandLine.arguments.count),
      let data = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])),
      let image = NSBitmapImageRep(data: data) else { exit(1) }
let world = CommandLine.arguments.last == "--world"
let space: NSColorSpace = world ? .sRGB : .deviceRGB
var magenta = 0, cyan = 0, land = 0, water = 0
for y in 0..<image.pixelsHigh {
    for x in 0..<image.pixelsWide {
        guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(space) else { continue }
        let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
        if (r > 0.85 && g > 0.80 && b > 0.65 && b < 0.94 && r - b > 0.04) || (g - r > 0.04 && g - b > 0.02 && g < 0.60 && g > 0.20) { land += 1 }
        if (b - r > 0.10 && b > 0.70 && g > 0.65) || (b - r > 0.08 && b > 0.16 && b < 0.40 && r < 0.20) { water += 1 }
        // Simulator wide-gamut PNG conversion introduces a smaller third channel.
        // Strong separated chroma regions still reject white/grey placeholders.
        if c.redComponent > 0.9 && c.greenComponent < 0.4 && c.blueComponent > 0.9 { magenta += 1 }
        if c.redComponent < 0.4 && c.greenComponent > 0.9 && c.blueComponent > 0.9 { cyan += 1 }
    }
}
let report: [String: Any] = world ? ["land": land, "water": water, "passed": land > 1000 && water > 1000] : ["magenta": magenta, "cyan": cyan, "passed": magenta > 5000 && cyan > 5000]
print(String(data: try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), encoding: .utf8)!)
