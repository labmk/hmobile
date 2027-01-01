import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HMSDK

/// `custom:hmcards.scan`: HMCards' declared `scan` shape and invented scans.
@Suite struct CardScanTests {
    static let entityJSON = """
    {"kind": "scan", "title": {"en": "Scan"}, "icon": "search",
     "list": {"path": "api/hm/scans", "page": "none"}, "detail": {"path": "api/hm/scans/{id}"},
     "fields": [
      {"key": "title", "type": "text", "role": "title"},
      {"key": "message", "type": "text", "role": "subtitle"},
      {"key": "state", "type": "enum", "choices": ["matches", "unsure", "none", "retake", "confirmed", "saved"]}],
     "layouts": ["custom:hmcards.scan", "list"],
     "actions": [
      {"id": "new", "method": "POST", "path": "api/hm/items/scan", "label": {"en": "Scan a card"},
       "form": [{"key": "photo", "type": "file", "label": "Photo", "accepts": ["image/jpeg"], "max_bytes": 100},
                {"key": "place", "type": "string", "label": "Place"}]},
      {"id": "delete", "method": "DELETE", "path": "api/hm/items/scan/{id}", "label": {"en": "End"}}]}
    """

    static func entity(_ json: String = entityJSON) throws -> ViewEntity {
        try JSONDecoder().decode(ViewEntity.self, from: Data(json.utf8))
    }

    static func scan(_ state: String) -> Item { Item(id: "s1", values: ["state": .string(state)]) }

    @Test func thePhotosCardsAreOneListInTheirOrder() {
        func one(_ id: String, _ photo: String?, _ state: String = "confirmed") -> Item {
            Item(id: id, values: ["state": .string(state), "value": .string("€2"), "message": .string("In a collection.")]
                .merging(photo.map { ["together": .string($0)] } ?? [:]) { $1 })
        }
        let scans = [one("a", "p"), one("b", nil), one("c", "q"), one("d", "p", "unsure"), one("e", "p", "matches"), one("f", "p", "saved")]
        #expect(CardScan.together(scans, "p").map(\.id) == ["a", "d", "e", "f"])
        #expect(CardScan.photo(scans[1]) == nil)
        #expect(scans.map(CardScan.late) == [false, false, false, false, true, false])
        #expect(CardScan.brief(scans[0], in: "en") == ["€2"])
        #expect(CardScan.brief(scans[3], in: "de") == ["Unsicher. Zum Vergleichen antippen."])      // never a value
        #expect(CardScan.brief(scans[5], in: "en") == ["€2", "In a collection."])
        #expect([CardScan.count(1, in: "en"), CardScan.count(5, in: "de"), CardScan.count(5, in: "ru")] == ["1 card", "5 Karten", "Карт: 5"])
    }

    @Test func hmcardsOpensOnTheScan() throws {
        let e = try Self.entity()
        #expect(e.layout() == .custom(CardScan.module))
        #expect(CardScan.create(e)?.action.id == "new")
        #expect(CardScan.create(e)?.field.key == "photo")
    }

