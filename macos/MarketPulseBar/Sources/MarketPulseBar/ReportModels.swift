import Foundation

// What the engine works out so the app never adds up money itself: the snapshot's rows per symbol, its
// cash and what needs a look, then the two reports loaded on demand. Amounts are in the base currency
// unless said otherwise, and nil is unknown, never zero.

/// One symbol across every active account, held now or only in the past.
struct DesktopSecurity: Decodable, Identifiable, Hashable {
  var id: String { symbol }
  let symbol: String
  let name: String
  /// market, fixed_income, manual or cash.
  let kind: String
  /// An `AssetClassOption` key; nil once nothing is held.
  let assetClass: String?
  let held: Bool
  /// How many active accounts hold it now.
  let accounts: Int
  /// The trading currency of `averageCost` and `price`. nil when nothing is held, or when its accounts
  /// recorded it in different ones.
  var currency: String?
  var quantity: Double
  let averageCost: Double?
  var price: Double?
  /// nil when any of its positions has no price: a partial sum would look complete.
  var value: Double?
  var book: Double?
  var gain: Double?
  var gainPct: Double?
  /// Percent of net worth.
  var weight: Double?
  var dayChange: Double?
  /// The listing's own move, without the exchange rate's.
  let dayChangePct: Double?
  /// Any of its prices comes from the offline cache.
  let stale: Bool
  let incomeYtd: Double
  /// Over the last 12 months.
  let incomeTrailing: Double
  let incomeTotal: Double
  let yieldOnCostPct: Double?
  /// The listing's lowest and highest price in 52 weeks, in `currency`. nil for what the market doesn't
  /// price, and when the quote didn't say.
  let week52Low: Double?
  let week52High: Double?
  /// Gains on past sales, at average cost per account. Not the tax figure, which pools accounts.
  let realized: Double
  /// Its first and latest entries.
  let firstDate: String?
  let lastDate: String?
  /// Currencies without an exchange rate, left out of the sums above: show those as incomplete.
  let unconverted: [String]
  /// The ones its income is in: a gain can be in a currency nothing was paid in. Absent from older engines.
  let incomeUnconverted: [String]?
  var incomeUnrated: [String] { incomeUnconverted ?? unconverted }
  /// A missing rate for income alone doesn't affect gains on sales.
  let realizedUnconverted: [String]?
  var realizedUnrated: [String] { realizedUnconverted ?? unconverted }

  /// Its class in the user's language, nil once nothing is held.
  var localizedAssetClass: String? { assetClass.map { AssetClassOption.localizedLabel($0) } }
}

/// Income that belongs to no symbol the app shows, so the list by holding adds up to the total.
struct DesktopIncomeOther: Decodable, Identifiable, Hashable {
  var id: String { kind }
  /// interest (it has no symbol), or archived accounts' income, which still counts.
  let kind: String
  let incomeYtd: Double
  let incomeTrailing: Double
  let incomeTotal: Double
  let unconverted: [String]
}

/// One currency's balance in an account that tracks its cash.
struct DesktopCash: Decodable, Identifiable, Hashable {
  var id: String { "\(accountId):\(currency)" }
  let accountId: Int
  let currency: String
  /// In `currency`; negative when overdrawn.
  let amount: Double
  /// nil without an exchange rate.
  let value: Double?
  /// What one unit of `currency` is worth in the base currency.
  var rate: Double?
}

/// Net money put in (+) or taken out (−) on one day.
struct LedgerFlow: Decodable, Identifiable, Hashable {
  var id: String { date }
  let date: String
  let value: Double
}

/// Something the user should look at, with the code the app words it from.
struct AttentionItem: Decodable, Identifiable, Hashable {
  enum Level {
    case critical, warning, info
  }

  var id: String { code + text }
  let code: String
  let severity: String
  let args: [String: MessageArg]
  /// In the engine's English. It can name an amount: use `localized(privacy:)`.
  let text: String

  var level: Level {
    switch severity {
    case "critical": .critical
    case "info": .info
    default: .warning
    }
  }

  /// In the user's language, without its amount or how far a share of the portfolio is off in privacy mode.
  /// The engine's English for a code the app doesn't know.
  func localized(privacy: Bool, locale: Locale = .current) -> String {
    worded(privacy: privacy, locale: locale)
      ?? (privacy && args["amount"] != nil
        ? String(localized: "Ledger warning details are hidden in privacy mode.") : text)
  }

