import Foundation

// What Holdings shows, worked out from a payload without a view, so that scripts/check_native_models.swift
// can check it. `HoldingsBook` is made once for each version of the portfolio; the table and the details
// ask it for rows as the search, the sort and the selection move.

/// A symbol in one account, or across the person's accounts: what a row of the table shows and sorts by.
protocol Holding: Identifiable where ID == String {
  var symbol: String { get }
  var name: String { get }
  /// "" across accounts.
  var account: String { get }
  var quantity: Double { get }
  var price: Double? { get }
  var value: Double? { get }
  var gain: Double? { get }
  var gainPct: Double? { get }
  var dayChange: Double? { get }
  var dayChangePct: Double? { get }
  var stale: Bool { get }
}

extension DesktopPosition: Holding {}
extension DesktopSecurity: Holding {
  var account: String { "" }

  /// Only some of its positions: what they come to, as the engine adds up all of them.
  func only(_ positions: [DesktopPosition]) -> DesktopSecurity {
    func sum(_ figure: (DesktopPosition) -> Double?) -> Double? {
      let known = positions.compactMap(figure)
      return known.count == positions.count ? known.reduce(0, +) : nil
    }
    var part = self
    part.quantity = positions.reduce(0) { $0 + $1.quantity }
    (part.value, part.book, part.gain, part.dayChange) = (sum(\.value), sum(\.book), sum(\.gain), sum(\.dayChange))
    part.gainPct = part.gain.flatMap { gain in part.book.flatMap { $0 == 0 ? nil : gain / $0 * 100 } }
    // The accounts left out can have it in another currency, or a GIC bought at another price.
    part.currency = Set(positions.map(\.currency)).count == 1 ? positions[0].currency : nil
    let native = part.currency == nil ? nil : sum { p in p.price.map { $0 * p.quantity } }
    part.price = native.map { $0 / part.quantity }
    part.weight = sum(\.weight)
    return part
  }
}

/// What the controls over the table let through, and in which order.
struct HoldingsFilter: Equatable {
  var search = ""
  /// 0 for every account.
  var account = 0
  /// An `AssetClassOption` key, or "" for every class.
  var assetClass = ""
  /// Under their accounts, rather than one row for a symbol held in several of them.
  var grouped = true
  var sort = LedgerSort<HoldingsColumn>.standard

  var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// An account's rows are all there, or none of them.
  var wholeAccounts: Bool { query.isEmpty && assetClass.isEmpty }
}

/// One row: a holding, a cash balance, the account the ones under it are in, or the total. nil is unknown,
/// and reads "—".
struct HoldingsRow: Identifiable, Equatable {
  enum ID: Hashable {
    case account(Int)
    case position(account: Int, symbol: String)
    case security(String)
    /// Account 0 is every account.
    case cash(account: Int, currency: String)
    case total

    var symbol: String? {
      switch self {
      case .position(_, let symbol), .security(let symbol): symbol
      case .account, .cash, .total: nil
      }
    }
  }
  /// Why a row has no value.
  enum Missing { case price, rate }

  let id: ID
  let title: String
  /// The second line.
  var detail = ""
  /// The second line has no room for all of this.
  var explained = ""
  var quantity: Double?
  /// Of one unit, in `currency`. For cash in another currency, its exchange rate.
  var price: Double?
  var currency = ""
  /// The price is personal: what the owner says something is worth, or the whole value of a GIC.
  var masksPrice = false
  /// The price comes from the offline cache.
  var stale = false
  /// How old that price is, or which other provider it came from.
  var note: String?
  /// In the base currency, like the gain and the change.
  var value: Double?
  /// Percent of net worth.
  var weight: Double?
  var gain: Double?
  var gainPct: Double?
  var dayChange: Double?
  var dayChangePct: Double?
  var missing: Missing?
  /// How many of the rows a sum is of have no value: they aren't in it.
  var unvalued = 0

  /// The account's own totals, as on every other page, in place of the sum of its rows. Its gain and its change are
  /// unknown when a price is missing, and blank when it holds only cash. An older engine has only the sum.
  func with(totalsOf account: DesktopAccount, in payload: DesktopPayload) -> HoldingsRow {
    var row = self
    let known = unvalued == 0
    row.value = payload.value(of: account) ?? value
    row.gain = gain == nil ? nil : account.gain ?? (known ? gain : nil)
    row.dayChange = dayChange == nil ? nil : account.dayChange ?? (known ? dayChange : nil)
    return row
  }

