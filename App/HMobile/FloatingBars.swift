import HMSDK
import SwiftUI

/// What the sections of HMFoto, and of HMeme, share (hmobile#466): the product's name, never an instance's, the
/// sections to switch between, the account's menu, and the app's tools (upload, the web's pages).
struct FloatingHost {
    struct Section: Identifiable {
        let id: String, title: String, symbol: String
    }
    let title: String
    let sections: [Section]
    let section: Binding<String>
    let account: () -> AnyView
    let tools: () -> AnyView
    /// HMeme's favorites and language, which narrow the stream and the dice alike.
    var filters: Binding<[String: String]>?
    /// Search asked for on Random, which has no list: Memes opens with its field.
    var searching: Binding<Bool>?
    /// How far the button above Search stands off the bar: level with the dice on HMeme's Random.
    var cornerLift: CGFloat = 2
    /// HMBI's: where its calendar stands, and the app's search over all its kinds.
    var place: CalendarPlace?
    var searchPath: String?
    /// The subjects under the header, for every section that is about one of them.
    var strip: AnyView?
    /// Stands over Search instead of the section's own action.
    var corner: AnyView?
    /// The app's own view options, and whether one of them leaves something out.
    var options: AnyView?
    var filtered = false
    var subtitle: String?
}

/// The scroll's effect on the bars. A class read by the bars alone: held as the list's state,
/// every row scrolled past would redraw the gallery.
@Observable @MainActor final class FloatingState {
    var date: String?
    private(set) var tuck = ScrollTuck()
    @ObservationIgnored private var offset: CGFloat = 0

    func moved(_ offset: CGFloat, date: String?) {
        self.offset = offset
        if let date, date != self.date { self.date = date }
        var next = tuck
        next.moved(to: offset)
        guard next != tuck else { return }
        if next.pastTop != tuck.pastTop || next.tucked != tuck.tucked { withAnimation(.snappy(duration: 0.25)) { tuck = next } }
        else { tuck = next }
    }

    /// After the app itself scrolled the page: the bars show.
    func settle() { withAnimation(.snappy(duration: 0.25)) { tuck.settle(at: offset) } }
}

private struct FloatingSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            // Tinted: clear glass loses white words over a white plate, black ones over a night sky.
            content.glassEffect(.regular.tint(scheme == .dark ? .black.opacity(0.5) : .white.opacity(0.5)).interactive(), in: shape).contentShape(shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.15), lineWidth: 0.5))
                .contentShape(shape)
        }
    }
}

/// iOS 26 blurs what scrolls under a bar, with a straight edge below it; the shade does that here.
private struct NoEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.scrollEdgeEffectHidden(true, for: .all) } else { content }
    }
}

/// Tells the bars how far a page other than the gallery is scrolled. Before iOS 18 nothing
/// reports it, and the bars stay as they are at the top.
struct TuckOnScroll: ViewModifier {
    let state: FloatingState?
    func body(content: Content) -> some View {
        // One branch whatever the state is: another one would build the list anew, at its top.
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.y + $0.contentInsets.top) / 16) } action: { _, step in
                state?.moved(CGFloat(step) * 16, date: nil)
            }
        } else { content }
    }
}

/// A round floating button's face.
struct FloatingIcon: View {
    let label: LocalizedStringKey
    let symbol: String
    var size: CGFloat = 44
    var body: some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium))
            .frame(width: size, height: size)
            .modifier(FloatingSurface(shape: Circle()))
            .accessibilityLabel(Text(label))
            .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
    }
}

/// An action in words, floating.
struct FloatingText: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 16).frame(height: 50)
            .modifier(FloatingSurface(shape: Capsule()))
    }

    /// How many of `words` stand side by side in `width`, 8 pt apart, with room left for a 50 pt
    /// menu button when not all of them do.
    static func fitting(_ words: [String], in width: CGFloat) -> Int {
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        var end: CGFloat = 0, fit = 0
        for (n, w) in words.enumerated() {
            end += (n == 0 ? 0 : 8) + ceil((w as NSString).size(withAttributes: [.font: font]).width) + 32
            if end + (n == words.count - 1 ? 0 : 58) <= width { fit = n + 1 }
        }
        return fit
    }
}

struct OptionalModifier<M: ViewModifier>: ViewModifier {
    let modifier: M?
    func body(content: Content) -> some View {
        if let modifier { content.modifier(modifier) } else { content }
    }
}

/// Select mode as the bars draw it: the count is the title, the actions replace the sections.
struct FloatingSelection {
    let on: Binding<Bool>
    let count: Int
    let all: Bool
    let toggleAll: () -> Void
    let actions: AnyView
}

