import Foundation

/// Which column a table is sorted by, and which way.
struct LedgerSort<ID: Hashable>: Equatable {
  var column: ID
  var order: SortOrder
}

/// Saved as text ("value:reverse"), so a sort can be kept across launches.
extension LedgerSort: RawRepresentable where ID: RawRepresentable, ID.RawValue == String {
  init?(rawValue: String) {
    let parts = rawValue.split(separator: ":").map(String.init)
    guard parts.count == 2, let column = ID(rawValue: parts[0]) else { return nil }
    self.init(column: column, order: parts[1] == "reverse" ? .reverse : .forward)
  }

  var rawValue: String { "\(column.rawValue):\(order == .reverse ? "reverse" : "forward")" }
}

enum HoldingsColumn: String {
  case symbol, quantity, value, gain, today
}

extension LedgerSort where ID == HoldingsColumn {
  /// Value, largest first.
  static var standard: LedgerSort { LedgerSort(column: .value, order: .reverse) }

  /// The amount a column sorts by, or nil for a holding without one (no price, or no change
  /// today), which goes last whichever way the column sorts. nil for the columns without an amount.
  private func amount<H: Holding>(_ h: H) -> Double? {
    switch column {
    case .value: h.value
    case .gain: h.gain
    case .today: h.dayChange
    case .symbol, .quantity: nil
    }
  }

  /// Cash balances, which have no gain and no change today: by currency under Holding, and by value otherwise.
  func sorted(_ balances: [DesktopCash]) -> [DesktopCash] {
    balances.sorted { a, b in
      if column != .symbol, a.value != b.value {
        guard let x = a.value, let y = b.value else { return b.value == nil }
        return column == .value && order == .forward ? x < y : x > y
      }
      return column == .symbol && order == .reverse ? a.currency > b.currency : a.currency < b.currency
    }
  }

  func compare<H: Holding>(_ a: H, _ b: H) -> ComparisonResult {
    // Ties read A to Z by symbol, then account, whichever way the column sorts.
    let symbol = a.symbol.localizedStandardCompare(b.symbol)
    switch (amount(a), amount(b)) {
    case (nil, nil):
      if column == .symbol && symbol != .orderedSame { return directed(symbol, order) }
    case (nil, _): return .orderedDescending
    case (_, nil): return .orderedAscending
    case (let x?, let y?):
      if x != y { return directed(compared(x, y), order) }
    }
    if symbol != .orderedSame { return symbol }
    let account = a.account.localizedStandardCompare(b.account)
    return account != .orderedSame ? account : compared(a.id, b.id)
  }
}

enum ActivityColumn: String {
  case date, type, symbol, quantity, account, note, amount
}

extension LedgerSort where ID == ActivityColumn {
  /// Newest first, as the engine sends it.
  static var standard: LedgerSort { LedgerSort(column: .date, order: .reverse) }

  /// `rows`, in the order the engine sends them or a filtered part of it, sorted this way.
  /// Entries with the same key stay newest first, and those without a symbol go last either way.
  /// Each row's key is worked out once and ranked, so a long ledger sorts by comparing integers.
  func sorted(_ rows: [DesktopTransaction], accounts: [DesktopAccount]) -> [DesktopTransaction] {
    switch column {
    case .type:
      let labels = Dictionary(Set(rows.map(\.type)).map { ($0, TransactionEntry.words($0)) }) { first, _ in first }
      return ranked(rows, keys: rows.map { labels[$0.type] ?? $0.type })
    case .symbol:
      return ranked(rows, keys: rows.map(\.symbol))
    case .account:
      let names = Dictionary(accounts.map { ($0.id, $0.name) }) { first, _ in first }
      return ranked(rows, keys: rows.map { names[$0.accountId] ?? String(localized: "Account #\($0.accountId)") })
    // Amounts are in each entry's own currency, so they don't sort against each other.
    case .date, .quantity, .note, .amount:
      return order == .reverse ? rows : rows.reversed()
    }
  }

  private func ranked(_ rows: [DesktopTransaction], keys: [String]) -> [DesktopTransaction] {
    let distinct = Set(keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    let rank = Dictionary(uniqueKeysWithValues: distinct.enumerated().map { ($1, $0) })
    // An empty key ranks after every other, in both directions.
    let ranks = keys.map { $0.isEmpty ? Int.max : rank[$0] ?? 0 }
    let forward = order == .forward
    let indices = rows.indices.sorted { i, j in
      let (a, b) = (ranks[i], ranks[j])
      if a == b { return i < j }
      if a == Int.max || b == Int.max { return b == Int.max }
      return forward ? a < b : a > b
    }
    return indices.map { rows[$0] }
  }
}

/// The Activity type filter. Every transaction type is in exactly one group; a type this app
/// doesn't know yet falls under adjustments.
enum ActivityKind: String, CaseIterable, Identifiable {
  case all, trades, income, cash, adjustments

  var id: String { rawValue }

  var label: String {
    switch self {
    case .all: String(localized: "All types")
    case .trades: String(localized: "Buys and sells")
    case .income: String(localized: "Dividends and interest")
    case .cash: String(localized: "Deposits, withdrawals, fees")
    case .adjustments: String(localized: "Transfers and adjustments")
    }
  }

  static func of(_ type: String) -> ActivityKind {
    switch type {
    case "BUY", "SELL": .trades
    // A reinvested dividend is income, as the engine counts it.
    case "DIVIDEND", "INTEREST", "DRIP": .income
    case "DEPOSIT", "WITHDRAWAL", "FEE": .cash
    // TRANSFER, SPLIT, ROC, ACB_INCREASE, VALUATION, and any type added later.
    default: .adjustments
    }
  }

  func includes(_ type: String) -> Bool { self == .all || Self.of(type) == self }
}

private func compared<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
  a < b ? .orderedAscending : b < a ? .orderedDescending : .orderedSame
}

/// `result` read the other way round when `order` is reverse.
private func directed(_ result: ComparisonResult, _ order: SortOrder) -> ComparisonResult {
  guard order == .reverse else { return result }
  switch result {
  case .orderedAscending: return .orderedDescending
  case .orderedDescending: return .orderedAscending
  case .orderedSame: return .orderedSame
  }
}
