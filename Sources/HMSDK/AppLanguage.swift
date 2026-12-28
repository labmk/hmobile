import Foundation
import os

/// The language of the app's own words and dates: the household's (hmobile#518), not the phone's,
/// because the servers' labels on the same page come in the household language. Until one is known
/// (before the first sign-in) it is the phone's. A language the app has no words in shows English.
///
/// SwiftUI literals (`Text("…")`) follow the environment's locale; everything that needs a `String`
/// goes through `translated`, which reads the same language. The words are in
/// App/Common/Localizable.xcstrings (scripts/language-check keeps it complete).
public enum AppLanguage {
    public static let shipped = ["en", "de", "ru"]
    private static let chosen = OSAllocatedUnfairLock<String?>(initialState: nil)

    public static var code: String {
        code(household: chosen.withLock { $0 }, phone: Locale.current.language.languageCode?.identifier)
    }
    static func code(household: String?, phone: String?) -> String {
        let wanted = household ?? phone ?? "en"
        return shipped.contains(wanted) ? wanted : "en"
    }
    public static var locale: Locale { Locale(identifier: code) }

    /// nil returns to the phone's language.
    public static func use(_ language: String?) {
        let two = read(language)
        chosen.withLock { $0 = two }
    }
    /// "de" from "de" or "de-DE"; nil from nothing.
    static func read(_ language: String?) -> String? {
        let two = language.map { String($0.prefix(2)).lowercased() }
        return two?.count == 2 ? two : nil
    }

    /// A label inside a sentence: lower case, but not in German, where a noun keeps its capital.
    public static func midSentence(_ label: String) -> String { code == "de" ? label : label.lowercased() }

    /// The words of one language. An extension has its own copy, so `main` is right there too; a
    /// test bundle has none and reads the English key.
    static func words(_ code: String) -> Bundle {
        Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }
}

/// The app's own words in the household language.
public func translated(_ words: String.LocalizationValue) -> String {
    let code = AppLanguage.code
    return String(localized: words, bundle: AppLanguage.words(code), locale: Locale(identifier: code))
}
