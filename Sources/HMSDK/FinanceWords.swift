import Foundation

extension Finance {
    /// The words of HMFin's Accounts and Investments pages, in the three languages it has. They are
    /// its own (hmfin/i18n), so the phone and the web name a thing alike.
    public enum Word: CaseIterable, Sendable {
        case group, accounts, investments, invest, plan, papers, range, earlier, later, month, lastMonth, months3, months6, months12, year
        case lastYear, years3, years5, years10, span, from, to, apply, needs, recent, recentEmpty, watch, machine
        case flowEmpty, moneyIn, moneyOut, left, figures, quarterOf, perQuarter, perYearBars, noStatement
        case balanceEmpty, dotted, balanceWhat, groupsEmpty, buy, sell, dividend, interest, fee, fromStatement
        case fromTrade, fromHand, fromExchange, fetchNote, fetchDay, fetchBad, gainOf, priceOn, noPriceYet, noISIN
        case units, nothingHeld, notAmount, notISIN, needsUnits, needsDepot, needsName, notPrice, notQuantity
        case valueNote, valueHistoryNote, shares, noValue, value, cost, gain, unpriced, held, awards, awardsNote, vests, statements
        case statementLine, addsUp, addsNotUp, perYear, realised, income, taxWithheld, noTrade, trades, fromDocument
        case remove, addTrade, depot, newDepotOption, newDepot, bank, day, quantity, amount, fees, tax, addPrice
        case security, price, fetching, fetch, kind, name, add, shown, inAndOut, balances, outPerGroup, completeness
        case completenessNote, all, offline, cancel, retry, tooLong, removeQuestion
        case complete, missing, notCounted, yearBefore, yearAfter, roleSpending, roleCredit, roleInvestment

        /// `values` fill the `{name}` places.
        public func text(in lang: String, _ values: [String: String] = [:]) -> String {
            var text = lang == "de" ? words.de : lang == "ru" ? words.ru : words.en
            for (key, value) in values { text = text.replacingOccurrences(of: "{" + key + "}", with: value) }
            return text
        }

