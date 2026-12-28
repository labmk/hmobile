import SwiftUI

enum PaperHeader {
    static let surface = Theme.base0
    static let ink = Theme.muted
    static let target: CGFloat = 44

    struct Title: View {
        let text: Text

        var body: some View {
            text.font(.headline.weight(.semibold).monospaced())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                // A long title ends before the words beside it, "Cancel" in a form.
                .padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)
        }
    }

    struct Divider: View {
        @Environment(\.displayScale) private var displayScale

        var body: some View {
            Rectangle().fill(Theme.border).frame(height: 1 / displayScale)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A flat control on the system navigation bar. Keeping the bar lets the system
/// position it in the safe area and animate it with the existing navigation stack.
struct PaperHeaderItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    @ViewBuilder let content: () -> Content

    init(placement: ToolbarItemPlacement, @ViewBuilder content: @escaping () -> Content) {
        self.placement = placement
        self.content = content
    }

    @ToolbarContentBuilder var body: some ToolbarContent {
        if #available(iOS 26, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: placement) {
            // Host the whole control as a view. Adapting a Button directly
            // produces a 36-point system bar button even with a larger label.
            HStack(spacing: 0) { content() }
                .buttonStyle(PaperHeaderButtonStyle())
                .tint(PaperHeader.ink)
                .foregroundStyle(PaperHeader.ink)
                .frame(minWidth: PaperHeader.target, minHeight: PaperHeader.target)
        }
    }
}

private struct PaperHeaderButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: PaperHeader.target, minHeight: PaperHeader.target)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
    }
}

private struct PaperTitleItem: ToolbarContent {
    let title: Text

    @ToolbarContentBuilder var body: some ToolbarContent {
        if #available(iOS 26, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .principal) { PaperHeader.Title(text: title) }
    }
}

extension View {
    /// App roots and sheets supply their actions. Pushed pages add Back through
    /// paperPageTitle and use the same title and surface.
    func paperHeaderTitle(_ title: Text) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PaperHeader.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { PaperTitleItem(title: title) }
            .safeAreaInset(edge: .top, spacing: 0) { PaperHeader.Divider() }
    }

    func paperHeaderTitle(_ title: LocalizedStringKey) -> some View {
        paperHeaderTitle(Text(title))
    }

    @_disfavoredOverload
    func paperHeaderTitle<S: StringProtocol>(_ title: S) -> some View {
        paperHeaderTitle(Text(title))
    }
}
