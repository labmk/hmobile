import HMSDK
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var galleryVisible: Bool? = nil
}

private struct GalleryVisibility: ViewModifier {
    let height: CGFloat
    let entered: () -> Void
    @State private var visible = false
    func body(content: Content) -> some View {
        content.environment(\.galleryVisible, visible)
            .onGeometryChange(for: Bool.self) { geometry in
                let r = geometry.frame(in: .named(TileFrames.space))
                return height > 0 && r.maxY > 0 && r.minY < height
            } action: {
                visible = $0
                if $0 { entered() }
            }
            .onDisappear { visible = false }
    }
}

/// How the gallery draws an entity's pictures, as the web UI's skins do (hmedia
/// `styles/skins.css`): a photo library is a contact sheet of squares, tile against tile;
/// anything else is a stream, each picture whole at its own shape, several columns stacked
/// independently. A meme cropped to a square loses the joke (operator on mkphone, 2026-10-24:
/// "everything is cropped"). An app on 1.15 says which (`gallery`, hmkit#241), absent meaning a
/// stream of 1 or 2; before 1.15 the kind decides, as 0.32 did.
struct GalleryStyle {
    let crops: Bool
    let columns: ClosedRange<Int>
    let start: Int
    let spacing: CGFloat

    init(_ e: ViewEntity, declared: Bool) {
        if declared {
            let g = e.gallery ?? ViewEntity.Gallery(tile: nil, columns: nil)
            crops = g.crops
            columns = g.range
            start = g.start
        } else {
            crops = e.kind == "photograph"
            columns = crops ? 1...6 : 1...3
            start = crops ? 2 : 1
        }
        spacing = crops ? 1 : 10
    }
}

/// The gallery of one list (the entity's screen, a map place): squares or a stream (above),
/// pinched between column counts, a tap opens the item. `trailing` draws over the right edge
/// (the year ruler) with the scroll proxy it jumps with.
struct PictureGrid: View {
    @Environment(\.appAccent) private var accent
    let model: AppViewsModel
    let entity: ViewEntity
    let items: [Item]
    let key: String
    var revealed: String?
    /// Select mode's picks: drawn ticked, since the tap that would open a tile toggles it instead.
    var selected: Set<String> = []
    var loading = false
    /// Changes when the list restarts (a ruler jump): the new list opens at its top.
    var identity = "list"
    var trailingRoom: CGFloat = 0
    var trailing: ((ScrollViewProxy) -> AnyView)?
    var headings: Binding<GalleryGrouping>?
    let rangeSelection: Binding<Set<String>>?
    private var resolvedGrouping: GalleryGrouping { headings?.wrappedValue ?? grouping }
    /// What floating bars cover at the two ends: free at rest, run under once scrolled
    /// (hmobile#466). Spacers in the content, not margins, so a pinch's `scrollTo` is unchanged.
    let covered: EdgeInsets?
    /// How far the list is scrolled, and the item its top row under the header starts with.
    let moved: (CGFloat, Item?) -> Void
    var appeared: (Item) -> Void = { _ in }
    let open: (Item) -> Void
    @State private var columns: Int
    @State private var tiles = TileFrames()
    @State private var sectionCache = GallerySections()
    @State private var hitches = ScrollHitchMeter()
    @State private var placed = StreamLanes()
    @State private var columnShift: [String: Int] = [:]
    @State private var viewport: CGSize = .zero
    @State private var grouping: GalleryGrouping
    private let style: GalleryStyle

    init(model: AppViewsModel, entity: ViewEntity, items: [Item], key: String, revealed: String? = nil,
         selected: Set<String> = [], loading: Bool = false, identity: String = "list", trailingRoom: CGFloat = 0,
         trailing: ((ScrollViewProxy) -> AnyView)? = nil, headings: Binding<GalleryGrouping>? = nil,
         start: Int? = nil,
         rangeSelection: Binding<Set<String>>? = nil,
         covered: EdgeInsets? = nil, moved: @escaping (CGFloat, Item?) -> Void = { _, _ in }, appeared: @escaping (Item) -> Void = { _ in },
         open: @escaping (Item) -> Void)
    {
        (self.model, self.entity, self.items, self.key, self.revealed) = (model, entity, items, key, revealed)
        self.selected = selected
        self.headings = headings
        self.rangeSelection = rangeSelection
        (self.covered, self.moved) = (covered, moved)
        (self.loading, self.identity, self.trailingRoom, self.trailing) = (loading, identity, trailingRoom, trailing)
        (self.appeared, self.open) = (appeared, open)
        style = GalleryStyle(entity, declared: model.declared)
        _columns = State(initialValue: Self.stored(key, GalleryStyle(entity, declared: model.declared), start: start))
        _grouping = State(initialValue: GalleryGrouping.stored(key + ".group"))
    }

