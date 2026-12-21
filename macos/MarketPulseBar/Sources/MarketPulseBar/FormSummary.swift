import Foundation

/// The transaction form's entry in plain words ("Buy 10 XEQT.TO at 42.00 CAD + 9.99 fee = 429.99 CAD
/// in Everyday TFSA"), shown above Save so a slip shows before it's recorded. Worked out from the
/// same fields `TransactionEntry.arguments` sends, read the same way; it never changes what's sent.
enum FormSummary {
  /// One sentence per type, so each language words it whole. Nil until the entry can be saved and
  /// its account is listed: until then the form says what's missing instead. `storedSymbol` is the
  /// symbol saved on the entry being edited, which an edit keeps when the form doesn't send one.
  static func transaction(
    _ entry: TransactionEntry, accounts: [DesktopAccount], assets: [DesktopAsset]?, privacy: Bool,
    storedSymbol: String = "", locale: Locale = .current
  ) -> String? {
    guard entry.isValid(locale: locale) else { return nil }
    guard let account = accounts.first(where: { String($0.id) == entry.account }) else { return nil }
    let code = currency(of: entry, account: account, assets: assets, storedSymbol: storedSymbol)
    func value(_ text: String) -> Double { NumberInput.parse(text, locale: locale) ?? 0 }
    // Privacy mode hides quantities and amounts, as in the form's other hints.
    func shown(_ text: String) -> String { privacy ? Format.mask : text }
    /// A typed number exactly as Save sends it: the CLI gets the whole parsed value, so it's never
    /// rounded here (0.000000004 stays 0.000000004).
    func units(_ number: Double) -> String { shown(exact(number, minimumDecimals: 0, locale: locale)) }
    /// A typed price, fee or amount: as `units`, with at least two decimals.
    func typed(_ number: Double) -> String { shown(exact(number, minimumDecimals: 2, locale: locale)) }
    /// A total worked out here, to the cent.
    func cents(_ number: Double) -> String {
      shown(number.formatted(.number.locale(locale).precision(.fractionLength(2))))
    }
    func money(_ text: String) -> String { code.map { "\(text) \($0)" } ?? text }
    let symbol = entry.symbolCode
    let name = account.name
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
        let total = money(cents(quantity * price + fees))
        if fees == 0 { return String(localized: "Buy \(shares) \(symbol) at \(each) = \(total) in \(name)") }
        return String(localized: "Buy \(shares) \(symbol) at \(each) + \(fee) fee = \(total) in \(name)")
      }
      // What the sale brings in: the shares less the fee.
      let total = money(cents(quantity * price - fees))
      if fees == 0 { return String(localized: "Sell \(shares) \(symbol) at \(each) = \(total) from \(name)") }
      return String(localized: "Sell \(shares) \(symbol) at \(each) − \(fee) fee = \(total) from \(name)")
    case "DRIP":
      let quantity = value(entry.quantity)
      let price = value(entry.price)
      let shares = units(quantity)
      let each = money(typed(price))
      let total = money(cents(quantity * price))
      return String(localized: "Reinvested dividend: \(shares) \(symbol) at \(each) = \(total) in \(name)")
    case "TRANSFER":
      guard let target = accounts.first(where: { String($0.id) == entry.target })?.name else { return nil }
      let quantity = value(entry.quantity)
      let shares = units(quantity)
      // Shares always move at their cost base (`ledger._apply`). The market price only counts across
      // the registered line, where tax treats the move as a sale or a new cost base: elsewhere it
      // changes nothing, so it isn't mentioned. A blank price is sent as none, and so is 0.
      let price = entry.price.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : value(entry.price)
      guard entry.priceRequired && price > 0 else {
        return String(localized: "Transfer \(shares) \(symbol) from \(name) to \(target) at their cost base")
      }
      let each = money(typed(price))
      let total = money(cents(quantity * price))
      return String(
        localized: "Transfer \(shares) \(symbol) from \(name) to \(target) at a market price of \(each) = \(total)")
    case "SPLIT":
      // Share counts, not amounts: privacy mode leaves them, as the split field's own hint does.
      let new = exact(value(entry.splitNew), minimumDecimals: 0, locale: locale)
      let old = exact(value(entry.splitOld), minimumDecimals: 0, locale: locale)
      return String(localized: "Split \(symbol) in \(name): \(new) for \(old)")
    case "ROC":
      let amount = money(typed(value(entry.amount)))
      return String(localized: "Return of capital of \(amount) on \(symbol) in \(name)")
    case "DIVIDEND":
      let amount = money(typed(value(entry.amount)))
      return String(localized: "Dividend of \(amount) from \(symbol) in \(name)")
    case "DEPOSIT":
      let amount = money(typed(value(entry.amount)))
      return String(localized: "Deposit \(amount) into \(name)")
    case "WITHDRAWAL":
      let amount = money(typed(value(entry.amount)))
      return String(localized: "Withdraw \(amount) from \(name)")
    case "INTEREST":
      let amount = money(typed(value(entry.amount)))
      return String(localized: "Interest of \(amount) in \(name)")
    case "FEE":
      let amount = money(typed(value(entry.amount)))
      return String(localized: "Fee of \(amount) charged to \(name)")
    default:
      return nil
    }
  }

  /// The currency the entry is recorded in, when the app can tell without a lookup: the one typed,
  /// the account's for an entry without a symbol, or the one saved for the symbol's asset (an asset
  /// valued by hand, a GIC or a bond takes the account's), as `Tracker.resolve_currency` picks it.
  /// Otherwise nil, and the summary leaves the currency out: the engine then uses the listing's
  /// currency, which only a quote can tell.
  static func currency(
    of entry: TransactionEntry, account: DesktopAccount, assets: [DesktopAsset]?, storedSymbol: String = ""
  ) -> String? {
    guard entry.usesCurrency else { return nil }
    if !entry.currencyCode.isEmpty { return entry.currencyCode }
    // The symbol the engine works the currency out from: the one sent, or for an edit that sends
    // none (interest paid by a security, say), the one already saved, which `txn edit` keeps.
    let symbol = entry.needsSymbol ? entry.symbolCode : storedSymbol.trimmingCharacters(in: .whitespaces).uppercased()
    if symbol.isEmpty { return account.currency }
    guard let asset = assets?.first(where: { $0.symbol == symbol }) else { return nil }
    if !asset.currency.isEmpty { return asset.currency }
    return asset.kind == "market" ? nil : account.currency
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
