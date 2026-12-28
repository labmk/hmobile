import HMSDK
import SwiftUI
import UIKit

/// The days of HMBI's calendar as one long strip (hmobile#479): one, three, five or seven of them
/// are on screen, a swipe runs over as many as it likes and rests at the start of a day, and a
/// pinch changes the width of a day without a jump. The web draws the same (hmbi's CalendarFeed.vue).
struct CalendarFeed: UIViewRepresentable {
    /// What is drawn; `version` changes with it, so a scroll never compares events.
    let events: [Agenda.Event]
    let version: Int
    let first: Date
    let days: Int
    /// Counts what was asked for from outside (Today, the options): only then the strip moves itself.
    let jump: Int
    /// What the floating bars cover at the bottom.
    let covered: CGFloat
    let place: CalendarPlace
    let accent: Color
    let onAccent: Color
    /// The first day on screen, while it moves and at rest with the width a pinch left.
    let seen: (Date) -> Void
    let rested: (Date, Int) -> Void
    let month: (Date) -> Void
    let scrolled: (CGFloat) -> Void
    let open: (Agenda.Event) -> Void
    let slot: ((Date) -> Void)?
    let canMove: (Agenda.Event) -> Bool
    let move: (Agenda.Event, Date) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize

    func makeUIView(context: Context) -> CalendarFeedView {
        let view = CalendarFeedView(first: first, days: days, jump: jump, hours: place.hours)
        update(view)
        return view
    }
    func updateUIView(_ view: CalendarFeedView, context: Context) { update(view) }

    private func update(_ view: CalendarFeedView) {
        view.actions = self
        view.still = reduceMotion
        view.tint(UIColor(accent), on: UIColor(onAccent))
        view.fonts(textSize)
        view.cover(covered)
        view.show(events, version: version)
        view.go(to: first, days: days, jump: jump)
    }
}

/// Where the calendar stands. Kept by the app's screen, so another section and back changes nothing.
@Observable @MainActor final class CalendarPlace {
    var anchor = Date()
    var yearDay: Date?
    @ObservationIgnored var placed = false
    @ObservationIgnored var view: String?
    /// What the calendar has read, so another section and back shows it at once.
    @ObservationIgnored var kept: Any?
    /// How far the hours are scrolled, without the all-day rows; nil until somebody scrolled them.
    @ObservationIgnored var hours: CGFloat?
}