    /// The count last pinched to for this list, else the style's own.
    static func stored(_ key: String, _ s: GalleryStyle, start: Int? = nil) -> Int {
        #if DEBUG
        if let n = GalleryPinchProbe.initialColumns(key: key, range: s.columns) { return n }
        #endif
        guard let n = UserDefaults.standard.object(forKey: key) as? Int else {
            return min(max(start ?? s.start, s.columns.lowerBound), s.columns.upperBound)
        }
        return min(max(n, s.columns.lowerBound), s.columns.upperBound)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let covered {
                    Color.clear.frame(height: covered.top + 6).accessibilityHidden(true)
                        // In steps: a call for every frame scrolled would be work for nothing.
                        .onGeometryChange(for: Int.self) { Int(-$0.frame(in: .named(TileFrames.space)).minY / 16) } action: { step in
                            moved(CGFloat(step) * 16, topItem(below: covered.top))
                        }
                }
                if entity.field(.date) != nil && headings == nil { groupBar }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { sec in
                        if let t = sec.title {
                            Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 6)
                        }
                        grid(sec.id, sec.rows)
                    }
                }
                .modifier(GalleryProbeScrollContent())
                if loading { WorkProgress().padding() }
                if let covered { Color.clear.frame(height: covered.bottom).accessibilityHidden(true) }
            }
            .contentMargins(.trailing, trailingRoom, for: .scrollContent)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
            .modifier(HitchMeasure(meter: hitches, label: "gallery \(columns) col"))
            .modifier(GalleryProbeViewport(key: key))
            .modifier(PinchColumns(columns: $columns, range: style.columns, key: key,
                                   frames: tiles, prepare: prepareAnchor, height: tileHeight,
                                   fillLeadingRow: fillLeadingRow) { id, at in proxy.scrollTo(id, anchor: at) })
            .overlay {
                if let rangeSelection {
                    SlideSelection(surface: .gallery, frames: tiles, order: items.map(\.id), selection: rangeSelection)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            // A new list or grouping starts a new viewport; the saved zoom count remains.
            .id(identity + ":" + resolvedGrouping.rawValue)
            .overlay(alignment: .trailing) { trailing?(proxy) }
            .modifier(GalleryProbeResolvedStyle(key: key, crops: style.crops, range: style.columns,
                                               start: style.start, declared: model.declared,
                                               tile: entity.gallery?.tile, counts: entity.gallery?.columns))
            .task(id: revealed) {
                guard let r = revealed else { return }
                // After the grid has laid out the restarted list.
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation { proxy.scrollTo(r, anchor: .center) }
            }
        }
        .task(id: "\(identity) \(items.count)") {
            // A single speculative read at a time; visible consumers join/promote it.
            // The shared loader reserves the remaining slots for the current viewport.
            guard let key = entity.field(.thumb)?.key else { return }
            for item in items {
                guard !Task.isCancelled else { return }
                if let rel = item[key]?.string {
                    _ = await ImageStore.load(model.client, rel, priority: .background)
                }
            }
        }
        // Before the first scroll: the list's own first row, and again for another list.
        .task(id: "\(identity) \(items.first?.id ?? "")") { if covered != nil { moved(0, items.first) } }
        .onChange(of: identity) { _, _ in columnShift.removeAll() }
        .onChange(of: resolvedGrouping) { _, _ in columnShift.removeAll() }
    }

    private func topItem(below header: CGFloat) -> Item? {
        let top = tiles.frames.filter { $0.value.maxY > header + 1 }
            .min { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }
        return top.flatMap { t in items.first { $0.id == t.key } } ?? items.first
    }

    /// The web's grouping chip (hmobile#69): headings per day or month, or none.
    private var groupBar: some View {
        HStack {
            Menu {
                Picker("Group", selection: Binding(get: { grouping }, set: { g in
                    columnShift.removeAll()
                    grouping = g
                    UserDefaults.standard.set(g.rawValue, forKey: key + ".group")
                })) {
                    ForEach(GalleryGrouping.allCases) { Text($0.label).tag($0) }
                }
            } label: {
                Label(grouping.label, systemImage: "calendar").font(.footnote)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.raised, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border))
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.top, 6)
    }

    /// A tile's height at `n` columns, as `grid` sizes it (PinchColumns places it by this first).
    private func tileHeight(_ id: String, _ n: Int) -> CGFloat? {
        guard let it = items.first(where: { $0.id == id }) else { return nil }
        let width = max(viewport.width - trailingRoom, 1)
        if style.crops && n > 1 { return (width - style.spacing * CGFloat(n - 1)) / CGFloat(n) }
        let a = StreamTile.aspect(model, entity, it)
        if n == 1 { return min((style.crops ? width : width - 16) / a, viewport.height * 0.85) }
        return ((width - 16 - style.spacing * CGFloat(n - 1)) / CGFloat(n)) / a
    }

    private func prepareAnchor(_ id: String, _ n: Int, _ finger: CGPoint, _ within: CGPoint) -> CGRect? {
        guard let section = sections.first(where: { $0.rows.contains(where: { items[$0].id == id }) }),
              let index = section.rows.firstIndex(where: { items[$0].id == id }),
              let h = tileHeight(id, n) else { return nil }
        let width = max(viewport.width - trailingRoom, 1)
        #if DEBUG
        if GalleryPinchProbe.shared.matches(key) { GalleryPinchProbe.shared.leadingBoundary(style.crops && index < n) }
        #endif
        guard n > 1 else {
            columnShift.removeAll()
            return CGRect(x: style.crops ? 0 : 8, y: 0, width: style.crops ? width : width - 16, height: h)
        }
        let tileWidth = (width - (style.crops ? 0 : 16) - style.spacing * CGFloat(n - 1)) / CGFloat(n)
        let slot: Int
        if style.crops { slot = index % n }
        else {
            let rows = section.rows.map { items[$0] }
            let lanes = placed.lanes(section.id, rows, n) { StreamTile.aspect(model, entity, $0) }
            slot = lanes.firstIndex(where: { $0.contains(index) }) ?? 0
        }
        let inset: CGFloat = style.crops ? 0 : 8
        let shift = GalleryAnchor.columnShift(currentColumn: slot, count: n, tileWidth: tileWidth,
                                             spacing: style.spacing, inset: inset, fingerX: finger.x,
                                             atLeadingBoundary: style.crops && index < n)
        columnShift = [section.id: shift]
        return CGRect(x: inset + CGFloat((slot + shift) % n) * (tileWidth + style.spacing), y: 0,
                      width: tileWidth, height: h)
    }

    /// Made once per list and grouping (`sectionCache`): it was made on every redraw, each
    /// tile's date parsed and formatted again, on every page and every tile entering (hmobile#270).
    private var sections: [GallerySection] {
        sectionCache.sections(items, key: entity.field(.date)?.key, by: resolvedGrouping)
    }

    private func fillLeadingRow(_ id: String, _ n: Int) -> Bool {
        guard style.crops, n > 1,
              let section = sections.first(where: { $0.rows.contains(where: { items[$0].id == id }) }),
              let first = section.rows.first, let frame = tiles.frames[items[first].id],
              let side = tileHeight(id, n), abs(frame.width - side) <= 1,
              GalleryAnchor.needsFilledLeadingRow(frame: frame, viewportHeight: viewport.height,
                                                  shift: columnShift[section.id] ?? 0) else { return false }
        columnShift[section.id] = 0
        #if DEBUG
        if GalleryPinchProbe.shared.matches(key) { GalleryPinchProbe.shared.leadingBoundary(true) }
        #endif
        return true
    }

    @ViewBuilder private func grid(_ section: String, _ rows: [Int]) -> some View {
        let items = rows.map { self.items[$0] }
        let width = max(viewport.width - trailingRoom, 1)
        if style.crops {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: style.spacing), count: columns),
                      spacing: style.spacing) {
                ForEach(0..<(columns > 1 ? (columnShift[section] ?? 0) % columns : 0), id: \.self) { _ in
                    Color.clear.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
                }
                ForEach(items) { it in
                    if columns == 1 {
                        cell(it, StreamTile(model: model, entity: entity, item: it, width: width,
                                            tallest: viewport.height * 0.85, rounded: false))
                    } else {
                        cell(it, SquareTile(model: model, entity: entity, item: it, sharpens: columns <= 2))
                    }
                }
            }
        } else if columns == 1 {
            LazyVStack(spacing: style.spacing * 2) {
                ForEach(items) { it in
                    cell(it, StreamTile(model: model, entity: entity, item: it, width: width - 16,
                                        tallest: viewport.height * 0.85, rounded: true))
                }
            }
            // Keep the whole-picture stream's cell bounds at the same inset
            // as its multi-column lanes and painted image, including after pinch.
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        } else {
            let lane = (width - 16 - style.spacing * CGFloat(columns - 1)) / CGFloat(columns)
            HStack(alignment: .top, spacing: style.spacing) {
                let lanes = placed.lanes(section, items, columns) { StreamTile.aspect(model, entity, $0) }
                ForEach(lanes.indices, id: \.self) { c in
                    LazyVStack(spacing: style.spacing) {
                        let source = (c - (columnShift[section] ?? 0) % columns + columns) % columns
                        ForEach(lanes[source].map { items[$0] }) { it in
                            cell(it, StreamTile(model: model, entity: entity, item: it, width: lane,
                                                tallest: .infinity, rounded: true, sharpens: columns <= 2))
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func cell<T: View>(_ it: Item, _ tile: T) -> some View {
        Button {
            if rangeSelection == nil || !tiles.blocksSelectionTap { open(it) }
        } label: {
            tile.overlay {
                if revealed == it.id { Rectangle().strokeBorder(accent, lineWidth: 4) }
            }
            .overlay {
                if selected.contains(it.id) { Rectangle().fill(.black.opacity(0.25)) }
            }
            .overlay(alignment: .topTrailing) {
                if selected.contains(it.id) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, accent)
                        .shadow(color: .white.opacity(0.6), radius: 3)
                        .padding(6)
                }
            }
            .contentShape([.interaction, .accessibility], Rectangle())
        }
        .buttonStyle(.plain)
        .contentShape([.interaction, .accessibility], Rectangle())
        .accessibilityAddTraits(selected.contains(it.id) ? .isSelected : [])
        .id(it.id)
        .modifier(GalleryVisibility(height: viewport.height, entered: { appeared(it) }))
        .modifier(TileFrame(id: it.id, frames: tiles))
        .modifier(GalleryProbeTile(id: it.id))
    }
}

/// How the gallery heads its pictures: by the day or the month of the `date` role, or not at
/// all. Undated pictures are a last section of their own.
enum GalleryGrouping: String, CaseIterable, Identifiable {
    case day, month, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .day: translated("By day")
        case .month: translated("By month")
        case .none: translated("No headings")
        }
    }

    static func stored(_ key: String, else start: GalleryGrouping = .day) -> GalleryGrouping {
        UserDefaults.standard.string(forKey: key).flatMap(GalleryGrouping.init(rawValue:)) ?? start
    }
}

