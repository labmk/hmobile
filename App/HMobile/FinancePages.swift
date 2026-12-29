import HMSDK
import SwiftUI

/// HMFin opens on Accounts and Investments as its web does (docs/architecture.md), with its months and
/// documents beside them. An HMFin before 2.34.0 has no such routes and keeps the lists alone.
struct FinanceHome: View {
    @Environment(Session.self) private var session
    @Environment(\.pushNativePage) private var push
    let model: AppViewsModel
    let account: () -> AnyView
    let tools: () -> AnyView
    @State private var tab = Self.accounts
    @State private var accounts: FinanceBoard
    @State private var investments: FinanceBoard
    @State private var picking = false
    @State private var bars = FloatingState()

    private static let accounts = "accounts", investments = "invest", plan = "plan", papers = "papers"

    init(model: AppViewsModel, account: @escaping () -> AnyView, tools: @escaping () -> AnyView) {
        (self.model, self.account, self.tools) = (model, account, tools)
        _accounts = State(initialValue: FinanceBoard(.accounts, model))
        _investments = State(initialValue: FinanceBoard(.investments, model))
    }

    /// The phone has a network but HMC did not answer.
    @State private var unreached = false
    private var connected: Bool { session.carried?.networkAvailable != false && !unreached }
    /// Without a connection the figures cannot be asked for; what the phone carries stands in their place.
    private func carried(_ kind: String) -> ViewEntity? {
        connected && model.financePages != false ? nil : model.entities.first { $0.kind == kind }
    }

    var body: some View {
        var host = FloatingHost(title: "HMFin", sections: [
            .init(id: Self.accounts, title: Finance.Word.accounts.text(in: accounts.lang), symbol: "chart.bar"),
            .init(id: Self.investments, title: Finance.Word.invest.text(in: accounts.lang), symbol: "chart.line.uptrend.xyaxis"),
            .init(id: Self.plan, title: Finance.Word.plan.text(in: accounts.lang), symbol: "calendar"),
            .init(id: Self.papers, title: Finance.Word.papers.text(in: accounts.lang), symbol: "doc"),
        ], section: $tab, account: account, tools: papersTools)
        let _ = host.corner = AnyView(ToolsCorner(host: host))
        Group {
            switch tab {
            case Self.plan: WebSection(host: host, url: page("plan"), title: host.sections[2].title, search: search)
            case Self.papers:
                if let documents = carried("document") { EntityView(model: model, entity: documents, floating: host, section: host.sections[3].title) }
                else { WebSection(host: host, url: page("papers"), title: host.sections[3].title, search: search) }
            case Self.investments:
                if let watch = carried("watch") { EntityView(model: model, entity: watch, floating: host, section: host.sections[1].title) }
                else { figures(investments, host) { InvestmentsPage(model: model, board: investments) } }
            default:
                if let months = carried("month") { EntityView(model: model, entity: months, floating: host, section: host.sections[0].title) }
                else { figures(accounts, host) { AccountsPage(model: model, board: accounts) { tab = Self.investments } } }
            }
        }
        .id(tab)
        // Asked again with each section and network until HMFin has answered once.
        .task(id: "\(tab) \(session.carried?.networkAvailable != false)") { if model.financePages == nil || unreached { await check() } }
        .onChange(of: model.reveal) { _, reveal in if reveal?.kind == "document" { tab = Self.papers } }
        .sheet(isPresented: $picking) {
            FinanceRangePicker(board: tab == Self.investments ? investments : accounts).appTheme(model.all.theme).presentationDetents([.large])
        }
    }

    /// The carried papers take a new one, which waits for the connection; the web's page has its own button.
    private func papersTools() -> AnyView {
        guard tab == Self.papers, let documents = carried("document") else { return tools() }
        return AnyView(Group {
            Section {
                ForEach(documents.entityActions) { a in
                    Button { model.asked = a } label: { Label(a.label.text(in: model.lang), systemImage: "doc.badge.plus") }
                }
            }
            tools()
        })
    }

    private func page(_ path: String) -> URL { model.client.base.appendingPathComponent(path) }
    /// Payments and papers together, with their limits: the web's own page.
    private func search() { push(NativePage { MountedWebPage(title: translated("Search"), url: page("search"), reuseWebView: false) }) }

    private func figures(_ board: FinanceBoard, _ host: FloatingHost, @ViewBuilder _ content: () -> some View) -> some View {
        let now = FinanceBoard.month
        func word(_ w: Finance.Word) -> String { w.text(in: board.lang) }
        func step(_ by: Int) { board.range = board.range.moved(by, now: now) }
        return content()
            .modifier(TuckOnScroll(state: bars))
            .modifier(FloatingBars(host: host, state: bars, subtitle: board.range.label(in: board.lang), overPictures: false, ruled: true,
                                   searchElsewhere: search, corner: host.corner, hasOptions: true,
                                   filtered: board.offered.contains { !$0.shown }, optionsValue: board.range.label(in: board.lang), step: step) {
                Section {
                    Button { step(-1) } label: { Label(word(.earlier), systemImage: "chevron.left") }
                    Button { step(1) } label: { Label(word(.later), systemImage: "chevron.right") }
                }
                Picker(word(.range), selection: Binding<Finance.Preset?>(get: { board.range.preset }, set: { if let p = $0 { board.range = Finance.Range(p, now: now) } })) {
                    ForEach(Finance.Preset.allCases, id: \.self) { Text($0.word.text(in: board.lang)).tag(Finance.Preset?.some($0)) }
                }
                .pickerStyle(.inline).labelsHidden()
                Section { Button("\(word(.from)), \(word(.to))…") { picking = true } }
            })
    }