  private func worded(privacy: Bool, locale: Locale) -> String? {
    let symbol = args["symbol"]?.text
    let date = args["date"]?.text.map { shownDay($0, locale: locale) }
    let amount = args["amount"]?.number.map(abs)
    switch code {
    case "room_exceeded":
      guard let type = args["account_type"]?.text.map(DesktopAccount.typeLabel), let amount else { return nil }
      if privacy { return String(localized: "Your \(type) contributions are over your room.") }
      return String(
        localized: "Your \(type) contributions are \(Format.money(amount, "CAD", privacy: false)) over your room.")
    case "alert_triggered":
      return symbol.map { String(localized: "Your price alert for \($0) has triggered.") }
    case "cash_overdrawn":
      guard let account = args["account"]?.text, let amount, let currency = args["currency"]?.text else { return nil }
      if privacy { return String(localized: "\(account) is overdrawn.") }
      return String(localized: "\(account) is overdrawn by \(Format.money(amount, currency, privacy: false)).")
    case "matured":
      guard let symbol, let date else { return nil }
      return String(localized: "\(symbol) matured on \(date).")
    case "maturing_soon":
      guard let symbol, let date, let days = args["days"]?.number.map({ Int($0) }) else { return nil }
      if days == 1 { return String(localized: "\(symbol) matures tomorrow.") }
      return String(localized: "\(symbol) matures on \(date), in \(days) days.")
    case "valuation_old":
      guard let symbol, let date else { return nil }
      return String(localized: "\(symbol) was last valued on \(date).")
    case "off_target":
      guard let bucket = args["bucket"]?.text, let drift = args["drift"]?.number else { return nil }
      let label = AssetClassOption.localizedLabel(bucket)
      let points = abs(drift).formatted(.number.locale(locale).precision(.fractionLength(1)))
      let count = args["classes"]?.number.map { Int($0) } ?? 1
      if privacy && count > 1 {
        return drift < 0
          ? String(localized: "\(count) asset classes are off target. The furthest, \(label), is below its target.")
          : String(localized: "\(count) asset classes are off target. The furthest, \(label), is above its target.")
      }
      if privacy {
        return drift < 0
          ? String(localized: "\(label) is below its target.") : String(localized: "\(label) is above its target.")
      }
      if count > 1 {
        return drift < 0
          ? String(
            localized:
              "\(count) asset classes are off target. The furthest, \(label), is \(points) points below its target.")
          : String(
            localized:
              "\(count) asset classes are off target. The furthest, \(label), is \(points) points above its target.")
      }
      return drift < 0
        ? String(localized: "\(label) is \(points) points below its target.")
        : String(localized: "\(label) is \(points) points above its target.")
    default:
      return nil
    }
  }
}

/// A `marketpulse desktop` report the app loads only when its workspace opens.
protocol VersionedReport: Decodable {
  static var supportedVersion: Int { get }
  var version: Int { get }
}

/// Such a report, with what its workspace shows meanwhile: the last one stays until a new one arrives.
struct OnDemandReport<Report> {
  private(set) var value: Report?
  private(set) var loading = false
  private(set) var error: String?
  /// Goes up with each change to any of these.
  private(set) var version = 0
  /// The ledger the shown, or loading, report is from.
  private var ledger: Int?
  private var ticket = 0

  /// The report for this ledger is here, or on its way.
  func covers(_ ledger: Int) -> Bool { self.ledger == ledger }

  /// Starts a load, and returns the ticket it has to match when it ends. A later one overtakes it.
  mutating func start(_ ledger: Int) -> Int {
    self.ledger = ledger
    ticket += 1
    version += 1
    (loading, error) = (true, nil)
    return ticket
  }

  func awaits(_ ticket: Int) -> Bool { loading && ticket == self.ticket }

  mutating func finish(_ report: Report) {
    version += 1
    (value, loading) = (report, false)
  }

  mutating func fail(_ reason: String) {
    version += 1
    (error, loading) = (reason, false)
    // So the next change, or Try Again, loads it again.
    ledger = nil
  }

  /// Forgets it: it's for the ledger being left. A load still running is dropped when it ends.
  mutating func clear() {
    version += 1
    (value, loading, error, ledger) = (nil, false, nil, nil)
  }
}

extension TaxPayload: VersionedReport {
  static let supportedVersion = 2
}

/// Versioned `marketpulse desktop performance`: how the portfolio did over its whole history. Loaded only
/// when its workspace opens. Returns are percentages (5 for 5%).
struct PerformanceReport: VersionedReport {
  /// Counts when money was added (XIRR), over the whole ledger.
  struct MoneyWeighted: Decodable, Equatable {
    /// The first deposit or purchase.
    let since: String
    let days: Int
    /// nil under a year.
    let annualPct: Double?
    /// Over the whole period. nil under 30 days.
    let periodPct: Double?
    let value: Double?
    let netContributions: Double?
    let gain: Double?
  }