  var isAccount: Bool { if case .account = id { true } else { false } }
  var isCash: Bool { if case .cash = id { true } else { false } }
}

struct HoldingsTable {
  let rows: [HoldingsRow]
  let total: HoldingsRow
  /// A price comes from the offline cache, and its row says so.
  let stale: Bool
  /// A row has no value for want of an exchange rate.
  let unrated: Bool
  private let ids: Set<HoldingsRow.ID>

  init(rows: [HoldingsRow], total: HoldingsRow) {
    self.rows = rows
    self.total = total
    stale = rows.contains(where: \.stale)
    unrated = rows.contains { $0.missing == .rate }
    ids = Set(rows.map(\.id))
  }

  func contains(_ id: HoldingsRow.ID) -> Bool { ids.contains(id) }

  /// The row for what `id` was selected as in another grouping: the same symbol, or the same currency.
  func counterpart(of id: HoldingsRow.ID) -> HoldingsRow.ID? {
    if contains(id) { return id }
    switch id {
    case .position(_, let symbol), .security(let symbol): return row(symbol: symbol)
    case .cash(_, let currency):
      return rows.first { if case .cash(_, currency) = $0.id { true } else { false } }?.id
    case .account, .total: return nil
    }
  }

  /// The row of a symbol; the largest of them when it's in several accounts.
  func row(symbol: String) -> HoldingsRow.ID? {
    rows.filter { $0.id.symbol == symbol }.max { ($0.value ?? 0) < ($1.value ?? 0) }?.id
  }
}

/// Everything the details say about one symbol. Held or not: a symbol that was sold keeps its entries.
struct HoldingSubject {
  let security: DesktopSecurity
  /// Largest first.
  let positions: [DesktopPosition]
  let asset: DesktopAsset?
  let alerts: [DesktopAlert]
  /// The latest ones, newest first.
  let entries: [DesktopTransaction]
  let entryCount: Int
  /// The day the current holding began.
  let since: String?
}

final class HoldingsBook {
  /// The versions of the ledger and of the values this is made from, and whether amounts are masked.
  struct Key: Equatable, Sendable {
    let ledger: Int
    let values: Int
    let privacy: Bool
  }
  static let shownEntries = 8

  let key: Key
  let payload: DesktopPayload
  private let index: ActivityIndex?
  /// Writes a ledger day as people read it.
  private let day: (String) -> String
  private var kept: (filter: HoldingsFilter, table: HoldingsTable)?
  private var subjects: [String: HoldingSubject] = [:]

  init(_ payload: DesktopPayload, index: ActivityIndex?, key: Key, day: @escaping (String) -> String) {
    (self.payload, self.index, self.key, self.day) = (payload, index, key, day)
  }

  private lazy var accounts = Dictionary(payload.accounts.map { ($0.id, $0.name) }) { first, _ in first }
  private lazy var securities = Dictionary((payload.securities ?? []).map { ($0.symbol, $0) }) { first, _ in first }
  private lazy var assets = Dictionary((payload.assets ?? []).map { ($0.symbol, $0) }) { first, _ in first }
  private lazy var positions = Dictionary(grouping: payload.positions, by: \.symbol)
    .mapValues { $0.sorted { ($0.value ?? 0) > ($1.value ?? 0) } }
  private lazy var cash = (payload.cash ?? []).filter { $0.amount != 0 }

  /// Nothing to list, whatever the filters.
  var isEmpty: Bool { payload.positions.isEmpty && cash.isEmpty }

  /// The asset classes held, in the engine's order.
  private(set) lazy var classes: [AssetClassOption] = {
    let held = Set(payload.positions.map(\.assetClass))
    return AssetClassOption.all.filter { held.contains($0.label) || ($0.key == "cash" && !cash.isEmpty) }
  }()

  func accountName(_ id: Int) -> String { accounts[id] ?? String(localized: "Account #\(id)") }
  func asset(_ symbol: String) -> DesktopAsset? { assets[symbol] }

  // MARK: The table

  func table(_ filter: HoldingsFilter) -> HoldingsTable {
    if let kept, kept.filter == filter { return kept.table }
    let table = made(filter)
    kept = (filter, table)
    return table
  }