/// A run of pictures under one heading, as indexes into the list; consecutive items with the
/// same day (or month) share it, so the list's own order is kept.
struct GallerySection: Identifiable {
    let id: String
    let title: String?
    var rows: [Int]

    static func make(_ items: [Item], key: String?, by g: GalleryGrouping) -> [GallerySection] {
        guard let key, g != .none else { return [GallerySection(id: "all", title: nil, rows: Array(items.indices))] }
        var out: [GallerySection] = []
        var previous: String?
        var runs: [String: Int] = [:]
        for (i, item) in items.enumerated() {
            let date = item[key]?.string.flatMap(ItemDate.init)
            let heading = headID(date, g)
            if heading == previous {
                out[out.count - 1].rows.append(i)
            } else {
                let occurrence = runs[heading, default: 0]
                runs[heading] = occurrence + 1
                let identifier = occurrence == 0 ? heading : "\(heading)#\(occurrence)"
                out.append(GallerySection(id: identifier, title: head(date, g).1, rows: [i]))
                previous = heading
            }
        }
        return out
    }

    /// The heading's id alone: no date is formatted for an item that joins the last section.
    static func headID(_ d: ItemDate?, _ g: GalleryGrouping) -> String {
        guard let d else { return "undated" }
        if g == .day, d.day > 0 { return String(format: "%04d-%02d-%02d", d.year, d.month, d.day) }
        if d.month > 0 { return String(format: "%04d-%02d", d.year, d.month) }
        return String(d.year)
    }

