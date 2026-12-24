import Foundation

// What the Performance workspace says, worked out from its report without a view so
// scripts/check_native_performance.swift can check it. Percentages aren't personal: they show in privacy mode.

/// The report as the workspace reads it, made once per report.
struct PerformanceFigures {
  let report: PerformanceReport
  let lines: PerformanceLines
  let measures: [ReturnMeasure]
  let calendar: ReturnCalendar

  init(_ report: PerformanceReport) {
    self.report = report
    lines = PerformanceLines(report.points)
    measures = report.measures
    calendar = ReturnCalendar(years: report.years, months: report.months)
  }
}

// MARK: - The lines

/// Each day's saved value, and the money put in by then.
struct PerformanceLines {
  let worth: [ValuePoint]
  /// For the same days, or empty when it isn't known.
  let putIn: [ValuePoint]
  /// The growth of 1 that the time-weighted return is worked out from. nil before the day it starts on.
  private let index: [Double?]

  init(_ points: [PerformanceReport.Point]) {
    let known = points.compactMap { point in ValuePoint(date: point.date, value: point.value).map { ($0, point) } }
    worth = known.map(\.0)
    index = known.map(\.1.index)
    let put = known.compactMap { $1.contributions.flatMap { [date = $1.date] in ValuePoint(date: date, value: $0) } }
    putIn = put.count == known.count ? put : []
  }

  /// The time-weighted return over a range, in percent, with the range in words. When the return starts
  /// inside the range, it's "since" that day.
  func growth(over span: ValueSpan) -> (percent: Double, period: String)? {
    guard let last = span.shown.last, let end = index[last],
      let first = span.shown.first(where: { index[$0] != nil }), first < last, let start = index[first], start > 0
    else { return nil }
    let period =
      first == span.shown.first ? span.period(worth) : String(localized: "since \(shownDay(worth[first].date))")
    return ((end / start - 1) * 100, period)
  }
}

// MARK: - The gain

extension PerformanceReport {
  /// Even an empty ledger asks for more snapshots. Other notes can be the only evidence of an entry
  /// when an archived account has deposits but doesn't track cash.
  var hasHistory: Bool {
    moneyWeighted != nil || !points.isEmpty || notes.contains { $0.code != "time_weighted_needs_snapshots" }
  }

  /// Why there's no gain in money, in a few words to go under the net worth. The measures say it in full.
  var gainUnknown: String {
    for note in notes {
      switch note.code {
      case "flows_without_rate":
        guard let currency = note.args["currency"]?.text else { continue }
        return String(localized: "Your gain isn't known: there's no exchange rate for \(currency)")
      case "untracked_deposits":
        guard let accounts = note.args["accounts"]?.text else { continue }
        return accounts.isEmpty
          ? String(localized: "Your gain isn't known: cash isn't tracked in an archived account")
          : String(localized: "Your gain isn't known: cash isn't tracked in \(accounts)")
      case "holdings_excluded":
        return note.args["count"]?.number == 0
          ? String(localized: "Your gain isn't known: a holding in an archived account has no price")
          : String(localized: "Your gain isn't known: a holding has no price")
      default: continue
      }
    }
    return String(localized: "Your gain isn't known: no money put in is recorded")
  }
}

// MARK: - The statement

/// A line of "How you got to $96,589.03". Together they add up to it, to the cent.
struct StatementLine: Identifiable {
  enum Part { case putIn, held, sold, income, fees, other }

  var id: Part { part }
  let part: Part
  let name: String
  var detail = ""
  let amount: Double
  var help = ""
}

