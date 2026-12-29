import Foundation

// HMFin's Accounts and Investments (hmobile#450): the range, the series and what a chart draws from
// them. The arithmetic is hmfin/web.py's, so the phone and the web show the same ticks, bars and
// labels for the same range. Amounts are cents with their sign; nothing is converted.

public enum Finance {
    // MARK: days and months

    /// A calendar day as a number, so a chart can measure with it. No time zone is involved.
    public struct Day: Hashable, Comparable, Sendable {
        public let number: Int
        public init(number: Int) { self.number = number }

        public init(year: Int, month: Int, day: Int) {
            // Days since 1970-01-01 in the proleptic Gregorian calendar, counted in years from March.
            let y = month <= 2 ? year - 1 : year
            let era = (y >= 0 ? y : y - 399) / 400
            let inEra = y - era * 400
            let inYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            number = era * 146_097 + inEra * 365 + inEra / 4 - inEra / 100 + inYear - 719_468
        }

        /// `YYYY-MM-DD`, or a month's first day from `YYYY-MM`.
        public init?(_ text: String) {
            let parts = text.prefix(10).split(separator: "-").map { Int($0) }
            guard (2...3).contains(parts.count), let year = parts[0], let month = parts[1], (1...12).contains(month),
                  let day = parts.count == 3 ? parts[2] : 1, (1...31).contains(day) else { return nil }
            self.init(year: year, month: month, day: day)
        }

        public init(_ date: Date, calendar: Calendar = EuropeanFormat.calendar()) {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            self.init(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
        }

        public var parts: (year: Int, month: Int, day: Int) {
            let z = number + 719_468
            let era = (z >= 0 ? z : z - 146_096) / 146_097
            let inEra = z - era * 146_097
            let yearInEra = (inEra - inEra / 1460 + inEra / 36_524 - inEra / 146_096) / 365
            let inYear = inEra - (365 * yearInEra + yearInEra / 4 - yearInEra / 100)
            let shifted = (5 * inYear + 2) / 153
            let month = shifted < 10 ? shifted + 3 : shifted - 9
            return (yearInEra + era * 400 + (month <= 2 ? 1 : 0), month, inYear - (153 * shifted + 2) / 5 + 1)
        }
        /// As HMFin's routes take it.
        public var iso: String { let p = parts; return String(format: "%04d-%02d-%02d", p.year, p.month, p.day) }
        /// Day first, as every date the household reads.
        public var text: String { let p = parts; return String(format: "%02d.%02d.%04d", p.day, p.month, p.year) }
        public static func < (a: Day, b: Day) -> Bool { a.number < b.number }
    }

    public struct Month: Hashable, Comparable, Sendable {
        private let index: Int
        private init(index: Int) { self.index = index }
        public init(year: Int, month: Int) { index = year * 12 + month - 1 }
        public init(_ day: Day) { let p = day.parts; self.init(year: p.year, month: p.month) }
        public init?(_ text: String) {
            guard let day = Day(String(text.prefix(7))) else { return nil }
            self.init(day)
        }

        public var year: Int { index / 12 }
        public var month: Int { index % 12 + 1 }
        public var iso: String { String(format: "%04d-%02d", year, month) }
        public var first: Day { Day(year: year, month: month, day: 1) }
        public var last: Day { Day(number: adding(1).first.number - 1) }
        public func adding(_ months: Int) -> Month { Month(index: index + months) }
        public func through(_ end: Month) -> [Month] { index <= end.index ? (index...end.index).map(Month.init(index:)) : [] }
        /// How many months a range from here through `end` has.
        public func count(through end: Month) -> Int { end.index - index + 1 }

        public func name(in lang: String) -> String { Self.names(lang)[month - 1] }
        /// The three letters an axis has room for.
        public func short(in lang: String) -> String { String(name(in: lang).prefix(3)) }
        public func title(in lang: String) -> String { name(in: lang) + " " + String(year) }