    static func head(_ d: ItemDate?, _ g: GalleryGrouping) -> (String, String) {
        guard let d else { return ("undated", translated("Undated")) }
        var c = DateComponents()
        c.year = d.year
        c.month = max(d.month, 1)
        c.day = max(d.day, 1)
        let date = Calendar(identifier: .gregorian).date(from: c) ?? Date()
        if g == .day, d.day > 0 {
            return (String(format: "%04d-%02d-%02d", d.year, d.month, d.day), EuropeanFormat.string(date, .longDate))
        }
        if d.month > 0 { return (String(format: "%04d-%02d", d.year, d.month), EuropeanFormat.string(date, .month)) }
        return (String(d.year), String(d.year))
    }
}

/// The meter runs while the scroll view is not idle (iOS 18's scroll phase; none before).
private struct HitchMeasure: ViewModifier {
    let meter: ScrollHitchMeter
    let label: String
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase in
                meter.label = label
                meter.moving(phase != .idle)
            }
        } else { content }
    }
}

/// Keep the section indexes until their date field, grouping or input rows change.
@MainActor final class GallerySections {
    private struct Row: Equatable {
        let id: String
        let date: String?
    }
    private var rows: [Row] = []
    private var key: String?
    private var grouping: GalleryGrouping?
    private var ungroupedCount: Int?
    private var made: [GallerySection] = []

    func sections(_ items: [Item], key: String?, by g: GalleryGrouping) -> [GallerySection] {
        let ungrouped = key == nil || g == .none
        if ungrouped, ungroupedCount == items.count { return made }
        func identity(_ item: Item) -> Row {
            Row(id: item.id, date: key.flatMap { item[$0]?.string })
        }
        if !ungrouped, ungroupedCount == nil, grouping == g, self.key == key,
           rows.count == items.count, rows.elementsEqual(items.lazy.map(identity)) { return made }
        made = Perf.interval("sections", in: Perf.gallery) { GallerySection.make(items, key: key, by: g) }
        rows = ungrouped ? [] : items.map(identity)
        self.key = key
        grouping = g
        ungroupedCount = ungrouped ? items.count : nil
        return made
    }
}

/// A square of the contact sheet: the thumbnail cropped, the item's marks on it; at two columns
/// and fewer the sharper picture replaces it (hmobile#109).
private struct SquareTile: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let item: Item
    let sharpens: Bool
    @Environment(\.displayScale) private var scale
    @State private var side: CGFloat = 0

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { side = $0 }
            .overlay { SharpImage(model: model, entity: entity, item: item, pixels: sharpens ? side * scale : 0) }
            .clipped()
            .overlay(alignment: .bottomLeading) { MarkIcons(entity: entity, item: item, onPicture: true).padding(5) }
            // The picture inside has a name of its own: VoiceOver read it twice.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.spoken(item, in: entity))
    }
}

