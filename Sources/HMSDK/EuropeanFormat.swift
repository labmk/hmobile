import Foundation

/// Display policy, independent of the device's region and 12-hour preference (#121).
/// Wire timestamps remain ISO 8601. locale-check: formatter
public enum EuropeanFormat {
    public enum Style: String, Sendable {
        case date = "dd.MM.yyyy", time = "HH:mm", dateTime = "dd.MM.yyyy HH:mm"
        case longDate = "d MMMM yyyy", longDateTime = "d MMMM yyyy HH:mm"
        case month = "MMMM yyyy", shortMonth = "MMM yyyy", day = "d"
        case dayLongMonth = "d MMMM", dayMonth = "d MMM", dayMonthYear = "d MMM yyyy"
        case weekdayDate = "EEEE d MMMM", weekdayShortDate = "EEEE d MMM"
        case weekday = "EEE", narrowWeekday = "EEEEE"
    }

    /// Keep language for month/day names, force the formatting region and hour cycle.
    public static func locale(_ source: Locale = AppLanguage.locale) -> Locale {
        let language = source.language.languageCode?.identifier ?? "en"
        let region = language == "en" ? "GB" : language == "ru" ? "RU" : "DE"
        return Locale(identifier: "\(language)_\(region)@hours=h23")
    }

    public static func calendar(timeZone: TimeZone = .current, locale: Locale = AppLanguage.locale) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Self.locale(locale)
        c.timeZone = timeZone
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }

    public static func string(_ date: Date, _ style: Style, locale: Locale = AppLanguage.locale,
                              timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        // POSIX keeps numeric patterns immune to the user's 12-hour override.
        f.locale = [.date, .time, .dateTime, .day].contains(style)
            ? Locale(identifier: "en_US_POSIX") : Self.locale(locale)
        f.calendar = calendar(timeZone: timeZone, locale: locale)
        f.timeZone = timeZone
        f.dateFormat = pattern(style, locale)
        return f.string(from: date)
    }

    /// German writes the day as an ordinal and a comma after the weekday: "Sonntag, 27. Dezember".
    private static func pattern(_ style: Style, _ locale: Locale) -> String {
        guard locale.language.languageCode?.identifier == "de" else { return style.rawValue }
        return style.rawValue.replacingOccurrences(of: "d MMM", with: "d. MMM")
            .replacingOccurrences(of: "EEEE d", with: "EEEE, d")
    }
}