final class CalendarFeedView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    static let hour: CGFloat = 48, gutter: CGFloat = 36
    /// Days in the strip. At rest it is moved back to its middle, so there is no end to reach.
    private static let total = 1601, middle = 800
    private static let rows = 4
    private static let stops = [1, 3, 7]

    var actions: CalendarFeed?
    var still = false

    private let cal = CalendarView.cal
    private let scroll = UIScrollView()
    private let lines = CalendarHourLines()
    private let head = UIView(), strip = UIView(), side = UIView()
    private let stripEdge = UIView(), headEdge = UIView()
    private var hourLabels: [UILabel] = []
    private var columns: [Int: CalendarColumn] = [:], sparedColumns: [CalendarColumn] = []
    private var heads: [Int: CalendarDayHead] = [:], sparedHeads: [CalendarDayHead] = []
    private var bands: [String: CalendarCard] = [:], sparedBands: [CalendarCard] = []
    private var more: [Int: UIButton] = [:]

    /// The day at the strip's start, the width of a day, and how many are on screen (a fraction in a pinch).
    private var origin: Date
    private var cw: CGFloat = 0
    private var span: CGFloat
    private var stop: Int
    private var jump: Int
    private var version = -1
    private var covered: CGFloat = 0
    private var keptHours: CGFloat?
    private let began: CGFloat
    private var laidOut = CGSize.zero
    private var today: Int
    private var minute: Timer?

    private var timed: [Int: [Agenda.Event]] = [:]
    private var laid: [Int: [CalendarColumn.Card]] = [:]
    private struct Band { let event: Agenda.Event; let first: Int, last: Int, lane: Int }
    private var allDay: [Band] = []
    private var unfolded = false
    private var stripHeight: CGFloat = 0
    private var headHeight: CGFloat = 52
    /// The height of an all-day row, which follows the text.
    private var lane: CGFloat = 20

    private var accent = UIColor(Theme.accent), onAccent = UIColor.black
    private var size: DynamicTypeSize?

    // MARK: Set up

    init(first: Date, days: Int, jump: Int, hours: CGFloat?) {
        let cal = CalendarView.cal
        origin = cal.date(byAdding: .day, value: -Self.middle, to: cal.startOfDay(for: first))!
        span = CGFloat(days); stop = days; self.jump = jump; keptHours = hours
        began = hours ?? 8 * Self.hour
        today = 0
        super.init(frame: .zero)
        backgroundColor = UIColor(Theme.raised)
        clipsToBounds = true
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.scrollsToTop = false
        scroll.accessibilityIdentifier = "hm.calendar.grid"
        scroll.addSubview(lines)
        for h in 0..<24 {
            let label = UILabel()
            label.text = String(format: "%02d", h)
            label.textAlignment = .right
            label.textColor = UIColor(Theme.faint)
            label.accessibilityIdentifier = "hm.calendar.hour.\(h)"
            side.addSubview(label); hourLabels.append(label)
        }
        for v in [head, strip, side] { v.clipsToBounds = true; v.backgroundColor = backgroundColor }
        for v in [stripEdge, headEdge] { v.backgroundColor = UIColor(Theme.border); v.isUserInteractionEnabled = false }
        addSubview(scroll); addSubview(side); addSubview(strip); addSubview(head); addSubview(stripEdge)
        // A pan anywhere moves the strip, also one that starts on the hours or on a heading.
        addGestureRecognizer(scroll.panGestureRecognizer)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holding))
        hold.minimumPressDuration = 0.4
        hold.delegate = self
        addGestureRecognizer(hold)
        today = index(Date())
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        minute?.invalidate(); minute = nil
        guard window != nil else { halt(); return }
        minute = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    private func tick() {
        let now = index(Date())
        if now != today { today = now; for (i, h) in heads { dress(h, i) } }
        for (i, c) in columns { c.now(i == today ? minutes(Date()) : nil, accent) }
    }

    func tint(_ accent: UIColor, on ink: UIColor) {
        guard accent != self.accent || ink != onAccent else { return }
        self.accent = accent; onAccent = ink
        redraw()
    }

    func fonts(_ size: DynamicTypeSize) {
        guard size != self.size else { return }
        self.size = size
        // The gutter and seven columns have no room for the largest texts; the item's page has.
        func font(_ style: UIFont.TextStyle, _ points: CGFloat, _ weight: UIFont.Weight, _ most: CGFloat) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: points, weight: weight), maximumPointSize: most)
        }
        CalendarCard.titleFont = font(.caption2, 11.5, .semibold, 24)
        CalendarCard.placeFont = font(.caption2, 11, .regular, 24)
        CalendarDayHead.nameFont = font(.caption2, 12, .regular, 16)
        CalendarDayHead.dayFont = font(.headline, 17, .semibold, 24)
        for l in hourLabels { l.font = font(.caption2, 11, .regular, 17).withMonospacedDigits }
        headHeight = CalendarDayHead.nameFont.lineHeight + max(28, CalendarDayHead.dayFont.lineHeight + 6) + 10
        lane = max(20, (CalendarCard.titleFont.lineHeight + 4).rounded(.up))
        laidOut = .zero
        redraw()
        setNeedsLayout()
    }

    func cover(_ bottom: CGFloat) {
        guard bottom != covered else { return }
        covered = bottom
        scroll.contentInset.bottom = bottom
    }

    // MARK: Days and events

    private func index(_ date: Date) -> Int {
        cal.dateComponents([.day], from: origin, to: cal.startOfDay(for: date)).day ?? 0
    }
    private func date(_ index: Int) -> Date { cal.date(byAdding: .day, value: index, to: origin)! }
    private func minutes(_ date: Date) -> Int {
        let c = cal.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    func show(_ events: [Agenda.Event], version: Int) {
        guard version != self.version else { return }
        self.version = version
        self.events = events
        sort()
        redraw()
        if !moving { settleStrip(animated: false) }
    }
    private var events: [Agenda.Event] = []

    /// Each day's timed events, and a lane of its own for every all-day one.
    private func sort() {
        timed = [:]; laid = [:]
        var spans: [(Agenda.Event, Int, Int)] = []
        for e in events {
            let days = e.days(in: cal)
            let a = index(days.lowerBound), z = index(days.upperBound)
            if e.allDay { spans.append((e, a, z)) }
            else { for i in a...max(a, min(z, a + 60)) { timed[i, default: []].append(e) } }
        }
        spans.sort { ($0.1, $1.2, $0.0.id) < ($1.1, $0.2, $1.0.id) }
        var ends: [Int] = []
        allDay = spans.map { e, a, z in
            let lane = ends.firstIndex { $0 < a } ?? ends.count
            if lane == ends.count { ends.append(z) } else { ends[lane] = z }
            return Band(event: e, first: a, last: z, lane: lane)
        }
    }

    private func cards(_ i: Int) -> [CalendarColumn.Card] {
        if let have = laid[i] { return have }
        let top = date(i), next = date(i + 1)
        let list = timed[i] ?? [], lanes = CalendarLanes.of(list)
        let made = list.map { e in
            let (lane, count) = lanes[e.id] ?? (0, 1)
            return CalendarColumn.Card(event: e, lane: lane, lanes: count,
                                       from: e.start < top ? 0 : minutes(e.start), to: e.end >= next ? 1440 : minutes(e.end))
        }
        laid[i] = made
        return made
    }

    // MARK: Layout

    private var room: CGFloat { max(bounds.width - Self.gutter, 1) }
    /// The first day on screen, with its fraction.
    private var left: CGFloat { cw > 0 ? scroll.contentOffset.x / cw : CGFloat(Self.middle) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > Self.gutter else { return }
        let fresh = cw == 0, at = fresh ? CGFloat(Self.middle) : left
        laidOut = bounds.size
        scroll.frame = CGRect(x: Self.gutter, y: headHeight, width: room, height: bounds.height - headHeight)
        scroll.contentInset.bottom = covered
        head.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headHeight)
        put(at.rounded(), days: CGFloat(stop))
        settleStrip(animated: false)
        if fresh { scroll.contentOffset.y = opening }
        draw()
    }

    private var opening: CGFloat { (keptHours ?? 8 * Self.hour) - scroll.contentInset.top }

    /// Everything stands at a day's number times the width of a day: this sets the two of them.
    private func put(_ first: CGFloat, days: CGFloat) {
        span = days
        cw = room / days
        let y = scroll.contentOffset.y
        placing = true
        scroll.contentSize = CGSize(width: cw * CGFloat(Self.total), height: Self.hour * 24)
        scroll.contentOffset = CGPoint(x: first * cw, y: y)
        placing = false
        draw()
    }
    private var placing = false

    private func redraw() {
        for (_, c) in columns { c.version = -1 }
        for (i, h) in heads { dress(h, i) }
        for (_, b) in bands { b.removeFromSuperview() }
        bands = [:]
        draw()
    }

    private func draw() {
        guard cw > 0 else { return }
        let offset = scroll.contentOffset
        let from = max(Int(left.rounded(.down)) - 1, 0), to = min(Int((left + span).rounded(.up)) + 1, Self.total)
        guard from < to else { return }
        let shown = from..<to
        lines.frame = CGRect(x: offset.x - room, y: 0, width: room * 3, height: Self.hour * 24)

        for (i, c) in columns where !shown.contains(i) { c.removeFromSuperview(); columns[i] = nil; sparedColumns.append(c) }
        for (i, h) in heads where !shown.contains(i) { h.removeFromSuperview(); heads[i] = nil; sparedHeads.append(h) }
        for i in shown {
            let frame = CGRect(x: CGFloat(i) * cw, y: 0, width: cw, height: Self.hour * 24)
            let column = columns[i] ?? {
                let c = sparedColumns.popLast() ?? CalendarColumn()
                c.version = -1
                columns[i] = c
                scroll.insertSubview(c, aboveSubview: lines)
                return c
            }()
            column.frame = frame
            if column.version != version {
                column.version = version
                column.fill(cards(i), day: i, rest: (cal.component(.weekday, from: date(i)) + 5) % 7 > 4,
                            accent: accent) { [weak self] in self?.actions?.open($0) }
                column.now(i == today ? minutes(Date()) : nil, accent)
                column.lift(grab?.event.id)
            }
            let heading = heads[i] ?? {
                let h = sparedHeads.popLast() ?? CalendarDayHead()
                heads[i] = h
                dress(h, i)
                head.addSubview(h)
                return h
            }()
            heading.frame = CGRect(x: Self.gutter + frame.minX - offset.x, y: 0, width: cw, height: headHeight)
        }
        // What leaves on the left goes under the gutter, not over it.
        if headMask.superview == nil { headMask.backgroundColor = backgroundColor; head.addSubview(headMask) }
        headMask.frame = CGRect(x: 0, y: 0, width: Self.gutter, height: headHeight)
        head.bringSubviewToFront(headMask)
        drawStrip(shown)
        drawHours()
        let whole = Int(left.rounded(.down)), visible = (left - CGFloat(whole) > 0.5 ? whole + 1 : whole)..<Int((left + span - 0.5).rounded(.up))
        for (i, c) in columns { c.accessibilityElementsHidden = !visible.contains(i) }
        for (i, h) in heads { h.isAccessibilityElement = false; h.accessibilityElementsHidden = !visible.contains(i) }
    }
    private let headMask = UIView()

    private func drawHours() {
        let top = headHeight + stripHeight
        side.frame = CGRect(x: 0, y: top, width: Self.gutter, height: max(bounds.height - top, 0))
        for (h, label) in hourLabels.enumerated() {
            label.frame = CGRect(x: 0, y: CGFloat(h) * Self.hour - scroll.contentOffset.y - stripHeight + 1, width: Self.gutter - 5, height: label.font.lineHeight)
            label.isHidden = label.frame.maxY < 0 || label.frame.minY > side.bounds.height
        }
    }

    private func dress(_ h: CalendarDayHead, _ i: Int) {
        let d = date(i)
        h.fill(name: EuropeanFormat.string(d, .weekday), day: cal.component(.day, from: d), today: i == today,
               label: EuropeanFormat.string(d, .weekdayShortDate) + (i == today ? ", " + translated("today") : ""), accent: accent, ink: onAccent)
        h.date.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: translated("Previous")) { [weak self] _ in self?.step(-1); return true },
            UIAccessibilityCustomAction(name: translated("Next")) { [weak self] _ in self?.step(1); return true },
        ]
    }

    // MARK: All-day rows

    private var allowed: Int { unfolded ? 99 : Self.rows }
    private func rowCount(_ from: Int, _ to: Int) -> Int {
        allDay.reduce(0) { $1.first < to && $1.last >= from ? max($0, $1.lane + 1) : $0 }
    }
    /// The rows lie over the hours and change their height only at rest: in between, an hour would
    /// move up and down under the finger.
    private func settleStrip(animated: Bool) {
        let first = Int(left.rounded())
        let rows = min(rowCount(first, first + Int(span.rounded())), allowed)
        let height = rows == 0 ? 0 : CGFloat(rows) * lane + 4
        guard height != stripHeight || strip.frame.isEmpty else { return }
        let atTop = scroll.contentOffset.y <= -scroll.contentInset.top + 0.5
        let change = { [self] in
            stripHeight = height
            placing = true
            scroll.contentInset.top = height
            if keptHours == nil { scroll.contentOffset.y = opening } else if atTop { scroll.contentOffset.y = -height }
            placing = false
            draw()
        }
        if animated, !still { UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .curveEaseOut], animations: change) }
        else { change() }
    }

    private func drawStrip(_ shown: Range<Int>) {
        strip.frame = CGRect(x: Self.gutter, y: headHeight, width: room, height: stripHeight)
        stripEdge.frame = CGRect(x: 0, y: headHeight + stripHeight - 0.5, width: bounds.width, height: 0.5)
        let x0 = scroll.contentOffset.x
        var present: Set<String> = [], hidden: [Int: Int] = [:]
        // With more than fit, the last row says how many are left.
        let crowded = !unfolded && rowCount(Int(left.rounded()), Int((left + span).rounded())) > Self.rows
        let last = crowded ? Self.rows - 1 : allowed
        for b in allDay where b.first < shown.upperBound && b.last >= shown.lowerBound {
            guard b.lane < last else {
                for i in max(b.first, shown.lowerBound)...min(b.last, shown.upperBound - 1) { hidden[i, default: 0] += 1 }
                continue
            }
            present.insert(b.event.id)
            let card = bands[b.event.id] ?? {
                let c = sparedBands.popLast() ?? CalendarCard()
                c.fill(b.event, accent: accent, timed: false) { [weak self] in self?.actions?.open($0) }
                bands[b.event.id] = c
                strip.addSubview(c)
                return c
            }()
            // Its name stays in sight while the days it started on have gone.
            let from = max(CGFloat(b.first) * cw - x0, -8), to = min(CGFloat(b.last + 1) * cw - x0, room + 8)
            card.frame = CGRect(x: from + 1, y: CGFloat(b.lane) * lane + 2, width: max(to - from - 2, 0), height: lane - 2)
            card.inset = max(-from - 1, 0)
            card.setNeedsLayout()
        }
        for (id, c) in bands where !present.contains(id) { c.removeFromSuperview(); bands[id] = nil; sparedBands.append(c) }
        for (i, b) in more where !crowded || hidden[i] == nil { b.removeFromSuperview(); more[i] = nil }
        guard crowded else { return }
        for (i, n) in hidden {
            let b = more[i] ?? {
                let b = UIButton(type: .system)
                b.titleLabel?.font = CalendarCard.titleFont
                b.setTitleColor(UIColor(Theme.muted), for: .normal)
                b.contentHorizontalAlignment = .left
                b.accessibilityIdentifier = "hm.calendar.more"
                b.addAction(UIAction { [weak self] _ in self?.unfold() }, for: .touchUpInside)
                more[i] = b
                strip.addSubview(b)
                return b
            }()
            if b.title(for: .normal) != "+\(n)" { b.setTitle("+\(n)", for: .normal) }
            b.accessibilityLabel = translated("\(n) more")
            b.frame = CGRect(x: CGFloat(i) * cw - x0 + 4, y: CGFloat(last) * lane + 1, width: max(cw - 6, 0), height: lane)
        }
    }
    private func unfold() { unfolded = true; redraw(); settleStrip(animated: true) }

    // MARK: Swipe

    private enum Axis { case across, down }
    private var axis: Axis?
    private var pinned = CGPoint.zero
    private var told = Int.min
    private var moving: Bool { scroll.isDragging || scroll.isDecelerating || link != nil || pinchFrom != nil || grab != nil || held != nil }

    func scrollViewWillBeginDragging(_ s: UIScrollView) {
        halt()
        axis = nil; pinned = s.contentOffset
        s.decelerationRate = stop == 1 ? .fast : .normal
    }

    func scrollViewDidScroll(_ s: UIScrollView) {
        guard !placing, cw > 0 else { return }
        // One way at a time: a swipe over the days does not shift the hours, nor the other way round.
        if s.isDragging, axis == nil {
            let by = s.panGestureRecognizer.translation(in: self)
            if max(abs(by.x), abs(by.y)) > 4 { axis = abs(by.x) > abs(by.y) ? .across : .down }
        }
        if axis != nil || s.isDragging {
            var at = s.contentOffset
            if axis != .down { at.y = pinned.y }
            if axis != .across { at.x = pinned.x }
            if at != s.contentOffset { placing = true; s.contentOffset = at; placing = false }
        }
        if axis == .down {
            keptHours = s.contentOffset.y + s.contentInset.top
            actions?.place.hours = keptHours
            // From where the day opened: the bars step aside for later hours and are there for earlier ones.
            actions?.scrolled((keptHours ?? 0) - began)
        }
        draw()
        tell()
    }

    private func tell() {
        let first = Int(left.rounded())
        guard first != told else { return }
        told = first
        actions?.seen(date(first))
    }

    func scrollViewWillEndDragging(_ s: UIScrollView, withVelocity v: CGPoint, targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
        guard cw > 0 else { return }
        if axis == .across {
            var day = (target.pointee.x / cw).rounded()
            // A flick always gets somewhere, and one day at a time stays one day at a time.
            let here = pinned.x / cw
            if stop == 1 { day = min(max(day, here.rounded(.up) - 1), here.rounded(.down) + 1) }
            if abs(v.x) > 0.3, day == here.rounded() { day += v.x > 0 ? 1 : -1 }
            target.pointee = CGPoint(x: day * cw, y: pinned.y)
        } else {
            target.pointee.x = pinned.x
        }
    }
    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate on: Bool) { if !on { rest() } }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) { rest() }

    /// The strip has stopped: on a day, with room for the rows it shows, and in its middle again.
    private func rest() {
        guard cw > 0, !scroll.isDragging, pinchFrom == nil, link == nil else { return }
        axis = nil
        let first = left.rounded()
        if abs(first - left) * cw > 0.6 { glide(to: first, days: CGFloat(stop), 0.22); return }
        let at = Int(first)
        if abs(at - Self.middle) > 300 { rebase(at) }
        settleStrip(animated: window != nil)
        told = Int(left.rounded())
        actions?.rested(date(told), stop)
    }

    private func rebase(_ at: Int) {
        origin = date(at - Self.middle)
        today = index(Date())
        for (_, c) in columns { c.removeFromSuperview(); sparedColumns.append(c) }
        for (_, h) in heads { h.removeFromSuperview(); sparedHeads.append(h) }
        for (_, b) in more { b.removeFromSuperview() }
        columns = [:]; heads = [:]; more = [:]
        sort()
        put(CGFloat(Self.middle), days: CGFloat(stop))
    }

    // MARK: Moves of its own

    /// Today, a view from the options, a day from the month.
    func go(to day: Date, days: Int, jump: Int) {
        guard jump != self.jump else { return }
        self.jump = jump
        stop = days
        guard cw > 0 else { origin = cal.date(byAdding: .day, value: -Self.middle, to: cal.startOfDay(for: day))!; sort(); return }
        let to = index(day)
        if to < 60 || to > Self.total - 60 { rebase(to); rest(); return }
        // From far away only the last stretch is run.
        let far = CGFloat(to) - left, most = span * 3
        if abs(far) > most { put(CGFloat(to) - (far > 0 ? most : -most), days: span) }
        glide(to: CGFloat(to), days: CGFloat(days), 0.32)
    }

    func step(_ n: Int) { glide(to: left.rounded() + CGFloat(n * (stop == 5 ? 7 : stop)), days: CGFloat(stop), 0.3) }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard direction == .left || direction == .right else { return false }
        step(direction == .left ? 1 : -1)
        return true
    }

    private struct Glide { let l0: CGFloat, l1: CGFloat, d0: CGFloat, d1: CGFloat, start: CFTimeInterval, length: CFTimeInterval }
    private var run: Glide?
    private var link: CADisplayLink?

    private func glide(to first: CGFloat, days: CGFloat, _ length: CFTimeInterval) {
        halt()
        guard !still, window != nil else { put(first, days: days); rest(); return }
        scroll.setContentOffset(scroll.contentOffset, animated: false)
        run = Glide(l0: left, l1: first, d0: span, d1: days, start: CACurrentMediaTime(), length: length)
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    @objc private func frame(_ link: CADisplayLink) {
        guard let g = run else { halt(); return }
        let t = min(max((link.targetTimestamp - g.start) / g.length, 0), 1), e = 1 - pow(1 - t, 3)
        put(g.l0 + (g.l1 - g.l0) * e, days: g.d0 + (g.d1 - g.d0) * e)
        tell()
        if t >= 1 { halt(); rest() }
    }
    private func halt() { link?.invalidate(); link = nil; run = nil }

    // MARK: Pinch

    private var pinchFrom: (span: CGFloat, focus: CGFloat, x: CGFloat)?
    private var wide: CGFloat = 0

    /// Past one day and past a week the width gives way, but less and less.
    private func give(_ days: CGFloat) -> CGFloat {
        days < 1 ? pow(days, 0.35) : days > 7 ? 7 * pow(days / 7, 0.35) : days
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            halt()
            cancelHold()
            let x = min(max(g.location(in: self).x - Self.gutter, 0), room)
            axis = nil; wide = span
            pinchFrom = (span, left + x / cw, x)
            // Ends a swipe still running, and keeps the pan out until the fingers have gone.
            scroll.panGestureRecognizer.isEnabled = false
            scroll.setContentOffset(scroll.contentOffset, animated: false)
        case .changed:
            guard var p = pinchFrom else { return }
            if g.numberOfTouches > 1 { p.x = min(max(g.location(in: self).x - Self.gutter, 0), room); pinchFrom = p }
            wide = p.span / max(g.scale, 0.01)
            let days = give(wide)
            put(p.focus - p.x / room * days, days: days)
            tell()
        case .ended, .cancelled, .failed:
            guard let p = pinchFrom else { return }
            pinchFrom = nil
            scroll.panGestureRecognizer.isEnabled = true
            if wide > 10.5, g.state == .ended { put(p.focus - p.x / room * 7, days: 7); actions?.month(date(Int(p.focus.rounded(.down)))); return }
            settle(p)
        default: break
        }
    }

    /// The width nearest to where the fingers left it, the day between them still on screen.
    private func settle(_ p: (span: CGFloat, focus: CGFloat, x: CGFloat)) {
        func far(_ n: Int, _ days: CGFloat) -> CGFloat { abs(log(CGFloat(n) / max(days, 0.01))) }
        var to = Self.stops.min { far($0, wide) < far($1, wide) } ?? 7
        let turned = wide / p.span
        if turned > 1.18, CGFloat(to) <= p.span { to = Self.stops.first { CGFloat($0) > p.span } ?? 7 }
        if turned < 0.85, CGFloat(to) >= p.span { to = Self.stops.last { CGFloat($0) < p.span } ?? 1 }
        if abs(turned - 1) < 0.08 { to = Int(p.span.rounded()) }
        stop = to
        let day = p.focus.rounded(.down)
        let first = min(max((p.focus - p.x / room * CGFloat(to)).rounded(), day - CGFloat(to) + 1), day)
        glide(to: first, days: CGFloat(to), 0.24)
    }

    // MARK: Hold: a new event, or an event to another time

    private struct Held: Equatable { var day: Int, minute: Int }
    private struct Grab { let event: Agenda.Event; let finger: CGPoint; let from: Held }
    private var held: Held?
    private var grab: Grab?
    private var finger = CGPoint.zero, start = CGPoint.zero
    private let block = CalendarHeldBlock()
    private var edge: Timer?
    private let tap = UIImpactFeedbackGenerator(style: .light)

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g is UILongPressGestureRecognizer else { return super.gestureRecognizerShouldBegin(g) }
        let at = g.location(in: self)
        guard cw > 0, at.x > Self.gutter, at.y > headHeight + stripHeight, at.y < bounds.height - covered,
              g.numberOfTouches < 2, pinchFrom == nil, link == nil, !scroll.isDragging, !scroll.isDecelerating else { return false }
        if let event = under(g.location(in: scroll)) { return actions?.canMove(event) == true }
        return actions?.slot != nil
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g is UIPinchGestureRecognizer && other === scroll.panGestureRecognizer
    }

    private func under(_ at: CGPoint) -> Agenda.Event? {
        let i = Int((at.x / cw).rounded(.down))
        guard let column = columns[i] else { return nil }
        return column.event(at: CGPoint(x: at.x - CGFloat(i) * cw, y: at.y))
    }

    @objc private func holding(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            finger = g.location(in: self); start = finger
            let at = g.location(in: scroll)
            if let event = under(at), actions?.canMove(event) == true {
                grab = Grab(event: event, finger: at, from: Held(day: index(event.start), minute: minutes(event.start)))
                for (_, c) in columns { c.lift(event.id) }
            }
            scroll.panGestureRecognizer.isEnabled = false
            tap.impactOccurred()
            track()
            edge = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lean() } }
        case .changed:
            guard held != nil else { return }
            finger = g.location(in: self)
            track()
        case .ended:
            guard held != nil else { return }      // a pinch took over
            finger = g.location(in: self)
            track()
            finishHold()
        case .cancelled, .failed: cancelHold()
        default: break
        }
    }

    private func track() {
        let at = CGPoint(x: min(max(finger.x - Self.gutter, 0), room - 1) + scroll.contentOffset.x, y: finger.y - headHeight + scroll.contentOffset.y)
        let day = Int((at.x / cw).rounded(.down))
        if let grab {
            let by = Int(((at.y - grab.finger.y) / Self.hour * 4).rounded()) * 15
            held = Held(day: day, minute: min(max(grab.from.minute + by, 0), 1425))
        } else {
            // The block's top is half an hour above the finger; the day it began on holds.
            let m = Int(((at.y / Self.hour * 60 - 30) / 15).rounded()) * 15
            held = Held(day: held?.day ?? day, minute: min(max(m, 0), 1380))
        }
        drawHeld()
    }

    private func drawHeld() {
        guard let held else { return }
        let long = grab.map { max(18, $0.event.end.timeIntervalSince($0.event.start) / 3600 * Self.hour) } ?? Self.hour
        let y = CGFloat(held.minute) / 60 * Self.hour
        let time = String(format: "%02d:%02d", held.minute / 60, held.minute % 60)
        if block.superview == nil { scroll.addSubview(block) }
        scroll.bringSubviewToFront(block)
        block.show(grab.map { time + " " + CalendarCard.name($0.event) } ?? time, accent, onAccent)
        block.frame = CGRect(x: CGFloat(held.day) * cw + 1, y: y, width: cw - 2, height: min(long, Self.hour * 24 - y))
    }

    /// At an edge the next day, or the next hour, comes in.
    private func lean() {
        guard held != nil, link == nil else { return }
        let bottom = bounds.height - covered
        if grab != nil, abs(finger.x - start.x) > 12 {
            let by: CGFloat = finger.x > bounds.width - 28 ? 1 : finger.x < Self.gutter + 20 ? -1 : 0
            if by != 0 {
                UIView.animate(withDuration: 0.22) { self.put(self.left.rounded() + by, days: self.span); self.track() }
                tell()
                return
            }
        }
        guard abs(finger.y - start.y) > 12 else { return }
        let by: CGFloat = finger.y > bottom - 40 ? 1 : finger.y < headHeight + stripHeight + 24 ? -1 : 0
        guard by != 0 else { return }
        let least = -scroll.contentInset.top, most = max(Self.hour * 24 + covered - scroll.bounds.height, least)
        let y = min(max(scroll.contentOffset.y + by * Self.hour, least), most)
        UIView.animate(withDuration: 0.25) {
            self.placing = true; self.scroll.contentOffset.y = y; self.placing = false
            self.draw(); self.track()
        }
        keptHours = y + scroll.contentInset.top
        actions?.place.hours = keptHours
    }

    private func finishHold() {
        let was = held, moved = grab, reach = hypot(finger.x - start.x, finger.y - start.y)
        cancelHold()
        guard let was, let at = cal.date(bySettingHour: was.minute / 60, minute: was.minute % 60, second: 0, of: date(was.day), matchingPolicy: .nextTime) else { return }
        if let moved {
            if reach >= 12, was != moved.from { actions?.move(moved.event, at) }
        } else { actions?.slot?(at) }
        rest()
    }

    private func cancelHold() {
        edge?.invalidate(); edge = nil
        held = nil; grab = nil
        block.removeFromSuperview()
        for (_, c) in columns { c.lift(nil) }
        scroll.panGestureRecognizer.isEnabled = true
    }
}

