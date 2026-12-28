import HMSDK
import SwiftUI

/// One declared pass per page. Original-file handoff is inside the card.
struct TripPassCarousel: View {
    let model: AppViewsModel
    let deck: TripPassDeck
    private var ids: [String] { deck.ids }
    @State private var selected: Int
    /// `start`: the pass to show first, a journey's own.
    init(model: AppViewsModel, deck: TripPassDeck, start: String? = nil) {
        self.model = model; self.deck = deck
        _selected = State(initialValue: start.flatMap { deck.ids.firstIndex(of: $0) } ?? 0)
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { selected -= 1 } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.disabled(selected == 0)
                    .accessibilityLabel("Previous boarding pass").accessibilityIdentifier("hm.pass.previous")
                Text("\(selected + 1) of \(ids.count)")
                    .font(.subheadline).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("hm.pass.position")
                Button { selected += 1 } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.disabled(selected == ids.count - 1)
                    .accessibilityLabel("Next boarding pass").accessibilityIdentifier("hm.pass.next")
            }
            TabView(selection: $selected) {
                ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                    TripPassPage(model: model, deck: deck, id: id)
                        .padding(.horizontal, 16).padding(.bottom, 36).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .accessibilityIdentifier("hm.pass.carousel")
        }
        .padding(.top, 12).background(Theme.bg)
        .paperPageTitle(translated("Boarding passes"))
        .task { await deck.prepare() }
    }
}

private struct TripPassPage: View {
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let deck: TripPassDeck
    let id: String
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let card = deck.cards[id] {
                    HStack(alignment: .top, spacing: 8) {
                        Image("Trip-" + (["flight", "train", "bus", "car", "ferry", "transfer", "taxi", "tram", "metro", "walk", "bike", "shuttle"].contains(card.icon ?? "") ? card.icon! : "docref"))
                            .resizable().scaledToFit().frame(width: 20, height: 20)
                            .foregroundStyle(Theme.accentText).accessibilityHidden(true)
                        Text(card.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if let reference = card.reference { Text(reference).font(.caption.monospaced()).foregroundStyle(Theme.muted) }
                    }
                    if let symbol = card.symbol {
                        PassSymbol(deck: deck, path: symbol)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No scannable symbol available").font(.subheadline)
                            if let format = card.format { Text(format).font(.caption) }
                            if let message = card.message { Text(message).font(.caption.monospaced()).textSelection(.enabled) }
                        }.foregroundStyle(Theme.muted)
                    }
                    Text(card.passenger).font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("hm.pass.passenger." + id)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 12) {
                        ForEach(card.facts) { fact in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(fact.label).font(.caption).foregroundStyle(Theme.muted)
                                Text(fact.value).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                            }.accessibilityElement(children: .combine)
                        }
                    }
                    if let original = card.original {
                        Button {
                            push(NativePage { DeclaredFileView(client: model.client, file: original).appTheme(model.all.theme) })
                        } label: { Label("Open original / Wallet", systemImage: "wallet.pass").frame(minHeight: 44) }
                            .buttonStyle(.bordered).accessibilityIdentifier("hm.pass.original." + id)
                    }
                } else if let error = deck.cardErrors[id] {
                    Text(error).foregroundStyle(Theme.danger)
                    Button("Retry pass") { Task { await deck.card(id, retry: true) } }.frame(minHeight: 44).accessibilityIdentifier("hm.pass.retry." + id)
                } else { WorkProgress(translated("Loading pass")) }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border, lineWidth: 1))
        }.accessibilityIdentifier("hm.pass.page." + id)
            .task { await deck.card(id) }
    }
}

private struct PassSymbol: View {
    let deck: TripPassDeck
    let path: String
    var body: some View {
        VStack(spacing: 8) {
            if let image = deck.images[path] {
                Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                    .accessibilityLabel("Boarding pass barcode").accessibilityIdentifier("hm.pass.symbol")
            } else if let error = deck.imageErrors[path] {
                Text(error).foregroundStyle(Color.black)
                Button("Retry barcode") { Task { await deck.symbol(path, retry: true) } }.frame(minHeight: 44).accessibilityIdentifier("hm.pass.symbol.retry")
            } else { WorkProgress(translated("Loading barcode")).tint(.black).foregroundStyle(Color.black) }
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 140)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
        .task { await deck.symbol(path) }
    }
}
