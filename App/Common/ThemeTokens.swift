import SwiftUI
import UIKit

/// HMC's look (hmkit design/tokens.css, as HMC's PWA uses it): the surface ramp, the accent, the
/// tile. Roles, not shades, as in the CSS; light and dark from the same token pairs.
enum Theme {
    static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }
    static func rgb(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    /// `--base-0`, the launcher field; pushed pages retain the page surface.
    static let base0 = pair(0xffffff, 0x0b0b0b)
    /// `--bg`, the page.
    static let bg = pair(0xf7f8f9, 0x141414)
    /// `--bg-raised`, cards and menus.
    static let raised = pair(0xffffff, 0x1c1c1c)
    static let hover = pair(0xe3e6e9, 0x262626)
    static let border = pair(0xd8dcdf, 0x2a2a2a)
    static let borderStrong = pair(0xb9c0c6, 0x3c3c3c)
    static let muted = pair(0x4d4d4d, 0xbdbdbd)
    static let faint = pair(0x6b6b6b, 0xa1a1a1)
    /// `--accent`, fills; `--accent-text` where the accent is text on `--bg`.
    static let accentRGB: UInt32 = 0xff543a
    static let accent = Color(rgb(accentRGB))
    static let accentText = pair(0xc43417, 0xff6a4d)
    static let accentQuiet = pair(0xffece8, 0x3a1a13)
    static let danger = pair(0xc0281f, 0xff6b5e)
    /// Deep light-mode and bright dark-mode danger fills need different badge ink.
    static let badgeInk = pair(0xffffff, 0x000000)
    // These colors also carry caption-sized text on page and raised surfaces.
    static let good = pair(0x1f7a35, 0x3fbf5f)
    static let warning = pair(0x8a6100, 0xfbbf28)
}
