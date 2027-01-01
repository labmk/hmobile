import Foundation
import ImageIO
import UniformTypeIdentifiers

// `custom:hmcards.scan`: HMCards opens on a photo of one card. The app stages the photo, creates a
// `scan` item from it, and draws the card it is, or lists that scan's `match` items when that is not
// certain. Language and variant come filled in and are changed on the result. The server owns recognition, values and every
// sentence about them; this file holds what the phone decides (docs/architecture.md).

public enum CardScan {
    /// The module name after `custom:` in the app's layouts.
    public static let module = "hmcards.scan"

    /// The entity says where a scan stands and is created from one staged photo.
    public static func fits(_ e: ViewEntity) -> Bool {
        e.fields.contains { $0.key == "state" && $0.type == .enum } && create(e) != nil
    }

    /// The entity action that takes the photo, with the form field it goes in.
    public static func create(_ e: ViewEntity) -> (action: ViewAction, field: Setting)? {
        for a in e.entityActions {
            if let f = a.form.first(where: { $0.type == .other("file") }) { return (a, f) }
        }
        return nil
    }

    /// What the page draws for a scan: its state decides, and an unknown one is a plain message.
    public enum Step: Sendable, Equatable { case again, pick, result, message }

    public static func step(_ scan: Item) -> Step {
        switch scan["state"]?.string {
        case "retake": .again
        case "matches", "unsure", "none": .pick
        case "confirmed", "saved": .result
        default: .message
        }
    }

    /// What the scans of one photo share; nil for a photo of one card, and from an HMCards before 0.09.0.
    public static func photo(_ scan: Item) -> String? { scan["together"]?.string }

    /// The scans of one photo among the last ones, in the order the cards lay.
    public static func together(_ scans: [Item], _ photo: String) -> [Item] { scans.filter { self.photo($0) == photo } }

    /// A certain card whose value is still being asked for.
    public static func late(_ scan: Item) -> Bool { scan["state"]?.string == "matches" }

    /// What stands under the name in a list of many: the value, and what the person should know of it.
    public static func brief(_ scan: Item, in lang: String) -> [String?] {
        switch scan["state"]?.string {
        case "unsure": [Word.unsure.text(in: lang)]
        case "saved": [scan["value"]?.string, scan["message"]?.string]
        default: [scan["value"]?.string]
        }
    }

    public static func count(_ n: Int, in lang: String) -> String {
        switch lang {
        case "de": n == 1 ? "1 Karte" : "\(n) Karten"
        case "ru": "Карт: \(n)"
        default: n == 1 ? "1 card" : "\(n) cards"
        }
    }

    /// Changes language or variant of the chosen card. An HMCards before 0.08.0 has no such action and asks for both
    /// before it shows a value.
    public static func change(_ e: ViewEntity) -> ViewAction? { e.actions.first { $0.id == "change" } }

    /// The variants the card was printed in, as the server lists them, with the chosen one; else all the form knows.
    public static func variants(_ scan: Item, _ change: ViewAction) -> [String] {
        var out: [String] = []
        if case .array(let some)? = scan["variants"] { out = some.compactMap(\.string) }
        if out.isEmpty { out = change.form.first { $0.key == "variant" }?.choices ?? [] }
        if let own = scan["variant"]?.string, !out.contains(own) { out.append(own) }
        return out
    }

    /// A card's facts wait in a fold under its price. A Pokémon that is no card has no value, and all it has is shown.
    public static func folded(_ scan: Item) -> Bool { scan["value"]?.string != nil }

    /// The first guesses are read with the scan; one that found nothing has none to read.
    public static func hasMatches(_ scan: Item) -> Bool {
        ["matches", "unsure"].contains(scan["state"]?.string ?? "")
    }