    /// Only a clear "no such route" is an older HMFin; no answer at all brings the carried lists.
    private func check() async {
        do throws(HMError) {
            investments.chips = try await model.client.financeAccounts(.investments)
            (model.financePages, unreached) = (true, false)
        } catch {
            if Task.isCancelled { return }
            if case .unauthenticated = error { model.expired(); return }
            switch error {
            case .transport, .http(502...504, _): unreached = true
            case .http(404, _): (model.financePages, unreached) = (false, false)
            default: (model.financePages, unreached) = (true, false)
            }
        }
    }
}

/// What one page shows: the range, this person's chips, and the figures for both.
@Observable @MainActor final class FinanceBoard {
    struct Request: Hashable { let range: Finance.Range; let accounts: [Int]?; let turn: Int }

    let page: AppClient.FinancePage
    let lang = AppLanguage.code
    @ObservationIgnored private let model: AppViewsModel
    var range: Finance.Range
    var chips: Finance.Accounts?
    var cross: FinanceCross?
    var error: String?
    /// A change HMFin did not take. The figures read again after it do not clear it.
    var refusal: String?
    private(set) var loading = false
    /// Counts what makes the figures stale without a new range or chip: a pull, a trade, a category.
    var turn = 0

    private(set) var lines: Finance.StepChart?
    private(set) var flow: Finance.FlowChart?
    private(set) var groups: [Finance.Group] = []
    private(set) var needs: [Finance.Need] = []
    private(set) var portfolio: Finance.Portfolio?
    private(set) var trades: [Finance.Trade] = []
    private(set) var drawn = false
    @ObservationIgnored private var peaks: [String: Int] = [:]

    init(_ page: AppClient.FinancePage, _ model: AppViewsModel) {
        (self.page, self.model) = (page, model)
        range = Finance.Range(.months12, now: Self.month)
    }

    static var today: Finance.Day { Finance.Day(Date()) }
    static var month: Finance.Month { Finance.Month(today) }

    /// Accounts has a chip for every account with bookings, Investments for every one it is given.
    var offered: [Finance.Account] { (chips?.accounts ?? []).filter { $0.bookings != false } }
    var shown: [Int] { offered.filter(\.shown).map(\.id) }
    var request: Request { Request(range: range, accounts: chips == nil ? nil : shown, turn: turn) }

    func load() async {
        loading = true
        defer { loading = false }
        let asked: Request
        do throws(HMError) {
            // The chips are part of the request: having them asks for the figures.
            if chips == nil { chips = try await model.client.financeAccounts(page); return }
            asked = request
            let days = asked.range.days(today: Self.today), only = asked.accounts ?? []
            if page == .accounts { try await loadAccounts(asked, days, only) } else { try await loadInvestments(asked, days, only) }
            if asked == request { error = nil; drawn = true }
        } catch {
            guard !Task.isCancelled else { return }
            fail(error)
        }
    }

    private func loadAccounts(_ asked: Request, _ days: (from: Finance.Day, to: Finance.Day), _ only: [Int]) async throws(HMError) {
        let client = model.client
        // Together: five answers one after another are five round trips.
        async let balance = Self.result { () async throws(HMError) in try await client.financeSeries(.balance, from: days.from, to: days.to, accounts: only) }
        async let cash = Self.result { () async throws(HMError) in try await client.financeSeries(.cashflow, from: days.from, to: days.to, accounts: only) }
        async let out = Self.result { () async throws(HMError) in try await client.financeSeries(.group, from: days.from, to: days.to, accounts: only) }
        async let looks = Self.result { () async throws(HMError) in try await client.financeNeeds() }
        let key = only.map(String.init).joined(separator: ",") + " \(asked.turn)"
        var peak = peaks[key]
        if peak == nil, let since = chips?.since {
            let all = try await client.financeSeries(.cashflow, from: Finance.Month(year: since, month: 1).first, to: Self.today, accounts: only)
            peak = Finance.FlowChart.peak(all)
        }
        let answers = await (balance, cash, out, looks)
        let (b, c, g, n) = (try answers.0.get(), try answers.1.get(), try answers.2.get(), try answers.3.get())
        guard asked == request, !Task.isCancelled else { return }
        peaks[key] = peak
        cross = nil
        lines = Finance.StepChart(b, names: names, in: lang)
        flow = Finance.FlowChart(c, months: asked.range.months, peak: peak ?? 0, in: lang)
        groups = Finance.groups(g)
        needs = n
    }

    private func loadInvestments(_ asked: Request, _ days: (from: Finance.Day, to: Finance.Day), _ only: [Int]) async throws(HMError) {
        let client = model.client
        async let value = Self.result { () async throws(HMError) in try await client.financeSeries(.value, from: days.from, to: days.to, accounts: only) }
        async let held = Self.result { () async throws(HMError) in try await client.portfolio(accounts: only) }
        async let list = Self.result { () async throws(HMError) in try await client.portfolioTrades(accounts: only) }
        let answers = await (value, held, list)
        let (v, p, t) = (try answers.0.get(), try answers.1.get(), try answers.2.get())
        guard asked == request, !Task.isCancelled else { return }
        cross = nil
        lines = Finance.StepChart(v, names: names, in: lang)
        portfolio = p
        trades = t
    }