        public static func names(_ lang: String) -> [String] { lang == "de" ? german : lang == "ru" ? russian : english }
        private static let english = ["January", "February", "March", "April", "May", "June", "July", "August",
                                      "September", "October", "November", "December"]
        private static let german = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August",
                                     "September", "Oktober", "November", "Dezember"]
        private static let russian = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август",
                                      "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]
        public static func < (a: Month, b: Month) -> Bool { a.index < b.index }
    }

    // MARK: the range

    public enum Preset: CaseIterable, Sendable {
        case month, lastMonth, months3, months6, months12, year, lastYear, years3, years5, years10

        public func months(at now: Month) -> (lo: Month, hi: Month) {
            switch self {
            case .month: (now, now)
            case .lastMonth: (now.adding(-1), now.adding(-1))
            case .months3: (now.adding(-2), now)
            case .months6: (now.adding(-5), now)
            case .months12: (now.adding(-11), now)
            case .year: (Month(year: now.year, month: 1), Month(year: now.year, month: 12))
            case .lastYear: (Month(year: now.year - 1, month: 1), Month(year: now.year - 1, month: 12))
            case .years3: (now.adding(-35), now)
            case .years5: (now.adding(-59), now)
            case .years10: (now.adding(-119), now)
            }
        }

        public var word: Word {
            switch self {
            case .month: .month
            case .lastMonth: .lastMonth
            case .months3: .months3
            case .months6: .months6
            case .months12: .months12
            case .year: .year
            case .lastYear: .lastYear
            case .years3: .years3
            case .years5: .years5
            case .years10: .years10
            }
        }
    }

    /// The months both pages show. A From and To that a preset covers is that preset.
    public struct Range: Hashable, Sendable {
        /// `store.SPAN_MAX`: the most months one range may cover.
        public static let longest = 360
        public let lo: Month, hi: Month
        public let preset: Preset?

        public init(_ preset: Preset, now: Month) {
            (lo, hi) = preset.months(at: now)
            self.preset = preset
        }

        /// Either order; nil when it is longer than HMFin answers.
        public init?(_ a: Month, _ b: Month, now: Month) {
            (lo, hi) = (min(a, b), max(a, b))
            guard lo.count(through: hi) <= Self.longest else { return nil }
            let bounds = (lo, hi)
            preset = Preset.allCases.first { $0.months(at: now) == bounds }
        }

        public var months: [Month] { lo.through(hi) }

        /// ‹ and ›: the range before or after this one, of the same length.
        public func moved(_ by: Int, now: Month) -> Range {
            let n = lo.count(through: hi) * by
            return Range(lo.adding(n), hi.adding(n), now: now) ?? self
        }

        /// The first and last day asked for: a range that runs into the future ends today.
        public func days(today: Day) -> (from: Day, to: Day) { (lo.first, max(min(hi.last, today), lo.first)) }

        /// One month by its name, a longer preset by its own, anything else from month to month.
        public func label(in lang: String) -> String {
            if lo == hi { return lo.title(in: lang) }
            if let preset { return preset.word.text(in: lang) }
            return Word.span.text(in: lang, ["a": lo.title(in: lang), "b": hi.title(in: lang)])
        }
    }

    // MARK: what the routes answer

    public struct Account: Decodable, Sendable, Equatable, Identifiable {
        public let id: Int
        /// The chip's text, built by HMFin; never made here.
        public let short: String
        public let name: String
        public let currency: String?
        public let kind: String?
        /// Only Accounts says it: a chip is drawn for an account with bookings.
        public let bookings: Bool?
        public var shown: Bool
    }

    public struct Accounts: Decodable, Sendable, Equatable {
        public var accounts: [Account]
        /// The year the range picker's years start at.
        public let since: Int
    }

    public struct Series: Decodable, Sendable, Equatable {
        public struct Point: Decodable, Sendable, Equatable {
            public let period: String, cents: Int
            public init(period: String, cents: Int) { (self.period, self.cents) = (period, cents) }
            public init(from decoder: any Decoder) throws {
                var pair = try decoder.unkeyedContainer()
                (period, cents) = (try pair.decode(String.self), try pair.decode(Int.self))
            }
        }
        public struct Line: Decodable, Sendable, Equatable {
            public let key: String
            public let name: String?
            public let account: Int?
            public let currency: String
            public let points: [Point]
            /// First and last day of each stretch no statement covers.
            public let gaps: [[String]]?
        }
        public let from: String, to: String
        public let lines: [Line]
        /// The charts are in euro, as on the web.
        public var euro: [Line] { lines.filter { $0.currency == "EUR" } }
    }

