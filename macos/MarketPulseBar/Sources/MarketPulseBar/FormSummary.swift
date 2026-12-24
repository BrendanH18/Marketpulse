import Foundation

/// What the transaction form records, in plain words, over its buttons: "Buy 10 XEQT.TO at 42.00 CAD + 9.99
/// fee", "429.99 CAD", and under it "Everyday TFSA, Dec 11", so a slip shows before it's recorded. Worked out
/// from the same fields `TransactionEntry.arguments` sends, read the same way; it never changes what's sent.
struct FormSummary: Equatable {
  /// One sentence per type, so each language words it whole.
  let text: String
  /// The account, or both of a transfer, and the day.
  let place: String
  /// What it comes to; nil when it only moves or splits shares.
  var total: String?

  /// Nil until the entry can be saved and its account is listed. `code` is the currency it's recorded in, as
  /// `currency(of:…)` gives it. `target` names the account a transfer that's edited went to, for one that's
  /// archived and so not listed.
  static func transaction(
    _ entry: TransactionEntry, accounts: [DesktopAccount], code: String?, privacy: Bool, target: String? = nil,
    locale: Locale = .current
  ) -> FormSummary? {
    guard entry.isValid(locale: locale) else { return nil }
    guard let account = accounts.first(where: { String($0.id) == entry.account }) else { return nil }
    func value(_ text: String) -> Double { NumberInput.parse(text, locale: locale) ?? 0 }
    // Privacy mode hides quantities and amounts, as in the form's other hints.
    func shown(_ text: String) -> String { privacy ? Format.mask : text }
    /// A typed number exactly as Save sends it: the CLI gets the whole parsed value, so it's never
    /// rounded here (0.000000004 stays 0.000000004).
    func units(_ number: Double) -> String { shown(exact(number, minimumDecimals: 0, locale: locale)) }
    /// A typed price, fee or amount: as `units`, with at least two decimals.
    func typed(_ number: Double) -> String { shown(exact(number, minimumDecimals: 2, locale: locale)) }
    func money(_ text: String) -> String { code.map { "\(text) \($0)" } ?? text }
    /// A total worked out here, to the cent.
    func total(_ number: Double) -> String {
      money(shown(number.formatted(.number.locale(locale).precision(.fractionLength(2)))))
    }
    let symbol = entry.symbolCode
    let place = "\(account.name), \(shownDay(entry.date))"
    func amount(_ text: String) -> FormSummary {
      FormSummary(text: text, place: place, total: money(typed(value(entry.amount))))
    }
    switch entry.type {
    case "BUY", "SELL":
      let quantity = value(entry.quantity)
      let price = value(entry.price)
      let fees = value(entry.fees)
      let shares = units(quantity)
      let each = money(typed(price))
      let fee = typed(fees)
      if entry.type == "BUY" {
        // What the purchase costs: the shares plus the fee (`ledger` adds them to the cost base).
        let cost = total(quantity * price + fees)
        return FormSummary(
          text: fees == 0
            ? String(localized: "Buy \(shares) \(symbol) at \(each)")
            : String(localized: "Buy \(shares) \(symbol) at \(each) + \(fee) fee"),
          place: place, total: cost)
      }
      // What the sale brings in: the shares less the fee.
      return FormSummary(
        text: fees == 0
          ? String(localized: "Sell \(shares) \(symbol) at \(each)")
          : String(localized: "Sell \(shares) \(symbol) at \(each) - \(fee) fee"),
        place: place, total: total(quantity * price - fees))
    case "DRIP":
      let quantity = value(entry.quantity)
      let price = value(entry.price)
      let shares = units(quantity)
      let each = money(typed(price))
      return FormSummary(
        text: String(localized: "Reinvested dividend, \(shares) \(symbol) at \(each)"), place: place,
        total: total(quantity * price))
    case "TRANSFER":
      guard let target = accounts.first(where: { String($0.id) == entry.target })?.name ?? target else { return nil }
      let quantity = value(entry.quantity)
      let shares = units(quantity)
      let move = String(localized: "From \(account.name) to \(target), \(shownDay(entry.date))")
      // Shares always move at their cost base (`ledger._apply`). The market price only counts across
      // the registered line, where tax treats the move as a sale or a new cost base: elsewhere it
      // changes nothing, so it isn't mentioned. A blank price is sent as none, and so is 0.
      let price = entry.price.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : value(entry.price)
      guard entry.priceRequired && price > 0 else {
        return FormSummary(text: String(localized: "Transfer \(shares) \(symbol) at their cost base"), place: move)
      }
      let each = money(typed(price))
      return FormSummary(
        text: String(localized: "Transfer \(shares) \(symbol) at a market price of \(each)"), place: move,
        total: total(quantity * price))
    case "SPLIT":
      // Share counts, not amounts: privacy mode leaves them, as the split field's own hint does.
      let new = exact(value(entry.splitNew), minimumDecimals: 0, locale: locale)
      let old = exact(value(entry.splitOld), minimumDecimals: 0, locale: locale)
      return FormSummary(text: String(localized: "Split \(symbol), \(new) for \(old)"), place: place)
    case "ROC": return amount(String(localized: "Return of capital on \(symbol)"))
    case "DIVIDEND": return amount(String(localized: "Dividend from \(symbol)"))
    case "DEPOSIT": return amount(String(localized: "Deposit"))
    case "WITHDRAWAL": return amount(String(localized: "Withdrawal"))
    case "INTEREST":
      return amount(symbol.isEmpty ? String(localized: "Interest") : String(localized: "Interest from \(symbol)"))
    case "FEE": return amount(String(localized: "Fee"))
    default: return nil
    }
  }