  /// Ignores when money was added, so it can be compared with a fund's. Covers only the days whose saved
  /// values agree with the ledger, which can start after the first one.
  struct TimeWeighted: Decodable, Equatable {
    let since: String
    let through: String
    let days: Int
    let totalPct: Double
    /// nil under a year.
    let annualPct: Double?
    /// Annualized. nil until there are enough days to tell.
    let volatilityPct: Double?
    let drawdown: Drawdown
  }

  /// The largest fall from a high point.
  struct Drawdown: Decodable, Equatable {
    /// Zero or negative.
    let maxPct: Double
    let peakDate: String?
    let troughDate: String?
    /// nil while it's still below the high point.
    let recoveredDate: String?
    /// How far it's below its high point now.
    let currentPct: Double
  }

  /// One day's saved value.
  struct Point: Decodable, Equatable, Identifiable {
    var id: String { date }
    let date: String
    let value: Double
    /// Money put in up to that day, less what was taken out.
    let contributions: Double?
    /// Growth since `timeWeighted.since`, which is 1. nil for earlier days.
    let index: Double?
  }

  /// A year ("2026") or a month ("2026-03"). One without a saved value is absent.
  struct Period: Decodable, Equatable, Identifiable {
    var id: String { period }
    let period: String
    let returnPct: Double
    /// The history doesn't cover all of it.
    let partial: Bool
    /// No value was saved near its start or its end.
    let approximate: Bool
  }

  /// How complete the saved values are.
  struct Coverage: Decodable, Equatable {
    struct Gap: Decodable, Equatable {
      let from: String
      let to: String
      let days: Int
    }
    let snapshots: Int
    let longestGap: Gap?
  }

  /// Where the value comes from. `contributed − withdrawn + heldGain + soldGain + income + fees + other`
  /// is `value`, to the cent.
  struct Statement: Decodable, Equatable {
    let contributed: Double
    let withdrawn: Double
    let heldGain: Double
    let soldGain: Double
    let income: Double
    /// Zero or negative.
    let fees: Double
    /// What's left, such as a cost adjustment that moved no money.
    let other: Double
    let value: Double
  }

  static let supportedVersion = 1

  let version: Int
  let demo: Bool?
  let baseCurrency: String
  let asOf: String
  /// Today's value uses prices from the offline cache.
  let stale: Bool
  let moneyWeighted: MoneyWeighted?
  let timeWeighted: TimeWeighted?
  /// Oldest first.
  let points: [Point]
  let years: [Period]
  let months: [Period]
  let coverage: Coverage
  /// nil whenever a part is unknown.
  let statement: Statement?
  let notes: [PerformanceNote]
}

/// Why a figure is missing from the performance report, or what it leaves out.
struct PerformanceNote: Decodable, Hashable, Identifiable {
  var id: String { code + text }
  let code: String
  let args: [String: MessageArg]
  /// In the engine's English.
  let text: String