    public struct Need: Decodable, Sendable, Equatable, Identifiable {
        public let id: String, text: String
        /// The page it is about (2.35.0): relative to HMFin's root, or `/...` for one of HMC's.
        public let url: String?

        /// Its address under HMFin's `base`; nil for none, and for one that leaves this HMC.
        public func page(under base: URL) -> URL? {
            guard let url, !url.isEmpty else { return nil }
            let root = base.absoluteString.hasSuffix("/") ? base : URL(string: base.absoluteString + "/")
            guard let page = URL(string: url, relativeTo: root)?.absoluteURL,
                  page.scheme == base.scheme, page.host() == base.host(), page.port == base.port else { return nil }
            return page
        }
        /// Statements are a fold of the native Investments.
        public var opensInvestments: Bool { url?.split(separator: "#").first == "portfolio" }
    }

    /// Which months the accepted statements cover, for every account that holds data (2.35.0).
    public struct Completeness: Decodable, Sendable, Equatable {
        public struct Row: Decodable, Sendable, Equatable, Identifiable {
            public let id: Int
            public let short: String, label: String, role: String
            public let years: [Int]
            public let months: [String: String]

            /// A month outside the account's first to this one is not counted.
            public func word(_ month: Month) -> Word {
                switch months[month.iso] { case "ok": .complete; case "gap": .missing; default: .notCounted }
            }
            public var roleWord: Word? {
                switch role { case "spending": .roleSpending; case "credit": .roleCredit; case "investment": .roleInvestment; default: nil }
            }
        }
        public let accounts: [Row]
        /// Months with a day no statement covers, over all accounts.
        public let missing: Int
    }

