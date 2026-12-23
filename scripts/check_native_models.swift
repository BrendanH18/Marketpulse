import Foundation

// The checks of what the app works out from a payload: which change redraws what, the entries it keeps
// between refreshes, the reports loaded on demand, and the workspaces' own figures. Compiled with
// check_native_bridge.swift. All data here is fictional.

// MARK: What a change redraws

/// A JSON value that can be changed anywhere.
private enum JSON: Codable {
  case null
  case bool(Bool)
  case number(Double)
  case text(String)
  case array([JSON])
  case object([String: JSON])

  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let bool = try? value.decode(Bool.self) {
      self = .bool(bool)
    } else if let number = try? value.decode(Double.self) {
      self = .number(number)
    } else if let text = try? value.decode(String.self) {
      self = .text(text)
    } else if let array = try? value.decode([JSON].self) {
      self = .array(array)
    } else {
      self = .object(try value.decode([String: JSON].self))
    }
  }

  func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .null: try value.encodeNil()
    case .bool(let bool): try value.encode(bool)
    case .number(let number): try value.encode(number)
    case .text(let text): try value.encode(text)
    case .array(let array): try value.encode(array)
    case .object(let object): try value.encode(object)
    }
  }

  subscript(key: String) -> JSON {
    get {
      guard case .object(let object) = self else { return .null }
      return object[key] ?? .null
    }
    set {
      guard case .object(var object) = self else { return }
      object[key] = newValue
      self = .object(object)
    }
  }

  /// With at most two of each list, so that a whole payload can be read hundreds of times.
  var short: JSON {
    switch self {
    case .array(let array): .array(array.prefix(2).map(\.short))
    case .object(let object): .object(object.mapValues(\.short))
    default: self
    }
  }

  /// Copies of this value with one thing in it changed, and where that was: ".positions[].price".
  var changed: [(path: String, json: JSON)] {
    switch self {
    // Its type isn't known, so one of each: the ones that don't fit aren't read.
    case .null: [.number(1), .text("x"), .bool(true), .array([.text("x")])].map { ("", $0) }
    case .bool(let bool): [("", .bool(!bool))]
    case .number(let number): [("", .number(number + 1))]
    case .text(let text): [("", .text(text + "x"))]
    case .array(let array):
      array.first.map { first in
        [("[]", .array(Array(array.dropFirst())))]
          + first.changed.map { ("[]" + $0.path, .array([$0.json] + array.dropFirst())) }
      } ?? []
    case .object(let object):
      object.flatMap { key, value in
        value.changed.map { (".\(key)\($0.path)", .object(object.merging([key: $0.json]) { _, new in new })) }
      }
    }
  }
}

/// What the app reads and shows without either version covering it.
private let uncovered = [
  // Checked, or read by the app itself, before anything is shown.
  "version", "cached",
  // The menu bar's own title, and privacy: in each view's key, as it changes before it's saved.
  "status.title", "status.privacy", "settings.privacy",
  // New with every refresh. Automation, the sidebar and Settings show these, and follow every payload.
  "status.generated_at", "automation.", "automation_history.", "backend.", "storage.", "providers[].configured",
  "providers[].ok", "providers[].last_attempt", "providers[].last_success", "providers[].last_error",
  "providers[].quotes",
  // Moves a version when its words change; here by a second.
  "positions[].quote_age_seconds",
]

/// Everything the app read into `value`. Not its description, where a dictionary is in no set order.
private func contents(_ value: Any) -> String {
  if let arguments = value as? [String: MessageArg] {
    return arguments.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
  }
  let children = Mirror(reflecting: value).children
  guard !children.isEmpty else { return "\(value)" }
  return "(" + children.map { "\($0.label ?? "")=\(contents($0.value))" }.joined(separator: ",") + ")"
}

/// Changes each field of the payload in turn: one the app reads has to move the version of the ledger or
/// the one of the values, or a workspace would go on showing the old one. `complete` is for a payload
/// with every field, which has to meet every exception.
private func checkVersions(_ data: Data, complete: Bool) throws {
  let json = try JSONDecoder().decode(JSON.self, from: data).short
  func read(_ json: JSON) throws -> LedgerSnapshot {
    try LedgerSnapshot(decoding: JSONEncoder().encode(json)) { $0 }
  }
  let before = try read(json)
  let shown = contents(before.payload)
  var met: Set<String> = []
  // `activity_unchanged` has its own check: without the entries it's about, it can't be true.
  for (path, changes) in Dictionary(grouping: json.changed, by: { String($0.path.dropFirst()) })
  where path != "activity_unchanged" {
    let after = changes.compactMap { try? read($0.json) }
    precondition(!after.isEmpty, "\(path) can't be read with another value")
    // A field the app doesn't read can't be out of date on screen.
    for after in after where contents(after.payload) != shown {
      let (ledger, values) = (after.ledgerKey != before.ledgerKey, after.valuesKey != before.valuesKey)
      if let exception = uncovered.first(where: { path == $0 || ($0.hasSuffix(".") && path.hasPrefix($0)) }) {
        precondition(!ledger && !values, "\(path) is a named exception, but it moves a version")
        met.insert(exception)
        continue
      }
      precondition(
        ledger || values,
        "\(path) changed and no version moved: add it to LedgerSnapshot.valuesKey or ledgerKey, or name it here")
      // The Activity table and the tax report don't follow prices, and nothing else follows an entry.
      let quoted = ["positions", "securities", "cash", "attention", "allocation", "watchlist", "alerts", "assets"]
      if quoted.contains(where: path.hasPrefix) || (path.hasPrefix("status.") && path != "status.base") {
        precondition(!ledger, "\(path) moves the ledger's version")
      }
      if path.hasPrefix("activity[]") { precondition(ledger && !values, "\(path) moves the wrong version") }
    }
  }
  precondition(!complete || met == Set(uncovered), "Never met: \(Set(uncovered).subtracting(met))")
}