// MARK: Pieces

/// Greedy lanes per overlapping cluster: (lane, lanes in its cluster).
enum CalendarLanes {
    static func of(_ events: [Agenda.Event]) -> [String: (Int, Int)] {
        var out: [String: (Int, Int)] = [:]
        var cluster: [(Agenda.Event, Int)] = [], ends: [Date] = [], clusterEnd = Date.distantPast
        func flush() {
            for (e, l) in cluster { out[e.id] = (l, max(1, ends.count)) }
            cluster = []; ends = []
        }
        for e in events.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            if e.start >= clusterEnd { flush() }
            if let free = ends.firstIndex(where: { $0 <= e.start }) { ends[free] = e.end; cluster.append((e, free)) }
            else { ends.append(e.end); cluster.append((e, ends.count - 1)) }
            clusterEnd = max(clusterEnd, e.end)
        }
        flush()
        return out
    }
}

private final class CalendarHourLines: UIView {
    private let marks = (0..<24).map { _ in UIView() }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for m in marks { m.backgroundColor = UIColor(Theme.border); addSubview(m) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        for (h, m) in marks.enumerated() { m.frame = CGRect(x: 0, y: CGFloat(h) * CalendarFeedView.hour, width: bounds.width, height: 0.5) }
    }
}

final class CalendarDayHead: UIView {
    static var nameFont = UIFont.systemFont(ofSize: 12), dayFont = UIFont.systemFont(ofSize: 17, weight: .semibold)
    private let name = UILabel(), disc = UIView()
    let date = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        name.textAlignment = .center; date.textAlignment = .center
        name.textColor = UIColor(Theme.muted)
        name.accessibilityIdentifier = "hm.calendar.weekday"
        date.accessibilityIdentifier = "hm.calendar.column-date"
        for v in [name, disc, date] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func fill(name: String, day: Int, today: Bool, label: String, accent: UIColor, ink: UIColor) {
        self.name.font = Self.nameFont; date.font = Self.dayFont
        self.name.text = name; date.text = String(day)
        date.accessibilityLabel = label
        date.accessibilityTraits = today ? [.staticText, .selected] : .staticText
        disc.isHidden = !today; disc.backgroundColor = accent
        date.textColor = today ? ink : .label
        setNeedsLayout()
    }
    override func layoutSubviews() {
        name.frame = CGRect(x: 0, y: 5, width: bounds.width, height: Self.nameFont.lineHeight)
        let d = max(28, Self.dayFont.lineHeight + 6)
        disc.frame = CGRect(x: (bounds.width - d) / 2, y: name.frame.maxY + 2, width: d, height: d)
        disc.layer.cornerRadius = d / 2
        date.frame = CGRect(x: 0, y: disc.frame.minY, width: bounds.width, height: d)
    }
}