    public struct Depot: Decodable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let short: String?, name: String, kind: String?
    }

    public struct Security: Decodable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let isin: String?, name: String
        public init(id: Int, isin: String?, name: String) { (self.id, self.isin, self.name) = (id, isin, name) }
        public var title: String { name + (isin.map { $0.isEmpty ? "" : " (" + $0 + ")" } ?? "") }
    }

    public struct Portfolio: Decodable, Sendable, Equatable {
        public struct Holding: Decodable, Sendable, Equatable {
            public let account_id: Int
            public let account: String?
            public let security: Int
            public let isin: String?
            public let name: String
            public let currency: String
            public let quantity_micro: Int
            public let price_e4: Int?
            public let price_on: String?
            public let price_source: String?
            public let value_cents: Int?
            public let unrealised_cents: Int?
        }
        public struct Award: Decodable, Sendable, Equatable {
            public let name: String
            public let account_id: Int?
            public let account: String
            public let quantity_micro: Int
            public let vests_on: String?
            public let value_cents: Int?
        }
        public struct Statement: Decodable, Sendable, Equatable {
            public let document_id: Int
            public let account_id: Int?
            public let name: String
            public let from: String?
            public let to: String
            public let opening_micro: Int, in_micro: Int, out_micro: Int, closing_micro: Int
            public let ok: Bool
        }
        public struct Year: Decodable, Sendable, Equatable {
            public let year: String, currency: String
            public let realised: Int, dividends: Int, interest: Int, tax: Int
        }
        public let holdings: [Holding]
        public let years: [Year]
        public let value_cents: Int, cost_cents: Int
        public let unpriced: [String]
        public let awards: [Award]
        public let statements: [Statement]
        /// A share sold in full keeps its trades and is no longer held.
        public var held: [Holding] { holdings.filter { $0.quantity_micro != 0 } }
    }

    public struct Trade: Decodable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let kind: String
        public let name: String
        public let on_date: String
        public let quantity_micro: Int
        public let amount_cents: Int
        /// The paper the trade was read from; only one typed in can be removed.
        public let document_id: Int?
    }

    public struct Fetch: Decodable, Sendable, Equatable {
        public struct Priced: Decodable, Sendable, Equatable { public let on_date: String }
        public struct Venue: Decodable, Sendable, Equatable { public let venue: String; public let error: String? }
        public struct Report: Decodable, Sendable, Equatable {
            public let at: Double
            public let held: Int
            public let priced: [Priced]
            public let venues: [Venue]
        }
        public let running: Bool
        public let last: Report?

        public func note(in lang: String) -> String? {
            guard let last else { return nil }
            let when = EuropeanFormat.string(Date(timeIntervalSince1970: last.at), .dateTime)
            var text = Word.fetchNote.text(in: lang, ["when": when, "priced": String(last.priced.count), "held": String(last.held)])
            if let day = last.priced.map(\.on_date).max().flatMap(Day.init(_:)) { text += Word.fetchDay.text(in: lang, ["day": day.text]) }
            let bad = last.venues.filter { !($0.error ?? "").isEmpty }.map(\.venue)
            return text + (bad.isEmpty ? "." : Word.fetchBad.text(in: lang, ["venues": bad.joined(separator: ", ")]))
        }
    }

    // MARK: figures

    /// Units are kept in millionths: `12.5`, without trailing zeros.
    public static func units(_ micro: Int, locale: Locale = .current) -> String {
        (Decimal(micro) / 1_000_000).formatted(.number.precision(.fractionLength(0...6)).locale(locale))
    }

    /// HMFin displays monetary figures with the same grouping and decimals in every language.
    public static let displayLocale = Locale(identifier: "de_DE")

    public static func money(_ cents: Int, _ currency: String = "EUR", plus: Bool = false, locale: Locale = displayLocale) -> String {
        let style = Decimal.FormatStyle.Currency(code: currency, locale: locale).precision(.fractionLength(2))
        return (Decimal(cents) / 100).formatted(plus ? style.sign(strategy: .always(showZero: false)) : style)
    }

    /// A price per unit has two to four decimals.
    public static func price(_ e4: Int, _ currency: String = "EUR", locale: Locale = displayLocale) -> String {
        (Decimal(e4) / 10_000).formatted(.currency(code: currency).precision(.fractionLength(2...4)).locale(locale))
    }

    /// Whole euros beside a gridline.
    public static func axis(_ cents: Int, locale: Locale = displayLocale) -> String {
        (cents / 100).formatted(.number.locale(locale))
    }

    /// A number typed "1500", "1.500,00" or "1500.00", as HMFin's own forms read it; nil for anything else.
    public static func number(_ typed: String) -> Decimal? {
        var text = typed.filter { !$0.isWhitespace }
        if text.contains(",") { text = text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        guard text.wholeMatch(of: /[0-9]{1,12}(\.[0-9]{0,6})?/) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Euros typed in a form, as cents; nil when they have more than two decimals.
    public static func cents(_ typed: String) -> Int? {
        guard let value = number(typed) else { return nil }
        let cents = value * 100
        let whole = NSDecimalNumber(decimal: cents).intValue
        return Decimal(whole) == cents ? whole : nil
    }

    /// Twelve characters with their check digit (ISO 6166).
    public static func validISIN(_ isin: String) -> Bool {
        guard isin.wholeMatch(of: /[A-Z]{2}[A-Z0-9]{9}[0-9]/) != nil else { return false }
        let digits = isin.flatMap { c in String(c.wholeNumberValue ?? Int(c.asciiValue! - 55)) }.compactMap(\.wholeNumberValue)
        let sum = digits.reversed().enumerated().reduce(0) { total, digit in
            let v = digit.offset % 2 == 1 ? digit.element * 2 : digit.element
            return total + v / 10 + v % 10
        }
        return sum % 10 == 0
    }
}

// MARK: charts

extension Finance {
    /// About three round gridlines in cents across `lo...hi`, zero among them when the range crosses it.
    public static func ticks(_ lo: Int, _ hi: Int) -> [Int] {
        let span = max(hi - lo, 100)
        var step = 1
        while step * 10 <= span / 3 { step *= 10 }
        if let k = [1, 2, 5, 10].first(where: { Double(span) / Double(step * $0) <= 4 }) { step *= k }
        let first = Int((Double(lo) / Double(step)).rounded(.up)) * step
        return first <= hi ? Array(stride(from: first, through: hi, by: step)) : []
    }

    /// The time axis under a line: every third month up to a year; then January as its year with the
    /// quarters (to two years) or July (to three) between; then years alone.
    public static func marks(_ months: [Month], in lang: String) -> [(month: Month, label: String)] {
        let n = months.count
        if n <= 12 { return stride(from: 0, to: n, by: 3).map { (months[$0], months[$0].short(in: lang)) } }
        let between = n <= 24 ? [4, 7, 10] : n <= 36 ? [7] : []
        let step = (n + 131) / 132
        return months.compactMap { m in
            if m.month == 1 && m.year % step == 0 { return (m, String(m.year)) }
            return between.contains(m.month) ? (m, m.short(in: lang)) : nil
        }
    }

    /// Balances or values as steps: a line keeps its level until its next point.
    public struct StepChart: Sendable {
        public struct Line: Sendable {
            public let name: String
            /// Which of the five tones draws it.
            public let tone: Int
            /// Days from the chart's first one.
            public let points: [(day: Int, cents: Int)]
            public let gaps: [ClosedRange<Int>]
            public var last: Int { points.last?.cents ?? 0 }

            public func value(at day: Int) -> Int? { points.last { $0.day <= day }?.cents }
            public func open(at day: Int) -> Bool { gaps.contains { $0.contains(day) } }

            /// The drawn pieces: dotted where a step touches days no statement covers.
            public func runs(to days: Int) -> [(dotted: Bool, points: [(day: Int, cents: Int)])] {
                var runs: [(dotted: Bool, points: [(day: Int, cents: Int)])] = []
                for (i, p) in points.enumerated() {
                    let next = i + 1 < points.count ? points[i + 1] : nil
                    let end = next?.day ?? days
                    let dotted = gaps.contains { $0.lowerBound <= end && p.day <= $0.upperBound }
                    if runs.last?.dotted != dotted { runs.append((dotted, [p])) }
                    runs[runs.count - 1].points.append((end, p.cents))
                    if let next { runs[runs.count - 1].points.append(next) }
                }
                return runs
            }
        }

        public let from: Day
        public let days: Int
        public let lo: Int, hi: Int
        public let ticks: [Int]
        public let marks: [(day: Int, label: String)]
        /// Where a year starts, once the range is longer than one.
        public let years: [Int]
        public let lines: [Line]
        public var dotted: Bool { lines.contains { $0.runs(to: days).contains(where: \.dotted) } }

        /// nil when no account has a figure in the range.
        public init?(_ series: Series, names: [Int: String] = [:], in lang: String) {
            let drawn = series.euro.filter { !$0.points.isEmpty }
            guard !drawn.isEmpty, let start = Day(series.from), let end = Day(series.to) else { return nil }
            from = start
            days = max(end.number - start.number, 1)
            lines = drawn.enumerated().map { i, l in
                Line(name: l.account.flatMap { names[$0] } ?? l.name ?? l.key, tone: i % 5,
                     points: l.points.compactMap { p in Day(p.period).map { ($0.number - start.number, p.cents) } },
                     gaps: (l.gaps ?? []).compactMap { g in
                         guard g.count == 2, let a = Day(g[0]), let z = Day(g[1]), a <= z else { return nil }
                         return a.number - start.number ... z.number - start.number
                     })
            }
            let values = drawn.flatMap { $0.points.map(\.cents) }
            lo = min(values.min() ?? 0, 0)
            let top = max(values.max() ?? 0, 0)
            hi = top > lo ? top : lo + 100
            ticks = Finance.ticks(lo, hi)
            let found = Finance.marks(Month(start).through(Month(end)), in: lang)
            marks = found.map { ($0.month.first.number - start.number, $0.label) }
            years = end.number - start.number > 366
                ? found.filter { $0.month.month == 1 && $0.month.first > start }.map { $0.month.first.number - start.number } : []
        }
    }

    /// Money in and out as pairs of bars: a month each up to two years, a quarter up to five, a year beyond.
    public struct FlowChart: Sendable {
        public enum Grain: Sendable { case month, quarter, year }
        public struct Bar: Sendable {
            public let name: String
            /// Empty where a label would crowd the next.
            public let axis: String
            public let from: Month, to: Month
            public let moneyIn: Int, moneyOut: Int
            public var left: Int { moneyIn - moneyOut }
        }
        public let grain: Grain
        public let bars: [Bar]
        public let top: Int

        /// `peak` is the monthly scale (`FlowChart.peak`): a month keeps its height whichever range is shown.
        /// nil when nothing was booked.
        public init?(_ series: Series, months: [Month], peak: Int, in lang: String) {
            guard !months.isEmpty else { return nil }
            let n = months.count
            let grain: Grain = n <= 24 ? .month : n <= 60 ? .quarter : .year
            var sums: [String: [Month: Int]] = [:]
            for l in series.euro {
                for p in l.points { if let m = Month(p.period) { sums[l.key, default: [:]][m, default: 0] += p.cents } }
            }
            var groups: [[Month]] = []
            for m in months {
                if let last = groups.last?.last,
                   grain == .quarter && last.year == m.year && (last.month - 1) / 3 == (m.month - 1) / 3
                    || grain == .year && last.year == m.year { groups[groups.count - 1].append(m) } else { groups.append([m]) }
            }
            let step = (groups.count + 10) / 11
            bars = groups.enumerated().map { i, group in
                let m = group[0]
                let name: String, axis: String
                switch grain {
                case .month:
                    name = m.title(in: lang)
                    axis = n <= 12 ? m.short(in: lang) : m.month == 1 ? String(m.year) : m.month % 3 == 1 ? m.short(in: lang) : ""
                case .quarter:
                    name = Word.quarterOf.text(in: lang, ["q": String((m.month + 2) / 3), "y": String(m.year)])
                    axis = m.month <= 3 ? String(m.year) : ""
                case .year:
                    name = String(m.year)
                    axis = i % step == 0 ? String(m.year) : ""
                }
                let total = { (key: String) in group.reduce(0) { $0 + (sums[key]?[$1] ?? 0) } }
                return Bar(name: name, axis: axis, from: m, to: group[group.count - 1], moneyIn: total("in"), moneyOut: -total("out"))
            }
            self.grain = grain
            let largest = bars.flatMap { [$0.moneyIn, $0.moneyOut] }.max() ?? 0
            guard largest > 0 else { return nil }
            top = grain == .month ? max(largest, peak) : largest
        }

        /// The largest month in or out of every month booked, rounded up to half a gridline.
        public static func peak(_ all: Series) -> Int {
            let top = all.euro.flatMap { $0.points.map { abs($0.cents) } }.max() ?? 0
            guard top > 0 else { return 0 }
            let ticks = Finance.ticks(0, top)
            let step = max((ticks.count > 1 ? ticks[1] : top) / 2, 1)
            return (top + step - 1) / step * step
        }
    }

    public struct Group: Sendable, Equatable, Identifiable {
        public let id: String, name: String
        public let cents: Int
        public let tone: Int
    }

    /// Money out over the range per budget group, largest first.
    public static func groups(_ series: Series) -> [Group] {
        series.euro.map { l in (l, -l.points.reduce(0) { $0 + $1.cents }) }.filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }.enumerated()
            .map { i, one in Group(id: one.0.key, name: one.0.name ?? one.0.key, cents: one.1, tone: i % 5) }
    }
}