    /// The declared choices are English words; a language has its own name in every locale.
    public static func language(_ word: String, in lang: String) -> String {
        let codes = ["English": "en", "German": "de", "Italian": "it", "French": "fr",
                     "Spanish": "es", "Portuguese": "pt", "Japanese": "ja"]
        let locale = Locale(identifier: lang)
        guard let name = codes[word].flatMap({ locale.localizedString(forLanguageCode: $0) }) else { return word }
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    public static func variant(_ word: String, in lang: String) -> String {
        switch word {
        case "normal": Word.normal.text(in: lang)
        case "holo": Word.holo.text(in: lang)
        case "reverse holo": Word.reverse.text(in: lang)
        case "first edition": Word.first.text(in: lang)
        default: word
        }
    }

    /// The module's own text, the names HMCards uses, and Russian.
    public enum Word: CaseIterable, Sendable {
        case lead, photo, library, recent, recentNote, which, none, again, searchLead, searchHint, search, mine, nobody
        case normal, holo, reverse, first, variantHelp, open, other, about, reading, unreadable, back, retry, unsure

        public func text(in lang: String) -> String { lang == "de" ? words.de : lang == "ru" ? words.ru : words.en }

        private var words: (en: String, de: String, ru: String) {
            switch self {
            case .lead: ("Photograph the front of a card. An angle is fine and keeps reflections away.",
                         "Fotografiere die Vorderseite einer Karte. Schräg ist gut, dann spiegelt nichts.",
                         "Сфотографируйте лицевую сторону карты. Можно под углом: так меньше бликов.")
            case .photo: ("Scan", "Scannen", "Сканировать")
            case .library: ("Choose", "Auswählen", "Выбрать")
            case .recent: ("Last scans", "Letzte Scans", "Последние сканы")
            case .recentNote: ("Kept for one day, then deleted.", "Einen Tag aufbewahrt, dann gelöscht.", "Хранятся один день, затем удаляются.")
            case .which: ("Which one is it?", "Welche ist es?", "Какая это карта?")
            case .none: ("No match found", "Keine Karte gefunden", "Карта не найдена")
            case .again: ("Or take the photo again.", "Oder mach das Foto noch einmal.", "Или сфотографируйте ещё раз.")
            case .searchLead: ("Not in the list? Search by name or number.", "Nicht dabei? Suche nach Name oder Nummer.", "Нет в списке? Ищите по названию или номеру.")
            case .searchHint: ("Name or number", "Name oder Nummer", "Название или номер")
            case .search: ("Search", "Suchen", "Поиск")
            case .normal: ("Normal", "Normal", "Обычная")
            case .holo: ("Holo", "Holo", "Холо")
            case .reverse: ("Reverse holo", "Reverse Holo", "Реверс-холо")
            case .first: ("First edition", "Erste Edition", "Первое издание")
            case .variantHelp: ("Holo: the picture shines. Reverse holo: everything but the picture shines. First edition: a small 1 beside the picture.",
                                "Holo: Das Bild glänzt. Reverse Holo: Alles außer dem Bild glänzt. Erste Edition: eine kleine 1 neben dem Bild.",
                                "Холо: блестит картинка. Реверс-холо: блестит всё, кроме картинки. Первое издание: маленькая 1 рядом с картинкой.")
            case .open: ("Open in the collection", "In der Sammlung öffnen", "Открыть в коллекции")
            case .other: ("Another card", "Andere Karte", "Другая карта")
            case .about: ("About this card", "Über diese Karte", "Об этой карте")
            case .nobody: ("No child in the household yet. An admin adds people in HMC.",
                           "Noch kein Kind im Haushalt. Ein Admin legt Personen in HMC an.",
                           "В семье пока нет ребёнка. Людей добавляет администратор в HMC.")
            case .mine: ("Add to my collection", "Zu meiner Sammlung", "В мою коллекцию")
            case .back: ("Back", "Zurück", "Назад")
            case .unsure: ("Not sure. Tap to compare.", "Unsicher. Zum Vergleichen antippen.", "Совпадение неточное. Нажмите, чтобы сравнить.")
            case .retry: ("Try again", "Noch einmal", "Повторить")
            case .reading: ("Looking at the card", "Karte wird gelesen", "Читаем карту")
            case .unreadable: ("This photo cannot be read. Choose another one.", "Dieses Foto lässt sich nicht lesen. Wähle ein anderes.", "Это фото не читается. Выберите другое.")
            }
        }
    }

    /// The children whose collections this person may open are the choices of the cards' `child`
    /// filter: every child for a parent, their own for a child. The server decides, not the app.
    public static func children(_ entities: [ViewEntity]) -> (cards: ViewEntity, filter: ViewEntity.Filter)? {
        for e in entities where e.kind == "card" {
            if let f = e.choices.first(where: { $0.key == "child" }) { return (e, f) }
        }
        return nil
    }

    /// Where a photo was taken, as the `place` field takes it; nil for a value that is no place.
    public static func place(_ lat: Double, _ lon: Double) -> String? {
        guard (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return String(format: "%.5f,%.5f", locale: Locale(identifier: "en_US_POSIX"), lat, lon)
    }

    /// The place in a photo's own data, read before `prepare` leaves it out.
    public static func place(of photo: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(photo as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let gps = all[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              let lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() == "S"
        let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() == "W"
        return place(south ? -abs(lat) : lat, west ? -abs(lon) : lon)
    }

    /// The longest side HMCards needs to read a card's number.
    public static let edge = 2600

    /// The photo HMCards reads: upright, bounded and a JPEG, without the original's place and time.
    public static func prepare(_ source: URL, to target: URL) -> Bool {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: edge]
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let out = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }

    /// Stages the prepared photo and creates its scan. The stage is the app's own: a scan is read
    /// on the server, so it never waits in the outbox.
    public static func send(_ photo: URL, place: String?, entity: ViewEntity, using client: AppClient) async throws(HMError) -> Item {
        guard let create = create(entity) else { throw .contract(["This app takes no photo"]) }
        guard let sync = try await client.contract().sync else { throw .contract(["This app declares no staging"]) }
        let id = UUID().uuidString.lowercased()
        let staged = try await client.stageFile(sync, id: id, file: photo, filename: "card.jpg", mime: "image/jpeg")
        guard staged.status != 409 else { throw .http(409, "Take the photo again.") }
        guard let scan = try await client.create(create.action, values(create, staged: id, place: place)) else {
            throw .decoding("The app returned no scan")
        }
        return scan
    }

    /// An HMCards before 0.01.0 has no `place` and would refuse the field.
    static func values(_ create: (action: ViewAction, field: Setting), staged id: String, place: String?) -> [String: JSONValue] {
        var values: [String: JSONValue] = [create.field.key: .string(id)]
        if let place, create.action.form.contains(where: { $0.key == "place" }) { values["place"] = .string(place) }
        return values
    }
}
