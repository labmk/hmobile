import HMSDK
import SwiftUI

/// The charts of HMFin's Accounts and Investments (docs/architecture.md). `Finance` holds the figures and
/// labels; this file draws them and answers a finger.

/// Which chart has the box, and where: a day of a line, or a pair of bars. One box stands at a time.
struct FinanceCross: Equatable {
    enum Chart { case line, bars }
    let chart: Chart
    let at: Int
}

enum FinanceTone {
    /// HMFin's tokens `--tone-a` to `--tone-e`.
    static let all = [Theme.pair(0x1a5fb4, 0x7fb0f0), Theme.pair(0xa6570f, 0xe0a76a), Theme.pair(0x6b3fa0, 0xc0a0ee),
                      Theme.pair(0x337a5b, 0x7fceaa), Theme.pair(0x5a6270, 0x9aa3b0)]
    static let moneyIn = 3, moneyOut = 0
}

/// Where a chart's axes leave room, shared by its drawing and its box.
private struct PlotFrame {
    /// Half a number stands above the top line: at the largest text 10 points cut it (hmobile#510).
    static var top: CGFloat { max(10, UIFont.preferredFont(forTextStyle: .caption2).lineHeight / 2 + 2) }
    /// The words under the axis at the reader's text size; the plot itself keeps its height.
    static var bottom: CGFloat { max(22, UIFont.preferredFont(forTextStyle: .caption2).lineHeight + 8) }
    static var height: CGFloat { 198 + top + bottom }
    let size: CGSize, left: CGFloat