/// A picture whole at its own shape, `width` across and at most `tallest` high: the thumbnail
/// first (its shape is known before anything else arrives), then a sharper picture for a wide
/// tile, which a 200-pixel thumbnail is not.
struct StreamTile: View {
    @Environment(\.galleryVisible) private var visible
    let model: AppViewsModel
    let entity: ViewEntity
    let item: Item
    let width: CGFloat
    let tallest: CGFloat
    let rounded: Bool
    var sharpens = true
    @Environment(\.displayScale) private var scale
    /// The shape once the thumbnail is in: a tile drawn before it arrived grows to it in place.
    @State private var arrived: CGFloat?

    /// Width over height, from the thumbnail already in memory; square until it is.
    static func aspect(_ model: AppViewsModel, _ entity: ViewEntity, _ item: Item) -> CGFloat {
        guard let rel = entity.field(.thumb).flatMap({ item[$0.key]?.string }),
              let i = ImageStore.held(model.client, rel), i.size.height > 0 else { return 1 }
        return min(max(i.size.width / i.size.height, 0.2), 5)
    }

    var body: some View {
        let a = arrived ?? Self.aspect(model, entity, item)
        let h = min(max(width, 1) / a, tallest)
        SharpImage(model: model, entity: entity, item: item, pixels: sharpens ? h * a * scale : 0)
            .frame(width: h * a, height: h)
            .clipShape(RoundedRectangle(cornerRadius: rounded ? 8 : 0))
            .overlay(alignment: .bottomLeading) { MarkIcons(entity: entity, item: item, onPicture: true).padding(6) }
            .frame(maxWidth: .infinity)
            // The picture inside has a name of its own: VoiceOver read it twice.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.spoken(item, in: entity))
            .task(id: "\(item.id) \(visible != false)") {
                guard visible != false, Self.aspect(model, entity, item) == 1, let rel = entity.field(.thumb).flatMap({ item[$0.key]?.string }),
                      ImageStore.held(model.client, rel) == nil, await ImageStore.load(model.client, rel) != nil else { return }
                arrived = Self.aspect(model, entity, item)
            }
    }
}

/// Three grades, each drawn over the last (hmobile#109): a gradient of the item's own while
/// nothing has arrived, so a feed scrolled faster than the network stays a feed and not a column
/// of grey boxes; the thumbnail; then the item's own picture (`AppViewsModel.sharp`) scaled to
/// `pixels` across when the tile is drawn much wider than the thumbnail is. `pixels` 0 keeps the
/// thumbnail: at three columns and more it is sharp enough, and the reads would only cost.
private struct SharpImage: View {
    @Environment(\.galleryVisible) private var visible
    let model: AppViewsModel
    let entity: ViewEntity
    let item: Item
    let pixels: CGFloat
    @State private var sharp: UIImage?

    var body: some View {
        let thumb = entity.field(.thumb).flatMap { item[$0.key]?.string }
        ZStack {
            TilePlaceholder(seed: item.id)
            AuthImage(client: model.client, rel: thumb, fill: true, bare: true)
            if let sharp { Image(uiImage: sharp).resizable().scaledToFill() }
        }
        .task(id: "\(item.id) \(Int(pixels / 200)) \(visible != false)") {
            let have = thumb.flatMap { ImageStore.held(model.client, $0) }.map { $0.size.width * $0.scale } ?? 0
            guard visible != false, pixels > 0, pixels > have * 1.5 else { return }
            // Scrolled past quickly: no detail read for a tile on screen for a moment only.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let rel = await model.sharp(entity, item) else { return }
            let bucket = (pixels / 200).rounded(.up) * 200
            if let i = await ImageStore.load(model.client, rel, pixels: bucket), !Task.isCancelled { sharp = i }
        }
    }
}