/// One day of the grid. Its cards are laid out from its own width, so a pinch only sets that.
final class CalendarColumn: UIView {
    struct Card { let event: Agenda.Event; let lane: Int, lanes: Int, from: Int, to: Int }
    var version = -1
    private var cards: [Card] = [], views: [CalendarCard] = []
    private let line = UIView(), nowLine = UIView()
    private var at: Int?
    override init(frame: CGRect) {
        super.init(frame: frame)
        line.backgroundColor = UIColor(Theme.border); line.isUserInteractionEnabled = false
        nowLine.isUserInteractionEnabled = false; nowLine.isHidden = true
        addSubview(line); addSubview(nowLine)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func fill(_ cards: [Card], day: Int, rest: Bool, accent: UIColor, open: @escaping (Agenda.Event) -> Void) {
        self.cards = cards
        backgroundColor = rest ? UIColor(Theme.border).withAlphaComponent(0.22) : .clear
        while views.count > cards.count { views.removeLast().removeFromSuperview() }
        while views.count < cards.count { let v = CalendarCard(); views.append(v); insertSubview(v, belowSubview: nowLine) }
        for (c, v) in zip(cards, views) { v.fill(c.event, accent: accent, timed: true, crowded: c.lanes > 1, open: open) }
        setNeedsLayout()
    }
    func now(_ minute: Int?, _ accent: UIColor) {
        at = minute
        nowLine.isHidden = minute == nil; nowLine.backgroundColor = accent
        setNeedsLayout()
    }
    func lift(_ id: String?) { for (c, v) in zip(cards, views) { v.alpha = c.event.id == id ? 0.35 : 1 } }
    func event(at p: CGPoint) -> Agenda.Event? { views.lastIndex { $0.frame.contains(p) }.map { cards[$0].event } }

    override func layoutSubviews() {
        line.frame = CGRect(x: 0, y: 0, width: 0.5, height: bounds.height)
        let hour = CalendarFeedView.hour
        for (c, v) in zip(cards, views) {
            let w = (bounds.width - 1) / CGFloat(c.lanes), y = CGFloat(c.from) / 60 * hour
            v.frame = CGRect(x: CGFloat(c.lane) * w + 1, y: y + 1, width: max(w - 1.5, 0), height: max(18, CGFloat(c.to - c.from) / 60 * hour - 1.5))
        }
        nowLine.frame = CGRect(x: 0, y: CGFloat(at ?? 0) / 60 * hour - 1, width: bounds.width, height: 2)
    }
}

final class CalendarCard: UIControl {
    static var titleFont = UIFont.systemFont(ofSize: 11.5, weight: .semibold), placeFont = UIFont.systemFont(ofSize: 11)
    static func name(_ e: Agenda.Event) -> String { e.item["title"]?.string ?? e.id }
    private let title = UILabel(), place = UILabel(), bar = UIView()
    private var event: Agenda.Event?
    private var open: ((Agenda.Event) -> Void)?
    /// How much of it is out of sight on the left.
    var inset: CGFloat = 0
    private var timed = true, crowded = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerRadius = 4
        backgroundColor = UIColor(Theme.accentQuiet)
        place.textColor = UIColor(Theme.muted)
        for v in [bar, title, place] { v.isUserInteractionEnabled = false; addSubview(v) }
        isAccessibilityElement = true
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in if let self, let event { open?(event) } }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func fill(_ e: Agenda.Event, accent: UIColor, timed: Bool, crowded: Bool = false, open: @escaping (Agenda.Event) -> Void) {
        event = e; self.open = open; self.timed = timed; self.crowded = crowded; inset = 0
        bar.backgroundColor = accent
        title.font = Self.titleFont; place.font = Self.placeFont
        title.text = Self.name(e)
        place.text = timed ? e.item["location"]?.string : nil
        accessibilityLabel = title.text
        accessibilityValue = [CalendarMonth.eventTime(e, calendar: CalendarView.cal), e.item["location"]?.string].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        accessibilityIdentifier = "hm.calendar.event." + e.id
        setNeedsLayout()
    }

