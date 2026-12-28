import HMSDK
import SwiftUI

/// hmtree's Timeline as its web draws it (hmobile#80, "Timeline shows lifespans"): one row per
/// person, oldest birth first, a bar from birth to death on a shared year axis, tinted by sex
/// as the tree's cards are. No death and born within `Lifespan.oldest` years runs to today;
/// otherwise the end is not known and the bar fades out. People with no date at all are
/// listed after, as the web says "Nobody in this tree has a date yet" when none has one.
struct Lifespans: View {
    @Environment(\.appAccent) private var accent
    let items: [Item]
    let start: String
    let end: String
    let title: (Item) -> String
    /// The entity's subtitle (hmtree's `life`, "21.08.1921 – 09.07.1992"): the server's own words
    /// for the dates, shown beside the name when it has them.
    var subtitle: String?
    let route: (Item, [Item]) -> ItemRoute
    let lit: (Item) -> Color?
    let more: () async -> Void
    let paging: Bool

    private let gutter: CGFloat = 16

    var body: some View {
        let now = Self.now
        let rows: [(Item, Lifespan?)] = items.map {
            ($0, Lifespan.make(born: $0[start]?.string.flatMap(ItemDate.init), died: $0[end]?.string.flatMap(ItemDate.init), now: now))
        }
        let dated = rows.compactMap { r in r.1.map { (r.0, $0) } }.sorted { $0.1.from < $1.1.from }
        let undated = rows.filter { $0.1 == nil }.map(\.0)
        let order = dated.map(\.0) + undated
        let axis = Lifespan.axis(dated.map(\.1), now: now)
        GeometryReader { g in
            let width = max(g.size.width - gutter * 2, 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        if dated.isEmpty, !paging {
                            Text("Nobody here has a date yet.").font(.footnote).foregroundStyle(.secondary)
                                .padding(gutter)
                        }
                        ForEach(dated, id: \.0.id) { it, span in
                            NavigationLink(value: route(it, order)) { row(it, span, axis, width) }
                                .buttonStyle(.plain)
                                .onAppear { if it.id == items.last?.id { Task { await more() } } }
                        }
                        ForEach(undated) { it in
                            NavigationLink(value: route(it, order)) {
                                Text(title(it)).font(.subheadline).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, gutter).padding(.vertical, 8)
                                    .background(lit(it) ?? .clear)
                            }
                            .buttonStyle(.plain)
                            .onAppear { if it.id == items.last?.id { Task { await more() } } }
                        }
                        if paging { HStack { Spacer(); WorkProgress(); Spacer() }.padding() }
                    } header: {
                        ruler(axis, width)
                    }
                }
            }
        }
    }

    private static var now: Double {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        return Double(c.year ?? 2026) + (Double((c.month ?? 1) - 1) + Double(c.day ?? 1) / 31) / 12
    }

    private func x(_ year: Double, _ axis: ClosedRange<Int>, _ width: CGFloat) -> CGFloat {
        let span = Double(axis.upperBound - axis.lowerBound)
        return CGFloat((year - Double(axis.lowerBound)) / span) * width
    }

    private func ruler(_ axis: ClosedRange<Int>, _ width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Lifespan.ticks(axis, width: Double(width)), id: \.self) { y in
                Text(String(y)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.faint)
                    .fixedSize()
                    .position(x: gutter + x(Double(y), axis, width), y: 10)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
        .padding(.vertical, 4)
        .background(Theme.bg)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func row(_ it: Item, _ s: Lifespan, _ axis: ClosedRange<Int>, _ width: CGFloat) -> some View {
        let (tint, tone) = PersonCard.colours(it["sex"]?.string)
        let x0 = x(s.from, axis, width)
        let x1 = x(s.to, axis, width)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title(it)).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(subtitle.flatMap { it[$0]?.string }.flatMap { $0.isEmpty ? nil : $0 } ?? years(s)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.leading, min(x0, max(width - 160, 0)))
            ZStack(alignment: .leading) {
                Color.clear.frame(height: 8)
                switch s.end {
                case .died, .living:
                    Capsule().fill(tint).overlay(Capsule().stroke(tone, lineWidth: 1))
                        .frame(width: max(x1 - x0, 8), height: 8)
                        .offset(x: x0)
                case .unknown:
                    Capsule().fill(LinearGradient(colors: [tone, tone.opacity(0)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: min(40, max(width - x0, 8)), height: 8)
                        .offset(x: x0)
                case .deathOnly:
                    Circle().fill(tone).frame(width: 8, height: 8).offset(x: x0 - 4)
                }
            }
        }
        .padding(.horizontal, gutter)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(lit(it) ?? .clear)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func years(_ s: Lifespan) -> String {
        let a = Int(s.from.rounded(.down)), b = Int(s.to.rounded(.down))
        switch s.end {
        case .died: return "\(a) – \(b)"
        case .living: return "\(a) –"
        case .unknown: return "\(a) – ?"
        case .deathOnly: return "† \(b)"
        }
    }
}
