import Foundation

enum AccentContrast {
    private static func luminance(_ rgb: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let c = Double(channel & 0xff) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let l = luminance(a), r = luminance(b)
        return (max(l, r) + 0.05) / (min(l, r) + 0.05)
    }

    /// The black and white contrast curves cross at a luminance of 0.179.
    static func wantsBlack(_ rgb: UInt32) -> Bool { luminance(rgb) > 0.179 }

    /// Keep the brand hue while making controls legible on raised, hover and menu
    /// material surfaces. The comparison colors allow for translucent button chrome.
    static func ink(_ rgb: UInt32, dark: Bool) -> UInt32 {
        let surface: UInt32 = dark ? 0x484848 : 0xd8dcdf
        let target: UInt32 = dark ? 255 : 0
        for step in 0...100 {
            func channel(_ shift: UInt32) -> UInt32 {
                let from = (rgb >> shift) & 255
                return (from * UInt32(100 - step) + target * UInt32(step) + 50) / 100
            }
            let candidate = channel(16) << 16 | channel(8) << 8 | channel(0)
            let ordered = dark ? luminance(candidate) > luminance(surface) : luminance(candidate) < luminance(surface)
            if ordered, ratio(candidate, surface) >= 4.5 { return candidate }
        }
        return dark ? 0xffffff : 0
    }
}