        private var words: (en: String, de: String, ru: String) {
            switch self {
            case .group: ("Group: {name}", "Gruppe: {name}", "Группа: {name}")
            case .accounts: ("Accounts", "Konten", "Счета")
            case .investments: ("Investments", "Anlagen", "Инвестиции")
            case .invest: ("Invest", "Anlagen", "Активы")
            case .plan: ("Plan", "Plan", "План")
            case .papers: ("Papers", "Papiere", "Бумаги")
            case .range: ("Time range", "Zeitraum", "Период")
            case .earlier: ("Earlier", "Früher", "Раньше")
            case .later: ("Later", "Später", "Позже")
            case .month: ("This month", "Dieser Monat", "Этот месяц")
            case .lastMonth: ("Last month", "Letzter Monat", "Прошлый месяц")
            case .months3: ("Last 3 months", "Letzte 3 Monate", "Последние 3 месяца")
            case .months6: ("Last 6 months", "Letzte 6 Monate", "Последние 6 месяцев")
            case .months12: ("Last 12 months", "Letzte 12 Monate", "Последние 12 месяцев")
            case .year: ("This year", "Dieses Jahr", "Этот год")
            case .lastYear: ("Last year", "Letztes Jahr", "Прошлый год")
            case .years3: ("Last 3 years", "Letzte 3 Jahre", "Последние 3 года")
            case .years5: ("Last 5 years", "Letzte 5 Jahre", "Последние 5 лет")
            case .years10: ("Last 10 years", "Letzte 10 Jahre", "Последние 10 лет")
            case .span: ("{a} to {b}", "{a} bis {b}", "{a} – {b}")
            case .from: ("From", "Von", "С")
            case .to: ("To", "Bis", "По")
            case .apply: ("Show range", "Zeitraum zeigen", "Показать период")
            case .needs: ("Needs a look", "Braucht einen Blick", "Требует взгляда")
            case .recent: ("Recent documents", "Letzte Dokumente", "Недавние документы")
            case .recentEmpty: ("Nothing here yet. Upload a statement or send one from the phone through HMC; it is read and accepted by itself.", "Noch nichts da. Lade einen Kontoauszug hoch oder schick ihn vom Handy über HMC; er wird selbstständig gelesen und übernommen.", "Пока ничего нет. Загрузите выписку или отправьте её с телефона через HMC; она будет прочитана и принята автоматически.")
            case .watch: ("Watch", "Beobachten", "Наблюдение")
            case .machine: ("written by a model", "von einem Modell geschrieben", "текст написан моделью")
            case .flowEmpty: ("Nothing booked in these months yet.", "In diesen Monaten ist noch nichts gebucht.", "За эти месяцы проводок пока нет.")
            case .moneyIn: ("In", "Eingang", "Приход")
            case .moneyOut: ("Out", "Ausgang", "Расход")
            case .left: ("Left", "Übrig", "Остаток")
            case .figures: ("Figures", "Zahlen", "Цифры")
            case .quarterOf: ("Q{q} {y}", "Q{q} {y}", "{q} кв. {y}")
            case .perQuarter: ("One pair of bars per quarter.", "Ein Balkenpaar je Quartal.", "Одна пара столбцов на квартал.")
            case .perYearBars: ("One pair of bars per year.", "Ein Balkenpaar je Jahr.", "Одна пара столбцов на год.")
            case .noStatement: ("no statement", "kein Auszug", "нет выписки")
            case .balanceEmpty: ("No statement with a closing balance yet.", "Noch kein Kontoauszug mit Schlusssaldo.", "Пока нет выписки с конечным остатком.")
            case .dotted: ("Dotted: no statement covers these days.", "Gepunktet: kein Kontoauszug deckt diese Tage ab.", "Пунктир: за эти дни выписки нет.")
            case .balanceWhat: ("Balance per account", "Saldo pro Konto", "Остаток по счетам")
            case .groupsEmpty: ("Nothing paid out in these months yet.", "In diesen Monaten wurde noch nichts ausgegeben.", "За эти месяцы расходов пока нет.")
            case .buy: ("Buy", "Kauf", "Покупка")
            case .sell: ("Sale", "Verkauf", "Продажа")
            case .dividend: ("Dividend", "Dividende", "Дивиденды")
            case .interest: ("Interest", "Zinsen", "Проценты")
            case .fee: ("Fee", "Gebühr", "Комиссия")
            case .fromStatement: ("depot statement", "Depotauszug", "выписка по портфелю")
            case .fromTrade: ("trade", "Handel", "сделка")
            case .fromHand: ("typed in", "von Hand eingetragen", "введено вручную")
            case .fromExchange: ("exchange", "Börse", "биржа")
            case .fetchNote: ("Last fetch {when}: {priced} of {held} held securities priced", "Letzter Abruf {when}: {priced} von {held} gehaltenen Wertpapieren mit Kurs", "Последняя загрузка {when}: цена есть у {priced} из {held} бумаг")
            case .fetchDay: (", trading day {day}", ", Handelstag {day}", ", торговый день {day}")
            case .fetchBad: (". Not reached: {venues}.", ". Nicht erreicht: {venues}.", ". Недоступно: {venues}.")
            case .gainOf: ("gain {gain}", "Gewinn {gain}", "прибыль {gain}")
            case .priceOn: ("{price} on {day}, {source}", "{price} am {day}, {source}", "{price} на {day}, {source}")
            case .noPriceYet: ("no price yet", "noch kein Kurs", "цены пока нет")
            case .noISIN: ("no ISIN yet", "noch keine ISIN", "ISIN ещё нет")
            case .units: ("{qty} units", "{qty} Stück", "{qty} шт.")
            case .nothingHeld: ("Nothing held yet.", "Noch nichts im Bestand.", "Пока ничего нет в портфеле.")
            case .notAmount: ("{what} is an amount in euro", "{what}: bitte einen Betrag in Euro angeben", "{what}: укажите сумму в евро")
            case .notISIN: ("{isin} is not a valid ISIN", "{isin} ist keine gültige ISIN", "{isin} не является допустимым ISIN")
            case .needsUnits: ("a buy or a sale has a quantity", "Ein Kauf oder Verkauf hat eine Stückzahl", "У покупки или продажи должно быть количество")
            case .needsDepot: ("a trade names its depot: account_id or depot", "Eine Transaktion nennt ihr Depot: Wähle eines aus oder gib einen Namen ein", "У сделки должен быть портфель: выберите его или введите название")
            case .needsName: ("a share needs a name", "ein Wertpapier braucht einen Namen", "у бумаги должно быть название")
            case .notPrice: ("price is a number per unit", "Der Kurs ist eine Zahl pro Stück", "Цена указывается числом за штуку")
            case .notQuantity: ("quantity is a number of units", "Die Stückzahl ist eine Zahl", "Количество должно быть числом")
            case .valueNote: ("Values use the latest statement, trade, exchange price or price you entered. Exchange prices are the last Xetra or Frankfurt trade, fetched daily.", "Die Werte beruhen auf dem neuesten Auszug, der letzten Transaktion, dem Börsenkurs oder einem Kurs, den du eingegeben hast. Börsenkurse sind der letzte Xetra- oder Frankfurt-Handel, täglich abgerufen.", "Стоимость берётся из последней выписки, сделки, биржевой цены или цены, введённой вами. Биржевые цены — это последняя сделка на Xetra или во Франкфурте, загружаются ежедневно.")
            case .valueHistoryNote: ("Depot values use the latest prices on record at month-end and at the end of the selected range. A line can stay flat until a newer price is recorded.", "Der Depotwert basiert auf den zuletzt erfassten Kursen zum Monatsende und zum Ende des gewählten Zeitraums. Die Linie kann flach bleiben, bis ein neuerer Kurs erfasst wird.", "Стоимость портфеля рассчитана по последним известным ценам на конец месяца и на конец выбранного периода. Линия может оставаться ровной до появления более свежей цены.")
            case .shares: ("Shares", "Wertpapiere", "Ценные бумаги")
            case .noValue: ("No investment account has a value in this range.", "Kein Anlagekonto hat in diesem Zeitraum einen Wert.", "Ни у одного инвестиционного счёта нет стоимости за этот период.")
            case .value: ("Value", "Wert", "Стоимость")
            case .cost: ("Cost of what is held", "Anschaffungskosten des Bestands", "Затраты на текущие позиции")
            case .gain: ("Gain not yet realised", "Nicht realisierter Gewinn", "Нереализованная прибыль")
            case .unpriced: ("Without a price, so not in the value: {names}. Add one under Trades.", "Ohne Kurs, daher nicht im Wert enthalten: {names}. Trage unter Transaktionen einen ein.", "Без цены, поэтому не вошли в стоимость: {names}. Добавьте цену в разделе «Сделки».")
            case .held: ("Held", "Bestand", "В портфеле")
            case .awards: ("Not yours yet", "Noch nicht übertragen", "Ещё не ваши")
            case .awardsNote: ("Stock awards a plan has promised, from the latest depot statement. They are in no total until they are handed over.", "Aktienzusagen aus dem neuesten Depotauszug. Sie zählen in keiner Summe, bis sie übertragen sind.", "Акции, обещанные по программе, из последней выписки депо. Они не входят в суммы, пока не переданы.")
            case .vests: ("from {day}", "ab {day}", "с {day}")
            case .statements: ("Depot statements", "Depotauszüge", "Выписки по счёту депо")
            case .statementLine: ("{open} at the start, {plus} in, {minus} out", "{open} zu Beginn, {plus} Zugang, {minus} Abgang", "{open} в начале, {plus} пришло, {minus} ушло")
            case .addsUp: ("adds up", "geht auf", "сходится")
            case .addsNotUp: ("does not add up", "geht nicht auf", "не сходится")
            case .perYear: ("Per year", "Pro Jahr", "По годам")
            case .realised: ("Gains realised", "Realisierte Gewinne", "Реализованная прибыль")
            case .income: ("Dividends and interest", "Dividenden und Zinsen", "Дивиденды и проценты")
            case .taxWithheld: ("Tax withheld", "Einbehaltene Steuer", "Удержанный налог")
            case .noTrade: ("No trade yet.", "Noch keine Transaktion.", "Сделок пока нет.")
            case .trades: ("Trades", "Transaktionen", "Сделки")
            case .fromDocument: ("from its document", "aus dem Dokument", "из документа")
            case .remove: ("Remove", "Entfernen", "Удалить")
            case .addTrade: ("Add a trade", "Transaktion hinzufügen", "Добавить сделку")
            case .depot: ("Depot", "Depot", "Портфель")
            case .newDepotOption: ("A new depot, named below", "Ein neues Depot, unten benannt", "Новый портфель, название ниже")
            case .newDepot: ("New depot's name", "Name des neuen Depots", "Название нового портфеля")
            case .bank: ("Its bank", "Die Bank", "Банк")
            case .day: ("Day", "Tag", "День")
            case .quantity: ("Units", "Stück", "Количество")
            case .amount: ("Amount, € (Kurswert or gross income)", "Betrag, € (Kurswert oder Bruttoertrag)", "Сумма, € (Kurswert или валовой доход)")
            case .fees: ("Fees, €", "Gebühren, €", "Комиссии, €")
            case .tax: ("Tax withheld, €", "Einbehaltene Steuer, €", "Удержанный налог, €")
            case .addPrice: ("Add a price", "Kurs hinzufügen", "Добавить цену")
            case .security: ("Security", "Wertpapier", "Ценная бумага")
            case .price: ("Price per unit, €", "Kurs pro Stück, €", "Цена за штуку, €")
            case .fetching: ("Fetching prices", "Kurse werden abgerufen", "Цены загружаются")
            case .fetch: ("Fetch exchange prices", "Börsenkurse abrufen", "Загрузить биржевые цены")
            case .kind: ("Kind", "Art", "Вид")
            case .name: ("Name", "Name", "Название")
            case .add: ("Add", "Hinzufügen", "Добавить")
            case .shown: ("Accounts shown", "Gezeigte Konten", "Показанные счета")
            case .inAndOut: ("In and out", "Ein- und Ausgänge", "Приход и расход")
            case .balances: ("Balances", "Salden", "Остатки")
            case .outPerGroup: ("Out per group", "Ausgaben nach Gruppe", "Расходы по группам")
            case .completeness: ("Data completeness", "Vollständigkeit der Daten", "Полнота данных")
            case .completenessNote: ("Green: statements cover the whole month. Red: a day of it is missing. Swipe or step through the years.", "Grün: Kontoauszüge decken den ganzen Monat ab. Rot: ein Tag davon fehlt. Wischen oder durch die Jahre blättern.", "Зелёный: выписки покрывают весь месяц. Красный: не хватает дня. Листайте годы жестом или кнопками.")
            case .complete: ("complete", "vollständig", "полный")
            case .missing: ("missing", "fehlt", "не хватает")
            case .notCounted: ("not counted", "nicht gezählt", "не учитывается")
            case .yearBefore: ("Year before", "Jahr davor", "Предыдущий год")
            case .yearAfter: ("Year after", "Jahr danach", "Следующий год")
            case .roleSpending: ("spending", "Ausgaben", "расходы")
            case .roleCredit: ("credit", "Kredit", "кредит")
            case .roleInvestment: ("investment", "Anlage", "вклад")
            case .all: ("Show all", "Alle zeigen", "Показать все")
            case .offline: ("Accounts and Investments need a connection.", "Konten und Anlagen brauchen eine Verbindung.", "Для счетов и инвестиций нужно соединение.")
            case .cancel: ("Cancel", "Abbrechen", "Отмена")
            case .retry: ("Try again", "Noch einmal", "Повторить")
            case .tooLong: ("A range is at most 30 years.", "Ein Zeitraum hat höchstens 30 Jahre.", "Период — не больше 30 лет.")
            case .removeQuestion: ("Remove this trade?", "Diese Transaktion entfernen?", "Удалить эту сделку?")
            }
        }
    }
}