    @Test func withoutAPhotoActionTheListIsDrawn() throws {
        let e = try Self.entity(Self.entityJSON.replacingOccurrences(of: #""type": "file""#, with: #""type": "string""#))
        #expect(!CardScan.fits(e))
        #expect(e.layout() == .list)
    }

    @Test func theStateDecidesTheStep() {
        #expect(CardScan.step(Self.scan("retake")) == .again)
        for s in ["matches", "unsure", "none"] { #expect(CardScan.step(Self.scan(s)) == .pick) }
        for s in ["confirmed", "saved"] { #expect(CardScan.step(Self.scan(s)) == .result) }
        #expect(CardScan.step(Self.scan("graded")) == .message)
        #expect(CardScan.hasMatches(Self.scan("unsure")))
        #expect(!CardScan.folded(Self.scan("saved")))      // no value: a Pokémon that is no card
        #expect(!CardScan.hasMatches(Self.scan("none")))
    }

    /// An HMCards before 0.08.0 declares no `change` and is asked as before.
    @Test func languageAndVariantAreChangedWhereHMCardsTakesIt() throws {
        #expect(CardScan.change(try Self.entity()) == nil)
        let e = try Self.entity(Self.entityJSON.replacingOccurrences(of: #"{"id": "delete""#, with: #"""
        {"id": "change", "method": "PATCH", "path": "api/hm/items/scan/{id}", "label": {"en": "Change"},
         "form": [{"key": "variant", "type": "enum", "label": "Variant", "choices": ["normal", "holo", "reverse holo"]}]},
        {"id": "delete"
        """#))
        let change = try #require(CardScan.change(e))
        func offered(_ variants: [String]?, _ own: String) -> [String] {
            var values: [String: JSONValue] = ["variant": .string(own)]
            if let variants { values["variants"] = .array(variants.map { .string($0) }) }
            return CardScan.variants(Item(id: "s1", values: values), change)
        }
        #expect(offered(["normal", "reverse holo"], "normal") == ["normal", "reverse holo"])
        #expect(offered(["normal"], "holo") == ["normal", "holo"])
        #expect(offered(nil, "normal") == ["normal", "holo", "reverse holo"])
        #expect(offered([], "normal") == ["normal", "holo", "reverse holo"])
    }

    @Test func wordsAreShownInTheAppsLanguage() {
        #expect(CardScan.language("German", in: "de") == "Deutsch")
        #expect(CardScan.language("Japanese", in: "en") == "Japanese")
        #expect(CardScan.language("Klingon", in: "de") == "Klingon")
        #expect(CardScan.variant("first edition", in: "de") == "Erste Edition")
        #expect(CardScan.variant("first edition", in: "ru") == "Первое издание")
        #expect(CardScan.variant("shadowless", in: "de") == "shadowless")
    }

    /// A phone's photo: larger than needed, turned by its orientation tag, and tagged with a place.
    @Test func thePhotoIsUprightBoundedAndWithoutItsPlace() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.jpg"), target = dir.appendingPathComponent("b.jpg")
        let context = try #require(CGContext(data: nil, width: 4000, height: 3000, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let out = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any],
        ] as [CFString: Any] as CFDictionary)
        #expect(CGImageDestinationFinalize(out))

        #expect(CardScan.prepare(source, to: target))
        let read = try #require(CGImageSourceCreateWithURL(target as CFURL, nil))
        let got = try #require(CGImageSourceCopyPropertiesAtIndex(read, 0, nil) as? [CFString: Any])
        #expect(got[kCGImagePropertyPixelWidth] as? Int == 1950)
        #expect(got[kCGImagePropertyPixelHeight] as? Int == CardScan.edge)
        #expect(got[kCGImagePropertyGPSDictionary] == nil)
        #expect((got[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    }

    @Test func aFileThatIsNoPictureIsRefused() throws {
        let dir = FileManager.default.temporaryDirectory
        let source = dir.appendingPathComponent(UUID().uuidString)
        try Data("text".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        #expect(!CardScan.prepare(source, to: dir.appendingPathComponent(UUID().uuidString)))
    }

    @Test func aPlaceIsDecimalDegreesOrNothing() {
        #expect(CardScan.place(52.52, 13.405) == "52.52000,13.40500")
        #expect(CardScan.place(-33.8568, -70.123456) == "-33.85680,-70.12346")
        #expect(CardScan.place(91, 0) == nil)
        #expect(CardScan.place(0, 180.1) == nil)
        #expect(CardScan.place(.nan, 0) == nil)
    }

    /// The photo's own data gives the place, south and west with their sign.
    @Test func thePlaceIsReadFromThePhoto() throws {
        #expect(CardScan.place(of: try Self.photo(["S", "W"])) == "-1.50000,-2.25000")
        #expect(CardScan.place(of: try Self.photo(["N", "E"])) == "1.50000,2.25000")
        #expect(CardScan.place(of: try Self.photo(nil)) == nil)
    }

    static func photo(_ refs: [String]?) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let out = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let gps: [CFString: Any] = refs.map { [kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: $0[0],
                                               kCGImagePropertyGPSLongitude: 2.25, kCGImagePropertyGPSLongitudeRef: $0[1]] } ?? [:]
        CGImageDestinationAddImage(out, try #require(context.makeImage()), (refs == nil ? [:] : [kCGImagePropertyGPSDictionary: gps]) as CFDictionary)
        #expect(CGImageDestinationFinalize(out))
        return file
    }

    @Test func anOlderHMCardsGetsNoPlace() throws {
        let new = try #require(CardScan.create(try Self.entity()))
        #expect(CardScan.values(new, staged: "a", place: "1.00000,2.00000") == ["photo": .string("a"), "place": .string("1.00000,2.00000")])
        #expect(CardScan.values(new, staged: "a", place: nil) == ["photo": .string("a")])
        let old = try #require(CardScan.create(try Self.entity(Self.entityJSON.replacingOccurrences(of: #""key": "place""#, with: #""key": "note""#))))
        #expect(CardScan.values(old, staged: "a", place: "1.00000,2.00000") == ["photo": .string("a")])
    }

    @Test func theChildrenAreTheCardsChoices() throws {
        let cards = """
        {"kind": "card", "title": {"en": "Collections"}, "list": {"path": "api/hm/cards", "page": "cursor", "filters": [
          {"key": "child", "path": "api/hm/children", "of": "child", "default_label": {"en": "Everyone"}}]},
         "detail": {"path": "api/hm/cards/{id}"}, "fields": [{"key": "title", "type": "text", "role": "title"}], "layouts": ["list"]}
        """
        let found = CardScan.children([try Self.entity(), try Self.entity(cards)])
        #expect(found?.cards.kind == "card"); #expect(found?.filter.path == "api/hm/children")
        #expect(CardScan.children([try Self.entity()]) == nil)
    }
}