/// A soft two-tone gradient, the same for an item every time it is drawn, so a tile waiting for
/// its thumbnail reads as a picture to come rather than an empty box.
struct TilePlaceholder: View {
    let seed: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let h = Double(seed.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value } % 360) / 360
        let (s, b) = scheme == .dark ? (0.28, 0.30) : (0.16, 0.93)
        LinearGradient(colors: [Color(hue: h, saturation: s, brightness: b),
                                Color(hue: (h + 0.08).truncatingRemainder(dividingBy: 1), saturation: s * 1.3, brightness: b - 0.08)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// The stream's columns (hmobile#103): each picture goes under the shortest column so far, by
/// the shapes known when it is placed, and stays there. Placing the whole list again on every
/// redraw (0.46) moved pictures between columns whenever a thumbnail had arrived since: on the
/// phone the tile under a finger was replaced by one far down the list, and the columns drifted
/// twenty items apart. Only a new column count or a list that is not the old one plus more
/// places from scratch. A class, not state, as `TileFrames`: placing redraws nothing.
final class StreamLanes {
    private struct Placed {
        var columns = 0
        var ids: [String] = []
        /// What each placed picture adds to its column's height, as it was when placed.
        var cost: [CGFloat] = []
        var lane: [[Int]] = []
    }
    private var sections: [String: Placed] = [:]

    /// Indexes into `items`, per column, top to bottom in the list's order.
    func lanes(_ section: String, _ items: [Item], _ n: Int, aspect: (Item) -> CGFloat) -> [[Int]] {
        var p = sections[section] ?? Placed()
        let kept = zip(p.ids, items).prefix { $0 == $1.id }.count
        if p.columns != n || kept < min(p.ids.count, items.count) {
            p = Placed(columns: n, lane: Array(repeating: [], count: n))
        } else if kept < p.ids.count {
            // A refresh that came back with the first page of the same list keeps its places.
            p.ids.removeLast(p.ids.count - kept)
            p.cost.removeLast(p.cost.count - kept)
            p.lane = p.lane.map { $0.filter { $0 < kept } }
        }
        var height = p.lane.map { $0.reduce(0) { $0 + p.cost[$1] } }
        for i in p.ids.count..<items.count {
            let c = height.indices.min { height[$0] < height[$1] } ?? 0
            let cost = 1 / aspect(items[i]) + 0.05
            p.lane[c].append(i)
            height[c] += cost
            p.ids.append(items[i].id)
            p.cost.append(cost)
        }
        sections[section] = p
        return p.lane
    }
}

/// Where each drawn tile of a pinched grid is, in the grid's viewport: what a pinch anchors on.
/// A class, not state: tiles move on every scroll frame, and nothing is redrawn for it.
@MainActor final class TileFrames {
    private(set) var frames: [String: CGRect] = [:]
    private var owners: [String: UUID] = [:]
    var centroid: CGPoint?
    var offset = CGSize.zero, travel = CGSize.zero
    var scale: CGFloat = 1
    var pivot = CGPoint.zero
    static let space = "pinch-grid"

    // A SwiftUI button may still receive a release when a simultaneous UIKit gesture owns the slide.
    // A new touch can tap immediately, and an accessibility activation also works after the release.
    private var slideTapDeadline: TimeInterval = 0
    var blocksSelectionTap: Bool { ProcessInfo.processInfo.systemUptime < slideTapDeadline }

    func newSelectionTouch() { slideTapDeadline = 0 }
    func beginSlide() { slideTapDeadline = .infinity }
    func endSlide() {
        if slideTapDeadline == .infinity { slideTapDeadline = ProcessInfo.processInfo.systemUptime + 0.25 }
    }

    func update(_ id: String, owner: UUID, rect: CGRect) { owners[id] = owner; frames[id] = rect }
    func remove(_ id: String, owner: UUID) {
        guard owners[id] == owner else { return }
        owners[id] = nil; frames[id] = nil
    }
    func display(_ r: CGRect) -> CGRect {
        GalleryAnchor.presented(frame: r, offset: offset, scale: scale, pivot: pivot, travel: travel)
    }

    /// The tile under a point, else the nearest one.
    func id(at p: CGPoint) -> String? {
        if let hit = frames.first(where: { display($0.value).contains(p) }) { return hit.key }
        return frames.min { Self.distance(display($0.value), p) < Self.distance(display($1.value), p) }?.key
    }

    private static func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat { hypot(r.midX - p.x, r.midY - p.y) }
}

struct TileFrame: ViewModifier {
    let id: String
    let frames: TileFrames
    var space: CoordinateSpace = .named(TileFrames.space)
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: space) } action: { frames.update(id, owner: owner, rect: $0) }
            .onDisappear { frames.remove(id, owner: owner) }
    }
}

/// Pinch resizes a grid between column counts (hmobile#60, #105). While the fingers move, the
/// grid is only transformed: scaled about where they started and carried with them, so nothing is
/// laid out again and the picture under them stays under them, and the scroll view is held still
/// (its own two-finger pan was the drag the operator felt). On release the count nearest the
/// scale is taken; the new layout is scrolled so the held tile's measured frame sits at the
/// fingers, drawn first at the size and place the fingers left it, then springs to its slot.
/// 0.31 changed the count while the fingers moved; 0.32 to 0.47 sprang into the new layout with
/// a computed anchor that missed when a tile changed shape (a square grid's one column is a
/// stream) and ignored the fingers' travel, which read as lost centring and jumps.
/// High-priority magnification reads its moving centroid from a passive UIKit observer.
private struct SidesOnly: Shape {
    func path(in r: CGRect) -> Path { Path(r.insetBy(dx: 0, dy: -10_000)) }
}

