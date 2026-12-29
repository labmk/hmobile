import Foundation
import Testing
@testable import HMSDK

/// HMFin's Accounts and Investments. The expected ticks, labels and scales are what hmfin/web.py
/// 2.34.0 gives for the same input; every account and amount is invented.
@Suite struct FinanceTests {
    typealias Month = Finance.Month
    typealias Day = Finance.Day
    static let now = Month(year: 2026, month: 12)

    static func months(_ start: String, _ n: Int) -> [Month] { let m = Month(start)!; return m.through(m.adding(n - 1)) }
    static func series(_ json: String) throws -> Finance.Series { try JSONDecoder().decode(Finance.Series.self, from: Data(json.utf8)) }

    @Test func daysCount() {
        #expect(Day("1970-01-01")?.number == 0)
        #expect(Day("2024-03-01")!.number - Day("2024-02-28")!.number == 2)
        #expect(Day("2026-12-24")?.text == "24.12.2026")
        for number in stride(from: -40_000, through: 40_000, by: 37) { #expect(Day(Day(number: number).iso)?.number == number) }
        #expect(Day("2026-13-01") == nil); #expect(Day("x") == nil)
        #expect(Month("2024-02")?.last.iso == "2024-02-29")
        #expect(Month(year: 2026, month: 1).adding(-1).iso == "2025-12")
    }

    @Test func rangesAndTheirNames() throws {
        let year = Finance.Range(.months12, now: Self.now)
        #expect(year.lo.iso == "2026-01"); #expect(year.label(in: "en") == "Last 12 months"); #expect(year.label(in: "de") == "Letzte 12 Monate")
        // Moved, it is pinned; back again it is a preset once more.
        let before = year.moved(-1, now: Self.now)
        #expect(before.lo.iso == "2025-01"); #expect(before.hi.iso == "2025-12"); #expect(before.preset == .lastYear)
        #expect(before.moved(1, now: Self.now) == Finance.Range(Month("2026-01")!, Self.now, now: Self.now))
        let pinned = try #require(Finance.Range(Month("2025-05")!, Month("2025-02")!, now: Self.now))
        #expect(pinned.lo.iso == "2025-02"); #expect(pinned.preset == nil)
        #expect(pinned.label(in: "en") == "February 2025 to May 2025"); #expect(pinned.label(in: "de") == "Februar 2025 bis Mai 2025")
        #expect(pinned.moved(1, now: Self.now).lo.iso == "2025-06")
        #expect(Finance.Range(.month, now: Self.now).label(in: "en") == "December 2026")
        #expect(Finance.Range(Month("1997-01")!, Self.now, now: Self.now) != nil)
        #expect(Finance.Range(Month("1996-12")!, Self.now, now: Self.now) == nil)
        let today = Day("2026-12-24")!
        #expect(Finance.Range(.year, now: Self.now).days(today: today).to == today)
        #expect(Finance.Range(.lastYear, now: Self.now).days(today: today).to.iso == "2025-12-31")
        let ahead = Finance.Range(Month("2027-02")!, Month("2027-03")!, now: Self.now)!.days(today: today)
        #expect(ahead.from == ahead.to)
    }

    @Test func gridlinesMatchTheWeb() {
        #expect(Finance.ticks(0, 0) == [0])
        #expect(Finance.ticks(0, 123_456) == [0, 50_000, 100_000])
        #expect(Finance.ticks(-50_000, 250_000) == [0, 100_000, 200_000])
        #expect(Finance.ticks(-1_234_567, 0) == [-1_000_000, -500_000, 0])
        #expect(Finance.ticks(0, 1_000_000) == [0, 500_000, 1_000_000])
        #expect(Finance.ticks(0, 300) == [0, 100, 200, 300])
        #expect(Finance.ticks(-7, 8_000_000) == [0, 5_000_000])
    }

    @Test func timeAxisMatchesTheWeb() {
        func marks(_ start: String, _ n: Int) -> [String] { Finance.marks(Self.months(start, n), in: "en").map { $0.month.iso + ":" + $0.label } }
        #expect(marks("2026-01", 12) == ["2026-01:Jan", "2026-04:Apr", "2026-07:Jul", "2026-10:Oct"])
        #expect(marks("2025-03", 15) == ["2025-04:Apr", "2025-07:Jul", "2025-10:Oct", "2026-01:2026", "2026-04:Apr"])
        #expect(marks("2024-02", 30) == ["2024-07:Jul", "2025-01:2025", "2025-07:Jul", "2026-01:2026", "2026-07:Jul"])
        #expect(marks("2023-02", 37) == ["2024-01:2024", "2025-01:2025", "2026-01:2026"])
        #expect(marks("2000-05", 300).map { $0.suffix(4) } == ["2001", "2004", "2007", "2010", "2013", "2016", "2019", "2022", "2025"])
    }

    @Test func barsMatchTheWeb() throws {
        func bars(_ start: String, _ n: Int) throws -> Finance.FlowChart {
            let span = Self.months(start, n)
            let points = span.map { "[\"\($0.iso)\", 100]" }.joined(separator: ",")
            let s = try Self.series("{\"from\":\"\(start)-01\",\"to\":\"x\",\"lines\":[{\"key\":\"in\",\"currency\":\"EUR\",\"points\":[\(points)]}]}")
            return try #require(Finance.FlowChart(s, months: span, peak: 0, in: "en"))
        }
        let month = try bars("2025-03", 15)
        #expect(month.grain == .month); #expect(month.bars.map(\.axis).filter { !$0.isEmpty } == ["Apr", "Jul", "Oct", "2026", "Apr"])
        let quarter = try bars("2024-02", 30)
        #expect(quarter.grain == .quarter); #expect(quarter.bars.count == 11)
        #expect(quarter.bars.first?.name == "Q1 2024"); #expect(quarter.bars.last?.name == "Q3 2026")
        #expect(quarter.bars.first?.moneyIn == 200); #expect(quarter.bars[1].moneyIn == 300); #expect(quarter.bars[1].from.iso == "2024-04")
        #expect(quarter.bars.map(\.axis) == ["2024", "", "", "", "2025", "", "", "", "2026", "", ""])
        let year = try bars("1997-01", 360)
        #expect(year.grain == .year); #expect(year.bars.count == 30)
        #expect(year.bars.map(\.axis).filter { !$0.isEmpty } == ["1997", "2000", "2003", "2006", "2009", "2012", "2015", "2018", "2021", "2024"])
    }

    @Test func monthlyScaleIsTheLargestMonthEver() throws {
        func peak(_ cents: Int) throws -> Int { Finance.FlowChart.peak(try Self.series("{\"from\":\"a\",\"to\":\"b\",\"lines\":[{\"key\":\"out\",\"currency\":\"EUR\",\"points\":[[\"2026-01\", \(-cents)]]}]}")) }
        #expect(try peak(123_456) == 125_000); #expect(try peak(99) == 100); #expect(try peak(800_000) == 800_000); #expect(try peak(1_000_001) == 1_250_000)
        let flow = try Self.series("""
        {"series":"cashflow","grain":"month","from":"2026-11-01","to":"2026-12-24","lines":[
         {"key":"in","currency":"EUR","points":[["2026-11",250000],["2026-12",0]]},
         {"key":"out","currency":"EUR","points":[["2026-11",-90000],["2026-12",-30050]]},
         {"key":"in","currency":"USD","points":[["2026-11",99999900]]}]}
        """)
        let chart = try #require(Finance.FlowChart(flow, months: Self.months("2026-11", 2), peak: 400_000, in: "de"))
        #expect(chart.top == 400_000)
        #expect(chart.bars.map(\.name) == ["November 2026", "Dezember 2026"])
        #expect(chart.bars[0].left == 160_000); #expect(chart.bars[1].moneyOut == 30_050); #expect(chart.bars[1].left == -30_050)
        #expect(Finance.FlowChart(try Self.series("{\"from\":\"a\",\"to\":\"b\",\"lines\":[]}"), months: Self.months("2026-11", 2), peak: 9, in: "en") == nil)
    }

    @Test func balanceStepsAndGaps() throws {
        let s = try Self.series("""
        {"series":"balance","grain":"day","from":"2026-01-01","to":"2026-01-31","lines":[
         {"key":"Invented Bank","name":"Bank ..12","account":4,"currency":"EUR","points":[["2026-01-01",10000],["2026-01-11",-5000],["2026-01-21",20000]],
          "gaps":[["2026-01-12","2026-01-20"]]},
         {"key":"Dollar","account":5,"currency":"USD","points":[["2026-01-01",1]],"gaps":[]},
         {"key":"Late","account":6,"currency":"EUR","points":[["2026-01-15",0]],"gaps":[]}]}
        """)
        let c = try #require(Finance.StepChart(s, in: "en"))
        #expect(c.lines.map(\.name) == ["Bank ..12", "Late"]); #expect(c.days == 30); #expect(c.lo == -5000); #expect(c.hi == 20000)
        let bank = c.lines[0]
        #expect(bank.value(at: 9) == 10000); #expect(bank.value(at: 10) == -5000); #expect(bank.value(at: 30) == 20000)
        #expect(!bank.open(at: 10)); #expect(bank.open(at: 11)); #expect(bank.open(at: 19)); #expect(!bank.open(at: 20))
        // Before its first figure a line has no value, which is not zero.
        #expect(c.lines[1].value(at: 3) == nil); #expect(c.lines[1].value(at: 14) == 0)
        let runs = bank.runs(to: c.days)
        #expect(runs.map(\.dotted) == [false, true, false]); #expect(c.dotted)
        #expect(runs[0].points.map(\.cents) == [10000, 10000, -5000]); #expect(runs[2].points.last?.day == 30)
        #expect(c.marks.map(\.label) == ["Jan"]); #expect(c.years.isEmpty)
    }

    @Test func groupsLargestFirst() throws {
        let s = try Self.series("""
        {"from":"a","to":"b","lines":[{"key":"home","name":"Wohnen","currency":"EUR","points":[["2026-01",-100],["2026-02",-50]]},
         {"key":"food","name":"Essen","currency":"EUR","points":[["2026-01",-900]]},{"key":"back","currency":"EUR","points":[["2026-01",70]]}]}
        """)
        #expect(Finance.groups(s).map(\.name) == ["Essen", "Wohnen"]); #expect(Finance.groups(s).map(\.cents) == [900, 150])
    }

    @Test func typedFigures() {
        #expect(Finance.cents("1500") == 150_000); #expect(Finance.cents("1.500,00") == 150_000); #expect(Finance.cents("1500.5") == 150_050)
        // One dot is a decimal point, as in HMFin's own forms.
        #expect(Finance.cents("1.500") == 150)
        #expect(Finance.cents("12,345") == nil); #expect(Finance.cents("-3") == nil); #expect(Finance.cents("") == nil); #expect(Finance.cents("abc") == nil)
        #expect(Finance.number("0,000001") == Decimal(string: "0.000001"))
        #expect(Finance.validISIN("US0378331005")); #expect(!Finance.validISIN("US0378331006")); #expect(!Finance.validISIN("US03"))
        let en = Locale(identifier: "en_GB")
        #expect(Finance.units(12_500_000, locale: en) == "12.5"); #expect(Finance.units(3_000_000, locale: en) == "3")
        #expect(Finance.money(-123_456, locale: en) == "-€1,234.56"); #expect(Finance.money(5, plus: true, locale: en) == "+€0.05")
        #expect(Finance.price(1_012_345, locale: en) == "€101.2345"); #expect(Finance.axis(5_000_000, locale: en) == "50,000")
    }

    @Test func moneyUsesTheSameEuropeanFormatAsPlan() {
        #expect(Finance.money(1_011_234) == "10.112,34\u{00a0}€")
        #expect(Finance.money(-662_466).contains("6.624,66\u{00a0}€"))
        #expect(Finance.money(5, plus: true) == "+0,05\u{00a0}€")
        #expect(Finance.price(1_012_345) == "101,2345\u{00a0}€")
        #expect(Finance.axis(5_000_000) == "50.000")
    }

    @Test func completenessPerMonth() throws {
        let c = try JSONDecoder().decode(Finance.Completeness.self, from: Data("""
        {"missing":1,"accounts":[{"id":4,"short":"House","label":"House ..12","role":"spending","years":[2024,2025],"months":{"2024-12":"ok","2025-01":"gap"}}]}
        """.utf8))
        let row = c.accounts[0]
        #expect(row.word(Finance.Month(year: 2024, month: 12)) == .complete); #expect(row.word(Finance.Month(year: 2025, month: 1)) == .missing)
        #expect(row.word(Finance.Month(year: 2024, month: 11)) == .notCounted); #expect(row.roleWord == .roleSpending); #expect(c.missing == 1)
    }

    @Test func needOpensOnlyThisHMC() throws {
        func need(_ url: String?) throws -> Finance.Need {
            try JSONDecoder().decode(Finance.Need.self, from: JSONEncoder().encode(["id": "a", "text": "b", "url": url]))
        }
        let base = try #require(URL(string: "https://hmc.example/hmfin"))
        #expect(try need("documents/7").page(under: base)?.absoluteString == "https://hmc.example/hmfin/documents/7")
        #expect(try need("search?from=2026-01&group=home").page(under: base)?.absoluteString == "https://hmc.example/hmfin/search?from=2026-01&group=home")
        #expect(try need("/_hmc/registry/hmfin/menu/securities").page(under: base)?.absoluteString == "https://hmc.example/_hmc/registry/hmfin/menu/securities")
        #expect(try need("//elsewhere.example/a").page(under: base) == nil); #expect(try need("https://elsewhere.example").page(under: base) == nil)
        #expect(try need("javascript:alert(1)").page(under: base) == nil); #expect(try need(nil).page(under: base) == nil)
        #expect(try need("portfolio#statements").opensInvestments); #expect(try !need("documents/7").opensInvestments)
    }

    @Test func wordsHaveNoOpenPlaces() {
        for word in Finance.Word.allCases { #expect(!word.text(in: "en").isEmpty); #expect(!word.text(in: "de").isEmpty); #expect(!word.text(in: "ru").isEmpty) }
        #expect(Finance.Word.units.text(in: "de", ["qty": "3"]) == "3 Stück")
        #expect(Finance.Word.units.text(in: "ru", ["qty": "3"]) == "3 шт.")
    }
}
