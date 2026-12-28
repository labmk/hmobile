import HMSDK
import SwiftUI

/// What an item's fields say at a glance (M3 parity, C and D): the marks a `true` bool draws on a
/// tile or row, the picture to show for an item, and the bools an action can flip.
enum Marks {
    /// A bool field's key on a symbol of this client's own, as an entity's `icon` is. A key the
    /// client does not know draws nothing on a tile (the detail still lists it), and `all_day` and
    /// `repeats` are none by design: they describe the item, they do not mark it.
    static func symbol(_ key: String) -> String? {
        switch key.lowercased() {
        case "favorite", "favourite": "heart.fill"
        case "video": "play.fill"
        case "completed", "done": "checkmark.circle.fill"
        case "archived": "archivebox.fill"
        default: nil
        }
    }

    /// The symbols of the role-less bool fields that are `true` on `item`, in field order.
    static func active(_ entity: ViewEntity, _ item: Item) -> [String] {
        entity.fields.compactMap { f in
            guard f.type == .bool, f.role == nil, item[f.key] == .bool(true) else { return nil }
            return symbol(f.key)
        }
    }

    /// The picture of an item: a full-size `image` field without a role when the item has one
    /// (hmedia's detail will, the list carries only the thumb), else the thumb.
    static func picture(_ entity: ViewEntity, _ item: Item) -> (key: String, rel: String)? {
        for f in entity.fields where f.type == .image && f.role == nil {
            if let rel = rel(item[f.key]) { return (f.key, rel) }
        }
        if let t = entity.field(.thumb), let rel = rel(item[t.key]) { return (t.key, rel) }
        return nil
    }

    private static func rel(_ v: JSONValue?) -> String? {
        if case .array(let a)? = v { return a.compactMap(\.string).first }
        return v?.string
    }

    /// A bool field the entity has a non-DELETE action to set: one tap flips it. An action whose
    /// form is that one key is the better fit than one that merely contains it.
    struct Toggle: Identifiable {
        let field: ViewField
        let action: ViewAction
        var id: String { field.key }
    }

    static func toggles(_ entity: ViewEntity, item: Item? = nil) -> [Toggle] {
        entity.fields.compactMap { f in
            guard f.type == .bool else { return nil }
            let own = entity.itemActions.filter { a in
                (item.map { a.offered(on: $0) } ?? (a.when == nil)) && !a.isDelete && a.prepare == nil && a.form.contains { $0.key == f.key } }
            guard let a = own.first(where: { $0.form.count == 1 }) ?? own.first else { return nil }
            return Toggle(field: f, action: a)
        }
    }

    /// A toggle's symbol: the field's own, else a plain checkbox, so no toggle is unmarked.
    static func toggleSymbol(_ key: String, on: Bool) -> String {
        if let s = symbol(key) { return on ? s : String(s.dropLast(5)) }
        return on ? "checkmark.square.fill" : "square"
    }
}

/// The marks on one item: small symbols, on a shadow over a tile, tinted in a row.
struct MarkIcons: View {
    let entity: ViewEntity
    let item: Item
    var onPicture = false

    var body: some View {
        let symbols = Marks.active(entity, item)
        if !symbols.isEmpty {
            HStack(spacing: 3) {
                ForEach(symbols, id: \.self) { Image(systemName: $0) }
            }
            .font(.caption2.weight(.semibold))
            // A tile's picture can be any colour; the shadow keeps a white mark readable on all.
            .foregroundStyle(onPicture ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.accentText))
            .shadow(color: onPicture ? .black.opacity(0.7) : .clear, radius: 2)
            .accessibilityHidden(true)
        }
    }
}