struct PinchColumns: ViewModifier {
    @Binding var columns: Int
    let range: ClosedRange<Int>
    let key: String
    let frames: TileFrames
    let prepare: (String, Int, CGPoint, CGPoint) -> CGRect?
    /// A tile's height at `n` columns, from its shape: where it is put before it can be measured.
    let height: (String, Int) -> CGFloat?
    let fillLeadingRow: (String, Int) -> Bool
    let scroll: (String, UnitPoint) -> Void
    @State private var scale: CGFloat = 1
    @State private var anchor: UnitPoint = .center
    @State private var shift: CGSize = .zero
    @State private var settledOffset: CGSize = .zero
    @State private var generation = 0
    @State private var pinching = false
    @State private var held: String?
    @State private var start: CGPoint = .zero
    /// Where the fingers were on the held tile, 0 at its top (left) and 1 at its bottom (right).
    @State private var within = CGPoint(x: 0.5, y: 0.5)
    @State private var heldHeight: CGFloat = 0
    @State private var heldWidth: CGFloat = 0
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .scrollDisabled(pinching)
            .coordinateSpace(.named(TileFrames.space))
            .offset(settledOffset)
            .scaleEffect(scale, anchor: anchor)
            .offset(shift)
            // Sides only: the feed runs on under the bars over it, as the Places map does
            //; the bars are drawn over it either way.
            .clipShape(SidesOnly())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; recordPresentation() }
            .modifier(PinchInput(frames: frames, changed: changed, ended: settle))
            .modifier(GalleryProbeOverlay(key: key, columns: columns, range: range))
    }

    private func changed(_ m: CGFloat, _ at: CGPoint?) {
        #if DEBUG
        if GalleryPinchProbe.shared.matches(key) { GalleryPinchProbe.shared.changed(m) }
        #endif
        if held == nil { begin(at: at ?? start) }
        scale = damped(m)
        // A finger lifted moves the centroid to the other one: keep the travel so far.
        if let at { shift = CGSize(width: at.x - start.x, height: at.y - start.y) }
        recordPresentation()
    }

    private func begin(at p: CGPoint) {
        #if DEBUG
        if GalleryPinchProbe.shared.matches(key) { GalleryPinchProbe.shared.began() }
        #endif
        start = p
        generation += 1
        pinching = true
        held = frames.id(at: p) ?? ""
        let r = held.flatMap { frames.frames[$0] }.map(frames.display) ?? .zero
        heldHeight = r.height
        heldWidth = r.width
        within = r.width > 0 && r.height > 0
            ? CGPoint(x: min(max((p.x - r.minX) / r.width, 0), 1), y: min(max((p.y - r.minY) / r.height, 0), 1))
            : CGPoint(x: 0.5, y: 0.5)
        anchor = unit(p)
    }

    private func unit(_ p: CGPoint) -> UnitPoint {
        size.width > 0 && size.height > 0 ? UnitPoint(x: p.x / size.width, y: p.y / size.height) : .center
    }

    /// Free between the scales of the fewest and the most columns; past them it only gives a little.
    private func damped(_ m: CGFloat) -> CGFloat {
        let hi = CGFloat(columns) / CGFloat(range.lowerBound)
        let lo = CGFloat(columns) / CGFloat(range.upperBound)
        if m > hi { return hi + (m - hi) * 0.15 }
        if m < lo { return lo - (lo - m) * 0.15 }
        return m
    }

    private func settle(_ m: CGFloat, _ at: CGPoint?) {
        guard held != nil else { return }
        let s = damped(m)
        var n = Int((CGFloat(columns) / s).rounded())
        // A small but deliberate pinch still moves one step.
        if n == columns { n += s > 1.12 ? -1 : s < 0.89 ? 1 : 0 }
        n = min(max(n, range.lowerBound), range.upperBound)
        #if DEBUG
        GalleryPinchProbe.shared.settle(key: key, target: n, id: held ?? "", frames: frames,
                                       within: within, finger: CGPoint(x: start.x + shift.width, y: start.y + shift.height), viewport: size,
                                       presentation: { frames.display($0) })
        #endif
        let id = held ?? ""
        held = nil
        pinching = false
        guard n != columns, !id.isEmpty, heldHeight > 0 else {
            if n != columns { columns = n; UserDefaults.standard.set(n, forKey: key) }
            withAnimation(.spring(duration: 0.3, bounce: 0)) { scale = 1; shift = .zero }
            recordPresentation()
            return
        }
        UserDefaults.standard.set(n, forKey: key)
        // Where the fingers left the held tile, and how big it looked there.
        let finger = CGPoint(x: start.x + shift.width, y: start.y + shift.height)
        let seen = heldHeight * s
        // First guess from the tile's shape, in the same frame as the new count.
        let guess = height(id, n) ?? heldHeight * CGFloat(columns) / CGFloat(n)
        var quiet = Transaction()
        quiet.disablesAnimations = true
        var scrollAt = place(top: finger.y - within.y * guess, height: guess)
        withTransaction(quiet) {
            let predicted = prepare(id, n, finger, within)
            columns = n
            scroll(id, scrollAt)
            anchor = unit(finger)
            scale = seen / guess
            settledOffset = CGSize(width: predicted.map { finger.x - $0.minX - within.x * $0.width } ?? 0, height: 0)
            shift = .zero
            recordPresentation()
        }
        // Then the frame the layout actually gave it: put exactly under the fingers, drawn the
        // size they left it, and let go.
        let token = generation
        let previousWidth = heldWidth
        Task { @MainActor in
            var lastY: CGFloat?
            var requestedFreshLayout = false
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(24))
                guard generation == token else { return }
                // The outgoing cell can still report its old frame while the new lazy layout
                // is being installed. Retarget only after that layout exists, then measure it.
                guard let r = frames.frames[id], r.height > 0, abs(r.width - previousWidth) > 1 else {
                    withTransaction(quiet) { scroll(id, scrollAt) }
                    continue
                }
                var realigned = false
                withTransaction(quiet) { realigned = fillLeadingRow(id, n) }
                if realigned {
                    // Clearing phase cells changes row membership; measure the replacement layout.
                    lastY = nil
                    requestedFreshLayout = false
                    withTransaction(quiet) { scroll(id, scrollAt) }
                    continue
                }
                let correction = GalleryAnchor.correction(frame: r, within: within, finger: finger)
                withTransaction(quiet) {
                    settledOffset = correction
                    scale = seen / r.height
                    recordPresentation()
                }
                if abs(correction.height) <= 0.5 { break }
                // The proxy's target registry can lag behind the tile's new dimensions.
                // First reissue the absolute placement; do not accumulate corrections until
                // a changed frame acknowledges the preceding scroll request.
                if requestedFreshLayout {
                    scrollAt.y = GalleryAnchor.scrollAnchor(previous: scrollAt.y, correctionY: correction.height,
                        viewportHeight: size.height, tileHeight: r.height,
                        measurementChanged: lastY.map { abs($0 - r.minY) > 0.1 } == true)
                }
                requestedFreshLayout = true
                lastY = r.minY
                withTransaction(quiet) { scroll(id, scrollAt) }
            }
            withAnimation(.spring(duration: 0.34, bounce: 0)) {
                scale = 1
                settledOffset = .zero
                shift = .zero
                recordPresentation()
            }
        }
    }

    private func recordPresentation() {
        frames.offset = settledOffset; frames.scale = scale; frames.travel = shift
        frames.pivot = CGPoint(x: anchor.x * size.width, y: anchor.y * size.height)
    }

    /// The scroll anchor that puts a tile `t` high with its top at `y`: `scrollTo` lines the tile's
    /// point `a` up with the viewport's point `a`, so `a = y / (H - t)`.
    private func place(top y: CGFloat, height t: CGFloat) -> UnitPoint {
        let room = size.height - t
        return UnitPoint(x: 0.5, y: abs(room) > 1 ? y / room : 0)
    }
}

