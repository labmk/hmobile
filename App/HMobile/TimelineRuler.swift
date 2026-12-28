import HMSDK
import SwiftUI
import UIKit

/// One heading of the timeline and its rows (M3 parity, G): a month for an item dated to the
/// month or finer, a year for one dated only to the year, "Undated" last. The web UI groups by
/// month too, so a long archive is not one list per year.
struct TimelineSection: Identifiable {
    let id: String
    let title: String
    let year: String?
    var rows: [(Item, ItemDate?)]

    /// `dated` is already newest first; consecutive items with one heading share a section.
    static func group(_ dated: [(Item, ItemDate?)]) -> [TimelineSection] {
        var out: [TimelineSection] = []
        for d in dated {
            let (id, title, year) = head(d.1)
            if out.last?.id == id { out[out.count - 1].rows.append(d) } else {
                out.append(TimelineSection(id: id, title: title, year: year, rows: [d]))
            }
        }
        return out
    }

    private static func head(_ d: ItemDate?) -> (String, String, String?) {
        guard let d else { return ("undated", translated("Undated"), nil) }
        let y = String(d.year)
        switch d.precision {
        case .year: return (y, y, y)
        case .month, .day, .time:
            let at = DateComponents(calendar: EuropeanFormat.calendar(), year: d.year, month: max(d.month, 1)).date
            return ("\(y)-\(d.month)", at.map { EuropeanFormat.string($0, .shortMonth) } ?? y, y)
        }
    }

    /// The ruler's years, newest first: how many items each has and the first row to scroll to.
    static func years(_ sections: [TimelineSection]) -> [TimelineRuler.Year] {
        var out: [TimelineRuler.Year] = []
        for s in sections {
            guard let y = s.year, let first = s.rows.first?.0.id else { continue }
            if out.last?.id == y { out[out.count - 1].count += s.rows.count } else {
                out.append(.init(id: y, count: s.rows.count, anchor: first))
            }
        }
        return out
    }

    /// The ruler's years over the whole archive (`list.histogram`, 1.14): counts from the
    /// buckets, an anchor where the year's first row is loaded, nil where it is not.
    static func years(_ months: [MonthBucket], _ sections: [TimelineSection]) -> [TimelineRuler.Year] {
        let loaded = Dictionary(years(sections).map { ($0.id, $0.anchor) }, uniquingKeysWith: { a, _ in a })
        var out: [TimelineRuler.Year] = []
        for m in months {
            if out.last?.id == m.year { out[out.count - 1].count += m.count } else {
                out.append(.init(id: m.year, count: m.count, anchor: loaded[m.year] ?? nil))
            }
        }
        return out
    }
}

/// A strip on the right edge listing the years of the loaded sections, spread evenly as on
/// hmedia's web scrubber. Dragging on it scrolls to the year under the finger, ticking at each year and
/// showing it in a bubble; reaching the bottom while more pages exist loads the next. Over the
/// whole archive when the entity declares `list.histogram` (1.14), else over the loaded months.
struct TimelineRuler: View {
    struct Year: Identifiable {
        let id: String
        var count: Int
        /// The year's first loaded row; nil when the year is not loaded yet (histogram only).
        let anchor: String?
    }

    let years: [Year]
    let canLoadMore: Bool
    let select: (Year) -> Void
    let loadMore: () -> Void
    @State private var active: Int?
    @State private var haptic = UISelectionFeedbackGenerator()

    var body: some View {
        GeometryReader { geo in
            let slots = Self.slots(years, height: geo.size.height)
            let tops = slots.reduce(into: [CGFloat(0)]) { $0.append($0.last! + $1) }
            VStack(spacing: 0) {
                ForEach(Array(years.enumerated()), id: \.element.id) { i, y in
                    Text(slots[i] >= 11 ? y.id : "")
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(active == i ? Theme.accentText : Theme.faint)
                        .frame(width: 28, height: slots[i], alignment: .top)
                }
            }
            .frame(width: 28)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if active == nil { haptic.prepare() }
                    let y = min(max(v.location.y, 0), max(geo.size.height - 0.5, 0))
                    // `tops` starts at 0, and a slice keeps its base's indices: slot k ends at tops[k + 1].
                    let i = (tops.dropFirst().firstIndex { y < $0 } ?? years.count) - 1
                    if i != active {
                        active = i
                        haptic.selectionChanged()
                        select(years[i])
                    }
                    if canLoadMore, y > geo.size.height - 12 { loadMore() }
                }
                .onEnded { _ in active = nil })
            .overlay(alignment: .topTrailing) {
                if let i = active, years.indices.contains(i) {
                    Text(years[i].id)
                        .font(.title2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .offset(x: -40, y: min(tops[i], max(geo.size.height - 44, 0)))
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: 28)
        .accessibilityLabel("Timeline years")
    }

    /// Every year the same height, as the web spreads them. Sharing the height by item count
    /// squeezed the sparse years at the bottom of a photo library until they could not be hit
    /// (hmobile#71).
    static func slots(_ years: [Year], height: CGFloat) -> [CGFloat] {
        guard !years.isEmpty else { return [] }
        return Array(repeating: height / CGFloat(years.count), count: years.count)
    }
}
