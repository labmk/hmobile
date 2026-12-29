import HMSDK
import SwiftUI

/// Random (M3 parity, F), one of the entity's views (`EntityView.random`) as on the web, where
/// hmedia's mark opens it and it is the view the app starts in: one item drawn at random over
/// the whole archive (`list.random`, 1.14), a batch at a time from the server. It was a die in
/// the top bar opening a full-screen cover, and was not found there.
/// Another (or a swipe left) draws again, Previous (a swipe right) walks the trail back, a tap
/// on the picture or Details opens the item.
struct RandomView: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.onAccent) private var onAccent
    let model: AppViewsModel
    let entity: ViewEntity
    /// What its host narrows by, where the bars float (HMeme); else this view's own heart does.
    var filters: [String: String]?
    /// The app's tools, at the end of the dice's row (HMeme).
    var tools: (() -> AnyView)?
    let details: (Item) -> Void
    @State private var shown: Item?
    @State private var trail: [Item] = []
    @State private var image: UIImage?
    /// Drawn by the server and not shown yet.
    @State private var drawn: [Item] = []
    @State private var drawing = false
    @State private var failed = false
    /// The bool filters drawn from (`list.filters`, proposed 1.15): the web's heart draws
    /// favourites only (hmobile#67).
    @State private var only: Set<String> = []
    @Environment(\.displayScale) private var scale
    /// The dice opens on five; every roll turns up another face.
    @State private var face = 5
    @State private var rolls = 0
    private var floats: Bool { tools != nil }
    private var narrowing: [String: String] { filters ?? Dictionary(uniqueKeysWithValues: only.map { ($0, "true") }) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: floats ? 14 : 8))
                            .overlay(alignment: .bottomLeading) {
                                if let s = current { MarkIcons(entity: entity, item: s, onPicture: true).padding(8) }
                            }
                            .onTapGesture { if let s = shown { details(s) } }
                            .id(shown?.id)
                            .transition(.opacity)
                    } else if failed && shown == nil && drawn.isEmpty {
                        ContentUnavailableView("Nothing to draw", systemImage: "dice")
                    } else {
                        WorkProgress()
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
                .task(id: shown?.id) { await picture(width: g.size.width) }
            }
            .padding(.horizontal, floats ? 14 : 16)
            .padding(.top, 8)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 30).onEnded { v in
                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                if v.translation.width < 0 { another() } else { back() }
            })
            if let tools { diceRow(tools) } else { bottom }
        }
        .onChange(of: filters) { Task { await redraw() } }
        .task {
            if shown == nil {
                await draw()
                if shown == nil, !drawn.isEmpty { shown = drawn.removeFirst() }
            }
        }
    }

    /// As the web's ("icons only"): under the picture its own toggles (the
    /// favourite's heart), Share (the picture as shown, hmobile#68) and Details; below, Previous as a small round icon and the die as the
    /// big one, then a round toggle per bool filter: the web's third button, the heart, draws
    /// favourites only.
    private var bottom: some View {
        VStack(spacing: 12) {
            HStack(spacing: 20) {
                ForEach(Marks.toggles(entity, item: current)) { t in
                    let on = current?[t.field.key]?.bool ?? false
                    Button { Task { await toggle(t, on: on) } } label: {
                        Image(systemName: Marks.toggleSymbol(t.field.key, on: on))
                    }
                    .accessibilityLabel(t.field.title(in: model.lang))
                }
                if let image {
                    ShareLink(item: SharedPhoto(image: image), preview: SharePreview(title, image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share")
                }
                Spacer()
                Button { if let s = current { details(s) } } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("Details")
            }
            .font(.title3)
            .disabled(shown == nil)
            .padding(.horizontal, 24)
            HStack(spacing: 24) {
                Button { back() } label: {
                    Image(systemName: "hand.point.left.fill").font(.title3)
                        .frame(width: 48, height: 48).background(Circle().fill(.thinMaterial))
                }
                .accessibilityLabel("Previous")
                .disabled(trail.isEmpty)
                Button { another() } label: {
                    Image(systemName: "dice.fill").font(.title).foregroundStyle(onAccent)
                        .frame(width: 64, height: 64).background(Circle().fill(accent))
                }
                .accessibilityLabel("Another")
                .disabled(drawn.isEmpty)
                ForEach(entity.filters.filter { $0.field.type == .bool }) { f in
                    let on = only.contains(f.id)
                    Button { Task { await narrow(f.id) } } label: {
                        Image(systemName: Marks.toggleSymbol(f.id, on: on)).font(.title3)
                            .foregroundStyle(on ? Color.white : accent)
                            .frame(width: 48, height: 48).background(Circle().fill(on ? AnyShapeStyle(accent) : AnyShapeStyle(.thinMaterial)))
                    }
                    .accessibilityLabel(f.title(in: model.lang))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .tint(accent)
        .padding(.vertical, 12)
    }

    /// The dice in the exact center: two buttons of one size on each side of it.
    private func diceRow(_ tools: () -> AnyView) -> some View {
        HStack(spacing: 0) {
            Button { back() } label: { FloatingIcon(label: "Previous", symbol: "arrow.uturn.backward", size: 50) }
                .disabled(trail.isEmpty).opacity(trail.isEmpty ? 0.5 : 1)
                .accessibilityIdentifier("random-previous")
            Spacer(minLength: 0)
            favorite
            Spacer(minLength: 0)
            Button { another() } label: { DiceFace(value: face, rolls: rolls) }
                .disabled(drawn.isEmpty)
                .accessibilityLabel("Another meme")
                .accessibilityIdentifier("random-dice")
            Spacer(minLength: 0)
            share
            Spacer(minLength: 0)
            Menu { tools() } label: { FloatingIcon(label: "Tools", symbol: "wrench.and.screwdriver", size: 50) }
                .menuOrder(.fixed).tint(.primary)
                .accessibilityIdentifier("photo-tools")
        }
        .buttonStyle(.plain).foregroundStyle(.primary)
        .frame(height: DiceFace.size)
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 2)
        .sensoryFeedback(.impact(weight: .medium), trigger: rolls)
    }

    @ViewBuilder private var favorite: some View {
        if let t = Marks.toggles(entity, item: current).first(where: { $0.field.key == "favorite" }) {
            let on = current?[t.field.key]?.bool ?? false
            Button { Task { await toggle(t, on: on) } } label: {
                FloatingIcon(label: "Favorite", symbol: Marks.toggleSymbol(t.field.key, on: on), size: 50)
                    .foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.primary))
            }
            .accessibilityValue(on ? "On" : "Off")
            .accessibilityIdentifier("random-favorite")
        } else {
            Color.clear.frame(width: 50, height: 50).accessibilityHidden(true)
        }
    }

    @ViewBuilder private var share: some View {
        let icon = FloatingIcon(label: "Share", symbol: "square.and.arrow.up", size: 50)
        if let image {
            ShareLink(item: SharedPhoto(image: image), preview: SharePreview(title, image: Image(uiImage: image))) { icon }
                .accessibilityIdentifier("random-share")
        } else {
            icon.opacity(0.5).accessibilityHidden(true)
        }
    }

    private var title: String {
        current.flatMap { c in entity.field(.title).flatMap { c[$0.key]?.string } } ?? entity.title.text(in: model.lang)
    }

    /// The shown item as last changed, so a toggle flipped here shows at once.
    private var current: Item? {
        shown.map { model.changed[AppViewsModel.key(entity.kind, $0.id)] ?? $0 }
    }

    /// One tap flips the bool, as in the detail: only that key is sent.
    private func toggle(_ t: Marks.Toggle, on: Bool) async {
        guard let s = shown, let fresh = try? await model.client.perform(t.action, s.id, [t.field.key: .bool(!on)])
        else { return }
        model.changed[AppViewsModel.key(entity.kind, s.id)] = fresh
        // A carried refresh clears the shared edit overlay. Keep the updated item in the dice's
        // own batch and history so clearing the overlay cannot bring back the old heart.
        if shown?.id == s.id { shown = fresh }
        for index in trail.indices where trail[index].id == s.id { trail[index] = fresh }
        for index in drawn.indices where drawn[index].id == s.id { drawn[index] = fresh }
    }

    /// The thumbnail at once, then the item's own picture at the view's width.
    private func picture(width: CGFloat) async {
        guard let s = shown else { image = nil; return }
        let thumb = entity.field(.thumb).flatMap { s[$0.key]?.string }
        image = thumb.flatMap { ImageStore.held(model.client, $0) }
        if image == nil, let thumb { image = await ImageStore.load(model.client, thumb) }
        guard !Task.isCancelled, let rel = await model.sharp(entity, s),
              let i = await ImageStore.load(model.client, rel, pixels: width * scale), !Task.isCancelled
        else { return }
        image = i
    }

    private func another() {
        guard !drawn.isEmpty else { return }
        if let s = shown { trail.append(s) }
        withAnimation(.easeOut(duration: 0.15)) { shown = drawn.removeFirst() }
        face = (1...6).filter { $0 != face }.randomElement() ?? 5
        rolls += 1
        if drawn.count < 3 { Task { await draw() } }
    }

    private func back() {
        guard let p = trail.popLast() else { return }
        if let s = shown { drawn.insert(s, at: 0) }
        withAnimation(.easeOut(duration: 0.15)) { shown = p }
    }

    /// A filter on or off: what was drawn before no longer fits, so the next picture is drawn
    /// with it; the one shown stays on the trail.
    private func narrow(_ key: String) async {
        if !only.insert(key).inserted { only.remove(key) }
        await redraw()
    }

    private func redraw() async {
        drawn = []
        if let s = shown { trail.append(s) }
        shown = nil
        image = nil
        while drawing { try? await Task.sleep(for: .milliseconds(50)) }
        await draw()
        if shown == nil, !drawn.isEmpty { shown = drawn.removeFirst() }
    }

    /// One batch from the server: pictures only, never the one shown or one already waiting.
    private func draw() async {
        guard !drawing else { return }
        drawing = true
        defer { drawing = false }
        let filters = narrowing
        guard let batch = try? await model.client.random(entity, filters: filters, limit: 20) else { failed = true; return }
        // A toggle while this was asked: the batch is for the old filters.
        guard filters == narrowing else { return }
        let have = Set(drawn.map(\.id) + [shown?.id].compactMap { $0 })
        drawn += batch.filter { Marks.picture(entity, $0) != nil && !have.contains($0.id) }
        await model.prefetch(entity, Array(drawn.prefix(3)))
        failed = drawn.isEmpty
    }
}

/// The dice itself, drawn: the symbols have no face large enough to press as the page's center.
private struct DiceFace: View {
    static let size: CGFloat = 84
    let value: Int
    let rolls: Int
    @Environment(\.appAccent) private var accent
    @Environment(\.onAccent) private var onAccent
    @Environment(\.accessibilityReduceMotion) private var still
    private static let pips: [Int: Set<Int>] = [1: [4], 2: [0, 8], 3: [0, 4, 8], 4: [0, 2, 6, 8], 5: [0, 2, 4, 6, 8], 6: [0, 2, 3, 5, 6, 8]]

    var body: some View {
        Grid(horizontalSpacing: 7, verticalSpacing: 7) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        Circle().fill(onAccent).frame(width: 13, height: 13)
                            .opacity(Self.pips[value, default: []].contains(row * 3 + column) ? 1 : 0)
                    }
                }
            }
        }
        .frame(width: Self.size, height: Self.size)
        .background(accent, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .rotationEffect(.degrees(still ? 0 : Double(rolls) * 90))
        .shadow(color: accent.opacity(0.4), radius: 10, y: 6)
        .animation(still ? nil : .spring(duration: 0.4, bounce: 0.35), value: rolls)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement().accessibilityAddTraits(.isButton)
        .accessibilityValue("\(value)")
    }
}