  /// In the user's language: worded from the code, else the English.
  func localized(locale: Locale = .current) -> String {
    func count(_ key: String) -> Int? { args[key]?.number.map { Int($0) } }
    switch code {
    case "time_weighted_needs_snapshots":
      guard let saved = count("snapshots"), let needed = count("needed") else { return text }
      return String(
        localized:
          "Your time-weighted return appears once MarketPulse has saved enough daily values: \(saved) of \(needed) so far."
      )
    case "time_weighted_needs_days":
      guard let needed = count("needed") else { return text }
      return String(
        localized: "Your time-weighted return needs \(needed) days of saved values that match your ledger.")
    case "time_weighted_total_loss":
      guard let date = args["date"]?.text.map({ shownDay($0, locale: locale) }) else { return text }
      return String(
        localized: "By \(date), the portfolio had lost its full value or more, excluding deposits and withdrawals.")
    case "statement_rounding":
      return String(
        localized: "The breakdown is hidden because rounding would show a positive fee or a negative deposit.")
    case "money_weighted_needs_days":
      guard let needed = count("needed") else { return text }
      return String(localized: "Your money-weighted return appears \(needed) days after your first entry.")
    case "flows_without_rate":
      guard let currency = args["currency"]?.text else { return text }
      return String(
        localized: "There's no exchange rate for \(currency), so your returns can't be worked out.")
    case "holdings_excluded":
      guard let holdings = count("count") else { return text }
      // Holdings doesn't list the ones in archived accounts, so a count of them says where they are.
      if let archived = count("archived"), archived > 0 {
        if holdings > 0 {
          return String(
            localized:
              "\(holdings + archived) holdings have no price, counting archived accounts, so your money-weighted return can't be worked out."
          )
        }
        return archived == 1
          ? String(
            localized:
              "1 holding in an archived account has no price, so your money-weighted return can't be worked out.")
          : String(
            localized:
              "\(archived) holdings in archived accounts have no price, so your money-weighted return can't be worked out."
          )
      }
      return holdings == 1
        ? String(localized: "1 holding has no price, so your money-weighted return can't be worked out.")
        : String(
          localized: "\(holdings) holdings have no price, so your money-weighted return can't be worked out.")
    case "untracked_deposits":
      guard let accounts = args["accounts"]?.text else { return text }
      // The engine doesn't name an archived account, and it has to be restored before it can be changed.
      if accounts.isEmpty {
        return String(
          localized:
            "Deposits or withdrawals are recorded in an archived account that doesn't track its cash, so your money-weighted return can't be worked out."
        )
      }
      return String(
        localized:
          "Deposits or withdrawals are recorded in \(accounts), but the cash there isn't tracked. Turn on cash tracking, or delete them, to see your money-weighted return."
      )
    case "snapshots_paused":
      guard let account = args["account"]?.text else { return text }
      return String(
        localized:
          "Daily values aren't being saved, because archived account \(account) still holds investments or cash.")
    case "time_weighted_starts_later":
      guard let date = args["date"]?.text.map({ shownDay($0, locale: locale) }) else { return text }
      switch args["reason"]?.text {
      case "flows_differ":
        return String(
          localized:
            "Time-weighted returns start on \(date): the values saved before then don't match the deposits and withdrawals in your ledger."
        )
      case "currency_changed":
        return String(
          localized: "Time-weighted returns start on \(date): the values saved before then are in another currency.")
      case "large_flow":
        return String(
          localized:
            "Time-weighted returns start on \(date), when more money was added or taken out than the portfolio was worth."
        )
      case "split":
        return String(
          localized:
            "Time-weighted returns start on \(date): a stock split makes the values saved before then unreliable.")
      default:
        return String(localized: "Time-weighted returns start on \(date).")
      }
    default:
      return text
    }
  }
}

/// Versioned `marketpulse desktop invest`: where new money would bring the portfolio closest to its
/// targets without selling anything. A suggestion only; it records nothing.
struct InvestPlan: Decodable {
  /// One asset class, held or targeted. Weights and drifts are percentages of the portfolio.
  struct Row: Decodable, Equatable, Identifiable {
    var id: String { bucket }
    /// An `AssetClassOption` key.
    let bucket: String
    let label: String
    let value: Double
    let weight: Double
    let target: Double
    /// How much of the new money goes here.
    let invest: Double
    let valueAfter: Double
    let weightAfter: Double
    var localizedLabel: String { AssetClassOption.localizedLabel(bucket, engine: label) }
  }

  static let supportedVersion = 1

  let version: Int
  let demo: Bool?
  let baseCurrency: String
  let amount: Double
  /// The money is cash already held, so the value stays the same.
  let fromCash: Bool
  let value: Double
  let valueAfter: Double
  let targetsTotal: Double
  /// What has no target, when the targets add up to less than 100%.
  let unassigned: Double
  /// Half the sum of every class's distance from its target, before and after.
  let offTargetPct: Double
  let offTargetAfterPct: Double
  /// Prices from the offline cache were used.
  let stale: Bool
  /// Every holding has a price. The weights leave out those that don't.
  let complete: Bool
  let rows: [Row]

  /// What the engine says when it can't plan, in the user's language. In privacy mode, without how much
  /// cash there is.
  static func refusal(_ message: String, privacy: Bool) -> String {
    if let cash = message.firstMatch(of: #/You have (-?[0-9,]+\.[0-9]{2}) ([A-Z]{3}) in cash\./#) {
      guard !privacy, let amount = Double(cash.1.replacing(",", with: "")) else {
        return String(localized: "That's more than your cash.")
      }
      let money = Format.money(amount, String(cash.2), privacy: false)
      return String(localized: "You have \(money) in cash. Enter an amount up to that.")
    }
    let known = [
      "Enter an amount above zero.": String(localized: "Enter an amount greater than zero."),
      "Set allocation targets first.": String(localized: "Set allocation targets first."),
      "Your portfolio's value has to be above zero.": String(localized: "Your portfolio's value has to be above zero."),
    ]
    return known.first { message.contains($0.key) }?.value ?? message
  }
}