// MARK: Entries kept between refreshes

private func checkHeldEntries(_ data: Data) throws {
  var json = try JSONDecoder().decode(JSON.self, from: data)
  func read(_ json: JSON, held: LedgerEntries? = nil) throws -> LedgerSnapshot {
    try LedgerSnapshot(decoding: JSONEncoder().encode(json), held: held) { "shown \($0)" }
  }
  let first = try read(json)
  precondition(!first.entries.rows.isEmpty && first.payload.activity == first.entries.rows)
  precondition(first.entries.arguments == ["--known-revision", first.entries.revision!])
  // Prices moved: the entries are the ones already held, sent again or left out.
  json["status"]["net_worth"] = .number(1)
  let resent = try read(json, held: first.entries)
  precondition(resent.payload.activity == first.entries.rows && resent.ledgerKey == first.ledgerKey)
  precondition(resent.valuesKey != first.valuesKey)
  let activity = json["activity"]
  json["activity"] = .array([])
  json["activity_unchanged"] = .bool(true)
  let leftOut = try read(json, held: resent.entries)
  precondition(leftOut.payload.activity == first.entries.rows && leftOut.ledgerKey == first.ledgerKey)
  precondition(leftOut.entries.index.positions(of: "").count == first.entries.rows.count)
  // Nothing to put in their place: an error, never an empty ledger.
  precondition((try? read(json)) == nil)
  // The ledger changed. Its old revision being in the answer, as a warning here, changes nothing.
  json["activity"] = .array([])
  json["activity_unchanged"] = .bool(false)
  json["ledger_revision"] = .text("another")
  let emptied = try read(json, held: first.entries)
  precondition(emptied.payload.activity.isEmpty)
  json["warnings"] = .array([.text(first.entries.revision!)])
  let changed = try read(json, held: first.entries)
  precondition(changed.payload.activity.isEmpty && changed.ledgerKey != first.ledgerKey)
  // An engine that doesn't know the option never gets it, and its entries are still used again.
  json["activity"] = activity
  json["activity_unchanged"] = .null
  let older = try read(json)
  precondition(older.entries.arguments.isEmpty && older.payload.activity == first.entries.rows)
  let again = try read(json, held: older.entries)
  precondition(again.payload.activity == older.entries.rows)
  // One that doesn't send a revision: nothing says the entries are the same.
  json["ledger_revision"] = .null
  let oldest = try read(json)
  json["activity"] = .array([])
  let next = try read(json, held: oldest.entries)
  precondition(oldest.entries.arguments.isEmpty && next.payload.activity.isEmpty)
}

/// Fictional entries, newest first as the engine sends them: (id, date, type, symbol, value, note).
private func entries(_ rows: [(Int, String, String, String, Double, String)]) throws -> [DesktopTransaction] {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  return try rows.map { id, date, type, symbol, value, note in
    let json = """
      {"id":\(id),"account_id":1,"date":"\(date)","type":"\(type)","symbol":"\(symbol)","quantity":1,"price":0,
      "amount":\(value),"fees":0,"currency":"CAD","note":"\(note)","ratio":0,"value":\(value),"direction":1,
      "target_account":""}
      """
    return try decoder.decode(DesktopTransaction.self, from: Data(json.utf8))
  }
}

private func checkSearch(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  decoder.userInfo[.knownActivity] = try entries([
    (4, "2026-11-02", "BUY", "XEQT.TO", 1, "Épargne d'été"),
    (3, "2026-11-01", "SELL", "AAPL", 1, "e\u{301}te\u{301} ends with an a"),
    (2, "2026-10-31", "DIVIDEND", "XEQT.TO", 1, ""),
    (1, "2026-10-30", "DEPOSIT", "", 1, "STRASSE straße"),
  ])
  let payload = try decoder.decode(DesktopPayload.self, from: data)
  let index = ActivityIndex(payload) { "shown \($0)" }
  precondition(index.positions(of: "") == [0, 1, 2, 3])
  precondition(index.positions(of: "xeqt") == [0, 2] && index.positions(of: "XEQT.to") == [0, 2])
  precondition(index.positions(of: "ETE") == [0, 1] && index.positions(of: "été") == [0, 1])  // however it's typed
  precondition(index.positions(of: "e\u{301}pargne") == [0])
  precondition(index.positions(of: "Dividend") == [2] && index.positions(of: "everyday tfsa") == [0, 1, 2, 3])
  precondition(index.positions(of: "shown 2026-10-3") == [2, 3])
  // Not from the end of the note into the account, nor from one entry into the next.
  precondition(index.positions(of: "an aeveryday").isEmpty && index.positions(of: "11-022026").isEmpty)
  precondition(index.positions(of: "nothing like it").isEmpty)
  precondition(index.matches("aapl", in: payload.activity).map(\.id) == [3])
  precondition(index.matches("", in: []).isEmpty)  // the entries of another ledger
}