/// High-priority magnification owns the complete two-finger sequence across tile Buttons.
/// UIKit only observes its centroid; it never recognizes, prevents or cancels a gesture.
private struct PinchInput: ViewModifier {
    let frames: TileFrames
    let changed: (CGFloat, CGPoint?) -> Void
    let ended: (CGFloat, CGPoint?) -> Void
    @GestureState private var active = false
    @State private var lastScale: CGFloat = 1
    func body(content: Content) -> some View {
        content
            .background { GalleryCentroid(frames: frames).allowsHitTesting(false).accessibilityHidden(true) }
            .highPriorityGesture(
                MagnifyGesture()
                    .updating($active) { _, state, _ in state = true }
                    .onChanged { value in
                        lastScale = value.magnification
                        changed(value.magnification, frames.centroid ?? value.startLocation)
                    }
                    .onEnded { ended($0.magnification, frames.centroid) }
            )
            .onChange(of: active) { _, value in
                if !value { ended(lastScale, frames.centroid) }
            }
    }
}

private struct GalleryCentroid: UIViewRepresentable {
    let frames: TileFrames
    func makeUIView(context: Context) -> Marker { Marker(frames: frames) }
    func updateUIView(_ view: Marker, context: Context) {}
    final class Marker: UIView {
        private let observer: Observer
        private weak var attached: UIWindow?
        init(frames: TileFrames) {
            observer = Observer(frames: frames)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            observer.viewport = self
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window !== attached else { return }
            attached?.removeGestureRecognizer(observer)
            attached = window
            window?.addGestureRecognizer(observer)
        }
    }
    final class Observer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        let frames: TileFrames
        weak var viewport: UIView?
        private var active = Set<UITouch>()
        init(frames: TileFrames) {
            self.frames = frames
            super.init(target: nil, action: nil)
            delegate = self
            cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
        }
        override func canPrevent(_ prevented: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool { false }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let viewport else { return false }
            return viewport.window != nil && viewport.bounds.contains(touch.location(in: viewport))
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if active.isEmpty { frames.centroid = nil }
            active.formUnion(touches)
            observe()
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { observe() }
        private func observe() {
            guard active.count == 2, let viewport else { return }
            let points = active.map { $0.location(in: viewport) }
            frames.centroid = CGPoint(x: points.map(\.x).reduce(0,+) / 2, y: points.map(\.y).reduce(0,+) / 2)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }
        private func finish(_ touches: Set<UITouch>) {
            active.subtract(touches)
            if active.isEmpty { state = .failed }
        }
        override func reset() { super.reset(); active.removeAll() }
    }
}