  private func made(_ filter: HoldingsFilter) -> HoldingsTable {
    let netWorth = payload.status.netWorth
    let label = AssetClassOption.all.first { $0.key == filter.assetClass }?.label ?? filter.assetClass
    let held = payload.positions.filter {
      (filter.account == 0 || $0.accountId == filter.account) && (label.isEmpty || $0.assetClass == label)
        && matches(filter.query, [$0.symbol, $0.name, $0.account, $0.localizedAssetClass])
    }.sorted { filter.sort.compare($0, $1) == .orderedAscending }
    let balances = cash.filter {
      (filter.account == 0 || $0.accountId == filter.account)
        && (filter.assetClass.isEmpty || filter.assetClass == "cash")
        && matches(filter.query, [Self.cashName, $0.currency, Self.name(of: $0.currency), accountName($0.accountId)])
    }

    var rows: [HoldingsRow] = []
    if filter.account != 0 {
      rows = held.map { row($0) } + filter.sort.sorted(balances).map { row($0) }
    } else if filter.grouped {
      // The largest account first, whatever the holdings in them are sorted by.
      let groups = AccountHoldings.grouped(held, cash: balances, accounts: payload.accounts, netWorth: netWorth)
        .sorted { ($0.total.value, $1.id) > ($1.total.value, $0.id) }
      for group in groups {
        let total = sum(group.total, id: .account(group.id), title: group.account.name)
        rows.append(filter.wholeAccounts ? total.with(totalsOf: group.account, in: payload) : total)
        rows += group.positions.map { row($0) } + filter.sort.sorted(group.cash).map { row($0) }
      }
    } else {
      rows = merged(held, sort: filter.sort) + filter.sort.sorted(merged(balances)).map { row($0) }
    }

    var total = HoldingsTotal()
    for row in rows where !row.isAccount {
      total.add(value: row.value, gain: row.gain, dayChange: row.dayChange, weight: row.weight)
    }
    return HoldingsTable(rows: rows, total: self.total(total, under: filter))
  }

  private func matches(_ query: String, _ text: [String]) -> Bool {
    query.isEmpty || text.contains { $0.localizedStandardContains(query) }
  }

  /// One row for each symbol, of the positions that are listed: a search can match only one of its accounts. An
  /// engine that doesn't send them has the rows of each account instead.
  private func merged(_ held: [DesktopPosition], sort: LedgerSort<HoldingsColumn>) -> [HoldingsRow] {
    guard payload.securities != nil else { return held.map { row($0) } }
    let listed = Dictionary(grouping: held, by: \.symbol)
    return listed.compactMap { symbol, held in
      securities[symbol].map { held.count == positions[symbol]?.count ? $0 : $0.only(held) }
    }
    .sorted { sort.compare($0, $1) == .orderedAscending }.map { row($0, in: listed[$0.symbol] ?? []) }
  }

  /// One balance for each currency.
  private func merged(_ balances: [DesktopCash]) -> [DesktopCash] {
    var order: [String] = []
    var sums: [String: DesktopCash] = [:]
    for balance in balances {
      if let sum = sums[balance.currency] {
        sums[balance.currency] = DesktopCash(
          accountId: 0, currency: sum.currency, amount: sum.amount + balance.amount,
          value: sum.value.flatMap { a in balance.value.map { a + $0 } }, rate: sum.rate)
      } else {
        order.append(balance.currency)
        sums[balance.currency] = DesktopCash(
          accountId: 0, currency: balance.currency, amount: balance.amount, value: balance.value, rate: balance.rate)
      }
    }
    return order.compactMap { sums[$0] }
  }

  // MARK: Rows

  private func row(_ p: DesktopPosition) -> HoldingsRow {
    var row = self.row(p, id: .position(account: p.accountId, symbol: p.symbol), currency: p.currency)
    row.detail = joined(described(p))
    row.explained = p.name
    row.weight = share(p.weight, of: p.value)
    row.masksPrice = payload.masksPrice(of: p)
    row.note = payload.quoteNote(p)
    return row
  }

  private func row(_ s: DesktopSecurity, in held: [DesktopPosition]) -> HoldingsRow {
    var row = self.row(s, id: .security(s.symbol), currency: s.currency ?? "")
    let names = payload.accounts.filter { account in held.contains { $0.accountId == account.id } }.map(\.name)
    row.detail = joined([names.joined(separator: ", ")] + described(s))
    row.explained = row.detail
    row.weight = share(s.weight, of: s.value)
    row.masksPrice = payload.status.privacy && s.kind != "market"
    row.note = held.first.flatMap(payload.quoteNote)
    return row
  }