// MARK: Reports loaded on demand

private func checkReports() throws {
  // A new report takes over from one still loading, and the last one stays until it arrives.
  var report = OnDemandReport<Int>()
  let first = report.start(1)
  precondition(report.loading && report.covers(1) && !report.covers(2) && report.awaits(first))
  report.finish(10)
  let second = report.start(2)
  let third = report.start(3)
  precondition(report.value == 10 && !report.awaits(second) && report.awaits(third))
  report.fail("Fictional error")
  precondition(report.value == 10 && report.error == "Fictional error" && !report.loading && !report.covers(3))
  let last = report.start(3)
  precondition(report.error == nil)
  let version = report.version
  report.clear()  // the demo was entered or left
  precondition(report.value == nil && !report.loading && !report.awaits(last) && report.version > version)

  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let performance = try decoder.decode(
    PerformanceReport.self,
    from: Data(
      #"""
      {"version":1,"demo":false,"base_currency":"CAD","as_of":"2026-11-20","stale":false,
      "money_weighted":{"since":"2025-01-02","days":687,"annual_pct":7.5,"period_pct":14.6,"value":1210.5,
      "net_contributions":1000,"gain":210.5},
      "time_weighted":{"since":"2026-01-02","through":"2026-11-20","days":322,"total_pct":9.1,"annual_pct":null,
      "volatility_pct":null,"drawdown":{"max_pct":-6.2,"peak_date":"2026-03-02","trough_date":"2026-04-07",
      "recovered_date":null,"current_pct":-1.1}},
      "points":[{"date":"2025-12-31","value":1100,"contributions":1000,"index":null},
      {"date":"2026-11-20","value":1210.5,"contributions":1000,"index":1.091}],
      "years":[{"period":"2026","return_pct":9.1,"partial":true,"approximate":false}],"months":[],
      "coverage":{"snapshots":2,"other_currency":0,"missing_days":322,
      "longest_gap":{"from":"2025-12-31","to":"2026-11-20","days":323}},
      "statement":{"contributed":1500,"withdrawn":500,"held_gain":150,"sold_gain":40,"income":25.5,"fees":-5,
      "other":0,"value":1210.5},
      "notes":[{"code":"time_weighted_starts_later","args":{"date":"2026-01-02","reason":"split"},"text":"English"}]}
      """#.utf8))
  precondition(performance.version == PerformanceReport.supportedVersion && performance.points.count == 2)
  precondition(performance.timeWeighted?.drawdown.recoveredDate == nil && performance.points[0].index == nil)
  precondition(performance.coverage.longestGap?.days == 323)
  let parts = performance.statement!
  let sum = parts.contributed - parts.withdrawn + parts.heldGain + parts.soldGain + parts.income + parts.fees
  precondition(abs(sum + parts.other - parts.value) < 0.005)
  let plan = try decoder.decode(
    InvestPlan.self,
    from: Data(
      #"""
      {"version":1,"demo":true,"base_currency":"CAD","amount":500,"value":1000,"value_after":1500,"targets_total":90,
      "unassigned":10,"off_target_pct":12.5,"off_target_after_pct":8,"stale":false,"complete":true,
      "rows":[{"bucket":"fixed_income","label":"Fixed Income","value":100,"weight":10,"target":40,"invest":500,
      "value_after":600,"weight_after":40,"drift_after":0}]}
      """#.utf8))
  precondition(plan.version == InvestPlan.supportedVersion && plan.rows[0].localizedLabel == "Fixed Income")
  let unset = InvestPlan.refusal("Error: Set allocation targets first.", privacy: false)
  precondition(unset == "Set allocation targets first.")
  precondition(InvestPlan.refusal("Fictional error", privacy: true) == "Fictional error")
  let short = "Error: You have 1,234.50 CAD in cash. Enter an amount up to that."
  let cash = Format.money(1234.5, "CAD", privacy: false)
  precondition(InvestPlan.refusal(short, privacy: false) == "You have \(cash) in cash. Enter an amount up to that.")
  precondition(InvestPlan.refusal(short, privacy: true) == "That's more than your cash.")
}

/// Every message the engine sends with a code, in the app's English. Its French is in fr.lproj, and
/// scripts/check_localization.py checks that none is missing.
private func checkMessages() throws {
  let decoder = JSONDecoder()
  let locale = Locale(identifier: "en_US")
  func money(_ value: Double, _ currency: String) -> String { Format.money(value, currency, privacy: false) }
  for (code, args, shown, inPrivate) in [
    (
      "room_exceeded", #"{"account_type":"TFSA","amount":500}"#,
      "Your TFSA contributions are \(money(500, "CAD")) over your room.", "Your TFSA contributions are over your room."
    ),
    (
      "alert_triggered", #"{"symbol":"XEQT.TO","alert_id":3,"triggered_at":"2026-11-20T10:00:00"}"#,
      "Your price alert for XEQT.TO has triggered.", nil
    ),
    (
      "cash_overdrawn", #"{"account":"Fictional Margin","account_id":4,"amount":-20.5,"currency":"USD"}"#,
      "Fictional Margin is overdrawn by \(money(20.5, "USD")).", "Fictional Margin is overdrawn."
    ),
    ("matured", #"{"symbol":"GIC","date":"2026-11-05","days":15}"#, "GIC matured on Nov 5, 2026.", nil),
    ("maturing_soon", #"{"symbol":"GIC","date":"2026-11-21","days":1}"#, "GIC matures tomorrow.", nil),
    (
      "maturing_soon", #"{"symbol":"GIC","date":"2026-12-05","days":15}"#,
      "GIC matures on Dec 5, 2026, in 15 days.", nil
    ),
    (
      "valuation_old", #"{"symbol":"HOUSE","date":"2025-01-02","days":687}"#,
      "HOUSE was last valued on Jan 2, 2025.", nil
    ),
    (
      "off_target", #"{"bucket":"fixed_income","drift":-7.25,"classes":1}"#,
      "Fixed Income is 7.2 points below its target.", nil
    ),
    (
      "off_target", #"{"bucket":"etf","drift":17.6378,"classes":3}"#,
      "3 asset classes are off target. The furthest, ETF, is 17.6 points above its own.", nil
    ),
    ("later", #"{"amount":5}"#, "English 5.00", "Ledger warning details are hidden in privacy mode."),
    ("room_exceeded", "{}", "English 5.00", nil),
  ] as [(String, String, String, String?)] {
    let item = try decoder.decode(
      AttentionItem.self,
      from: Data(#"{"code":"\#(code)","severity":"warning","args":\#(args),"text":"English 5.00"}"#.utf8))
    let (open, hidden) = (item.localized(privacy: false, locale: locale), item.localized(privacy: true, locale: locale))
    precondition(open == shown && hidden == (inPrivate ?? shown), "\(code): \(open) / \(hidden)")
  }
  for (code, args, shown) in [
    (
      "time_weighted_needs_snapshots", #"{"snapshots":12,"needed":30}"#,
      "Your time-weighted return appears once MarketPulse has saved enough daily values: 12 of 30 so far."
    ),
    (
      "time_weighted_needs_days", #"{"days":4,"needed":30}"#,
      "Your time-weighted return needs 30 days of saved values that match your ledger."
    ),
    (
      "money_weighted_needs_days", #"{"days":4,"needed":30}"#,
      "Your money-weighted return appears 30 days after your first entry."
    ),
    (
      "flows_without_rate", #"{"currency":"EUR"}"#,
      "There's no exchange rate for EUR, so your returns can't be worked out."
    ),
    (
      "holdings_excluded", #"{"count":1}"#,
      "1 holding has no price, so your money-weighted return can't be worked out."
    ),
    (
      "holdings_excluded", #"{"count":2}"#,
      "2 holdings have no price, so your money-weighted return can't be worked out."
    ),
    (
      "untracked_deposits", #"{"accounts":"Fictional TFSA"}"#,
      "Deposits or withdrawals are recorded in Fictional TFSA, but the cash there isn't tracked. Turn on cash tracking, or delete them, to see your money-weighted return."
    ),
    (
      "untracked_deposits", #"{"accounts":"","archived":1}"#,
      "Deposits or withdrawals are recorded in an archived account that doesn't track its cash, so your money-weighted return can't be worked out."
    ),
    (
      "snapshots_paused", #"{"account":"Old RRSP"}"#,
      "Daily values aren't being saved, because archived account Old RRSP still holds investments or cash."
    ),
    (
      "time_weighted_starts_later", #"{"date":"2026-03-02","reason":"large_flow"}"#,
      "Time-weighted returns start on Mar 2, 2026, when more money was added or taken out than the portfolio was worth."
    ),
    (
      "time_weighted_starts_later", #"{"date":"2026-03-02","reason":"later"}"#,
      "Time-weighted returns start on Mar 2, 2026."
    ),
    ("later", "{}", "English"),
    ("flows_without_rate", "{}", "English"),
  ] {
    let note = try decoder.decode(
      PerformanceNote.self, from: Data(#"{"code":"\#(code)","args":\#(args),"text":"English"}"#.utf8))
    precondition(note.localized(locale: locale) == shown, "\(code): \(note.localized(locale: locale))")
  }
}

// MARK: The workspaces' own figures

private func checkDerived(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let json = try JSONDecoder().decode(JSON.self, from: data)
  guard case .array(let holdings) = json["securities"], case .array(let held) = json["positions"],
    case .array(let owned) = json["accounts"]
  else { preconditionFailure("The payload has no securities, positions or accounts") }
  func make<T: Decodable>(_ template: JSON, _ fields: [String: JSON]) throws -> T {
    let json = fields.reduce(into: template) { $0[$1.key] = $1.value }
    return try decoder.decode(T.self, from: JSONEncoder().encode(json))
  }

  // The day's movers and the rest add up to the day's change, to the cent.
  let securities: [DesktopSecurity] = try [
    ("UP", 20.1), ("DOWN", -150.35), ("SMALL", 0.2), ("FLAT", 0), ("MID", 20.1),
  ].map { symbol, change in
    try make(holdings[0], ["symbol": .text(symbol), "day_change": .number(change), "stale": .bool(false)])
  }
  let gic: DesktopSecurity = try make(
    holdings[0], ["symbol": .text("GIC"), "day_change": .number(900), "kind": .text("fixed_income")])
  let cached: DesktopSecurity = try make(
    holdings[0], ["symbol": .text("CACHED"), "day_change": .number(900), "stale": .bool(true)])
  let sold: DesktopSecurity = try make(
    holdings[0], ["symbol": .text("SOLD"), "day_change": .null, "held": .bool(false), "stale": .bool(false)])
  let movers = Movers(securities + [gic, cached, sold], total: 800.15, limit: 3)
  precondition(movers.rows.map(\.symbol) == ["DOWN", "MID", "UP"] && movers.others == 910.3)
  precondition(Movers(securities, total: nil, limit: 3).others == nil)
  let none = Movers(securities, total: 12.5, limit: 0)
  precondition(none.rows.isEmpty && none.others == 12.5)

  // Holdings by account: the accounts' order, the rows' own order, cash after them, and what they add up to.
  let accounts: [DesktopAccount] = try [(1, "Everyday TFSA"), (2, "Fictional Empty"), (3, "Fictional Margin")].map {
    try make(owned[0], ["id": .number($0), "name": .text($1)])
  }
  func position(_ id: String, _ account: Double, _ fields: [String: JSON]) throws -> DesktopPosition {
    try make(held[0], ["id": .text(id), "account_id": .number(account)].merging(fields) { $1 })
  }
  let positions = try [
    position("3:B", 3, ["value": .number(300), "book": .number(250), "gain": .number(50), "weight": .number(30)]),
    position("1:A", 1, ["value": .number(100), "book": .number(120), "gain": .number(-20), "weight": .number(10)]),
    position("3:C", 3, ["value": .null, "book": .null, "gain": .null, "weight": .number(0)]),
  ]
  let cash: [DesktopCash] = [
    DesktopCash(accountId: 3, currency: "CAD", amount: -50, value: -50),
    DesktopCash(accountId: 3, currency: "EUR", amount: 10, value: nil),
    DesktopCash(accountId: 1, currency: "CAD", amount: 0, value: 0),
  ]
  let groups = AccountHoldings.grouped(positions, cash: cash, accounts: accounts, netWorth: 1000)
  precondition(groups.map(\.id) == [1, 3] && groups[0].cash.isEmpty && groups[1].cash.count == 2)
  precondition(groups[1].positions.map(\.id) == ["3:B", "3:C"])
  let margin = groups[1].total
  precondition(margin.value == 250 && margin.book == 250 && margin.gain == 50 && margin.weight == 25)
  precondition(margin.unvalued == 2 && margin.dayChange == positions[0].dayChange)
  precondition(AccountHoldings.grouped(positions, cash: [], accounts: accounts, netWorth: nil)[1].total.value == 300)

  let ledger = try entries([
    (6, "2026-11-20", "DIVIDEND", "XEQT.TO", 5, ""), (5, "2026-11-10", "BUY", "AAPL", 5, ""),
    (4, "2026-11-10", "DIVIDEND", "XEQT.TO", 5, ""), (3, "2026-11-01", "DRIP", "XEQT.TO", 5, ""),
    (2, "2026-11-01", "INTEREST", "", 5, ""), (1, "2026-10-31", "BUY", "XEQT.TO", 5, ""),
  ])
  precondition(ledger.of(symbol: "XEQT.TO").map(\.id) == [6, 4, 3, 1])
  precondition(ledger.withIDs([2, 5, 99]).mapValues(\.type) == [2: "INTEREST", 5: "BUY"])
  let days = ledger.byDay(from: "2026-11-01", through: "2026-11-10")
  precondition(days.map(\.date) == ["2026-11-01", "2026-11-10"] && days.map(\.kind) == [.income, .activity])
  precondition(days.map { $0.entries.map(\.id) } == [[3, 2], [5, 4]])

  let flows = [
    LedgerFlow(date: "2026-01-05", value: 0.1), LedgerFlow(date: "2026-02-01", value: 0.2),
    LedgerFlow(date: "2026-03-01", value: -500),
  ]
  // The first saved value already has its own day's money.
  precondition(flows.added(after: "2026-01-05", through: "2026-03-01") == -499.8)
  precondition(flows.added(after: "2026-01-01", through: "2026-02-01") == 0.3)
  precondition(flows.added(after: "2026-03-01", through: "2026-12-31") == 0)
}

private func checkRecords(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let json = try JSONDecoder().decode(JSON.self, from: data)
  guard case .array(let holdings) = json["securities"], case .array(let other) = json["income_other"],
    case .array(let activity) = json["activity"], case .array(let alerts) = json["alerts"]
  else { preconditionFailure("The payload has no securities, income, entries or alerts") }
  func make<T: Decodable>(_ template: JSON, _ fields: [String: JSON]) throws -> T {
    let json = fields.reduce(into: template) { $0[$1.key] = $1.value }
    return try decoder.decode(T.self, from: JSONEncoder().encode(json))
  }

  // The date filter: a calendar year has both its ends, and the last 12 months start after the day a year ago.
  let year = ActivityPeriod.year(2026).days(today: "2026-12-22")
  precondition(year?.after == "2025-12-31" && year?.through == "2026-12-31")
  precondition(ActivityPeriod.lastTwelveMonths.days(today: "2026-12-22")?.after == "2025-12-22")
  precondition(ActivityPeriod.lastTwelveMonths.days(today: "2028-02-29")?.after == "2027-02-28")
  precondition(ActivityPeriod.all.days(today: "2026-12-22") == nil)
  func entry(_ fields: [String: JSON]) throws -> DesktopTransaction { try make(activity[0], fields) }
  func moved(_ date: String, _ direction: Double, _ value: Double, _ currency: String) throws -> DesktopTransaction {
    try entry([
      "date": .text(date), "direction": .number(direction), "value": .number(value), "currency": .text(currency),
    ])
  }
  let moves = try [
    moved("2026-03-01", 1, 100.5, "CAD"), moved("2026-01-05", -1, 40, "CAD"), moved("2025-07-01", 0, 999, "USD"),
    moved("2025-06-01", 1, 5, "CAD"), moved("2023-06-01", 1, 5, "USD"),
  ]
  precondition(ActivityPeriod.years(in: moves) == [2026, 2025, 2023])

  // Money in and out adds up in one currency only; an entry that moves none doesn't count as another.
  let sum = ActivitySum(moves.prefix(4))
  precondition(sum.currencies == ["CAD"] && sum.moneyIn == 105.5 && sum.moneyOut == 40)
  let mixed = ActivitySum(moves)
  precondition(mixed.currencies == ["CAD", "USD"] && mixed.moneyIn == nil && mixed.moneyOut == nil)
  precondition(ActivitySum([DesktopTransaction]()).currencies.isEmpty)

  // Duplicating an entry fills the form with what it recorded, but its day and the broker's exchange rate.
  let bought = try entry([
    "type": .text("BUY"), "symbol": .text("AAPL"), "quantity": .number(3), "price": .number(12.5), "amount": .number(0),
    "fees": .number(4.95), "currency": .text("USD"), "fx_rate": .number(1.35), "note": .text("Fictional"),
  ])
  let again = TransactionEntry(again: bought)
  precondition(again?.date == "" && again?.fxRate == "" && again?.type == "BUY" && again?.symbol == "AAPL")
  precondition(again?.quantity == "3" && again?.price == "12.5" && again?.amount == "" && again?.fees == "4.95")
  precondition(again?.account == String(bought.accountId) && again?.currency == "USD" && again?.note == "Fictional")
  let valued = try entry(["type": .text("VALUATION")])
  precondition(TransactionEntry(again: valued) == nil)
  let split = TransactionEntry(again: try entry(["type": .text("SPLIT"), "ratio": .number(1.5)]))
  precondition(split?.splitNew == "3" && split?.splitOld == "2" && split?.currency == "")
  precondition(TransactionEntry.shareCounts(2) == ("2", "1") && TransactionEntry.shareCounts(0.1) == ("1", "10"))
  precondition(TransactionEntry.shareCounts(1.0 / 3) == ("1", "3") && TransactionEntry.shareCounts(0) == ("", ""))

  // Income by holding: the most over the last 12 months first, what has no symbol last, and the same totals
  // over and under it. What a currency without a rate leaves out is unknown, never a smaller sum.
  func paid(_ symbol: String, _ trailing: Double, _ total: Double, _ missing: [String] = []) throws -> DesktopSecurity {
    try make(
      holdings[0],
      [
        "symbol": .text(symbol), "income_trailing": .number(trailing), "income_total": .number(total),
        "unconverted": .array(missing.map(JSON.text)),
      ])
  }
  let interest: DesktopIncomeOther = try make(
    other[0],
    ["kind": .text("interest"), "income_trailing": .number(50), "income_total": .number(80), "unconverted": .array([])])
  let sources = IncomeSources(try [paid("A", 0, 10), paid("B", 150.1, 200), paid("C", 0, 0)], other: [interest])
  precondition(
    sources.rows.map(\.id) == ["B", "A", "interest"] && sources.rows.map(\.security) == [true, true, false])
  precondition(sources.trailing == 200.1 && sources.total == 290 && sources.unconverted.isEmpty)
  precondition(abs((sources.rows[0].share ?? 0) - 75.0125) < 0.001 && sources.rows[1].share == 0)
  let unknown = IncomeSources(try [paid("A", 5, 10, ["NOK"]), paid("B", 150, 200)], other: [interest])
  precondition(unknown.rows.map(\.id) == ["B", "A", "interest"] && unknown.rows[1].trailing == nil)
  precondition(unknown.trailing == nil && unknown.total == nil && unknown.rows[0].share == nil)
  precondition(unknown.unconverted == ["NOK"] && IncomeSources([], other: []).trailing == 0)

  // Gridlines on round amounts, the last one at or over the highest bar.
  for (highest, ticks) in [
    (129.14, [0, 50, 100, 150]), (150, [0, 50, 100, 150]), (0.9, [0, 0.5, 1]), (2300, [0, 1000, 2000, 3000]),
    (0, [0, 1]),
  ] as [(Double, [Double])] {
    precondition(AxisScale(upTo: highest).ticks == ticks, "\(highest): \(AxisScale(upTo: highest).ticks)")
  }

  // A symbol's alerts: one it has reached, else the nearest price, else a daily move.
  func alert(_ condition: String, _ threshold: Double, _ fields: [String: JSON] = [:]) throws -> DesktopAlert {
    let common: [String: JSON] = [
      "symbol": .text("AAPL"), "condition": .text(condition), "threshold": .number(threshold), "active": .bool(true),
      "triggered_at": .text(""),
    ]
    return try make(alerts[0], common.merging(fields) { $1 })
  }
  let (above, below, move) = (try alert("above", 200), try alert("below", 100), try alert("down_pct", 3))
  let hit = try alert("above", 150, ["triggered_at": .text("2026-12-22T10:00:00")])
  let paused = try alert("above", 191, ["active": .bool(false)])
  precondition(
    AlertDistance([move, below, above, paused], symbol: "AAPL", price: 190) == .away(above, percent: 5, below: true))
  guard case .away(below, let over, below: false)? = AlertDistance([below, move], symbol: "AAPL", price: 104.9) else {
    preconditionFailure("The price is over its alert")
  }
  precondition(abs(over - 4.9) < 1e-9 && AlertDistance([above, hit], symbol: "AAPL", price: 190) == .reached(hit))
  precondition(AlertDistance([move, above], symbol: "AAPL", price: nil) == .move(move))
  precondition(AlertDistance([above, move], symbol: "MSFT", price: 190) == nil)

  // The watchlist's order, and the place `watch move --to` counts from 1.
  let order = ["A", "B", "C", "D"]
  precondition(order.placing("A", before: "D").map { $0.order } == ["B", "C", "A", "D"])
  precondition(order.placing("A", before: "D")?.position == 3 && order.placing("D", before: "A")?.position == 1)
  precondition(order.placing("B", before: nil).map { $0.order } == ["A", "C", "D", "B"])
  precondition(order.placing("B", before: "C") == nil && order.placing("D", before: nil) == nil)
  precondition(order.placing("B", before: "B") == nil && order.placing("Z", before: "A") == nil)
  precondition(order.stepping("B", down: true).map { $0.order } == ["A", "C", "B", "D"])
  precondition(order.stepping("B", down: false)?.position == 1 && order.stepping("A", down: false) == nil)
}

private func checkTypedEntries(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let json = try JSONDecoder().decode(JSON.self, from: data)
  guard case .array(let owned) = json["accounts"] else { preconditionFailure("The payload has no accounts") }
  func accounts(_ rows: [(Double, String, String)]) throws -> [DesktopAccount] {
    try rows.map { id, name, type in
      var account = owned[0]
      (account["id"], account["name"], account["type"]) = (.number(id), .text(name), .text(type))
      return try decoder.decode(DesktopAccount.self, from: JSONEncoder().encode(account))
    }
  }
  let mine = try accounts([(1, "Everyday", "TFSA"), (2, "Everyday USD", "NONREG"), (3, "Épargne-retraite", "RRSP")])
  let symbols = ["XEQT.TO", "VFV.TO", "BRK-B", "RY.TO", "RY", "ABC.TO", "ABC.V"]
  /// The fields filled in, in this order: type, quantity, symbol, price, amount, currency, account, date.
  func parse(_ text: String, _ language: String = "en_CA") -> [String]? {
    TypedEntry.parse(text, accounts: mine, symbols: symbols, locale: Locale(identifier: language)).map {
      [$0.type, $0.quantity, $0.symbol, $0.price, $0.amount, $0.currency, $0.account, $0.date]
    }
  }
  for (text, fields) in [
    ("buy 10 xeqt 35.10", ["BUY", "10", "XEQT.TO", "35.10", "", "", "", ""]),
    ("  Buy   XEQT.TO 10 ", ["BUY", "10", "XEQT.TO", "", "", "", "", ""]),  // no price: left blank
    ("sell brk-b 1,000 at $410.5 USD", ["SELL", "1,000", "BRK-B", "410.5", "", "USD", "", ""]),
    ("sold 5 shares of ry @151 in everyday usd", ["SELL", "5", "RY", "151", "", "", "2", ""]),
    ("buy 3 abc", ["BUY", "3", "ABC", "", "", "", "", ""]),  // two listings: not either one's
    ("buy 3 new.to 12 tfsa", ["BUY", "3", "NEW.TO", "12", "", "", "1", ""]),
    ("deposit 500 in everyday", ["DEPOSIT", "", "", "", "500", "", "1", ""]),
    ("deposit 500 usd in rrsp on 2026-11-05", ["DEPOSIT", "", "", "", "500", "USD", "3", "2026-11-05"]),
    ("dividend xeqt 12.34", ["DIVIDEND", "", "XEQT.TO", "", "12.34", "", "", ""]),
    ("withdraw", ["WITHDRAWAL", "", "", "", "", "", "", ""]),
    ("drip 0.5 vfv 140", ["DRIP", "0.5", "VFV.TO", "140", "", "", "", ""]),
  ] {
    precondition(parse(text) == fields, "\(text): \(parse(text) ?? [])")
  }
  for (text, fields) in [
    ("acheter 10 actions de xeqt à 35,10", ["BUY", "10", "XEQT.TO", "35,10", "", "", "", ""]),
    ("Vendre 5 vfv 120,5 dans epargne-retraite", ["SELL", "5", "VFV.TO", "120,5", "", "", "3", ""]),
    ("dépôt 250 le 2026-11-05", ["DEPOSIT", "", "", "", "250", "", "", "2026-11-05"]),
  ] {
    precondition(parse(text, "fr_CA") == fields, "\(text): \(parse(text, "fr_CA") ?? [])")
  }
  for text in [
    "", "   ", "xeqt", "holdings", "10 xeqt", "split 2 xeqt", "buy 10 xeqt 35 40", "buy 10 xeqt in nowhere",
    "deposit 500 at 5", "deposit 500 lunch", "buy 10 xeqt 35 on 2026-02-30", "buy 10 xeqt at", "buy 10 @ xeqt",
    "deposit 5 cad usd", "deposit 5 in everyday tfsa",
  ] {
    precondition(parse(text) == nil, "\(text): \(parse(text) ?? [])")
  }
}

// MARK: Dates and numbers

private func checkDates() {
  for (text, year, month, day) in [("2026-11-05", 2026, 11, 5), ("2024-02-29", 2024, 2, 29)] {
    let parts = LedgerDate.date(text).map { LedgerDate.calendar.dateComponents([.year, .month, .day], from: $0) }
    precondition(parts?.year == year && parts?.month == month && parts?.day == day)
    precondition(LedgerDate.string(LedgerDate.date(text)!) == text)
  }
  for text in [
    "", "2026-2-3", "2026-02-29", "2026-13-01", "2026-00-10", "2026-01-00", "2026-01-32", "2026/01/02", "now",
  ] {
    precondition(LedgerDate.date(text) == nil, text)
  }
  let iso = ISO8601DateFormatter()
  iso.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
  iso.timeZone = .current
  for text in ["2026-11-05T14:02:11", "2026-01-01T00:00:00", "2024-02-29T23:59:59"] {
    precondition(BridgeDate.parse(text) == iso.date(from: text), text)
    precondition(BridgeDate.parse(text.replacingOccurrences(of: "T", with: " ")) == iso.date(from: text))
    let later = BridgeDate.parse(text + ".25").map { $0.timeIntervalSince(iso.date(from: text)!) }
    precondition(later.map { abs($0 - 0.25) < 0.001 } == true)
  }
  precondition(
    BridgeDate.parse("2026-11-05T14:02:11Z") == BridgeDate.parse("2026-11-05T09:02:11-05:00")
      && BridgeDate.parse("2026-11-05T14:02:11.5+00:00") != nil)
  for text in ["2026-11-05", "2026-11-05T25:00:00", "2026-11-05T14:02", "2026-02-30T10:00:00", "2026-11-05T14:02:11x"] {
    precondition(BridgeDate.parse(text) == nil, text)
  }
}

// MARK: The engine's own answers

/// `unchanged` is the engine's answer for the ledger in `saved`, given that ledger's revision.
func checkUnchanged(saved: Data, unchanged: Data) throws {
  let first = try LedgerSnapshot(decoding: saved) { $0 }
  precondition(first.entries.canBeLeftOut)
  let second = try LedgerSnapshot(decoding: unchanged, held: first.entries) { $0 }
  precondition(second.payload.activityUnchanged == true && second.payload.activity == first.payload.activity)
  precondition(second.ledgerKey == first.ledgerKey && second.valuesKey == first.valuesKey)
}

func checkPerformance(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let report = try decoder.decode(PerformanceReport.self, from: data)
  precondition(report.version == PerformanceReport.supportedVersion && report.demo == true && !report.points.isEmpty)
  precondition(report.notes.allSatisfy { !$0.localized().isEmpty })
}

func checkPlan(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let plan = try decoder.decode(InvestPlan.self, from: data)
  precondition(plan.version == InvestPlan.supportedVersion && plan.demo == true && plan.amount == 500)
  precondition(abs(plan.rows.reduce(0) { $0 + $1.invest } - plan.amount) < 0.01)
}

/// `demo` is the engine's own demo snapshot, and `full` a payload with a value in every field.
func checkModels(demo: Data, full: Data) throws {
  try checkVersions(demo, complete: false)
  try checkVersions(full, complete: true)
  try checkHeldEntries(full)
  try checkSearch(full)
  try checkReports()
  try checkMessages()
  try checkDerived(full)
  try checkRecords(full)
  try checkTypedEntries(full)
  checkDates()
}
