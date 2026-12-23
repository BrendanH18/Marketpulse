import Foundation

// What the workspaces work out from a payload, without a view, so scripts/check_native_bridge.swift can
// check it. Each goes through its rows once: ask once per payload, not once per row or per pointer move.

/// The holdings that moved the portfolio most today, in money, and what everything else adds up to.
struct Movers: Equatable {
  /// Largest move first, up or down.
  let rows: [DesktopSecurity]
  /// The rest of the day's change, so the rows and this add up to it: smaller moves, the interest on GICs and
  /// bonds, and rounding. nil when it isn't known, as when something held has no price.
  let others: Double?

  /// `total` is the portfolio's change today, which the list adds up to: what prices did, without what
  /// exchange rates did. A GIC or a bond has no price that moves.
  init(_ securities: [DesktopSecurity], total: Double?, limit: Int) {
    let held = securities.filter(\.held)
    let moved = held.filter { $0.kind == "market" && ($0.dayChange ?? 0) != 0 }
    let ranked = moved.sorted {
      let (a, b) = (abs($0.dayChange ?? 0), abs($1.dayChange ?? 0))
      return a == b ? $0.symbol < $1.symbol : a > b
    }
    rows = Array(ranked.prefix(limit))
    let shown = rows.reduce(0) { $0 + ($1.dayChange ?? 0) }
    others = held.contains { $0.dayChange == nil } ? nil : total.map { cents($0 - shown) }
  }
}

// What an account comes to, as every page shows it: the engine's own totals. The sum of rounded rows can be a cent off.
extension DesktopPayload {
  /// Largest first.
  var accountsByValue: [DesktopAccount] {
    accounts.sorted { (value(of: $0) ?? -.infinity, $1.id) > (value(of: $1) ?? -.infinity, $0.id) }
  }

  /// What's in it without a price or an exchange rate isn't counted, as in net worth: only the figures under
  /// `status` do without it. An older engine has no others.
  func value(of account: DesktopAccount) -> Double? { account.value ?? row(account)?.value }

  /// Everything in the account has a price and an exchange rate. When something doesn't, `value(of:)` and net worth
  /// leave it out, and the engine gives the account no value of its own. An older engine gives none to any account.
  func countsAll(_ account: DesktopAccount) -> Bool { securities == nil || account.value != nil }
  var complete: Bool { accounts.allSatisfy(countsAll) }

  /// Today's change in percent, or nil when there's none to give.
  func dayPct(of account: DesktopAccount) -> Double? {
    row(account).flatMap { dayPercent($0.dayChangePct, of: account.dayChange, to: value(of: account)) }
  }

  private func row(_ account: DesktopAccount) -> AccountRow? { status.accounts.first { $0.name == account.name } }

  /// There's more than one account to share a positive net worth, and every share lies between 0 and 100%. An
  /// account in debt (overdrawn cash) has a negative share and pushes the others' past the whole, which reads
  /// as nonsense, so then no row shows one. The tolerance absorbs rounding left in a cash balance.
  var sharesNetWorth: Bool {
    accounts.count > 1 && (status.netWorth ?? 0) > 0
      && status.accounts.allSatisfy { (-0.05...100.05).contains($0.weight) }
  }

  /// The account's share of net worth ("23.4%"), masked in privacy mode, as every share is.
  func share(of account: DesktopAccount) -> String? {
    guard sharesNetWorth, let weight = account.weight ?? row(account)?.weight else { return nil }
    return shownShare(weight)
  }

  /// "100%" under the accounts' shares, or nil when one of them isn't known.
  var sharesTotal: String? {
    accounts.allSatisfy { share(of: $0) != nil } ? status.privacy ? Format.mask : 100.formatted(.percent) : nil
  }

  /// A share of net worth, given in percent. Privacy mode masks it: with one amount known, it gives away the others.
  func shownShare(_ weight: Double) -> String { status.privacy ? Format.mask : shownPercent(weight) }

  /// The ones of these entries that the ledger still has.
  func still(_ entries: Set<Int>) -> Set<Int> {
    entries.isEmpty ? entries : entries.intersection(activity.lazy.map(\.id))
  }

  /// Whether the ledger still has what was selected. A symbol stays once it's sold: its gain, its income and its
  /// entries are still there to read. An older engine doesn't say which ones those are.
  func has(_ id: HoldingsRow.ID) -> Bool {
    switch id {
    case .account(let id): accounts.contains { $0.id == id }
    case .position(_, let symbol), .security(let symbol): securities?.contains { $0.symbol == symbol } ?? true
    case .cash(let account, let currency):
      cash?.contains { (account == 0 || $0.accountId == account) && $0.currency == currency && $0.amount != 0 } ?? false
    case .total: true
    }
  }