// MARK: requests

extension AppClient {
    public enum FinancePage: String, Sendable { case accounts = "api/trends/accounts", investments = "api/invest/accounts" }
    public enum FinanceSeries: String, Sendable { case balance, cashflow, group, value }

    /// The chips of a page and the first year of its range. 404 on Investments is an HMFin before 2.34.0.
    public func financeAccounts(_ page: FinancePage) async throws(HMError) -> Finance.Accounts {
        try HTTP.decode(Finance.Accounts.self, try await send("GET", page.rawValue).1)
    }

    /// Shows an account on a page or leaves it out, for this person, on the phone and the web.
    public func financeShow(_ page: FinancePage, _ id: Int, _ shown: Bool) async throws(HMError) -> Bool {
        struct Row: Decodable { let shown: Bool }
        return try HTTP.decode(Row.self, try await send("PUT", page.rawValue + "/" + String(id), body: ["shown": .bool(shown)]).1).shown
    }

    /// `accounts` is always sent: an empty set asks for none, and leaving it out would ask for all.
    static func accountList(_ ids: [Int]) -> String { ids.sorted().map(String.init).joined(separator: ",") }

    public func financeSeries(_ name: FinanceSeries, from: Finance.Day, to: Finance.Day, accounts: [Int]) async throws(HMError) -> Finance.Series {
        try HTTP.decode(Finance.Series.self, try await send("GET", "api/series/" + name.rawValue,
            query: ["from": from.iso, "to": to.iso, "accounts": Self.accountList(accounts)]).1)
    }