  private func row<H: Holding>(_ h: H, id: HoldingsRow.ID, currency: String) -> HoldingsRow {
    var row = HoldingsRow(id: id, title: h.symbol)
    (row.quantity, row.price, row.currency, row.stale) = (h.quantity, h.price, currency, h.stale)
    (row.value, row.gain, row.dayChange) = (h.value, h.gain, h.dayChange)
    // Without an exchange rate, no percentage under the dash.
    (row.gainPct, row.dayChangePct) = (h.gain.flatMap { _ in h.gainPct }, h.dayChange.flatMap { _ in h.dayChangePct })
    row.missing = h.value != nil ? nil : h.price == nil ? .price : .rate
    return row
  }

  private func row(_ c: DesktopCash) -> HoldingsRow {
    var row = HoldingsRow(id: .cash(account: c.accountId, currency: c.currency), title: Self.cashName)
    row.detail = Self.name(of: c.currency)
    row.explained = row.detail
    (row.quantity, row.value, row.weight) = (c.amount, c.value, c.share(of: payload.status.netWorth))
    if let rate = c.rate, c.currency != payload.status.base {
      (row.price, row.currency) = (rate, payload.status.base)
    } else {
      row.currency = c.currency
    }
    row.missing = c.value == nil ? .rate : nil
    return row
  }

  /// What it is, for a holding whose name doesn't say all of it.
  private func described<H: Holding>(_ h: H) -> [String] {
    let name = h.name == h.symbol ? "" : h.name
    guard let asset = assets[h.symbol] else { return [name] }
    if asset.fixedIncome {
      let rate = asset.shownRate
      let matures = asset.maturityDate.isEmpty ? nil : shownMaturity(asset.maturityDate)
      return [matures.map { String(localized: "\(rate), matures \($0)") } ?? rate, name]
    }
    if asset.manual, let valuedOn = asset.valuedOn {
      return [name, String(localized: "valued \(day(valuedOn))")]
    }
    return [name]
  }

  private static let month = Date.FormatStyle.dateTime.month(.abbreviated).year()

  /// The day in the current year, and otherwise the month: a row has little room, and the details have the day.
  private func shownMaturity(_ raw: String) -> String {
    guard let date = LedgerDate.date(raw), !LedgerDate.calendar.isDate(date, equalTo: Date(), toGranularity: .year)
    else { return day(raw) }
    return date.formatted(Self.month)
  }

  private func joined(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: " · ") }

  /// A share of net worth means something only while that's positive: at zero the engine leaves shares at
  /// 0, and below it they come out negative.
  private func share(_ weight: Double?, of value: Double?) -> Double? {
    value != nil && (payload.status.netWorth ?? 0) > 0 ? weight : nil
  }

  private func sum(_ total: HoldingsTotal, id: HoldingsRow.ID, title: String) -> HoldingsRow {
    var row = HoldingsRow(id: id, title: title)
    row.unvalued = total.unvalued
    guard total.valued > 0 else { return row }
    (row.value, row.gain, row.dayChange) = (total.value, total.gain, total.dayChange)
    return row
  }

  /// What the rows come to: the portfolio's own totals, one account's, or the sum of what a search or a class
  /// lets through, which has a part of net worth too.
  private func total(_ total: HoldingsTotal, under filter: HoldingsFilter) -> HoldingsRow {
    guard filter.account != 0 || !filter.wholeAccounts else {
      var row = sum(total, id: .total, title: String(localized: "Net worth"))
      let status = payload.status
      (row.value, row.gain, row.dayChange) = (status.netWorth, status.unrealized, status.dayChange)
      return row
    }
    var row = sum(total, id: .total, title: String(localized: "Total"))
    if filter.wholeAccounts, let account = payload.accounts.first(where: { $0.id == filter.account }) {
      row = row.with(totalsOf: account, in: payload)
    }
    row.weight = share(total.weight, of: row.value)
    return row
  }

  static var cashName: String { String(localized: "Cash") }

  /// "US dollars". The two currencies most ledgers have read as in a sentence, any other as the system
  /// names it.
  static func name(of currency: String) -> String {
    switch currency {
    case "CAD": String(localized: "Canadian dollars")
    case "USD": String(localized: "US dollars")
    default:
      // French writes them small, also where a line starts.
      Locale.current.localizedString(forCurrencyCode: currency)
        .map { $0.prefix(1).localizedUppercase + $0.dropFirst() } ?? currency
    }
  }

  // MARK: One symbol

  /// nil for a symbol the ledger doesn't have.
  func subject(_ symbol: String) -> HoldingSubject? {
    if let kept = subjects[symbol] { return kept }
    guard let security = securities[symbol] else { return nil }
    let held = positions[symbol] ?? []
    let entries = index?.positions(symbol: symbol) ?? []
    let subject = HoldingSubject(
      security: security, positions: held, asset: assets[symbol],
      alerts: payload.alerts.filter { $0.symbol == symbol },
      entries: entries.prefix(Self.shownEntries).filter(payload.activity.indices.contains).map { payload.activity[$0] },
      entryCount: entries.count, since: held.compactMap { $0.heldSince ?? $0.firstDate }.min())
    subjects[symbol] = subject
    return subject
  }

  /// A balance, for its details: in one account, or (0) across them.
  func balance(account: Int, currency: String) -> HoldingsRow? {
    let balances = cash.filter { $0.currency == currency && (account == 0 || $0.accountId == account) }
    return (account == 0 ? merged(balances) : balances).first.map { row($0) }
  }
}