    private nonisolated static func result<T: Sendable>(_ work: @Sendable () async throws(HMError) -> T) async -> Result<T, HMError> {
        do throws(HMError) { return .success(try await work()) } catch { return .failure(error) }
    }

    /// The chips' names, so a line and its chip read alike.
    var names: [Int: String] { Dictionary(offered.map { ($0.id, $0.short) }, uniquingKeysWith: { a, _ in a }) }

    /// The chip changes at once and goes back when HMFin does not take it.
    func press(_ account: Finance.Account) async {
        guard let i = chips?.accounts.firstIndex(where: { $0.id == account.id }) else { return }
        chips?.accounts[i].shown = !account.shown
        refusal = nil
        do throws(HMError) {
            _ = try await model.client.financeShow(page, account.id, !account.shown)
        } catch {
            chips?.accounts[i].shown = account.shown
            refuse(error)
        }
    }

    func reload() async {
        do throws(HMError) { chips = try await model.client.financeAccounts(page) } catch { fail(error); return }
        turn += 1
    }

    func refuse(_ e: HMError) {
        if case .unauthenticated = e { model.expired() } else { refusal = SignInView.message(e) }
    }

    private func fail(_ e: HMError) {
        switch e {
        case .unauthenticated: model.expired()
        case .transport: error = Finance.Word.offline.text(in: lang)
        default: error = SignInView.message(e)
        }
    }
}

// MARK: the two pages

private struct AccountsPage: View {
    let model: AppViewsModel
    let board: FinanceBoard
    let showInvestments: () -> Void
    @State private var completeness: Finance.Completeness?
    @State private var watch: [Item] = []
    @State private var documents: [Item] = []
    @State private var recent = false
    @State private var complete = false

    private func word(_ word: Finance.Word) -> String { word.text(in: board.lang) }

