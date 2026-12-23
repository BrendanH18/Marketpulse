import Foundation

// What the figures on a value line say, worked out without a view so scripts/check_native_models.swift can
// check it.

/// How net worth changed between two days, in words. Net worth also moves with deposits and withdrawals, so
/// this is only ever called a change, never a return or a gain.
struct ValueChange: Equatable {
  /// "Up $9,141.64 (10.84%)". The word carries the direction, so it never depends on colour alone.
  let amount: String
  /// Over 0 when it's up, under 0 when it's down.
  let direction: Int
  /// "over 6 months", or "since Nov 21, 2025, with $71,472 added".
  let period: String
  /// Money put in or taken out is a good part of it, or may be.
  let moved: Bool

  /// The part of the starting value that money has to reach to be worth a mention.
  static let noticed = 0.005

  /// From one saved value to a later one. `added` is the money put in between them, less what was taken out,
  /// or nil when that isn't known. When it's more than 0.5% of the starting value, this says how much and
  /// leaves out the percentage, which would mostly measure the deposit. Without it, no percentage either.
  init(from start: Double, to end: Double, added: Double?, period: String, currency: String) {
    let delta = end - start
    guard let added, abs(added) > abs(start) * Self.noticed else {
      let percent = added == nil || start == 0 ? nil : delta / abs(start) * 100
      self.init(delta, percent: percent, period: period, currency: currency, privacy: false, moved: added == nil)
      return
    }
    let money = Format.money(abs(added), currency, privacy: false, decimals: 0)
    let when =
      added > 0
      ? String(localized: "\(period), with \(money) added") : String(localized: "\(period), with \(money) taken out")
    self.init(delta, percent: nil, period: when, currency: currency, privacy: false, moved: true)
  }

  /// A change the engine worked out, such as today's. In privacy mode only its percentage shows.
  init(
    _ change: Double?, percent: Double?, period: String, currency: String, privacy: Bool, moved: Bool = false
  ) {
    (self.period, self.moved) = (period, moved)
    guard let change else {
      (amount, direction) = ("—", 0)
      return
    }
    guard abs(change) >= 0.005 else {
      (amount, direction) = (String(localized: "No change"), 0)
      return
    }
    direction = change > 0 ? 1 : -1
    let share = percent.map { (abs($0) / 100).formatted(.percent.precision(.fractionLength(2))) }
    if privacy {
      let shown = share ?? Format.mask
      amount = change > 0 ? String(localized: "Up \(shown)") : String(localized: "Down \(shown)")
      return
    }
    let money = Format.money(abs(change), currency, privacy: false)
    if let share {
      amount = change > 0 ? String(localized: "Up \(money) (\(share))") : String(localized: "Down \(money) (\(share))")
    } else {
      amount = change > 0 ? String(localized: "Up \(money)") : String(localized: "Down \(money)")
    }
  }
}

extension ValueSpan {
  /// "over 6 months"; "since Mar 4" when the history starts inside the range; or "from Mar 4 to Mar 14" when
  /// its last value is days old, so a change over ten days never reads as one over a month.
  func period(_ points: [ValuePoint]) -> String {
    guard let first = shown.first, let last = shown.last else { return "" }
    let start = shownDay(points[first].date)
    guard recent else { return String(localized: "from \(start) to \(shownDay(points[last].date))") }
    guard covered else { return String(localized: "since \(start)") }
    return switch days {
    case 30: String(localized: "over 1 month")
    case 365: String(localized: "over 1 year")
    default: String(localized: "over \(days / 30) months")
    }
  }
}

extension Format {
  /// "95K" or "1.25M": a value on an axis, with as many decimals as set it apart from the next one.
  static func axis(_ value: Double) -> String {
    value.formatted(.number.notation(.compactName).precision(.fractionLength(0...3)))
  }
}

extension DesktopTransaction {
  /// What happened, to finish a line that starts with the day: "bought 10 VFV.TO at $132.96".
  var told: String {
    let units = quantity.formatted(.number.precision(.fractionLength(0...4)))
    let each = Format.money(price, currency, privacy: false)
    let money = Format.money(amount, currency, privacy: false)
    return switch type {
    case "BUY": String(localized: "bought \(units) \(symbol) at \(each)")
    case "SELL": String(localized: "sold \(units) \(symbol) at \(each)")
    case "DEPOSIT": String(localized: "deposited \(money)")
    case "WITHDRAWAL": String(localized: "withdrew \(money)")
    case "DIVIDEND": String(localized: "\(money) dividend from \(symbol)")
    case "INTEREST": String(localized: "\(money) in interest")
    case "FEE": String(localized: "\(money) in fees")
    case "DRIP": String(localized: "reinvested a dividend in \(units) \(symbol)")
    case "TRANSFER": String(localized: "transferred \(units) \(symbol)")
    case "SPLIT": String(localized: "\(symbol) split \(ratio.formatted()) for 1")
    default: [TransactionEntry.label(type), symbol].filter { !$0.isEmpty }.joined(separator: " ")
    }
  }
}

extension [LedgerDay] {
  /// "Sep 22: bought 10 VFV.TO at $132.96", or how many there were. nil without an entry.
  var told: String? {
    guard let day = last?.date else { return nil }
    let entries = flatMap(\.entries)
    let what = entries.count == 1 ? entries[0].told : String(localized: "\(entries.count) transactions")
    return String(localized: "\(shownDay(day)): \(what)")
  }
}