  /// The account a new entry starts in: the only one, the only one that holds its symbol, the one the window is
  /// narrowed to, the one named in Settings › Portfolio, or the one the latest entry went to.
  func usualAccount(for symbol: String = "", narrowedTo filter: Int = 0) -> String {
    if accounts.count == 1 { return String(accounts[0].id) }
    let holders = Set(positions.lazy.filter { $0.symbol == symbol }.map(\.accountId))
    let latest = activity.max { $0.id < $1.id }?.accountId
    return [holders.count == 1 ? holders.first : nil, filter, settings?.defaultAccountId, latest].compactMap { $0 }
      .first { id in accounts.contains { $0.id == id } }.map(String.init) ?? ""
  }
}

// What net worth and today's change are made of, for the words beside them.
extension DesktopPayload {
  var moneyMoved: MoneyMoved { MoneyMoved(flows: flows, late: lateFlows) }

  static var incompleteNote: String {
    String(localized: "Net worth leaves out what has no price or no exchange rate.")
  }

  static var justBoughtNote: String {
    String(
      localized: "Today's change for what you just bought starts from the previous close, not from the price you paid.")
  }

  /// What's held and was bought on the day its price change is of. The change is the whole day's, whatever was paid.
  func justBought(today: Int = DayNumber.today) -> Set<String> {
    // Before the market opens, and over a weekend, it's still the last trading day's.
    var day = status.marketState == "PRE" ? today - 1 : today
    while (day - 4) % 7 > 4 { day -= 1 }  // January 5, 1970 was a Monday
    let since = DayNumber.text(day)
    let bought = Set(activity.prefix { $0.date >= since }.filter { ["BUY", "DRIP"].contains($0.type) }.map(\.symbol))
    guard !bought.isEmpty else { return [] }
    return bought.intersection(
      (securities ?? []).filter { $0.held && $0.kind == "market" && ($0.dayChange ?? 0) != 0 }.map(\.symbol))
  }

  /// What the figures don't say by themselves, for their tooltip.
  var figureNotes: String {
    [complete ? nil : Self.incompleteNote, justBought().isEmpty ? nil : Self.justBoughtNote].compactMap { $0 }
      .joined(separator: "\n")
  }
}

extension ContributionRoom {
  /// The room there was before any of it was used: "$14,000.00 on Jan 1, 2025 + $7,000.00 of new limits". With
  /// `used`, less what was, so that it comes to what's left.
  func words(privacy: Bool, used: Bool = false, locale: Locale = .current) -> String {
    func money(_ value: Double) -> String { Format.money(value, "CAD", privacy: privacy) }
    let day = shownDay("\(asOfYear)-01-01", locale: locale)
    var words = String(localized: "\(money(startingRoom)) on \(day)")
    if let newLimits, newLimits > 0 { words += " + " + String(localized: "\(money(newLimits)) of new limits") }
    if let back = withdrawalsAddedBack, back > 0 {
      words += " + " + String(localized: "\(money(back)) of withdrawals added back")
    }
    if let forfeited, forfeited > 0.005 {
      words += " - " + String(localized: "\(money(forfeited)) above the plan's limits")
    }
    if used, let contributions, contributions > 0 {
      words += " - " + String(localized: "\(money(contributions)) contributed")
    }
    return words
  }
}

/// The sum of some rows of the Holdings table, in the base currency.
struct HoldingsTotal: Equatable {
  var value = 0.0
  /// nil when no row has one, as when they're all cash; so is the change today.
  var gain: Double?
  var dayChange: Double?
  /// Percent of net worth.
  var weight = 0.0
  /// Rows in the sums, and rows without a value, such as a holding without a price: left out of them.
  var valued = 0
  var unvalued = 0

  mutating func add(value: Double?, gain: Double? = nil, dayChange change: Double? = nil, weight: Double? = nil) {
    guard let value else {
      unvalued += 1
      return
    }
    valued += 1
    self.value += value
    self.weight += weight ?? 0
    if let gain { self.gain = (self.gain ?? 0) + gain }
    if let change { dayChange = (dayChange ?? 0) + change }
  }

  mutating func add(_ position: DesktopPosition) {
    add(value: position.value, gain: position.gain, dayChange: position.dayChange, weight: position.weight)
  }