    var body: some View {
        FinancePage(model: model, board: board) {
            FinanceSection(word(.balances)) {
                if let lines = board.lines {
                    FinanceLines(chart: lines, what: word(.balanceWhat), lang: board.lang, cross: Bindable(board).cross)
                } else { FinanceEmpty(word(.balanceEmpty)) }
            }
            FinanceSection(word(.inAndOut)) {
                if let flow = board.flow {
                    FinanceBars(chart: flow, lang: board.lang, cross: Bindable(board).cross) { bar, way in
                        bookings(bar.from, bar.to, way, nil, title: word(way == "in" ? .moneyIn : .moneyOut) + ", " + bar.name)
                    }
                } else { FinanceEmpty(word(.flowEmpty)) }
            }
            FinanceSection(word(.outPerGroup)) {
                if board.groups.isEmpty { FinanceEmpty(word(.groupsEmpty)) }
                ForEach(board.groups) { group in
                    NavigationLink(value: bookings(board.range.lo, board.range.hi, "out", group.id, title: Finance.Word.group.text(in: board.lang, ["name": group.name]))) {
                        GroupBar(group: group, top: board.groups[0].cents)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hm.fin.group." + group.id)
                }
            }
            if let entity = model.all.entity("watch"), !watch.isEmpty {
                FinanceSection(word(.watch)) {
                    ForEach(watch.prefix(3)) { row($0, entity, among: watch) }
                    NavigationLink(value: NativePage {
                        EntityView(model: model, entity: entity)
                            .paperPageTitle(word(.watch)).appTheme(model.all.theme)
                            .navigationDestination(for: ItemRoute.self) { ItemPager(model: model, route: $0) }
                    }) { Text(word(.all)).frame(minHeight: 44) }
                    .accessibilityIdentifier("hm.fin.watch.all")
                }
            }
            if !board.needs.isEmpty {
                FinanceSection(word(.needs)) {
                    ForEach(board.needs) { look($0) }
                }
            }
            if let entity = model.all.entity("document") {
                FinanceFold(id: "recent", title: word(.recent), count: String(documents.count), open: $recent) {
                    if documents.isEmpty { FinanceEmpty(word(.recentEmpty)) }
                    ForEach(documents) { row($0, entity, among: documents) }
                }
            }
            if let completeness, !completeness.accounts.isEmpty {
                FinanceFold(id: "completeness", title: word(.completeness), count: String(completeness.missing),
                            attention: completeness.missing > 0 ? word(.missing) : nil, open: $complete) {
                    FinanceEmpty(word(.completenessNote))
                    ForEach(completeness.accounts) { FinanceYears(row: $0, lang: board.lang) }
                }
            }
        }
        .task(id: board.turn) {
            // Lists of their own: one that cannot be read leaves the charts alone.
            do throws(HMError) { completeness = try await model.client.financeCompleteness() } catch {}
            if let entity = model.all.entity("watch") { watch = (try? await model.client.items(entity, limit: 20).items) ?? watch }
            if let entity = model.all.entity("document") {
                let page = try? await model.client.items(entity, limit: 25)
                if let page { documents = Array(page.items.filter { $0["state"]?.string != "discarded" }.prefix(8)) }
            }
        }
    }

    /// A paper is accepted on HMFin's own page, so an item opens that; statements are native.
    @ViewBuilder private func look(_ need: Finance.Need) -> some View {
        let line = HStack {
            Text(need.text).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if need.opensInvestments || need.page(under: model.client.base) != nil {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        if need.opensInvestments {
            Button(action: showInvestments) { line }.buttonStyle(.plain).accessibilityIdentifier("hm.fin.need." + need.id)
        } else if let url = need.page(under: model.client.base) {
            NavigationLink(value: NativePage { MountedWebPage(title: "HMFin", url: url, reuseWebView: false) }) { line }
                .buttonStyle(.plain).accessibilityIdentifier("hm.fin.need." + need.id)
        } else { line }
    }

    private func row(_ item: Item, _ entity: ViewEntity, among items: [Item]) -> some View {
        NavigationLink(value: ItemRoute(kind: entity.kind, id: item.id, title: item.contentTitle(in: entity), ids: items.map(\.id))) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.contentTitle(in: entity)).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                if entity.kind == "document" {
                    FinanceDocumentLine(item: item)
                } else if let at = item["published"]?.string.flatMap(ItemDate.init) {
                    Text(ViewFormat.long(at)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func bookings(_ from: Finance.Month, _ to: Finance.Month, _ way: String, _ group: String?, title: String) -> NativePage {
        let accounts = board.shown
        return NativePage {
            if let entity = model.all.entity("txn") {
                FinanceRangeBookings(model: model, entity: entity, from: from, to: to, accounts: accounts, way: way, group: group, title: title)
                    .appTheme(model.all.theme)
            }
        }
    }
}

private struct InvestmentsPage: View {
    let model: AppViewsModel
    let board: FinanceBoard
    @State private var shares = false
    @State private var statements = false
    @State private var years = false
    @State private var trades = false
    @State private var form: FinanceForm.Kind?
    @State private var removing: Finance.Trade?
    @State private var fetch: Finance.Fetch?
    @State private var fetching = false

    private func word(_ word: Finance.Word, _ values: [String: String] = [:]) -> String { word.text(in: board.lang, values) }
    private func units(_ micro: Int) -> String { word(.units, ["qty": Finance.units(micro)]) }
    private func day(_ iso: String?) -> String { iso.flatMap(Finance.Day.init(_:))?.text ?? "" }

    var body: some View {
        FinancePage(model: model, board: board) {
            FinanceSection(word(.value)) {
                if let lines = board.lines {
                    FinanceLines(chart: lines, what: word(.value), lang: board.lang, cross: Bindable(board).cross)
                    Text(word(.valueHistoryNote)).font(.footnote).foregroundStyle(Theme.muted)
                } else { FinanceEmpty(word(.noValue)) }
                if let names = board.portfolio?.unpriced, !names.isEmpty {
                    FinanceEmpty(word(.unpriced, ["names": names.joined(separator: ", ")]))
                }
            }
            if let portfolio = board.portfolio {
                FinanceSection(word(.held)) {
                    if portfolio.held.isEmpty { FinanceEmpty(word(.nothingHeld)) }
                    ForEach(Array(portfolio.held.enumerated()), id: \.offset) { _, h in holding(h) }
                }
                if !portfolio.awards.isEmpty {
                    FinanceSection(word(.awards)) {
                        FinanceEmpty(word(.awardsNote))
                        ForEach(Array(portfolio.awards.enumerated()), id: \.offset) { _, a in
                            FinanceRow(title: a.name, amount: a.value_cents.map { Finance.money($0) }, lines: [
                                [units(a.quantity_micro), a.vests_on == nil ? "" : word(.vests, ["day": day(a.vests_on)]), account(a.account_id) ?? a.account]])
                        }
                    }
                }
                folds(portfolio)
            }
        }
        .sheet(item: $form) { kind in
            FinanceForm(kind: kind, board: board, model: model) { board.turn += 1 }.appTheme(model.all.theme)
        }
        .confirmationDialog(word(.removeQuestion), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { trade in
            Button(word(.remove), role: .destructive) { Task { await remove(trade) } }
            Button(word(.cancel), role: .cancel) {}
        } message: { Text(kind($0.kind) + " " + $0.name + ", " + day($0.on_date)) }
        .task(id: shares) { if shares, fetch == nil { fetch = try? await model.client.priceFetch() } }
    }

    private func holding(_ h: Finance.Portfolio.Holding) -> some View {
        let price = h.price_e4.map {
            word(.priceOn, ["price": Finance.price($0, h.currency), "day": day(h.price_on), "source": source(h.price_source)])
        } ?? word(.noPriceYet)
        return FinanceRow(title: h.name, amount: h.value_cents.map { Finance.money($0, h.currency) }, lines: [
            [units(h.quantity_micro), h.isin ?? word(.noISIN), account(h.account_id) ?? h.account ?? ""],
            [price, h.unrealised_cents.map { word(.gainOf, ["gain": Finance.money($0, h.currency, plus: true)]) } ?? ""]])
    }

    private func source(_ source: String?) -> String {
        switch source {
        case "statement": word(.fromStatement)
        case "trade": word(.fromTrade)
        case "manual": word(.fromHand)
        case "exchange": word(.fromExchange)
        default: source ?? ""
        }
    }

    private func kind(_ kind: String) -> String { FinanceForm.kinds.first { $0.0 == kind }.map { word($0.1) } ?? kind }

    @ViewBuilder private func folds(_ portfolio: Finance.Portfolio) -> some View {
        FinanceFold(id: "shares", title: word(.shares), count: Finance.money(portfolio.value_cents), open: $shares) {
            FinanceSides(amount: Finance.money(portfolio.value_cents)) { Text(word(.value)) }.frame(minHeight: 32)
            FinanceSides(amount: Finance.money(portfolio.cost_cents)) { Text(word(.cost)) }.frame(minHeight: 32)
            FinanceSides(amount: Finance.money(portfolio.value_cents - portfolio.cost_cents, plus: true)) { Text(word(.gain)) }.frame(minHeight: 32)
            FinanceEmpty(word(.valueNote))
            Button(word(fetching ? .fetching : .fetch)) { Task { await fetchPrices() } }
                .buttonStyle(.bordered).disabled(fetching)
                .accessibilityIdentifier("hm.fin.fetch")
            if let note = fetch?.note(in: board.lang) { FinanceEmpty(note) }
        }
        if !portfolio.statements.isEmpty {
            FinanceFold(id: "statements", title: word(.statements), count: String(portfolio.statements.count),
                        attention: portfolio.statements.contains { !$0.ok } ? word(.addsNotUp) : nil, open: $statements) {
                ForEach(Array(portfolio.statements.enumerated()), id: \.offset) { _, s in statement(s) }
            }
        }
        let euro = portfolio.years.filter { $0.currency == "EUR" }
        FinanceFold(id: "years", title: word(.perYear), count: String(euro.count), open: $years) {
            if euro.isEmpty { FinanceEmpty(word(.noTrade)) }
            ForEach(euro, id: \.year) { y in
                VStack(alignment: .leading, spacing: 2) {
                    Text(y.year).font(.body.weight(.medium))
                    figure(.realised, y.realised, plus: true)
                    figure(.income, y.dividends + y.interest)
                    figure(.taxWithheld, y.tax)
                }
                .padding(.vertical, 6)
            }
        }
        FinanceFold(id: "trades", title: word(.trades), count: String(board.trades.count), open: $trades) {
            ForEach(board.trades.prefix(100)) { trade($0) }
            ActionRows {
                Button(word(.addTrade)) { form = .trade }.accessibilityIdentifier("hm.fin.trade.add")
                if !portfolio.holdings.isEmpty {
                    Button(word(.addPrice)) { form = .price }.accessibilityIdentifier("hm.fin.price.add")
                }
            }
            .buttonStyle(.bordered)
            .padding(.top, 8)
        }
    }

    private func figure(_ name: Finance.Word, _ cents: Int, plus: Bool = false) -> some View {
        FinanceSides(amount: Finance.money(cents, plus: plus)) { Text(word(name)) }.font(.subheadline)
    }

    /// The name the person gave the account, as its chip shows it.
    private func account(_ id: Int?) -> String? { id.flatMap { board.names[$0] } }

    private func statement(_ s: Finance.Portfolio.Statement) -> some View {
        let line = word(.statementLine, ["open": Finance.units(s.opening_micro), "plus": Finance.units(s.in_micro), "minus": Finance.units(s.out_micro)])
        return NavigationLink(value: ItemRoute(kind: "document", id: String(s.document_id), title: s.name)) {
            VStack(alignment: .leading, spacing: 2) {
                FinanceRow(title: s.name, amount: units(s.closing_micro), lines: [
                    [account(s.account_id) ?? "", (s.from == nil ? "" : day(s.from) + " – ") + day(s.to)], [line]])
                Text(word(s.ok ? .addsUp : .addsNotUp)).font(.footnote.weight(s.ok ? .regular : .semibold))
                    .foregroundStyle(s.ok ? Theme.muted : Theme.danger)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.all.entity("document") == nil)
    }

    private func trade(_ t: Finance.Trade) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            FinanceRow(title: kind(t.kind) + " " + t.name, amount: Finance.money(t.amount_cents), lines: [
                [day(t.on_date), t.quantity_micro == 0 ? "" : units(t.quantity_micro)]])
            if let document = t.document_id {
                if model.all.entity("document") != nil {
                    NavigationLink(value: ItemRoute(kind: "document", id: String(document), title: t.name)) {
                        Text(word(.fromDocument)).font(.footnote).frame(minHeight: 44)
                    }
                }
            } else {
                Button(word(.remove)) { removing = t }.font(.footnote).frame(minHeight: 44)
                    .accessibilityIdentifier("hm.fin.trade.remove.\(t.id)")
            }
        }
    }

    private func remove(_ trade: Finance.Trade) async {
        do throws(HMError) { try await model.client.removeTrade(trade.id); board.refusal = nil; board.turn += 1 } catch { board.refuse(error) }
    }

    /// HMFin fetches on its own; the phone asks until the report is there.
    private func fetchPrices() async {
        fetching = true
        defer { fetching = false }
        do throws(HMError) {
            var state = try await model.client.priceFetch(start: true)
            for _ in 0..<60 where state.running {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                state = try await model.client.priceFetch()
            }
            fetch = state
            board.refusal = nil
            board.turn += 1
        } catch { board.refuse(error) }
    }
}

// MARK: parts

/// The order both pages share: range, chips, then what the page has.
private struct FinancePage<Content: View>: View {
    let model: AppViewsModel
    let board: FinanceBoard
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize
    private func word(_ word: Finance.Word) -> String { word.text(in: board.lang) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 240 : 104), spacing: 6)], spacing: 6) {
                        ForEach(board.offered) { chip($0) }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(word(.shown))
                }
                if let error = board.error {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(error).foregroundStyle(Theme.danger)
                        Button(word(.retry)) { Task { await board.reload() } }.buttonStyle(.bordered)
                    }
                }
                if let refusal = board.refusal { Text(refusal).foregroundStyle(Theme.danger) }
                if board.drawn { content } else if board.error == nil { WorkProgress() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .contentShape(Rectangle())
            .onTapGesture { board.cross = nil }
        }
        .background(Theme.bg)
        .overlay(alignment: .top) { if board.loading && board.drawn { WorkProgress().padding(.horizontal, 16).allowsHitTesting(false) } }
        .refreshable { await board.reload() }
        .task(id: board.request) { await board.load() }
        // A category changed on a booking moves its group's bar.
        .onChange(of: model.financeMutation) { board.turn += 1 }
    }

