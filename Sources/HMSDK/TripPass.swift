import Foundation

/// The declared card result of HMTrip's pass calculation, not issuer-field heuristics.
public struct TripPass: Sendable, Equatable {
    public struct Fact: Sendable, Equatable, Identifiable {
        public let id: Int
        public let label: String
        public let value: String
    }
    public let title: String
    public let passenger: String
    public let reference: String?
    public let icon: String?
    public let symbol: String?
    public let format: String?
    public let message: String?
    public let facts: [Fact]
    public let original: FileResource?

    /// Capability gate for the declared pass_cards module mapping (hmtrip#144).
    public static func deck(trip: Item, entity: ViewEntity, views: ViewsDocument, app: String) -> (ViewEntity, [String])? {
        guard let field = entity.fields.first(where: { $0.key == "pass_cards" && $0.type == .ref && $0.isMany }),
              let kind = field.of, let pass = views.entity(kind),
              pass.fields.contains(where: { $0.key == "title" && $0.type == .text }),
              pass.fields.contains(where: { $0.key == "who" && $0.type == .text }),
              pass.fields.contains(where: { $0.key == "symbol" && $0.type == .image }),
              pass.fields.contains(where: { $0.key == "original" && $0.type == .file }) else { return nil }
        return (pass, FamilyTree.ids(trip[field.key], app: app, kind: kind))
    }
    public init(item: Item, entity: ViewEntity) throws(HMError) {
        func text(_ key: String) -> String? {
            guard entity.fields.contains(where: { $0.key == key && $0.type == .text }),
                  let value = item[key]?.string, !value.isEmpty else { return nil }
            return value
        }
        guard let title = text("title"), let passenger = text("who") else { throw .decoding("Pass card has no title or passenger") }
        self.title = title; self.passenger = passenger
        reference = text("ref"); icon = text("icon"); format = text("format"); message = text("message")
        let image = entity.fields.contains { $0.key == "symbol" && $0.type == .image } ? item["symbol"]?.string : nil
        if let image, !image.isEmpty {
            guard FileResource.relative(image) else { throw .decoding("Unsafe pass symbol path") }
            symbol = image
        } else { symbol = nil }
        facts = (1...4).compactMap { i in
            guard let label = text("field\(i)_label"), let value = text("field\(i)_value") else { return nil }
            return Fact(id: i, label: label, value: value)
        }
        original = entity.fields.contains { $0.key == "original" && $0.type == .file } ? FileResource.values(item["original"]).first : nil
        if let original, original.mime != "application/vnd.apple.pkpass" { throw .decoding("Pass original has the wrong media type") }
    }
}
