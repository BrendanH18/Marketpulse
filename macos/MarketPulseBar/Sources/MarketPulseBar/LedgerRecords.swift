import Foundation

// What Activity, Income and Watchlist work out from a payload, without a view, so
// scripts/check_native_models.swift can check it.

// MARK: Activity

/// The Activity date filter. Days are the ledger's own ("2026-11-05"), which compare as text.
enum ActivityPeriod: Hashable {
  case all, lastTwelveMonths
  case year(Int)

  /// The days after `after` and through `through`, or nil for every day. The last 12 months begin after the
  /// same day last year, as the engine counts them in a security's income.
  func days(today: String) -> (after: String, through: String)? {
    switch self {
    case .all: return nil
    case .year(let year): return (String(format: "%04d-12-31", year - 1), String(format: "%04d-12-31", year))
    case .lastTwelveMonths:
      guard let year = Int(today.prefix(4)) else { return nil }
      let day = today.dropFirst(4)
      return (String(format: "%04d", year - 1) + (day == "-02-29" ? "-02-28" : day), "9999-12-31")
    }
  }

  /// The years with an entry, latest first. `entries` come newest first, as the engine sends them.
  static func years(in entries: [DesktopTransaction]) -> [Int] {
    var years: [Int] = []
    var last: Substring = ""
    for entry in entries where entry.date.prefix(4) != last {
      last = entry.date.prefix(4)
      if let year = Int(last), !years.contains(year) { years.append(year) }
    }
    return years.sorted(by: >)
  }
}

/// What some entries brought into their accounts and took out of them, with the fees on the trades: an entry's own
/// amount leaves those out.
struct ActivitySum: Equatable {
  /// The currencies that moved, in the order they're first met.
  let currencies: [String]
  /// nil unless the entries that moved money are all in one currency: two don't add up.
  let moneyIn: Double?
  let moneyOut: Double?
  /// A trade had one, so the amounts listed don't add up to these.
  let withFees: Bool

  init(_ entries: some Sequence<DesktopTransaction>) {
    var currencies: [String] = []
    var (moneyIn, moneyOut) = (0.0, 0.0)
    var withFees = false
    for entry in entries where entry.direction != 0 {
      if entry.currency != currencies.last && !currencies.contains(entry.currency) { currencies.append(entry.currency) }
      let fees = ["BUY", "SELL"].contains(entry.type) ? entry.fees : 0
      let moved = Double(entry.direction) * entry.value - fees
      if moved > 0 { moneyIn += moved } else { moneyOut -= moved }
      withFees = withFees || fees != 0
    }
    self.currencies = currencies
    self.moneyIn = currencies.count == 1 ? moneyIn : nil
    self.moneyOut = currencies.count == 1 ? moneyOut : nil
    self.withFees = withFees
  }
}

extension DesktopTransaction {
  /// A zero price is valid for trades and reinvestments. A transfer stores zero for a missing market price.
  var formPrice: String {
    if type == "TRANSFER" && price == 0 { return "" }
    return ["BUY", "SELL", "DRIP", "TRANSFER"].contains(type) ? NumberInput.editable(price) : ""
  }
}

extension TransactionEntry {
  /// A new entry like `t`, for the form: everything it recorded but its day, and the exchange rate the broker
  /// charged that day. nil for a type the form doesn't record.
  init?(again t: DesktopTransaction) {
    guard Self.types.contains(t.type) else { return nil }
    let ratio = Self.shareCounts(t.ratio)
    self.init(
      type: t.type, account: String(t.accountId), target: t.targetAccountId.map(String.init) ?? "", symbol: t.symbol,
      quantity: t.quantity == 0 ? "" : NumberInput.editable(t.quantity),
      price: t.formPrice,
      amount: t.amount == 0 ? "" : NumberInput.editable(t.amount), fees: NumberInput.editable(t.fees),
      currency: t.type == "SPLIT" ? "" : t.currency, note: t.note, splitNew: ratio.new, splitOld: ratio.old)
  }

  /// A split's ratio as share counts: 2 for 1, 1 for 10, or 3 for 2.
  static func shareCounts(_ ratio: Double) -> (new: String, old: String) {
    guard ratio > 0 else { return ("", "") }
    for old in 1...100 {
      let new = ratio * Double(old)
      if new >= 0.5, abs(new - new.rounded()) < 1e-6 * new { return (String(Int(new.rounded())), String(old)) }
    }
    return (NumberInput.editable(ratio), "1")
  }
}

// MARK: Income

/// Where income came from: a row for each security that has paid, most over the last 12 months first, then
/// what belongs to none. The rows add up to the totals under them.
struct IncomeSources: Equatable {
  struct Row: Identifiable, Equatable {
    /// The security's symbol, or the engine's name for income without one: interest, or archived.
    let id: String
    let name: String
    /// false for income without a symbol.
    let security: Bool
    let held: Bool
    /// What has an exchange rate, or nil when none of it does.
    let trailing: Double?
    let total: Double?
    let yieldOnCost: Double?
    /// Percent of the last 12 months' income.
    var share: Double?
  }