    /// What Accounts lists as "Needs a look".
    public func financeNeeds() async throws(HMError) -> [Finance.Need] {
        struct Body: Decodable { let items: [Finance.Need] }
        return try HTTP.decode(Body.self, try await send("GET", "api/attention").1).items
    }

    /// The Data completeness fold; nil from an HMFin before 2.35.0, which has no such route.
    public func financeCompleteness() async throws(HMError) -> Finance.Completeness? {
        do throws(HMError) { return try HTTP.decode(Finance.Completeness.self, try await send("GET", "api/trends/completeness").1) } catch {
            if case .http(404, _) = error { return nil }
            throw error
        }
    }

    /// The depots a trade can be added to, whatever the chips leave out.
    public func financeDepots() async throws(HMError) -> [Finance.Depot] {
        struct Body: Decodable { let accounts: [Finance.Depot] }
        return try HTTP.decode(Body.self, try await send("GET", "api/accounts").1).accounts.filter { $0.kind == "depot" }
    }

    /// Every share known, in HMFin's order, to pick one a price is typed for.
    public func financeSecurities() async throws(HMError) -> [Finance.Security] {
        struct Body: Decodable { let securities: [Finance.Security] }
        return try HTTP.decode(Body.self, try await send("GET", "api/portfolio/securities").1).securities
    }

