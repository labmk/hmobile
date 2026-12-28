import Foundation
import Testing
@testable import HMSDK

struct EuropeanFormatTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private var date: Date { ISO8601DateFormatter().date(from: "2026-10-25T14:05:00Z")! }

    @Test func usDeviceStillUsesEuropeanDateAndTime() {
        for locale in ["en_US", "de_DE", "ru_RU", "ar_SA"] {
            let l = Locale(identifier: locale)
            #expect(EuropeanFormat.string(date, .date, locale: l, timeZone: utc) == "25.10.2026")
            #expect(EuropeanFormat.string(date, .time, locale: l, timeZone: utc) == "14:05")
            #expect(EuropeanFormat.string(date, .dateTime, locale: l, timeZone: utc) == "25.10.2026 14:05")
        }
        #expect(EuropeanFormat.string(date, .longDate, locale: Locale(identifier: "en_US"), timeZone: utc) == "25 October 2026")
        #expect(EuropeanFormat.string(date, .longDateTime, locale: Locale(identifier: "en_US"), timeZone: utc) == "25 October 2026 14:05")
    }

    @Test func languageAndTimeZoneSurvive() {
        #expect(EuropeanFormat.string(date, .month, locale: Locale(identifier: "de_US"), timeZone: utc) == "Oktober 2026")
        #expect(EuropeanFormat.string(date, .time, timeZone: TimeZone(identifier: "Europe/Berlin")!) == "15:05")
        let midnight = ISO8601DateFormatter().date(from: "2026-10-26T00:05:00Z")!
        #expect(EuropeanFormat.string(midnight, .time, timeZone: utc) == "00:05")
    }

    @Test func weekStartsOnMondayWithISOWeekNumbers() {
        let c = EuropeanFormat.calendar(timeZone: utc, locale: Locale(identifier: "en_US"))
        #expect(c.firstWeekday == 2)
        #expect(c.minimumDaysInFirstWeek == 4)
        let start = c.dateInterval(of: .weekOfYear, for: date)!.start
        #expect(EuropeanFormat.string(start, .date, timeZone: utc) == "19.10.2026")
        #expect(EuropeanFormat.locale(Locale(identifier: "en_US")).hourCycle == .zeroToTwentyThree)
    }
}
