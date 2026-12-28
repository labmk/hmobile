import HMSDK
import SwiftUI
import UIKit

/// HMC's mark (`app/static/icon.svg`): a green triangle on a white rounded square.
/// The Home Screen icon uses the same triangle (App/Config/make-icon).
struct HMCMark: View {
    @Environment(\.displayScale) private var displayScale
    var size: CGFloat = 28
    var tile = true

    var body: some View {
        let unit = size / 512
        let square = RoundedRectangle(cornerRadius: 96 * unit, style: .circular)
        ZStack {
            if tile {
                square.fill(.white)
                square.strokeBorder(.black.opacity(0.25), lineWidth: 1 / displayScale)
            }
            Path { triangle in
                triangle.move(to: CGPoint(x: 380 * unit, y: 72 * unit))
                triangle.addLine(to: CGPoint(x: 425 * unit, y: 356 * unit))
                triangle.addLine(to: CGPoint(x: 84 * unit, y: 439 * unit))
                triangle.closeSubpath()
            }
            .fill(Color(Theme.rgb(0x3da68c)))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// `.hmc-tile`: a larger icon with its name under it, as on HMC's launcher; the first letter on a
/// raised square when there is no icon (`.hmc-tile__mono`).
struct Tile<Icon: View>: View {
    let name: String
    var note: String? = nil
    var badge: String? = nil
    var updateAvailable = false
    /// A carried copy whose last sync failed: a small mark, the cause is inside the app.
    var attention = false
    var shadowed = true
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        VStack(spacing: 8) {
            icon()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: shadowed ? .black.opacity(0.12) : .clear, radius: 1.5, y: 1)
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        HStack(spacing: 3) {
                            if updateAvailable { Image(systemName: "arrow.up") }
                            if !badge.isEmpty { Text(badge) }
                        }.font(.caption2.weight(.bold)).foregroundStyle(Theme.badgeInk)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.danger))
                            .offset(x: 8, y: -6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if attention {
                        Image(systemName: "exclamationmark.circle.fill").font(.footnote.weight(.bold))
                            .symbolRenderingMode(.palette).foregroundStyle(Theme.badgeInk, Theme.danger)
                            .background(Circle().fill(Theme.bg).padding(-1.5))
                            .offset(x: 6, y: 6)
                    }
                }
            TileName(name: name)
            if let note { Text(note).font(.caption).foregroundStyle(Theme.faint) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12).padding(.horizontal, 8)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

/// The paper launcher wraps between words. On a narrow tile a long word scales
/// to the minimum text size, then truncates on one line.
private struct TileName: UIViewRepresentable {
    let name: String
    @ScaledMetric(relativeTo: .footnote) private var points: CGFloat = 13

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.textAlignment = .center
        label.textColor = .label
        label.lineBreakMode = .byTruncatingTail
        label.lineBreakStrategy = []
        label.numberOfLines = 2
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = name
        label.accessibilityLabel = name
        fit(label, width: label.bounds.width)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        fit(label, width: width)
        let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    /// A name too long for its tile gets smaller before it is cut; at the largest sizes it is still large (hmobile#510).
    /// Measured at each size: smaller letters stand wider apart, so a computed size was still cut.
    private func fit(_ label: UILabel, width: CGFloat) {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        let least = min(points * 0.75, 13)
        func font(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .semibold) }
        func fits(_ size: CGFloat) -> Bool {
            words.allSatisfy { ceil(($0 as NSString).size(withAttributes: [.font: font(size)]).width) <= width }
        }
        var size = points
        while width > 0, size > least, !fits(size) { size = max(least, size - 0.5) }
        label.font = font(size)
        label.numberOfLines = words.count <= 1 || (width > 0 && !fits(size)) ? 1 : 2
    }
}

struct Monogram: View {
    let name: String

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: 20, weight: .semibold, design: .monospaced))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.raised)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.borderStrong))
    }
}

/// A native screen's tile: an SF Symbol on the accent.
struct SymbolIcon: View {
    let symbol: String
    var tint: Color = Theme.accent

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(tint.gradient)
    }
}

/// The accent of the app on screen: HMC's, or the one its views declare (`theme.accent`, 1.16).
/// Fills read it instead of `Theme.accent`, so a skinned app draws in its own colour.
private struct AppAccentKey: EnvironmentKey { static let defaultValue = Theme.accent }
extension EnvironmentValues {
    var appAccent: Color {
        get { self[AppAccentKey.self] }
        set { self[AppAccentKey.self] = newValue }
    }
}

private struct AppInkKey: EnvironmentKey { static let defaultValue = Theme.accentText }
extension EnvironmentValues {
    var appInk: Color {
        get { self[AppInkKey.self] }
        set { self[AppInkKey.self] = newValue }
    }
}

/// What is drawn on an accent fill: white, or black on a light accent. hmbi's #00e5ff carried
/// white labels at 1.5:1 (consolidated parity test, 2026-10-24); black on it is 13:1.
private struct OnAccentKey: EnvironmentKey { static let defaultValue = Color.black }
extension EnvironmentValues {
    var onAccent: Color {
        get { self[OnAccentKey.self] }
        set { self[OnAccentKey.self] = newValue }
    }
}

extension AccentContrast {
    static func inkColor(_ rgb: UInt32) -> Color {
        Theme.pair(ink(rgb, dark: false), ink(rgb, dark: true))
    }
}

/// A filled button in the app's accent with a readable label: `.borderedProminent` keeps its
/// label white whatever the tint.
struct AccentButtonStyle: ButtonStyle {
    @Environment(\.appAccent) private var accent
    @Environment(\.onAccent) private var onAccent
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(onAccent)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(accent, in: RoundedRectangle(cornerRadius: 17))   // a capsule on one line; on two its ends cut the text
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.4)
    }
}

extension View {
    /// An app's own look (hmobile#86): its scheme and accent over its native screens and their
    /// sheets. Absent keys leave the system's scheme and HMC's accent.
    @ViewBuilder func appTheme(_ t: ViewsDocument.Theme?) -> some View {
        let scheme: ColorScheme? = switch t?.scheme { case .dark?: .dark; case .light?: .light; case nil: nil }
        let rgb = t?.accent ?? Theme.accentRGB
        let fill = Color(Theme.rgb(rgb))
        let ink = AccentContrast.inkColor(rgb)
        preferredColorScheme(scheme)
            .tint(ink)
            .environment(\.appInk, ink)
            .environment(\.appAccent, fill)
            .environment(\.onAccent, AccentContrast.wantsBlack(rgb) ? .black : .white)
    }
}