/// Where today's price and the average cost fall between the lowest and the highest price of 52 weeks.
struct PriceRange: Equatable {
  let low: Double
  let high: Double
  let price: Double
  let cost: Double?

  /// nil without a price or a range, and when they're all the same. A price past the range the market data
  /// gives, which can be a day old, is its new end.
  init?(_ security: DesktopSecurity) {
    guard let price = security.price, let low = security.week52Low, let high = security.week52High else { return nil }
    (self.low, self.high, self.price) = (min(low, price), max(high, price), price)
    cost = security.averageCost.flatMap { $0 > 0 ? $0 : nil }
    guard self.high > self.low else { return nil }
  }

  /// From 0 at the low to 1 at the high. A cost outside of them is at the end it's past.
  func place(_ value: Double) -> Double { min(1, max(0, (value - low) / (high - low))) }
  var costIsOutside: Bool { cost.map { $0 < low || $0 > high } ?? false }
}

extension DesktopAsset {
  /// "4.2%": what a GIC or a bond pays in a year.
  var shownRate: String { (rate / 100).formatted(.percent.precision(.fractionLength(0...3))) }
}

extension DesktopTransaction {
  /// What happened to the symbol it's about, as a sentence would say it: "Bought 60 at 112.86 USD".
  func shownEvent(privacy: Bool) -> String {
    let units = privacy ? Format.mask : Format.units(quantity)
    let amount = Format.money(value, currency, privacy: privacy)
    let priced = "\(Format.unitPrice(price)) \(currency)"
    // The price paid is the cost of a unit, so it's masked with the quantity.
    let traded = privacy ? units : String(localized: "\(units) at \(priced)")
    return switch type {
    case "BUY": String(localized: "Bought \(traded)")
    case "SELL": String(localized: "Sold \(traded)")
    case "DRIP": String(localized: "Reinvested \(traded)")
    case "DIVIDEND": String(localized: "Dividend of \(amount)")
    case "INTEREST": String(localized: "Interest of \(amount)")
    case "ROC": String(localized: "Return of capital of \(amount)")
    case "ACB_INCREASE": String(localized: "Cost base raised by \(amount)")
    case "VALUATION": String(localized: "Valued at \(privacy ? Format.mask : priced)")
    case "SPLIT": String(localized: "Split ×\(ratio.formatted())")
    case "TRANSFER":
      targetAccount.isEmpty
        ? String(localized: "Moved \(units) to an archived account")
        : String(localized: "Moved \(units) to \(targetAccount)")
    default: "\(TransactionEntry.label(type)) \(amount)"
    }
  }
}

extension DesktopPayload {
  /// The price's tooltip and spoken detail: how old a cached price is, and which provider
  /// served it when that isn't the primary one. nil for a fresh price from the primary.
  func quoteNote(_ p: DesktopPosition) -> String? {
    var parts: [String] = []
    if p.stale {
      parts.append(
        p.quoteAgeSeconds.map {
          String(localized: "Cached price from \(BridgeDate.relative(Date(timeIntervalSinceNow: -$0)))")
        } ?? String(localized: "Cached price from the offline cache"))
    }
    // Without a provider list there's no telling which is primary, so say nothing.
    if let source = p.quoteSource, !source.isEmpty, let primary = primaryProvider, source != primary {
      let fallback = providers?.first { $0.name == source }?.role == "fallback"
      let label = providerLabel(source)
      parts.append(
        fallback
          ? String(localized: "Price from \(label), the fallback provider") : String(localized: "Price from \(label)"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: ". ")
  }
}