/// The bars over a section, on one grid in all of them (hmobile#466):
///
///     [HMC] HMFoto            [options] [Select] [account]
///           date
///                                              [corner]
///     [ Photographs  Places  Albums  People ]  [Search]
///
/// A section leaves out what it has no use for, and nothing else moves. The content runs under
/// all of it. The system's navigation bar is hidden here and back on a pushed page; Back's swipe
/// is AppHost's own. The bars follow the phone's light or dark setting, pictures or not.
struct FloatingBars<Options: View>: ViewModifier {
    static var bottomHeight: CGFloat { 50 }
    let host: FloatingHost
    let state: FloatingState
    /// Under the title where no row has a date.
    let subtitle: String
    /// Over pictures or a map the header's shade lets them through.
    let overPictures: Bool
    /// A line under the header instead of the shade: what follows has a heading of its own.
    var ruled = false
    var canSelect = false
    var selection: FloatingSelection?
    var query: Binding<String>?
    /// Search, in a section that has no list of its own to search.
    var searchElsewhere: (() -> Void)?
    var noun = ""
    /// Under the header: the subjects the sections are about, where there are several.
    var strip: AnyView?
    /// In Search's place, for a section that is not searched (the map's kind).
    var main: AnyView?
    /// In the middle, above the sections: the one thing to do right now, there only while it helps.
    var act: AnyView?
    /// Above Search: the section's own action.
    var corner: AnyView?
    var hasOptions = false
    /// A filter chosen in the options is on: marked, since the closed menu hides it.
    var filtered = false
    /// What the options are set to, for a screen reader.
    var optionsValue: String?
    /// A page below its section: Back stands in the mark's place.
    var back: (() -> Void)?
    /// A finger sideways on the name goes one step on, where the line under it is a range of time.
    var step: ((Int) -> Void)?
    @ViewBuilder let options: () -> Options
    @Environment(\.goHome) private var goHome
    @Environment(\.appAccent) private var accent
    @State private var searching = false
    /// Under 380 pt a word beside the name would cut it (hmkit design/maui.md, P2).
    @State private var narrow = false
    @FocusState private var focused: Bool

    private var selecting: Bool { selection?.on.wrappedValue == true }

    func body(content: Content) -> some View {
        content
            // Inside the bottom bar's inset, so it sits on that bar and takes no room from the page.
            .overlay(alignment: .bottomTrailing) {
                if let corner, !selecting, !searching, !state.tuck.tucked {
                    corner.buttonStyle(.plain).foregroundStyle(.primary)
                        .padding(.trailing, 14).padding(.bottom, host.cornerLift)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottom) {
                if let act, !selecting, !searching {
                    act.buttonStyle(.plain).foregroundStyle(.primary)
                        .padding(.bottom, host.cornerLift)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width < 380 } action: { narrow = $0 }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottom
                    .buttonStyle(.plain).foregroundStyle(.primary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        heading
                        Spacer(minLength: 0)
                        trailing
                    }
                    .buttonStyle(.plain).foregroundStyle(.primary)
                    .frame(height: 44).padding(.horizontal, 14).padding(.bottom, 10)
                    strip
                }
                .background {
                    if ruled { Theme.bg.ignoresSafeArea(edges: .top).overlay(alignment: .bottom) { Divider() } } else { shade }
                }
            }
            // The keyboard covers half the page: a scroll puts it away, the words stay in the field.
            .scrollDismissesKeyboard(.immediately)
            .modifier(NoEdgeEffect())
            .onAppear {
                guard query != nil, host.searching?.wrappedValue == true else { return }
                host.searching?.wrappedValue = false
                search()
            }
            // The system's bar blurs a map under it, with a straight edge below, whatever its
            // background is set to. So these sections draw the header themselves.
            .navigationTitle(host.title)
            .toolbar(.hidden, for: .navigationBar)
    }

    private func search() {
        withAnimation(.snappy(duration: 0.25)) { searching = true }
        focused = true
    }