  let rows: [Row]
  /// Over the last 12 months, and since the first entry: what's known of the rows, or nil when none of it is.
  let trailing: Double?
  let total: Double?
  /// Currencies without an exchange rate, whose income is in none of the figures.
  let unconverted: [String]

  init(_ securities: [DesktopSecurity], other: [DesktopIncomeOther]) {
    // The engine's sums have only what it could convert, so with a rate missing, a zero may not be one.
    func known(_ amount: Double, _ unrated: [String]) -> Double? { amount == 0 && !unrated.isEmpty ? nil : amount }
    let paid = securities.filter { $0.incomeTotal != 0 || !$0.incomeUnrated.isEmpty }.map { s in
      Row(
        id: s.symbol, name: s.name, security: true, held: s.held, trailing: known(s.incomeTrailing, s.incomeUnrated),
        total: known(s.incomeTotal, s.incomeUnrated), yieldOnCost: s.yieldOnCostPct)
    }.sorted {
      let (a, b) = (($0.trailing ?? -1, $0.total ?? -1), ($1.trailing ?? -1, $1.total ?? -1))
      return a == b ? $0.id < $1.id : a > b
    }
    let rest = other.map { o in
      Row(
        id: o.kind, name: "", security: false, held: false, trailing: known(o.incomeTrailing, o.unconverted),
        total: known(o.incomeTotal, o.unconverted), yieldOnCost: nil)
    }
    var rows = paid + rest
    let trailing = Self.sum(rows.map(\.trailing))
    if let trailing, trailing > 0 {
      for index in rows.indices { rows[index].share = rows[index].trailing.map { $0 / trailing * 100 } }
    }
    self.rows = rows
    self.trailing = trailing
    total = Self.sum(rows.map(\.total))
    unconverted = Set(securities.flatMap(\.incomeUnrated) + other.flatMap(\.unconverted)).sorted()
  }

  private static func sum(_ values: [Double?]) -> Double? {
    let known = values.compactMap { $0 }
    return known.isEmpty && !values.isEmpty ? nil : (known.reduce(0, +) * 100).rounded() / 100
  }
}

/// Round gridlines from zero to just over a chart's highest bar.
struct AxisScale: Equatable {
  let step: Double
  let top: Double

  init(upTo highest: Double, lines: Int = 3) {
    guard highest > 0, highest.isFinite else {
      (step, top) = (1, 1)
      return
    }
    let rough = highest / Double(lines)
    let magnitude = pow(10, floor(log10(rough)))
    let step = [1, 2, 2.5, 5, 10].map { $0 * magnitude }.first { $0 >= rough * (1 - 1e-9) } ?? rough
    self.step = step
    top = step * max(1, (highest / step - 1e-9).rounded(.up))
  }

  var ticks: [Double] { (0...Int((top / step).rounded())).map { Double($0) * step } }
}

// MARK: Watchlist

/// Where a symbol stands against the alerts set on it: the one it has reached, else the price it's nearest to,
/// else a daily move it's watched for.
enum AlertDistance: Equatable {
  case reached(DesktopAlert)
  /// `percent` of the alert's price, over it or under it.
  case away(DesktopAlert, percent: Double, below: Bool)
  case move(DesktopAlert)

  init?(_ alerts: [DesktopAlert], symbol: String, price: Double?) {
    let set = alerts.filter { $0.symbol == symbol && $0.active }
    if let reached = set.first(where: { !$0.triggeredAt.isEmpty }) {
      self = .reached(reached)
      return
    }
    let away = set.compactMap { alert -> (alert: DesktopAlert, percent: Double)? in
      guard ["above", "below"].contains(alert.condition), alert.threshold > 0, let price else { return nil }
      return (alert, (price - alert.threshold) / alert.threshold * 100)
    }
    if let nearest = away.min(by: { abs($0.percent) < abs($1.percent) }) {
      self = .away(nearest.alert, percent: abs(nearest.percent), below: nearest.percent < 0)
    } else if let move = set.first(where: { ["up_pct", "down_pct"].contains($0.condition) }) {
      self = .move(move)
    } else {
      return nil
    }
  }
}

extension [String] {
  /// The order with `symbol` right before `other`, or last for nil, and its place in it counted from 1, as
  /// `watch move --to` counts. nil when nothing moves.
  func placing(_ symbol: String, before other: String?) -> (order: [String], position: Int)? {
    guard let from = firstIndex(of: symbol) else { return nil }
    var order = self
    order.remove(at: from)
    let to = other.map { order.firstIndex(of: $0) ?? from } ?? order.endIndex
    guard to != from else { return nil }
    order.insert(symbol, at: to)
    return (order, to + 1)
  }

  /// The same with `symbol` one place further, or one place back.
  func stepping(_ symbol: String, down: Bool) -> (order: [String], position: Int)? {
    guard let from = firstIndex(of: symbol) else { return nil }
    let to = down ? from + 1 : from - 1
    guard indices.contains(to) else { return nil }
    var order = self
    order.swapAt(from, to)
    return (order, to + 1)
  }
}