  /// Cash has a value and a share, but no gain. `netWorth` gives its share.
  mutating func add(_ cash: DesktopCash, netWorth: Double?) {
    add(value: cash.value, weight: cash.share(of: netWorth))
  }
}

extension DesktopCash {
  /// Percent of net worth, or nil when that isn't positive: a share of it means nothing then.
  func share(of netWorth: Double?) -> Double? {
    guard let value, let netWorth, netWorth > 0 else { return nil }
    return value / netWorth * 100
  }
}

/// One account's rows in the Holdings table: what it holds, its cash, and their total.
struct AccountHoldings: Identifiable {
  var id: Int { account.id }
  let account: DesktopAccount
  let positions: [DesktopPosition]
  let cash: [DesktopCash]
  let total: HoldingsTotal

  /// In the accounts' order, without those that have no row. `positions` keep the order they come in, so
  /// filter and sort them first. `cash` is every balance to show: none under a search for a symbol.
  static func grouped(
    _ positions: [DesktopPosition], cash: [DesktopCash], accounts: [DesktopAccount], netWorth: Double?
  ) -> [AccountHoldings] {
    let held = Dictionary(grouping: positions, by: \.accountId)
    // An account that tracks cash has a row of zero for a currency it has spent.
    let balances = Dictionary(grouping: cash.filter { $0.amount != 0 }, by: \.accountId)
    return accounts.compactMap { account in
      let (positions, cash) = (held[account.id] ?? [], balances[account.id] ?? [])
      guard !positions.isEmpty || !cash.isEmpty else { return nil }
      var total = HoldingsTotal()
      for position in positions { total.add(position) }
      for balance in cash { total.add(balance, netWorth: netWorth) }
      return AccountHoldings(account: account, positions: positions, cash: cash, total: total)
    }
  }
}

/// What was recorded on one day.
struct LedgerDay: Identifiable {
  /// How the value chart marks a day: money that moved or a trade stands taller than income.
  enum Kind {
    case activity, income
  }

  var id: String { date }
  let date: String
  /// Latest recorded first, as in Activity.
  let entries: [DesktopTransaction]
  var kind: Kind { entries.allSatisfy { ActivityKind.of($0.type) == .income } ? .income : .activity }
}

extension [DesktopTransaction] {
  /// The entries with these ids. For a few of them: one pass, whatever the ledger's length.
  func withIDs(_ ids: Set<Int>) -> [Int: DesktopTransaction] {
    guard !ids.isEmpty else { return [:] }
    return Dictionary(filter { ids.contains($0.id) }.map { ($0.id, $0) }) { first, _ in first }
  }

  /// The days with an entry from `first` to `last`, both included, oldest first.
  func byDay(from first: String, through last: String) -> [LedgerDay] {
    // ISO days compare as text, and the same day's entries keep their order.
    Dictionary(grouping: filter { first <= $0.date && $0.date <= last }, by: \.date)
      .map { LedgerDay(date: $0.key, entries: $0.value) }
      .sorted { $0.date < $1.date }
  }
}

extension [LedgerFlow] {
  /// The net money added between two saved values: after the day of `first`, whose value already has that
  /// day's, through the day of `last`.
  func added(after first: String, through last: String) -> Double {
    cents(reduce(0) { first < $1.date && $1.date <= last ? $0 + $1.value : $0 })
  }
}

/// The money put in or taken out over a time, for saying what a change in value is made of.
struct MoneyMoved {
  /// On the ledger's dates. nil when it isn't known.
  let flows: [LedgerFlow]?
  /// Where those dates aren't when a saved value changed: an entry made after its date counts as less on that
  /// date, and as more on the day it was made. nil when that can't be told, and from older engines.
  let late: [LedgerFlow]?

  /// The net amount added after the day of `first`, whose saved value was `value`, through the day of `last`.
  /// nil when it isn't known, or the ledger's dates don't say.
  func added(after first: String, at value: Double, through last: String) -> Double? {
    isLate(after: first, at: value, through: last) ? nil : flows?.added(after: first, through: last)
  }

  /// A good part of the change comes from entries dated outside this time and made during it, or the reverse.
  /// One dated and made inside it cancels out.
  func isLate(after first: String, at value: Double, through last: String) -> Bool {
    abs(late?.added(after: first, through: last) ?? 0) > abs(value) * ValueChange.noticed
  }
}

/// Rounded as the engine rounds money, so sums of cents don't end in 0.30000000000000004.
private func cents(_ value: Double) -> Double {
  let rounded = (value * 100).rounded() / 100
  return rounded == 0 ? 0 : rounded  // never "-$0.00"
}