    init(_ size: CGSize, ticks: [Int]) {
        self.size = size
        let font = UIFont.preferredFont(forTextStyle: .caption2)
        left = (ticks.map { (Finance.axis($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0).rounded(.up) + 8
    }

    var wide: CGFloat { max(size.width - left, 1) }
    var floor: CGFloat { size.height - Self.bottom }
    func y(_ value: Int, _ lo: Int, _ hi: Int) -> CGFloat {
        floor - (floor - Self.top) * CGFloat(value - lo) / CGFloat(max(hi - lo, 1))
    }

    func grid(_ context: GraphicsContext, ticks: [Int], lo: Int, hi: Int) {
        for tick in ticks {
            let y = y(tick, lo, hi)
            context.stroke(Path { $0.move(to: CGPoint(x: left, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                           with: .color(tick == 0 ? Theme.borderStrong : Theme.border), lineWidth: 1)
            context.draw(label(Finance.axis(tick)), at: CGPoint(x: left - 6, y: y), anchor: .trailing)
        }
    }

    /// The words under the axis; one that would touch the word before it is left out.
    func axis(_ context: GraphicsContext, _ words: [(x: CGFloat, text: String)], anchor: UnitPoint) {
        var end = -CGFloat.infinity
        for word in words where !word.text.isEmpty {
            let text = context.resolve(label(word.text)), width = text.measure(in: size).width
            let start = word.x - width * anchor.x
            guard start > end + 3, start + width <= size.width + 1 else { continue }
            context.draw(text, at: CGPoint(x: word.x, y: size.height - 2), anchor: UnitPoint(x: anchor.x, y: 1))
            end = start + width
        }
    }

    private func label(_ text: String) -> Text { Text(text).font(.caption2).foregroundStyle(Theme.faint) }
}

/// Balances or depot values as step lines, dotted where no statement covers the days.
struct FinanceLines: View {
    let chart: Finance.StepChart
    let what: String
    let lang: String
    @Binding var cross: FinanceCross?

    private var at: Int? { cross?.chart == .line ? cross.map { min(max($0.at, 0), chart.days) } : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { space in
                let frame = PlotFrame(space.size, ticks: chart.ticks)
                Canvas { context, _ in draw(context, frame) }
                    .overlay {
                        ChartTouch { x in
                            cross = FinanceCross(chart: .line, at: Int(((x - frame.left) / frame.wide * CGFloat(chart.days)).rounded()))
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let at {
                            FinanceBox(x: x(at, frame), width: space.size.width, title: Finance.Day(number: chart.from.number + at).text) {
                                ForEach(Array(chart.lines.enumerated()), id: \.offset) { _, line in
                                    if let value = line.value(at: at) {
                                        FinanceBoxRow(tone: line.tone, name: line.name, value: Finance.money(value),
                                                      note: line.open(at: at) ? Finance.Word.noStatement.text(in: lang) : nil)
                                    }
                                }
                            }
                        }
                    }
            }
            .frame(height: PlotFrame.height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(what)
            .accessibilityValue(spoken)
            .accessibilityAdjustableAction { way in
                let step = max(1, chart.days / 60) * (way == .increment ? 1 : -1)
                cross = FinanceCross(chart: .line, at: min(max((at ?? chart.days) + step, 0), chart.days))
            }
            .accessibilityIdentifier("hm.fin.lines")
            ActionRows(spacing: 12) {
                ForEach(Array(chart.lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Swatch(tone: line.tone)
                        FinanceSides(amount: Finance.money(line.last), spreads: false) { Text(line.name) }
                    }
                    .accessibilityElement(children: .combine)
                }
                if chart.dotted { Text(Finance.Word.dotted.text(in: lang)) }
            }
            .font(.footnote).foregroundStyle(Theme.muted)
        }
    }

    private var spoken: String {
        let day = at ?? chart.days
        return ([Finance.Day(number: chart.from.number + day).text] + chart.lines.compactMap { line in
            line.value(at: day).map { line.name + " " + Finance.money($0) + (line.open(at: day) ? ", " + Finance.Word.noStatement.text(in: lang) : "") }
        }).joined(separator: ", ")
    }

    private func x(_ day: Int, _ frame: PlotFrame) -> CGFloat { frame.left + frame.wide * CGFloat(day) / CGFloat(chart.days) }

    private func draw(_ context: GraphicsContext, _ frame: PlotFrame) {
        frame.grid(context, ticks: chart.ticks, lo: chart.lo, hi: chart.hi)
        for day in chart.years {
            context.stroke(Path { $0.move(to: CGPoint(x: x(day, frame), y: PlotFrame.top)); $0.addLine(to: CGPoint(x: x(day, frame), y: frame.floor)) },
                           with: .color(Theme.border), lineWidth: 1)
        }
        frame.axis(context, chart.marks.map { (x($0.day, frame), $0.label) }, anchor: .leading)
        for line in chart.lines {
            for run in line.runs(to: chart.days) {
                let path = Path { p in p.addLines(run.points.map { CGPoint(x: x($0.day, frame), y: frame.y($0.cents, chart.lo, chart.hi)) }) }
                context.stroke(path, with: .color(FinanceTone.all[line.tone]),
                               style: StrokeStyle(lineWidth: chart.days > 1100 ? 1 : 2, lineCap: .round, lineJoin: .round, dash: run.dotted ? [1, 5] : []))
            }
        }
        guard let at else { return }
        context.stroke(Path { $0.move(to: CGPoint(x: x(at, frame), y: PlotFrame.top)); $0.addLine(to: CGPoint(x: x(at, frame), y: frame.floor)) },
                       with: .color(Theme.muted), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        for line in chart.lines {
            guard let value = line.value(at: at) else { continue }
            let dot = CGRect(x: x(at, frame) - 4, y: frame.y(value, chart.lo, chart.hi) - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(Theme.bg))
            context.fill(Path(ellipseIn: dot), with: .color(FinanceTone.all[line.tone]))
        }
    }
}

/// Money in and out as pairs of bars, out drawn upward too: heights are compared, not signs.
struct FinanceBars: View {
    let chart: Finance.FlowChart
    let lang: String
    @Binding var cross: FinanceCross?
    /// The bookings behind one bar.
    let bookings: (Finance.FlowChart.Bar, _ way: String) -> NativePage
    @State private var figures = false

    private var at: Int? { cross?.chart == .bars ? cross.map { min(max($0.at, 0), chart.bars.count - 1) } : nil }
    private func word(_ word: Finance.Word) -> String { word.text(in: lang) }

    var body: some View {
        let ticks = Finance.ticks(0, chart.top)
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { space in
                let frame = PlotFrame(space.size, ticks: ticks), slot = frame.wide / CGFloat(chart.bars.count)
                Canvas { context, _ in draw(context, frame, slot, ticks) }
                    .overlay {
                        ChartTouch { x in
                            cross = FinanceCross(chart: .bars, at: min(max(Int(((x - frame.left) / slot).rounded(.down)), 0), chart.bars.count - 1))
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let at {
                            let bar = chart.bars[at]
                            FinanceBox(x: frame.left + (CGFloat(at) + 0.5) * slot, width: space.size.width, title: bar.name) {
                                drill(bar, "in", FinanceBoxRow(tone: FinanceTone.moneyIn, name: word(.moneyIn), value: Finance.money(bar.moneyIn), opens: bar.moneyIn != 0))
                                drill(bar, "out", FinanceBoxRow(tone: FinanceTone.moneyOut, name: word(.moneyOut), value: Finance.money(bar.moneyOut), opens: bar.moneyOut != 0))
                                FinanceBoxRow(tone: nil, name: word(.left), value: Finance.money(bar.left))
                            }
                        }
                    }
            }
            .frame(height: PlotFrame.height)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(word(.inAndOut))
            .accessibilityIdentifier("hm.fin.bars")
            ActionRows(spacing: 12) {
                HStack(spacing: 5) { Swatch(tone: FinanceTone.moneyIn); Text(word(.moneyIn)) }
                HStack(spacing: 5) { Swatch(tone: FinanceTone.moneyOut); Text(word(.moneyOut)) }
                if chart.grain == .quarter { Text(word(.perQuarter)) }
                if chart.grain == .year { Text(word(.perYearBars)) }
            }
            .font(.footnote).foregroundStyle(Theme.muted)
            DisclosureGroup(word(.figures), isExpanded: $figures) {
                ForEach(Array(chart.bars.enumerated()), id: \.offset) { _, bar in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(bar.name).font(.subheadline.weight(.medium)).padding(.top, 8)
                        drill(bar, "in", figure(.moneyIn, bar.moneyIn, opens: bar.moneyIn != 0))
                        drill(bar, "out", figure(.moneyOut, bar.moneyOut, opens: bar.moneyOut != 0))
                        figure(.left, bar.left, plus: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.subheadline)
            .accessibilityIdentifier("hm.fin.figures")
        }
    }

    private func figure(_ name: Finance.Word, _ cents: Int, plus: Bool = false, opens: Bool = false) -> some View {
        FinanceSides(amount: Finance.money(cents, plus: plus), underlined: opens) { Text(word(name)).foregroundStyle(Theme.muted) }
        .frame(minHeight: opens ? 44 : 30)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func drill(_ bar: Finance.FlowChart.Bar, _ way: String, _ row: some View) -> some View {
        if (way == "in" ? bar.moneyIn : bar.moneyOut) != 0 {
            NavigationLink(value: bookings(bar, way)) { row }.buttonStyle(.plain)
                .accessibilityIdentifier("hm.fin.bar." + way)
        } else { row }
    }

    private func draw(_ context: GraphicsContext, _ frame: PlotFrame, _ slot: CGFloat, _ ticks: [Int]) {
        if let at {
            context.fill(Path(CGRect(x: frame.left + CGFloat(at) * slot, y: PlotFrame.top, width: slot, height: frame.floor - PlotFrame.top)),
                         with: .color(.primary.opacity(0.07)))
        }
        frame.grid(context, ticks: ticks, lo: 0, hi: chart.top)
        for (i, bar) in chart.bars.enumerated() {
            for (j, value, tone) in [(0, bar.moneyIn, FinanceTone.moneyIn), (1, bar.moneyOut, FinanceTone.moneyOut)] where value > 0 {
                let y = frame.y(value, 0, chart.top)
                let x = frame.left + CGFloat(i) * slot + slot * (0.12 + 0.38 * CGFloat(j))
                context.fill(Path(CGRect(x: x, y: y, width: slot * 0.36, height: frame.floor - y)), with: .color(FinanceTone.all[tone]))
            }
        }
        frame.axis(context, chart.bars.enumerated().map { (frame.left + (CGFloat($0) + 0.5) * slot, $1.axis) }, anchor: .center)
    }
}

/// A name beside its amount. At the accessibility text sizes the amount stands under the name: beside it, it
/// broke inside the number (hmobile#510). Longer than the line, it gets smaller and stays whole.
struct FinanceSides<Name: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let amount: String
    var underlined = false
    /// The amount at the far edge, as in a row; otherwise right after the name, as in a legend.
    var spreads = true
    @ViewBuilder let name: Name

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: spreads ? 8 : 5))
        layout {
            if spreads { name.frame(maxWidth: .infinity, alignment: .leading) } else { name }
            Text(amount).monospacedDigit().underline(underlined).foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.5).layoutPriority(stacked ? 0 : 1)
        }
    }
}

struct Swatch: View {
    let tone: Int
    var body: some View { RoundedRectangle(cornerRadius: 2).fill(FinanceTone.all[tone]).frame(width: 10, height: 10).accessibilityHidden(true) }
}

/// The values beside the line, on the side with more room.
private struct FinanceBox<Rows: View>: View {
    let x: CGFloat, width: CGFloat
    let title: String
    @ViewBuilder let rows: Rows

    var body: some View {
        let before = x > width / 2
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            rows
        }
        .padding(8)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.borderStrong) }
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        .frame(width: max((before ? x : width - x) - 12, 0), alignment: before ? .trailing : .leading)
        .padding(.leading, before ? 0 : x + 12)
        // Half of a chart of fixed height: larger words would cover it, and VoiceOver reads the values from the chart.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hm.fin.box")
    }
}

private struct FinanceBoxRow: View {
    let tone: Int?
    let name: String, value: String
    var note: String?
    var opens = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let tone { Swatch(tone: tone) } else { Color.clear.frame(width: 10, height: 10) }
                Text(name).lineLimit(1).foregroundStyle(Theme.muted)
                Spacer(minLength: 4)
                Text(value).monospacedDigit().underline(opens).lineLimit(1).layoutPriority(1)
            }
            if let note { Text(note).foregroundStyle(Theme.faint).padding(.leading, 16) }
        }
        .font(.footnote)
        .minimumScaleFactor(0.8)
        .frame(minHeight: opens ? 44 : 20)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A tap, or a finger sliding sideways, gives its place. A finger moving up or down scrolls the page:
/// the pan only begins sideways, and the page's own swipe back waits for it, except from the edge.
private struct ChartTouch: UIViewRepresentable {
    let at: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(at) }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.at = at }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.moved))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.moved)))
        return view
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var at: (CGFloat) -> Void
        init(_ at: @escaping (CGFloat) -> Void) { self.at = at }

        @objc func moved(_ gesture: UIGestureRecognizer) {
            guard [.began, .changed, .ended].contains(gesture.state), let view = gesture.view else { return }
            at(gesture.location(in: view).x)
        }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: pan.view)
            return abs(speed.x) > abs(speed.y)
        }
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gesture is UIPanGestureRecognizer && other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }
    }
}