    /// The bookings behind a bar or a group. The list declares only its month's filters; these three are
    /// HMFin's own (2.34.0), so they are asked for by name and always live.
    public func financeBookings(_ entity: ViewEntity, from: Finance.Month, to: Finance.Month, accounts: [Int], way: String,
                                group: String? = nil, after: String? = nil) async throws(HMError) -> ItemPage {
        var query = ["from": from.iso, "to": to.iso, "accounts": Self.accountList(accounts), "way": way]
        query["group"] = group
        query["after"] = after
        return try HTTP.decode(ItemPage.self, try await send("GET", entity.list.path, query: query).1)
    }

    public func portfolio(accounts: [Int]) async throws(HMError) -> Finance.Portfolio {
        try HTTP.decode(Finance.Portfolio.self, try await send("GET", "api/portfolio", query: ["accounts": Self.accountList(accounts)]).1)
    }

    public func portfolioTrades(accounts: [Int]) async throws(HMError) -> [Finance.Trade] {
        struct Body: Decodable { let trades: [Finance.Trade] }
        return try HTTP.decode(Body.self, try await send("GET", "api/portfolio/trades", query: ["accounts": Self.accountList(accounts)]).1).trades
    }

    public func addTrade(_ body: [String: JSONValue]) async throws(HMError) { _ = try await send("POST", "api/portfolio/trades", body: body) }
    public func removeTrade(_ id: Int) async throws(HMError) { _ = try await send("DELETE", "api/portfolio/trades/" + String(id)) }
    public func addPrice(security: Int, on day: Finance.Day, price: String) async throws(HMError) {
        _ = try await send("POST", "api/portfolio/prices",
                           body: ["security": .number(Double(security)), "on_date": .string(day.iso), "price": .string(price)])
    }

    public func priceFetch(start: Bool = false) async throws(HMError) -> Finance.Fetch {
        try HTTP.decode(Finance.Fetch.self, try await send(start ? "POST" : "GET", "api/portfolio/prices/fetch").1)
    }
}