/// An entry typed as a sentence: "buy 10 xeqt 35.10", "deposit 500 in tfsa", "vendre 5 vfv à 120,50".
struct TypedEntry {
  /// The transaction form filled in with what was typed. A field that wasn't typed stays blank, and a
  /// word that can't be placed gives none: it never guesses. The form checks the rest. What can be meant in
  /// more than one way, such as "tfsa" with two of them, gives an entry for each.
  ///
  /// A trade's first number is its quantity and the second its price, as in the CLI; "at" or "@" marks a
  /// price. The account comes after "in", or last. `symbols` are the ones the user has: "xeqt" is
  /// XEQT.TO when that's the only one it can be.
  static func parse(
    _ text: String, accounts: [DesktopAccount], symbols: [String], locale: Locale = .current
  ) -> [TransactionEntry] {
    readings(of: text.split(whereSeparator: \.isWhitespace).map(String.init), locale: locale)
      .flatMap { reading -> [TransactionEntry] in
        var words = reading[...]
        guard let verb = words.popFirst(), let type = types[plain(verb)] else { return [] }
        var typed = TypedEntry(accounts: accounts, symbols: symbols, locale: locale)
        typed.entry.type = type
        while let word = words.popFirst() {
          guard typed.place(word, before: &words) else { return [] }
        }
        return typed.finished()
      }
  }

