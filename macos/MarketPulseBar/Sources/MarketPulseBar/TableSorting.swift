import Foundation

/// How the Holdings table is sorted: the column whose header was clicked last, and which way.
/// Saved as text ("value:reverse") so the choice is kept across launches.
struct HoldingsOrder: SortComparator, RawRepresentable {
  enum Column: String {
    case symbol, account, value, gain, today, weight
  }

  var column: Column
  var order: SortOrder

  /// Value, largest first.
  static let standard = HoldingsOrder(.value, .reverse)

  init(_ column: Column, _ order: SortOrder = .forward) {
    self.column = column
    self.order = order
  }

  init?(rawValue: String) {
    let parts = rawValue.split(separator: ":").map(String.init)
    guard parts.count == 2, let column = Column(rawValue: parts[0]) else { return nil }
    self.init(column, parts[1] == "reverse" ? .reverse : .forward)
  }

  var rawValue: String { "\(column.rawValue):\(order == .reverse ? "reverse" : "forward")" }

  /// The order to sort rows in. Without weights (`weighted` false: net worth isn't positive, and
  /// the column shows "—"), every position ties on Weight, so the tie-breaks alone decide.
  func sorting(weighted: Bool) -> HoldingsOrder { column == .weight && !weighted ? HoldingsOrder(.symbol) : self }

  /// The amount a column sorts by, or nil for a position without one (no price, or no change
  /// today), which goes last whichever way the column sorts. nil for the text columns.
  private func amount(_ p: DesktopPosition) -> Double? {
    switch column {
    case .value: p.value
    case .gain: p.gain
    case .today: p.dayChangePct
    // The engine leaves the weight at 0 without a value; that's missing, not small.
    case .weight: p.value == nil ? nil : p.weight
    case .symbol, .account: nil
    }
  }

  func compare(_ a: DesktopPosition, _ b: DesktopPosition) -> ComparisonResult {
    let first: ComparisonResult
    switch column {
    case .symbol:
      first = a.symbol.localizedStandardCompare(b.symbol)
    case .account:
      first = a.account.localizedStandardCompare(b.account)
    case .value, .gain, .today, .weight:
      switch (amount(a), amount(b)) {
      case (nil, nil): first = .orderedSame
      case (nil, _): return .orderedDescending
      case (_, nil): return .orderedAscending
      case (let x?, let y?): first = compared(x, y)
      }
    }
    if first != .orderedSame { return directed(first, order) }
    // Ties read A to Z by symbol, then account, whichever way the column sorts.
    let symbol = a.symbol.localizedStandardCompare(b.symbol)
    if symbol != .orderedSame { return symbol }
    let account = a.account.localizedStandardCompare(b.account)
    if account != .orderedSame { return account }
    return compared(a.id, b.id)
  }
}

/// How the Activity table is sorted. Its standard order is the one `payload.activity` arrives
/// in: newest first, and entries of the same day latest recorded first.
struct ActivityOrder: SortComparator {
  enum Column: String {
    case date, type, symbol, account
  }

  var column: Column
  var order: SortOrder

  /// Newest first, as the engine sends it.
  static let standard = ActivityOrder(.date, .reverse)

  init(_ column: Column, _ order: SortOrder = .forward) {
    self.column = column
    self.order = order
  }

  /// For `SortComparator`. The table sorts with `sorted(_:accounts:)` instead, which works each
  /// row's key out once; unlike that, this orders accounts by id rather than by name.
  func compare(_ a: DesktopTransaction, _ b: DesktopTransaction) -> ComparisonResult {
    let first: ComparisonResult
    switch column {
    case .date: first = compared(a.date, b.date)
    case .type: first = TransactionEntry.label(a.type).localizedStandardCompare(TransactionEntry.label(b.type))
    case .symbol: first = a.symbol.localizedStandardCompare(b.symbol)
    case .account: first = compared(a.accountId, b.accountId)
    }
    if first != .orderedSame { return directed(first, order) }
    // Newest first, then latest recorded first, as the ledger is shown.
    let day = compared(b.date, a.date)
    return day != .orderedSame ? day : compared(b.id, a.id)
  }

  /// `rows`, in the order the engine sends them or a filtered part of it, sorted this way.
  /// Entries with the same key stay newest first, and those without a symbol go last either way.
  /// Each row's key is worked out once and ranked, so a long ledger sorts by comparing integers.
  func sorted(_ rows: [DesktopTransaction], accounts: [DesktopAccount]) -> [DesktopTransaction] {
    switch column {
    case .date:
      return order == .reverse ? rows : rows.reversed()
    case .type:
      let labels = Dictionary(Set(rows.map(\.type)).map { ($0, TransactionEntry.label($0)) }) { first, _ in first }
      return ranked(rows, keys: rows.map { labels[$0.type] ?? $0.type })
    case .symbol:
      return ranked(rows, keys: rows.map(\.symbol))
    case .account:
      let names = Dictionary(accounts.map { ($0.id, $0.name) }) { first, _ in first }
      return ranked(rows, keys: rows.map { names[$0.accountId] ?? String(localized: "Account #\($0.accountId)") })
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
    case .income: String(localized: "Income")
    case .cash: String(localized: "Deposits, withdrawals and fees")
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