    private var shade: some View {
        LinearGradient(stops: [.init(color: Theme.bg.opacity(overPictures ? 0.8 : 1), location: 0),
                                       .init(color: Theme.bg.opacity(overPictures ? 0.6 : 0.9), location: 0.7),
                                       .init(color: Theme.bg.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
            .padding(.bottom, -28).ignoresSafeArea(edges: .top)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var heading: some View {
        HStack(spacing: 8) {
            if let back {
                Button(action: back) { FloatingIcon(label: "Back", symbol: "chevron.backward") }.accessibilityIdentifier("photo-back")
            } else {
                Button { goHome() } label: {
                    HMCMark(size: 26, tile: false).frame(width: 44, height: 44).modifier(FloatingSurface(shape: Circle()))
                }
                .accessibilityLabel("HMC home")
            }
            VStack(alignment: .leading, spacing: 0) {
                if selecting || ruled || !state.tuck.pastTop {
                    Group {
                        if selecting { Text("\(selection?.count ?? 0) selected") } else { Text(host.title) }
                    }
                    .font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("photo-title")
                }
                Text(state.date ?? subtitle).font(.system(size: 14, weight: .semibold))
                    .accessibilityIdentifier("photo-date")
            }
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            .shadow(color: overPictures ? Theme.bg.opacity(0.7) : .clear, radius: 3)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 24).onEnded { g in
                if abs(g.translation.width) > abs(g.translation.height) * 1.5 { step?(g.translation.width < 0 ? 1 : -1) }
            }, including: step == nil ? .subviews : .all)
        }
    }

    private var trailing: some View {
        HStack(spacing: 8) {
            if let selection, selecting {
                Button(action: selection.toggleAll) {
                    FloatingIcon(label: selection.all ? "Select none" : "Select all", symbol: selection.all ? "circle.dashed" : "checklist")
                }
                .accessibilityIdentifier("photo-select-all")
            } else if hasOptions {
                Menu { options() } label: {
                    FloatingIcon(label: "View options", symbol: "line.3.horizontal.decrease")
                        .overlay(alignment: .topTrailing) {
                            if filtered { Circle().fill(accent).frame(width: 10, height: 10).padding(3) }
                        }
                }
                .frame(width: 44, height: 44).contentShape(Circle())
                .accessibilityValue(optionsValue ?? (filtered ? translated("Filtered") : ""))
                .accessibilityIdentifier("photo-options")
            }
            if let selection, canSelect || selecting {
                Button { selection.on.wrappedValue.toggle() } label: {
                    if narrow, !selecting {
                        FloatingIcon(label: "Select", symbol: "checkmark.circle")
                    } else {
                        Text(selecting ? "Done" : "Select").font(.system(size: 16, weight: .semibold))
                            .lineLimit(1).fixedSize().padding(.horizontal, 14).frame(height: 44)
                            .modifier(FloatingSurface(shape: Capsule()))
                    }
                }
                .accessibilityIdentifier("photo-select")
            }
            if !selecting {
                Menu { host.account() } label: { FloatingIcon(label: "Account menu", symbol: "person.crop.circle") }
                    .frame(width: 44, height: 44).contentShape(Circle())
                    .accessibilityIdentifier("photo-account")
            }
        }
    }

    @ViewBuilder private var bottom: some View {
        if let selection, selecting {
            selection.actions
        } else if searching, let query {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField("Search \(AppLanguage.midSentence(noun))", text: query).focused($focused)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                        .onSubmit { focused = false }
                        .accessibilityIdentifier("photo-search-field")
                    if !query.wrappedValue.isEmpty {
                        Button { query.wrappedValue = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .padding(.trailing, -12)
                        .accessibilityLabel("Clear search").accessibilityIdentifier("photo-search-clear")
                    }
                }
                .padding(.horizontal, 16).frame(height: Self.bottomHeight)
                .modifier(FloatingSurface(shape: Capsule()))
                Button {
                    query.wrappedValue = ""; focused = false
                    withAnimation(.snappy(duration: 0.25)) { searching = false }
                } label: { FloatingIcon(label: "Close search", symbol: "xmark", size: Self.bottomHeight) }
                    .accessibilityIdentifier("photo-search-close")
            }
        } else {
            HStack(spacing: 0) {
                if host.sections.count > 1, !state.tuck.tucked {
                    sections.transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Spacer(minLength: 10)
                if query != nil || searchElsewhere != nil {
                    Button { if let searchElsewhere { searchElsewhere() } else { search() } } label: { FloatingIcon(label: "Search", symbol: "magnifyingglass", size: Self.bottomHeight) }
                        .accessibilityIdentifier("photo-search")
                } else if let main {
                    main
                }
            }
            .frame(height: Self.bottomHeight)
        }
    }

    private var sections: some View {
        HStack(spacing: 0) {
            ForEach(host.sections) { s in
                let on = s.id == host.section.wrappedValue
                Button { host.section.wrappedValue = s.id } label: {
                    Text(s.title).font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, host.sections.count > 2 ? 7 : 16).frame(height: 42)
                        .background(on ? Color.primary.opacity(0.18) : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("photo-section-" + s.id)
                .accessibilityShowsLargeContentViewer { Label(s.title, systemImage: s.symbol) }
            }
        }
        .padding(4)
        .modifier(FloatingSurface(shape: Capsule()))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }
}

struct TopMargin: ViewModifier {
    func body(content: Content) -> some View { content.contentMargins(.top, 14, for: .scrollContent) }
}
