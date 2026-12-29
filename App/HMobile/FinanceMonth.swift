import HMSDK
import SwiftUI

struct FinanceMonth: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let month: Item

    var body: some View {
        Section("Month totals") {
            ForEach(entity.fields.filter { ["in", "out", "left"].contains($0.key) }, id: \.key) { field in
                let way = ["in", "out"].contains(field.key) ? field.key : nil
                total(field, way: way)
            }
        }
        Section("Spending by group") {
            ForEach(entity.fields.filter { $0.key.hasPrefix("out_") }, id: \.key) { field in
                total(field, way: "out", group: String(field.key.dropFirst(4)))
            }
        }
        Section("Month-end balances") {
            ForEach(entity.fields.filter { $0.key.hasSuffix("_end") }, id: \.key) { field in
                amount(field, title: field.title(in: model.lang))
            }
        }
    }

    @ViewBuilder private func total(_ field: ViewField, way: String?, group: String? = nil) -> some View {
        let title = field.title(in: model.lang)
        if let way, Self.euro(month[field.key]) != nil {
            if let bookings = model.all.entity("txn"),
               let keys = bookings.list.filters?.map(\.key),
               Set(keys).isSuperset(of: ["month", "way", "group"]) {
                let filters = Self.filters(month: month.id, way: way, group: group)
                NavigationLink(value: NativePage {
                    FinanceBookings(model: model, entity: bookings, filters: filters, title: title)
                        .appTheme(model.all.theme)
                }) { amount(field, title: title) }
                .accessibilityIdentifier("hm.fin.drill." + field.key)
            } else if let url = searchURL(way: way, group: group) {
                NavigationLink(value: NativePage {
                    MountedWebPage(title: title, url: url, reuseWebView: false)
                }) { amount(field, title: title) }
                .accessibilityIdentifier("hm.fin.drill." + field.key)
            } else {
                amount(field, title: title)
            }
        } else {
            amount(field, title: title)
        }
    }

    private func amount(_ field: ViewField, title: String) -> some View {
        let value = Self.euro(month[field.key]) ?? translated("Unavailable")
        return LabeledContent(title) {
            Text(value).monospacedDigit()
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier("hm.fin.month." + field.key)
    }

    private func searchURL(way: String, group: String?) -> URL? {
        var url = URLComponents(url: model.client.base.appendingPathComponent("search"), resolvingAgainstBaseURL: true)
        url?.queryItems = [URLQueryItem(name: "from", value: month.id), URLQueryItem(name: "to", value: month.id),
                           URLQueryItem(name: "way", value: way)]
        if let group { url?.queryItems?.append(URLQueryItem(name: "group", value: group)) }
        return url?.url
    }

    static func filters(month: String, way: String, group: String?) -> [String: String] {
        var filters = ["month": month, "way": way]
        filters["group"] = group
        return filters
    }

    static func euro(_ value: JSONValue?) -> String? { money(value, "EUR") }

    /// A booking's or document's own amount, in its own currency: nothing is converted.
    static func amount(_ item: Item) -> String? {
        let currency = item["currency"]?.string ?? ""
        return money(item["amount"], currency.isEmpty ? "EUR" : currency)
    }

    private static func money(_ value: JSONValue?, _ currency: String) -> String? {
        guard case .number(let amount) = value else { return nil }
        return amount.formatted(.currency(code: currency).precision(.fractionLength(2)).locale(Finance.displayLocale))
    }
}

/// What tells one document from the next in the list: its kind and date, its amount, and its
/// state, so the ones that need a look stand out.
struct FinanceDocumentLine: View {
    let item: Item

    var body: some View {
        let kind = item["type"]?.string.map(FilterChips.word)
        let date = item["date"]?.string.flatMap(ItemDate.init).map(ViewFormat.long)
        let facts = [kind, date, FinanceMonth.amount(item)].compactMap(\.self)
        if !facts.isEmpty {
            Text(facts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
        if let state = item["state"]?.string, state != "accepted" {
            Text(FilterChips.word(state)).font(.caption.weight(.semibold))
                .foregroundStyle(state == "failed" ? Theme.danger : state == "proposed" ? Theme.accentText : Theme.muted)
        }
    }
}

private struct FinanceBookings: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let filters: [String: String]
    let title: String

    var body: some View {
        List {
            RelatedItems(model: model, entity: entity, filters: filters, empty: translated("No bookings")) { item in
                FinanceBookingRow(entity: entity, item: item)
            }
            // The filter may no longer hold a booking whose category changed.
            .id(model.financeMutation)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .paperPageTitle(title)
        .accessibilityIdentifier("hm.fin.bookings")
        .navigationDestination(for: ItemRoute.self) { ItemPager(model: model, route: $0) }
    }
}

/// A booking in a list: who, when and how much; it opens the booking.
struct FinanceBookingRow: View {
    let entity: ViewEntity
    let item: Item

    var body: some View {
        let name = item.contentTitle(in: entity)
        NavigationLink(value: ItemRoute(kind: entity.kind, id: item.id, title: name, ids: [item.id])) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.body.weight(.medium))
                if let date = item["date"]?.string.flatMap(ItemDate.init) {
                    Text(ViewFormat.long(date)).foregroundStyle(.secondary).font(.subheadline)
                }
                if let amount = FinanceMonth.amount(item) {
                    Text(amount).monospacedDigit()
                }
            }
            .frame(minHeight: 44, alignment: .leading)
        }
        .accessibilityIdentifier("hm.fin.booking." + item.id)
    }
}