extension PerformanceReport.Statement {
  /// Where the value comes from. A part that's nothing is left out, so the ones that count stand out.
  func lines(_ currency: String, privacy: Bool) -> [StatementLine] {
    func money(_ value: Double) -> String { Format.money(value, currency, privacy: privacy) }
    var putIn = StatementLine(
      part: .putIn, name: String(localized: "Money you put in"), amount: contributed - withdrawn,
      help: String(
        localized:
          "In an account that doesn't track its cash, a purchase counts as money put in, and a sale or a dividend as money taken out."
      ))
    if withdrawn != 0 {
      putIn = StatementLine(
        part: .putIn, name: String(localized: "Money you put in, less what you took out"),
        detail: privacy ? "" : String(localized: "\(money(contributed)) in, \(money(withdrawn)) out"),
        amount: putIn.amount, help: putIn.help)
    }
    let others = [
      StatementLine(
        part: .sold, name: String(localized: "Gain on what you sold"), amount: soldGain,
        help: String(
          localized:
            "Your sales at today's exchange rate, on each account's own average cost. Tax uses each trade's own rate, so its figure can differ."
        )),
      StatementLine(part: .income, name: String(localized: "Dividends and interest"), amount: income),
      StatementLine(
        part: .fees, name: String(localized: "Account fees"), amount: fees,
        help: String(localized: "The fee on a purchase or a sale is already in its gain.")),
      StatementLine(
        part: .other, name: String(localized: "Other changes"),
        detail: String(localized: "Such as a change to a cost base that moved no money"), amount: other),
    ]
    return [
      putIn, StatementLine(part: .held, name: String(localized: "Gain on what you still hold"), amount: heldGain),
    ]
      + others.filter { $0.amount != 0 }
  }
}

// MARK: - The measures

/// One figure about how the portfolio did, with what it means, or why it's missing.
struct ReturnMeasure: Identifiable {
  var id: String { name }
  let name: String
  /// In percent. nil when it can't be worked out: never a guess.
  let value: Double?
  /// "+19.08%", or a dash.
  let shown: String
  let detail: String
  var help = ""

  fileprivate init(_ name: String, _ value: Double?, signed: Bool = true, detail: String, help: String = "") {
    (self.name, self.value, self.detail, self.help) = (name, value, detail, help)
    shown =
      value.map { signed ? Format.pct($0) : ($0 / 100).formatted(.percent.precision(.fractionLength(2))) } ?? "—"
  }
}

extension PerformanceReport {
  /// How fast it grew and how bumpy it was, in the order they're read in.
  fileprivate var measures: [ReturnMeasure] { [moneyWeightedMeasure, timeWeightedMeasure, largestDrop, volatility] }

  /// The sentences of these notes, or nil without any.
  private func told(_ codes: String...) -> String? {
    let sentences = notes.filter { codes.contains($0.code) }.map { $0.localized() }
    return sentences.isEmpty ? nil : sentences.joined(separator: " ")
  }

  private var moneyWeightedMeasure: ReturnMeasure {
    if let annual = moneyWeighted?.annualPct {
      return ReturnMeasure(
        String(localized: "Money-weighted return, per year"), annual,
        detail: String(localized: "What your money earned, counting when you added it"))
    }
    let name = String(localized: "Money-weighted return")
    if let moneyWeighted, let period = moneyWeighted.periodPct {
      return ReturnMeasure(name, period, detail: notYetAYear(since: moneyWeighted.since))
    }
    let why =
      told("flows_without_rate", "untracked_deposits", "holdings_excluded") ?? told("money_weighted_needs_days")
    return ReturnMeasure(
      name, nil, detail: why ?? String(localized: "It can't be worked out from what's recorded so far."))
  }

  private var timeWeightedMeasure: ReturnMeasure {
    let name = String(localized: "Time-weighted return")
    guard let timeWeighted else {
      // The money-weighted return above has just said which exchange rate.
      let why =
        told("flows_without_rate") == nil
        ? told("time_weighted_needs_snapshots", "time_weighted_needs_days", "time_weighted_total_loss")
        : String(localized: "It needs that exchange rate too.")
      return ReturnMeasure(name, nil, detail: [why, rebuild].compactMap { $0 }.joined(separator: " "))
    }
    let since = shownDay(timeWeighted.since)
    guard let annual = timeWeighted.annualPct else {
      return ReturnMeasure(name, timeWeighted.totalPct, detail: notYetAYear(since: timeWeighted.since))
    }
    return ReturnMeasure(
      String(localized: "Time-weighted return, per year"), annual,
      detail: String(localized: "Ignores when you added money, as funds report theirs"),
      help: String(localized: "\(Format.pct(timeWeighted.totalPct)) in all since \(since)"))
  }

  private func notYetAYear(since: String) -> String {
    String(localized: "Since \(shownDay(since)). It's shown per year after a full year.")
  }

