import Foundation

// The checks of what Performance and Allocation say (PerformanceFigures.swift, AllocationFigures.swift): that a
// statement adds up, and that a figure that isn't known is a dash with its reason. Compiled with
// check_native_bridge.swift. All data here is fictional.

func checkPerformanceFigures() throws {
  try checkStatement()
  try checkMeasures()
  try checkGrowth()
  try checkCalendar()
  try checkTargets()
}

private func decode<Value: Decodable>(_ json: String, as type: Value.Type = Value.self) throws -> Value {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  return try decoder.decode(type, from: Data(json.utf8))
}

private let yearOfReturns = #"""
  {"since":"2025-12-02","through":"2026-12-22","days":385,"total_pct":20.93,"annual_pct":19.74,
  "volatility_pct":7.85,"drawdown":{"max_pct":-5.35,"peak_date":"2026-03-16","trough_date":"2026-06-10",
  "recovered_date":"2026-07-08","current_pct":-2.01}}
  """#

/// A report with only the parts a check is about.
private func report(
  moneyWeighted: String = "null", timeWeighted: String = "null", points: String = "[]", years: String = "[]",
  months: String = "[]", gap: String = "null", notes: String = "[]"
) throws -> PerformanceReport {
  try decode(
    """
    {"version":1,"demo":false,"base_currency":"CAD","as_of":"2026-12-22","stale":false,
    "money_weighted":\(moneyWeighted),"time_weighted":\(timeWeighted),"points":\(points),"years":\(years),
    "months":\(months),"coverage":{"snapshots":2,"other_currency":0,"missing_days":0,"longest_gap":\(gap)},
    "statement":null,"notes":\(notes)}
    """)
}

private func note(_ code: String, _ args: String = "{}") -> String {
  #"{"code":"\#(code)","args":\#(args),"text":"English"}"#
}

// MARK: The statement

private func checkStatement() throws {
  let all: PerformanceReport.Statement = try decode(
    #"""
    {"contributed":81972.4,"withdrawn":377.54,"held_gain":11813.41,"sold_gain":2138.42,"income":1056.18,
    "fees":-13.84,"other":0,"value":96589.03}
    """#)
  let lines = all.lines("CAD", privacy: false)
  precondition(lines.map(\.part) == [.putIn, .held, .sold, .income, .fees])
  precondition(abs(lines.reduce(0) { $0 + $1.amount } - all.value) < 0.005)
  let out = Format.money(377.54, "CAD", privacy: false)
  precondition(lines[0].detail.contains(out) && lines[0].name == "Money you put in, less what you took out")
  precondition(all.lines("CAD", privacy: true).allSatisfy { !$0.detail.contains(where: \.isNumber) })

  // Nothing taken out, sold, earned or paid: what's nothing isn't listed, but the gain always is.
  let plain: PerformanceReport.Statement = try decode(
    #"""
    {"contributed":1000,"withdrawn":0,"held_gain":0,"sold_gain":0,"income":0,"fees":0,"other":2.5,"value":1002.5}
    """#)
  precondition(plain.lines("CAD", privacy: false).map(\.part) == [.putIn, .held, .other])
  precondition(plain.lines("CAD", privacy: false)[0].name == "Money you put in")
}

// MARK: The measures

private func checkMeasures() throws {
  let year = PerformanceFigures(
    try report(
      moneyWeighted: #"""
        {"since":"2025-11-21","days":396,"annual_pct":19.08,"period_pct":20.8,"value":96589.03,
        "net_contributions":81594.86,"gain":14994.17}
        """#, timeWeighted: yearOfReturns))
  precondition(
    year.measures.map(\.shown) == [Format.pct(19.08), Format.pct(19.74), Format.pct(-5.35), "7.85%"],
    "\(year.measures.map(\.shown))")
  precondition(year.measures[0].name.hasSuffix("per year") && year.measures[1].name.hasSuffix("per year"))
  precondition(year.measures[2].detail.hasSuffix("made up by \(shownDay("2026-07-08"))"))
  precondition(year.report.startsLater == nil && year.report.gaps.isEmpty)

  // Under a year: what it did so far, never made into a year's.
  let short = PerformanceFigures(
    try report(
      moneyWeighted: #"""
        {"since":"2026-06-26","days":180,"annual_pct":null,"period_pct":13.86,"value":2,"net_contributions":1,"gain":1}
        """#,
      timeWeighted: #"""
        {"since":"2026-06-26","through":"2026-12-22","days":180,"total_pct":12.1,"annual_pct":null,"volatility_pct":null,
        "drawdown":{"max_pct":-3,"peak_date":"2026-09-01","trough_date":"2026-12-01","recovered_date":null,
        "current_pct":-1.5}}
        """#))
  precondition(short.measures[0].value == 13.86 && !short.measures[0].name.contains("year"))
  precondition(short.measures[1].value == 12.1 && short.measures[1].detail.contains(shownDay("2026-06-26")))
  precondition(short.measures[2].detail.hasSuffix("not made up yet") && short.measures[3].shown == "—")

  // Not known: a dash, and each reason once.
  let rate = PerformanceFigures(try report(notes: "[\(note("flows_without_rate", #"{"currency":"EUR"}"#))]"))
  precondition(rate.measures.allSatisfy { $0.shown == "—" && $0.value == nil && !$0.detail.isEmpty })
  precondition(rate.measures.filter { $0.detail.contains("EUR") }.count == 1)
  precondition(rate.report.gainUnknown.contains("EUR"))
  let untracked = try report(notes: "[\(note("untracked_deposits", #"{"accounts":"Fictional Margin"}"#))]")
  precondition(untracked.gainUnknown.hasSuffix("cash isn't tracked in Fictional Margin"))
  let noValues = note("time_weighted_needs_snapshots", #"{"snapshots":0,"needed":2}"#)
  let empty = try report(notes: "[\(noValues)]")
  let deposit = note("untracked_deposits", #"{"accounts":"","archived":1}"#)
  let hidden = try report(notes: "[\(deposit),\(noValues)]")
  precondition(!empty.hasHistory && hidden.hasHistory && hidden.gainUnknown.contains("an archived account"))
  let archived = try report(notes: "[\(note("holdings_excluded", #"{"count":0,"archived":1}"#))]")
  precondition(archived.gainUnknown.hasSuffix("a holding in an archived account has no price"))
  let new = PerformanceFigures(
    try report(
      notes: """
        [\(note("time_weighted_needs_snapshots", #"{"snapshots":1,"needed":2}"#)),
        \(note("money_weighted_needs_days", #"{"needed":30}"#))]
        """))
  precondition(new.measures[0].detail.contains("30 days") && new.measures[1].detail.contains("1 of 2"))
  let loss = PerformanceFigures(try report(notes: "[\(note("time_weighted_total_loss", #"{"date":"2026-03-02"}"#))]"))
  precondition(loss.measures[1].shown == "—" && loss.measures[1].detail.contains(shownDay("2026-03-02")))

  // Values that don't match the ledger can be worked out again; those from before a large deposit can't.
  func later(_ reason: String) throws -> String? {
    try report(
      timeWeighted: yearOfReturns,
      notes: "[\(note("time_weighted_starts_later", #"{"date":"2025-12-02","reason":"\#(reason)"}"#))]"
    ).startsLater
  }
  let (differ, flow) = (try later("flows_differ"), try later("large_flow"))
  precondition(differ?.contains("marketpulse backfill") == true && flow?.contains("backfill") == false)

  let gap = #"{"from":"2026-01-02","to":"2026-03-01","days":58}"#
  let (long, brief) = (try report(gap: gap).gaps, try report(gap: gap.replacing("58", with: "5")).gaps)
  precondition(long.count == 1 && brief.isEmpty)
}

// MARK: The lines

private func checkGrowth() throws {
  let points = #"""
    [{"date":"2026-06-01","value":100,"contributions":90,"index":null},
    {"date":"2026-07-01","value":110,"contributions":90,"index":1},
    {"date":"2026-12-22","value":121,"contributions":95,"index":1.1}]
    """#
  let lines = PerformanceLines(try report(points: points).points)
  precondition(lines.worth.count == 3 && lines.putIn.map(\.value) == [90, 90, 95])
  let today = DayNumber.of("2026-12-22")!
  // Its return starts inside the range, so it's since that day.
  let all = lines.growth(over: ValueSpan(lines.worth, days: 0, today: today))!
  precondition(abs(all.percent - 10) < 1e-9 && all.period == "since \(shownDay("2026-07-01"))")
  precondition(lines.growth(over: ValueSpan(lines.worth, days: 30, today: today)) == nil)
  // One day without it, and there's no line of what was put in.
  let part = try report(points: points.replacing("\"contributions\":95", with: "\"contributions\":null"))
  precondition(PerformanceLines(part.points).putIn.isEmpty)
}

// MARK: Month by month

private func checkCalendar() throws {
  func period(_ name: String, _ percent: Double, partial: Bool = false, approximate: Bool = false) -> String {
    #"{"period":"\#(name)","return_pct":\#(percent),"partial":\#(partial),"approximate":\#(approximate)}"#
  }
  let calendar = PerformanceFigures(
    try report(
      years: "[\(period("2025", 1, partial: true)),\(period("2026", -2.25))]",
      months: """
        [\(period("2025-12", 1, partial: true)),\(period("2026-01", -3.04)),\(period("2026-04", 0.5, approximate: true))]
        """)
  ).calendar
  precondition(calendar.years == [2026, 2025] && calendar.monthly.count == 3 && calendar.yearly.count == 2)
  precondition(calendar.month(12, of: 2025)?.shown == "+1.0%" && calendar.month(1, of: 2026)?.shown == "-3.0%")
  precondition(calendar.month(4, of: 2026)?.shown == "≈ +0.5%" && calendar.total(2025)?.period.partial == true)
  // February had no value. November 2025 is before the first one, and May 2026 is still to come.
  precondition(calendar.skips(2, of: 2026) && !calendar.skips(11, of: 2025) && !calendar.skips(5, of: 2026))
  // One that reads 0.0% is neither up nor down.
  let flat = PerformanceFigures(try report(months: "[\(period("2026-01", -0.04))]")).calendar.month(1, of: 2026)
  precondition(flat?.shown == "0.0%" && flat?.change == 0)
  let new = PerformanceFigures(try report())
  precondition(new.calendar.years.isEmpty)
}

// MARK: Targets

private func checkTargets() throws {
  func row(_ bucket: String, _ value: Double, weight: Double, target: Double) -> String {
    """
    {"bucket":"\(bucket)","label":"\(bucket)","value":\(value),"weight":\(weight),"target":\(target),
    "drift":\(weight - target),"delta":0}
    """
  }
  let mix: [RebalanceRow] = try decode(
    "[\(row("etf", 60, weight: 60, target: 80)),\(row("cash", 40, weight: 40, target: 10))]")
  precondition(OffTarget(mix).points == "25.0" && OffTarget(mix).share == "25.0%" && mix.targeted == 90)
  precondition(OffTarget(0.04).isNone && !OffTarget(0.05).isNone && OffTarget.signed(-20) == "-20.0 pts")
  precondition(mix.fitBars && !mix.holdNothing)
  let owed: [RebalanceRow] = try decode(
    "[\(row("etf", 120, weight: 120, target: 100)),\(row("cash", -20, weight: -20, target: 0))]")
  precondition(!owed.fitBars)
  let none: [RebalanceRow] = try decode("[\(row("etf", 0, weight: 0, target: 100))]")
  precondition(none.holdNothing && none.fitBars)

  func plan(_ before: Double, _ after: Double, unassigned: Double = 0, fromCash: Bool = false) throws -> InvestPlan {
    try decode(
      """
      {"version":1,"demo":false,"base_currency":"CAD","amount":500,"from_cash":\(fromCash),"value":1000,
      "value_after":1500,"targets_total":90,"unassigned":\(unassigned),"off_target_pct":\(before),
      "off_target_after_pct":\(after),"stale":false,"complete":true,"rows":[
      {"bucket":"etf","label":"ETF","value":1,"weight":1,"target":1,"invest":1,"value_after":1,"weight_after":1,
      "drift_after":0},{"bucket":"cash","label":"Cash","value":1,"weight":1,"target":1,"invest":1,"value_after":1,
      "weight_after":1,"drift_after":0},{"bucket":"new","label":"New","value":1,"weight":1,"target":1,"invest":1,
      "value_after":1,"weight_after":1,"drift_after":0}]}
      """)
  }
  let (closer, same, there) = (try plan(17.6, 14.4), try plan(17.6, 17.58), try plan(17.6, 0.01))
  precondition(closer.outcome == "You'd be 14.4 points off target instead of 17.6." && closer.leftOver == nil)
  precondition(same.outcome == "You'd still be 17.6 points off target." && there.outcome == "You'd be on target.")
  precondition(closer.rows(like: ["cash", "etf"]).map(\.bucket) == ["cash", "etf", "new"])
  let fifty = Format.money(50, "CAD", privacy: false)
  let (new, held) = (try plan(1, 1, unassigned: 50), try plan(1, 1, unassigned: 50, fromCash: true))
  precondition(new.leftOver?.contains("\(fifty) has no class") == true)
  precondition(held.leftOver?.contains("\(fifty) stays in your cash") == true)
}