    override func layoutSubviews() {
        bar.frame = CGRect(x: 0, y: 0, width: 2.5, height: bounds.height)
        let x = max(inset + 2, 5), line = Self.titleFont.lineHeight
        // In whole steps: a label draws itself again with every new width, a pinch has 120 a second.
        let width = max(((bounds.width - x - 1) / 3).rounded(.down) * 3, 0)
        // A word is never broken, and a narrow card shows letters instead of dots.
        let two = timed && !crowded && title.text?.contains(" ") == true && bounds.height >= line * 2 + 4 && width < title.intrinsicContentSize.width
        if title.numberOfLines != (two ? 2 : 1) { title.numberOfLines = two ? 2 : 1 }
        title.lineBreakMode = two || width > 90 ? .byTruncatingTail : .byClipping
        place.lineBreakMode = width > 90 ? .byTruncatingTail : .byClipping
        let top = timed ? 2 : (bounds.height - line) / 2, height = line * (two ? 2 : 1)
        title.frame = CGRect(x: x, y: top, width: width, height: height)
        let below = title.frame.maxY
        place.isHidden = place.text?.isEmpty != false || below + Self.placeFont.lineHeight > bounds.height
        place.frame = CGRect(x: x, y: below, width: width, height: Self.placeFont.lineHeight)
    }
}

private final class CalendarHeldBlock: UIView {
    private let label = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 4; clipsToBounds = true
        label.numberOfLines = 2
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func show(_ text: String, _ accent: UIColor, _ ink: UIColor) {
        label.text = text; label.textColor = ink; label.font = CalendarCard.titleFont
        backgroundColor = accent.withAlphaComponent(0.88)
    }
    override func layoutSubviews() {
        label.frame = CGRect(x: 4, y: 2, width: max(bounds.width - 6, 0), height: min(label.sizeThatFits(CGSize(width: bounds.width - 6, height: .greatestFiniteMagnitude)).height, bounds.height - 2))
    }
}

private extension UIFont {
    var withMonospacedDigits: UIFont {
        UIFont(descriptor: fontDescriptor.addingAttributes([.featureSettings: [[
            UIFontDescriptor.FeatureKey.type: kNumberSpacingType, UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]]]), size: 0)
    }
}