  private var largestDrop: ReturnMeasure {
    let name = String(localized: "Largest drop")
    guard let drop = timeWeighted?.drawdown else {
      return ReturnMeasure(name, nil, detail: String(localized: "Comes with the time-weighted return"))
    }
    guard drop.maxPct < 0, let peak = drop.peakDate, let trough = drop.troughDate else {
      return ReturnMeasure(name, 0, detail: String(localized: "No day has ended below an earlier one so far"))
    }
    let (from, to) = (shownDay(peak), shownDay(trough))
    let detail =
      drop.recoveredDate.map { String(localized: "\(from) to \(to), made up by \(shownDay($0))") }
      ?? String(localized: "\(from) to \(to), not made up yet")
    let below = (abs(drop.currentPct) / 100).formatted(.percent.precision(.fractionLength(2)))
    return ReturnMeasure(
      name, drop.maxPct, detail: detail,
      help: drop.currentPct < 0
        ? String(localized: "Today it's \(below) below its highest point.")
        : String(localized: "Today it's at its highest point."))
  }

  private var volatility: ReturnMeasure {
    let volatility = timeWeighted?.volatilityPct
    let detail =
      volatility != nil
      ? String(localized: "How far your returns swing around their average")
      : timeWeighted == nil
        ? String(localized: "Comes with the time-weighted return")
        : String(localized: "Needs two months with a value saved nearly every day")
    return ReturnMeasure(String(localized: "Volatility, per year"), volatility, signed: false, detail: detail)
  }

  /// From which day the time-weighted figures count, and why, when it isn't the first one.
  var startsLater: String? {
    guard timeWeighted != nil, let why = told("time_weighted_starts_later") else { return nil }
    return [why, rebuild].compactMap { $0 }.joined(separator: " ")
  }

  /// How to get back the values that don't match the ledger. The app has no button for it.
  private var rebuild: String? {
    guard demo != true, notes.contains(where: { $0.args["reason"]?.text == "flows_differ" }) else { return nil }
    return String(localized: "To work them out again, run \("marketpulse backfill") in Terminal.")
  }

  /// Missing values and sections, explained under the chart.
  var gaps: [String] {
    var gaps = [told("snapshots_paused"), told("statement_rounding")].compactMap { $0 }
    if let gap = coverage.longestGap, gap.days > 7 {
      gaps.append(
        String(
          localized:
            "No value was saved between \(shownDay(gap.from)) and \(shownDay(gap.to)), so the line is straight there."))
    }
    return gaps
  }
}

// MARK: - Month by month

/// The time-weighted return of each month and year that has one, newest year first.
struct ReturnCalendar {
  struct Cell {
    let period: PerformanceReport.Period
    /// "+9.1%", or "≈ +9.1%" for an approximate one.
    let shown: String
    /// The return as it's shown, to a tenth: a month that reads 0.0% is neither up nor down.
    let change: Double

    fileprivate init(_ period: PerformanceReport.Period) {
      self.period = period
      change = (period.returnPct * 10).rounded() / 10
      let percent = (period.returnPct / 100).formatted(
        .percent.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
      shown = period.approximate ? "≈ " + percent : percent
    }
  }

  let years: [Int]
  private let totals: [Int: Cell]
  /// By month, counted from year 0.
  private let months: [Int: Cell]

  init(years: [PerformanceReport.Period], months: [PerformanceReport.Period]) {
    totals = Dictionary(years.compactMap { year in Int(year.period).map { ($0, Cell(year)) } }) { $1 }
    self.months = Dictionary(
      months.compactMap { month in
        let parts = month.period.split(separator: "-").compactMap { Int($0) }
        return parts.count == 2 ? (Self.number(parts[1], of: parts[0]), Cell(month)) : nil
      }
    ) { $1 }
    self.years = totals.keys.sorted(by: >)
  }

  private static func number(_ month: Int, of year: Int) -> Int { year * 12 + month - 1 }

  func total(_ year: Int) -> Cell? { totals[year] }
  func month(_ month: Int, of year: Int) -> Cell? { months[Self.number(month, of: year)] }

  /// No value was saved in it, though the history goes on on both sides. Other empty months are before
  /// the first one or still to come.
  func skips(_ month: Int, of year: Int) -> Bool {
    let number = Self.number(month, of: year)
    guard months[number] == nil, let first = months.keys.min(), let last = months.keys.max() else { return false }
    return first < number && number < last
  }

  var monthly: [Cell] { Array(months.values) }
  var yearly: [Cell] { Array(totals.values) }
}