  /// The currency the entry is recorded in, when the app can tell without a lookup: the one typed, the
  /// account's for an entry without a symbol, the one the account holds the symbol in, the one saved for the
  /// symbol's asset (an asset valued by hand, a GIC or a bond takes the account's), or the one its listing is
  /// known to trade in. The form sends it along. The engine picks the same one, but for the holding's: it
  /// doesn't look at that, nor convert an entry in another currency.
  static func currency(
    of entry: TransactionEntry, account: DesktopAccount?, holding: String?, assets: [DesktopAsset]?,
    known: KnownSymbol?
  ) -> String? {
    guard entry.usesCurrency else { return nil }
    if !entry.currencyCode.isEmpty { return entry.currencyCode }
    let symbol = entry.symbolCode
    if symbol.isEmpty { return entry.needsSymbol ? nil : account?.currency }
    if let holding { return holding }
    if let asset = assets?.first(where: { $0.symbol == symbol }) {
      if !asset.currency.isEmpty { return asset.currency }
      if asset.kind != "market" { return account?.currency }
    }
    return known?.currency
  }

  /// What the asset form records: a GIC or bond, an asset valued by hand, or a new valuation of one. Nil until
  /// it can be saved. `code` is the currency its figures are in.
  static func asset(
    _ entry: AssetEntry, accounts: [DesktopAccount], code: String?, privacy: Bool, locale: Locale = .current
  ) -> FormSummary? {
    guard entry.isValid(locale: locale), let value = NumberInput.parse(entry.value, locale: locale) else { return nil }
    let amount = privacy ? Format.mask : exact(value, minimumDecimals: 2, locale: locale)
    let total = code.map { "\(amount) \($0)" } ?? amount
    let day = shownDay(entry.date)
    if entry.kind == "VALUE" {
      return FormSummary(text: String(localized: "Value of \(entry.symbolCode)"), place: day, total: total)
    }
    guard let account = accounts.first(where: { String($0.id) == entry.account })?.name else { return nil }
    let place = "\(account), \(day)"
    guard entry.kind == "FIXED", let rate = NumberInput.parse(entry.rate, locale: locale) else {
      return FormSummary(text: String(localized: "Add \(entry.symbolCode)"), place: place, total: total)
    }
    let percent = (rate / 100).formatted(.percent.locale(locale).precision(.fractionLength(0...8)))
    let until = shownDay(entry.maturity)
    return FormSummary(
      text: String(localized: "Buy \(entry.symbolCode), earning \(percent) until \(until)"), place: place, total: total)
  }

  /// `number` with the fewest decimals, at least `minimumDecimals`, that read back as exactly the
  /// same value, grouped as the locale groups thousands; else as an editable field shows it.
  static func exact(_ number: Double, minimumDecimals: Int, locale: Locale = .current) -> String {
    let style = FloatingPointFormatStyle<Double>.number.locale(locale)
    for decimals in minimumDecimals...20 {
      let text = number.formatted(style.precision(.fractionLength(minimumDecimals...decimals)))
      if NumberInput.parse(text, locale: locale) == number { return text }
    }
    return NumberInput.editable(number, locale: locale)
  }
}

/// What the app already knows about the symbol in a form, from the snapshot it has. Never a lookup.
struct KnownSymbol: Equatable {
  /// "" when it has none, or only the symbol again.
  let name: String
  /// The currency its listing trades in; nil when the app can't be sure, and the engine will ask.
  let currency: String?
  /// The latest price, in `priceCurrency`; nil for what the market doesn't price.
  let price: Double?
  let priceCurrency: String?
  /// Alert thresholds use only an actual listing quote. A holding's price may have been converted.
  let listing: ListingQuote?
  /// The price comes from the offline cache.
  let stale: Bool

  init?(_ symbol: String, in desktop: DesktopPayload?) {
    guard !symbol.isEmpty, let desktop else { return nil }
    let position = desktop.positions.first { $0.symbol == symbol }
    let quote = desktop.status.watchlist.first { $0.symbol == symbol && $0.price > 0 }
    let asset = desktop.assets?.first { $0.symbol == symbol }
    if let quote {
      listing = ListingQuote(price: quote.price, currency: quote.currency)
    } else if let held = position?.listing {
      listing = held
    } else if let alert = desktop.alerts.first(where: { $0.symbol == symbol }),
      let price = alert.price, let currency = alert.currency
    {
      listing = ListingQuote(price: price, currency: currency)
    } else {
      listing = nil
    }
    guard listing != nil || position != nil || asset != nil else { return nil }
    let names = [position?.name, quote?.name, asset?.name].compactMap { $0 }
    name = names.first { !$0.isEmpty && $0.caseInsensitiveCompare(symbol) != .orderedSame } ?? ""
    let market = (position?.kind ?? asset?.kind ?? "market") == "market"
    price = market ? quote?.price ?? position?.price : nil
    priceCurrency = quote?.currency ?? position?.currency
    stale = position?.stale ?? desktop.status.stale
    // A holding's currency is the one its entries were recorded in, which can differ from the listing's.
    if let quote {
      currency = quote.currency
    } else if market, let recorded = position?.currency, Self.trades(symbol, in: recorded) {
      currency = recorded
    } else {
      currency = nil
    }
  }

  /// Whether a Yahoo symbol reads as one that trades in this currency: XEQT.TO in CAD, AAPL in USD, BTC-CAD
  /// in CAD. Other exchanges aren't told apart here.
  static func trades(_ symbol: String, in currency: String) -> Bool {
    if let dot = symbol.lastIndex(of: ".") {
      return currency == "CAD" && [".TO", ".V", ".NE", ".CN"].contains(symbol[dot...])
    }
    if let dash = symbol.lastIndex(of: "-"), symbol[dash...].count == 4 { return symbol[dash...] == "-\(currency)" }
    return currency == "USD"
  }
}