    private func chip(_ account: Finance.Account) -> some View {
        Button { Task { await board.press(account) } } label: {
            Text(account.short).font(.footnote).lineLimit(typeSize.isAccessibilitySize ? nil : 1).truncationMode(.tail)
                .strikethrough(!account.shown, color: Theme.borderStrong)
                .foregroundStyle(account.shown ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.muted))
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(account.shown ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(account.shown ? AnyShapeStyle(.tint) : AnyShapeStyle(Theme.border)) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(account.name)
        .accessibilityAddTraits(account.shown ? .isSelected : [])
        .accessibilityIdentifier("hm.fin.chip.\(account.id)")
    }
}

private struct FinanceSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { (self.title, self.content) = (title, content()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FinanceFold<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let id: String
    let title: String
    let count: String?
    /// What is wrong inside, said beside the count.
    var attention: String?
    @Binding var open: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation { open.toggle() } } label: {
                HStack {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    let sides = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
                    sides {
                        Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            if let attention { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.danger).accessibilityLabel(attention) }
                            if let count {
                                Text(count).monospacedDigit().foregroundStyle(attention == nil ? Theme.muted : Theme.danger)
                                    .lineLimit(1).minimumScaleFactor(0.5)
                            }
                        }
                        .layoutPriority(typeSize.isAccessibilitySize ? 0 : 1)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("hm.fin." + id)
            if open { content() }
            Divider()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One account's months, a year at a time: the latest first in view, the others a swipe or a step away.
private struct FinanceYears: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let row: Finance.Completeness.Row
    let lang: String
    @State private var year: Int?

    private var at: Int { year ?? row.years.last ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(row.short).font(.body.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? nil : 1).truncationMode(.tail)
                Spacer(minLength: 8)
                if let role = row.roleWord { Text(role.text(in: lang)).font(.footnote).foregroundStyle(Theme.muted) }
                step(-1, .yearBefore, "chevron.left", "back")
                step(1, .yearAfter, "chevron.right", "next")
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(row.years, id: \.self) { months($0).containerRelativeFrame(.horizontal) }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .defaultScrollAnchor(.trailing)
            .scrollPosition(id: $year)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private func step(_ by: Int, _ name: Finance.Word, _ symbol: String, _ id: String) -> some View {
        Button { withAnimation { year = at + by } } label: { Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .disabled(!row.years.contains(at + by))
            .accessibilityLabel(name.text(in: lang) + ", " + row.short)
            .accessibilityIdentifier("hm.fin.years.\(row.id).\(id)")
    }

    private func months(_ year: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(year)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.muted)
            HStack(spacing: 4) {
                ForEach(1...12, id: \.self) { number in
                    let month = Finance.Month(year: year, month: number), word = row.word(month)
                    Circle().fill(word == .complete ? Theme.good : word == .missing ? Theme.danger : Theme.hover)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 36)
                        .overlay { Text(month.name(in: lang).prefix(1)).font(.caption2).foregroundStyle(word == .notCounted ? Theme.muted : Theme.bg) }
                        .accessibilityElement()
                        .accessibilityLabel(month.title(in: lang) + ": " + word.text(in: lang))
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FinanceEmpty: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.footnote).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
}

/// A name and its amount, with facts under them; an amount that is not known stays empty.
private struct FinanceRow: View {
    let title: String
    let amount: String?
    let lines: [[String]]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let name = Text(title).font(.body.weight(.medium))
            if let amount { FinanceSides(amount: amount) { name.multilineTextAlignment(.leading) } } else { name.multilineTextAlignment(.leading) }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, facts in
                Text(facts.filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct GroupBar: View {
    let group: Finance.Group
    let top: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FinanceSides(amount: Finance.money(group.cents)) { Text(group.name) }
            GeometryReader { space in
                RoundedRectangle(cornerRadius: 2).fill(FinanceTone.all[group.tone])
                    .frame(width: max(space.size.width * CGFloat(group.cents) / CGFloat(max(top, 1)), 2))
            }
            .frame(height: 6)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The ready ranges, or any From and To as month and year.
private struct FinanceRangePicker: View {
    @Environment(\.dismiss) private var dismiss
    let board: FinanceBoard
    @State private var lo: Finance.Month
    @State private var hi: Finance.Month

    init(board: FinanceBoard) {
        self.board = board
        _lo = State(initialValue: board.range.lo)
        _hi = State(initialValue: board.range.hi)
    }

    private func word(_ word: Finance.Word) -> String { word.text(in: board.lang) }
    private var years: [Int] {
        let now = FinanceBoard.month.year
        return Array(min(board.chips?.since ?? now, lo.year, hi.year)...max(now, lo.year, hi.year))
    }

    var body: some View {
        let now = FinanceBoard.month
        NavigationStack {
            Form {
                Section {
                    ForEach(Finance.Preset.allCases, id: \.self) { preset in
                        Button { choose(Finance.Range(preset, now: now)) } label: {
                            HStack {
                                Text(preset.word.text(in: board.lang)).foregroundStyle(.primary)
                                Spacer()
                                if board.range.preset == preset { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(board.range.preset == preset ? .isSelected : [])
                    }
                }
                Section {
                    pick(.from, $lo)
                    pick(.to, $hi)
                    let range = Finance.Range(lo, hi, now: now)
                    if range == nil { Text(word(.tooLong)).foregroundStyle(Theme.danger) }
                    Button(word(.apply)) { if let range { choose(range) } }.disabled(range == nil)
                        .accessibilityIdentifier("hm.fin.range.apply")
                }
            }
            .navigationTitle(word(.range)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(word(.cancel)) { dismiss() } } }
        }
    }

    private func choose(_ range: Finance.Range) { board.range = range; dismiss() }

    private func pick(_ name: Finance.Word, _ month: Binding<Finance.Month>) -> some View {
        HStack {
            Text(word(name))
            Spacer()
            Picker(word(name), selection: Binding(get: { month.wrappedValue.month }, set: { month.wrappedValue = Finance.Month(year: month.wrappedValue.year, month: $0) })) {
                ForEach(1...12, id: \.self) { Text(Finance.Month.names(board.lang)[$0 - 1]).tag($0) }
            }
            .accessibilityIdentifier("hm.fin.range." + (name == .from ? "from" : "to") + ".month")
            .fixedSize()
            Picker(word(name), selection: Binding(get: { month.wrappedValue.year }, set: { month.wrappedValue = Finance.Month(year: $0, month: month.wrappedValue.month) })) {
                ForEach(years, id: \.self) { Text(String($0)).tag($0) }
            }
            .accessibilityIdentifier("hm.fin.range." + (name == .from ? "from" : "to") + ".year")
            .fixedSize()
        }
        .labelsHidden()
    }
}

/// The bookings a bar or a group adds up, for the accounts shown.
private struct FinanceRangeBookings: View {
    let model: AppViewsModel
    let entity: ViewEntity
    let from: Finance.Month, to: Finance.Month
    let accounts: [Int]
    let way: String
    let group: String?
    let title: String
    @State private var items: [Item] = []
    @State private var next: String?
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        List {
            ForEach(items) { FinanceBookingRow(entity: entity, item: $0) }
            if let error {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error)
                    Button("Retry") { Task { await read() } }.frame(minHeight: 44)
                }
            } else if !loaded {
                WorkProgress()
            } else if items.isEmpty {
                Text("No bookings").foregroundStyle(.secondary)
            } else if next != nil {
                WorkProgress().task(id: next) { await read() }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .paperPageTitle(title)
        .accessibilityIdentifier("hm.fin.bookings")
        .navigationDestination(for: ItemRoute.self) { ItemPager(model: model, route: $0) }
        // Read again after a category change: the booking may belong to another group now.
        .task(id: model.financeMutation) { next = nil; items = []; loaded = false; await read() }
    }

    private func read() async {
        error = nil
        do throws(HMError) {
            let page = try await model.client.financeBookings(entity, from: from, to: to, accounts: accounts, way: way, group: group, after: next)
            guard !Task.isCancelled else { return }
            let held = Set(items.map(\.id)), fresh = page.items.filter { !held.contains($0.id) }
            items += fresh
            next = fresh.isEmpty ? nil : page.next
            loaded = true
        } catch {
            guard !Task.isCancelled else { return }
            if case .unauthenticated = error { model.expired() } else { self.error = SignInView.message(error) }
        }
    }
}

/// A trade or a price typed in, as HMFin's own forms take them.
struct FinanceForm: View {
    enum Kind: String, Identifiable { case trade, price; var id: String { rawValue } }
    static let kinds: [(String, Finance.Word)] = [("buy", .buy), ("sell", .sell), ("dividend", .dividend), ("interest", .interest), ("fee", .fee)]

    @Environment(\.dismiss) private var dismiss
    let kind: Kind
    let board: FinanceBoard
    let model: AppViewsModel
    let done: () -> Void
    @State private var depot: Int?
    @State private var newDepot = ""
    @State private var bank = ""
    @State private var way = "buy"
    @State private var isin = ""
    @State private var name = ""
    @State private var day = Date()
    @State private var quantity = ""
    @State private var amount = ""
    @State private var fee = ""
    @State private var tax = ""
    @State private var security: Int?
    /// Asked for when the form opens; an HMFin before 2.35.0 has no such list, so what the page shows stands in.
    @State private var listed: [Finance.Security]?
    @State private var known: [Finance.Depot]?
    @State private var price = ""
    @State private var busy = false
    @State private var error: String?

    private func word(_ word: Finance.Word, _ values: [String: String] = [:]) -> String { word.text(in: board.lang, values) }
    private var depots: [(id: Int, short: String)] {
        known?.map { ($0.id, $0.short ?? $0.name) } ?? board.offered.filter { $0.kind == "depot" }.map { ($0.id, $0.short) }
    }
    private var securities: [Finance.Security] {
        if let listed { return listed }
        var seen = Set<Int>()
        return (board.portfolio?.holdings ?? []).filter { seen.insert($0.security).inserted }
            .map { Finance.Security(id: $0.security, isin: $0.isin, name: $0.name) }.sorted { $0.name < $1.name }
    }

    /// The first of each list is chosen once the lists are there, so no pick changes under a finger.
    private func open() async {
        busy = true
        if kind == .trade {
            if let all = try? await model.client.financeDepots(), all.allSatisfy({ $0.short != nil }) { known = all }
            depot = depots.first?.id
        } else {
            listed = try? await model.client.financeSecurities()
            security = securities.first?.id
        }
        busy = false
    }

    var body: some View {
        NavigationStack {
            Form {
                if kind == .trade { trade } else { prices }
                if let error { Text(error).foregroundStyle(Theme.danger).accessibilityIdentifier("hm.fin.form.error") }
            }
            .disabled(busy)
            .environment(\.locale, EuropeanFormat.locale(Locale(identifier: board.lang)))
            .navigationTitle(word(kind == .trade ? .addTrade : .addPrice)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(word(.cancel)) { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(word(.add)) { Task { await send() } }.disabled(busy).accessibilityIdentifier("hm.fin.form.add")
                }
            }
            .interactiveDismissDisabled(busy)
            .task { await open() }
        }
    }

    @ViewBuilder private var trade: some View {
        Section {
            Picker(word(.depot), selection: $depot) {
                ForEach(depots, id: \.id) { Text($0.short).tag(Int?.some($0.id)) }
                Text(word(.newDepotOption)).tag(Int?.none)
            }
            if depot == nil {
                field(.newDepot, $newDepot)
                field(.bank, $bank)
            }
        }
        Section {
            Picker(word(.kind), selection: $way) { ForEach(Self.kinds, id: \.0) { Text(word($0.1)).tag($0.0) } }
            LabeledContent("ISIN") {
                TextField("ISIN", text: $isin).textInputAutocapitalization(.characters).autocorrectionDisabled().multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("hm.fin.form.isin")
            }
            field(.name, $name)
            DatePicker(word(.day), selection: $day, displayedComponents: .date)
            field(.quantity, $quantity, number: true)
            field(.amount, $amount, number: true)
            field(.fees, $fee, number: true)
            field(.tax, $tax, number: true)
        }
    }

    @ViewBuilder private var prices: some View {
        Picker(word(.security), selection: $security) { ForEach(securities) { Text($0.title).tag(Int?.some($0.id)) } }
        DatePicker(word(.day), selection: $day, displayedComponents: .date)
        field(.price, $price, number: true)
    }

    private func field(_ name: Finance.Word, _ text: Binding<String>, number: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(word(name)).font(.footnote).foregroundStyle(Theme.muted)
            TextField(word(name), text: text, prompt: Text(verbatim: "")).keyboardType(number ? .decimalPad : .default)
                .frame(minHeight: 32)
                .accessibilityIdentifier("hm.fin.form.\(name)")
        }
    }

    /// The words of what is wrong, before anything is sent; nil when the trade can go.
    private func tradeBody() -> (body: [String: JSONValue]?, problem: String?) {
        let code = isin.filter { !$0.isWhitespace }.uppercased()
        guard Finance.validISIN(code) else { return (nil, word(.notISIN, ["isin": code.isEmpty ? "ISIN" : code])) }
        guard depot != nil || !newDepot.trimmingCharacters(in: .whitespaces).isEmpty else { return (nil, word(.needsDepot)) }
        var body: [String: JSONValue] = ["kind": .string(way), "isin": .string(code), "on_date": .string(Finance.Day(day).iso)]
        if let depot { body["account_id"] = .number(Double(depot)) } else {
            body["depot"] = .string(newDepot.trimmingCharacters(in: .whitespaces))
            body["institution"] = .string(bank.trimmingCharacters(in: .whitespaces))
        }
        let title = name.trimmingCharacters(in: .whitespaces)
        if !title.isEmpty { body["name"] = .string(title) }
        if !quantity.isEmpty {
            guard let units = Finance.number(quantity) else { return (nil, word(.notQuantity)) }
            body["quantity"] = .string("\(units)")
        } else if ["buy", "sell"].contains(way) { return (nil, word(.needsUnits)) }
        for (key, typed, name) in [("amount_cents", amount, Finance.Word.amount), ("fee_cents", fee, .fees), ("tax_cents", tax, .tax)] {
            if typed.isEmpty && key != "amount_cents" { continue }
            guard let cents = Finance.cents(typed) else { return (nil, word(.notAmount, ["what": word(name)])) }
            body[key] = .number(Double(cents))
        }
        return (body, nil)
    }

    private func send() async {
        error = nil
        busy = true
        defer { busy = false }
        do throws(HMError) {
            if kind == .trade {
                let (body, problem) = tradeBody()
                guard let body else { error = problem; return }
                try await model.client.addTrade(body)
                // A new depot has a chip of its own.
                if depot == nil { board.chips = nil }
            } else {
                guard let security, let value = Finance.number(price) else { error = word(.notPrice); return }
                try await model.client.addPrice(security: security, on: Finance.Day(day), price: "\(value)")
            }
            done()
            dismiss()
        } catch {
            if case .unauthenticated = error { dismiss(); model.expired() } else { self.error = SignInView.message(error) }
        }
    }
}