  /// The words in every way their numbers can be read. Where thousands are grouped with a space, "1 250" is one
  /// number or two, but "1 000" only one: nobody writes a number "000".
  private static func readings(of words: [String], locale: Locale) -> [[String]] {
    let grouped = locale.groupingSeparator?.allSatisfy(\.isWhitespace) == true
    var readings: [[String]] = [[]]
    for word in words {
      // French writes "500 $".
      if word == "$", readings[0].last?.first?.isNumber == true { continue }
      let group = grouped && word.wholeMatch(of: #/[0-9]{3}([.,][0-9]+)?\$?/#) != nil
      readings = readings.flatMap { reading -> [[String]] in
        guard group, let last = reading.last, last.wholeMatch(of: #/[1-9][0-9]{0,2}( [0-9]{3})*/#) != nil else {
          return [reading + [word]]
        }
        let joined: [String] = reading.dropLast() + ["\(last) \(word)"]
        return word.hasPrefix("0") ? [joined] : [joined, reading + [word]]
      }
      // An entry has two numbers at most. More are never read, however many ways there are.
      readings = Array(readings.prefix(8))
    }
    return readings
  }

  private let accounts: [DesktopAccount]
  private let symbols: [String]
  private let locale: Locale
  private var entry = TransactionEntry()
  /// The numbers typed so far, without a price marked as one.
  private var numbers: [String] = []
  /// The accounts the one that was typed can be.
  private var named: [DesktopAccount] = []

  private init(accounts: [DesktopAccount], symbols: [String], locale: Locale) {
    self.accounts = accounts
    self.symbols = symbols
    self.locale = locale
  }

  private var priced: Bool { entry.trade || entry.type == "DRIP" }
  private var needsSymbol: Bool { entry.needsSymbol && entry.symbol.isEmpty }

  /// Puts `word` in its field, with the ones after it that belong to it. False when it has none.
  private mutating func place(_ word: String, before rest: inout ArraySlice<String>) -> Bool {
    let lower = word.lowercased()
    if word.hasPrefix("@") || ["at", "à"].contains(lower) {
      let price = word.count > 1 && word.hasPrefix("@") ? String(word.dropFirst()) : rest.popFirst()
      guard priced, entry.price.isEmpty, let number = price.flatMap(number) else { return false }
      entry.price = number
      return true
    }
    if ["in", "into", "from", "dans"].contains(lower) {
      if place(account: rest, after: &rest) { return true }
      // "dividend 50 from xeqt"
      return lower == "from" && entry.type == "DIVIDEND" && needsSymbol && rest.first.map(isSymbol) == true
    }
    // "dividend of 50", "frais de 5". A trade has no such word: "buy de 10" is Deere, as DE is for who has it.
    if ["of", "de"].contains(lower), !priced, !(needsSymbol && symbols.contains(lower.uppercased())),
      rest.first.flatMap(number) != nil
    {
      return true
    }
    if ["on", "le"].contains(lower), let date = rest.first, LedgerDate.date(date) != nil {
      return true
    }
    if LedgerDate.date(word) != nil {
      guard entry.date.isEmpty else { return false }
      entry.date = word
      return true
    }
    if let number = number(word) {
      numbers.append(number)
      return true
    }
    if needsSymbol {
      // "10 shares of XEQT", "10 actions de XEQT". DE is also a symbol, so "de" only before another one.
      if ["shares", "units", "actions", "parts"].contains(lower) { return true }
      if ["of", "de"].contains(lower), let next = rest.first, isSymbol(next) { return true }
      guard isSymbol(word) else { return false }
      entry.symbol = symbol(word)
      return true
    }
    let currency = (!numbers.isEmpty || !entry.price.isEmpty) && Self.currencies.contains(word.uppercased())
    var after = rest
    let account = place(account: ([word] + rest)[...], after: &after)
    // An account named "USD": there's no telling which one is meant.
    if account && currency { return false }
    if account {
      rest = after
      return true
    }
    guard currency, entry.currency.isEmpty else { return false }
    entry.currency = word.uppercased()
    return true
  }

  /// The accounts the first of `words` name, by their name or else their type.
  private mutating func place(account words: ArraySlice<String>, after rest: inout ArraySlice<String>) -> Bool {
    let typed = words.map(Self.plain)
    func length(_ name: String) -> Int? {
      let name = Self.plain(name).split(whereSeparator: \.isWhitespace).map(String.init)
      return !name.isEmpty && typed.starts(with: name) ? name.count : nil
    }
    var found = accounts.compactMap { account in length(account.name).map { (account, $0) } }
    if found.isEmpty {
      found = accounts.compactMap { account in
        (length(account.type) ?? length(DesktopAccount.typeLabel(account.type))
          ?? Self.frenchTypes[account.type].flatMap(length)).map { (account, $0) }
      }
    }
    // The longest name wins: "TFSA USD" over "TFSA".
    let longest = found.map(\.1).max()
    found.removeAll { $0.1 != longest }
    guard named.isEmpty, let longest else { return false }
    named = found.map(\.0)
    rest = words.dropFirst(longest)
    return true
  }

  private func finished() -> [TransactionEntry] {
    var (entry, numbers) = (entry, numbers)
    if priced && numbers.count == 2 && entry.price.isEmpty { entry.price = numbers.removeLast() }
    guard numbers.count <= 1 else { return [] }
    if priced { entry.quantity = numbers.first ?? "" } else { entry.amount = numbers.first ?? "" }
    guard !named.isEmpty else { return [entry] }
    return named.map { account in
      entry.account = String(account.id)
      return entry
    }
  }

  /// `word` as typed, without a dollar sign or spaces between thousands, when it reads as a number.
  private func number(_ word: String) -> String? {
    let text = word.trimmingCharacters(in: ["$"]).replacing(" ", with: "")
    guard let first = text.first, first.isNumber || first == "." || first == ",",
      NumberInput.parse(text, locale: locale) != nil
    else { return nil }
    return text
  }

  private func isSymbol(_ word: String) -> Bool {
    let characters = word.lowercased()
    return characters.allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789.-^=".contains($0) }
      && characters.contains(where: \.isLetter) && !["at", "in", "into", "from", "dans"].contains(characters)
  }

  private func symbol(_ word: String) -> String {
    let code = word.uppercased()
    if symbols.contains(code) { return code }
    let listings = symbols.filter { $0.hasPrefix(code + ".") }
    return listings.count == 1 ? listings[0] : code
  }

  /// In English and French, whichever language the app is in, without accents.
  private static let types = [
    "buy": "BUY", "bought": "BUY", "acheter": "BUY", "achat": "BUY",
    "sell": "SELL", "sold": "SELL", "vendre": "SELL", "vente": "SELL",
    "deposit": "DEPOSIT", "deposer": "DEPOSIT", "depot": "DEPOSIT",
    "withdraw": "WITHDRAWAL", "withdrawal": "WITHDRAWAL", "retirer": "WITHDRAWAL", "retrait": "WITHDRAWAL",
    "dividend": "DIVIDEND", "dividende": "DIVIDEND",
    "interest": "INTEREST", "interet": "INTEREST", "interets": "INTEREST",
    "fee": "FEE", "fees": "FEE", "frais": "FEE",
    "drip": "DRIP",
  ]
  private static let currencies = Set(Locale.commonISOCurrencyCodes)
  /// What an account type is called in French. The English names are the types themselves.
  private static let frenchTypes = [
    "TFSA": "CELI", "RRSP": "REER", "FHSA": "CELIAPP", "RESP": "REEE", "LIRA": "CRI", "RRIF": "FERR",
  ]

  /// Lower case, without accents.
  private static func plain(_ word: String) -> String {
    word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
  }
}
