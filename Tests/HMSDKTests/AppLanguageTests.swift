import Foundation
import Testing
@testable import HMSDK

/// The app speaks the household's language (hmobile#518). Pure functions only: the chosen language
/// is one per process, and tests run side by side.
@Suite struct AppLanguageTests {
    @Test func theHouseholdWinsOverThePhone() {
        #expect(AppLanguage.code(household: "de", phone: "en") == "de")
        #expect(AppLanguage.code(household: nil, phone: "ru") == "ru")
        #expect(AppLanguage.code(household: nil, phone: nil) == "en")
    }

    @Test func aLanguageWithoutWordsIsEnglish() {
        #expect(AppLanguage.code(household: "fr", phone: "de") == "en")
    }

    @Test func aRegionIsLeftOut() {
        #expect(AppLanguage.read("de-DE") == "de")
        #expect(AppLanguage.read("RU") == "ru")
        #expect(AppLanguage.read("") == nil)
        #expect(AppLanguage.read(nil) == nil)
    }

    @Test func aTextWithoutWordsReadsItsEnglishKey() {
        #expect(translated("Saved") == "Saved")
    }

    @Test func datesFollowTheLanguage() throws {
        let day = try #require(EuropeanFormat.calendar().date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 15)))
        #expect(EuropeanFormat.string(day, .dayMonth, locale: Locale(identifier: "en")) == "7 Dec")
        #expect(EuropeanFormat.string(day, .dayMonth, locale: Locale(identifier: "de")).hasPrefix("7. Dez"))
        #expect(EuropeanFormat.string(day, .dayMonth, locale: Locale(identifier: "ru")).hasPrefix("7 дек"))
    }
}
