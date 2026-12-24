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
  if let currencies = value as? [String: String] {
    return currencies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
  }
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
      {"version":1,"demo":true,"base_currency":"CAD","amount":500,"from_cash":false,"value":1000,"value_after":1500,
      "targets_total":90,"unassigned":10,"off_target_pct":12.5,"off_target_after_pct":8,"stale":false,"complete":true,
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
  // What a refused command prints. In privacy mode a form says none of it (`TransactionSaveResult`).
  for (output, shown) in [
    (
      "Error: Cannot sell 1,234.5 XEQT.TO — only 20 held in this account on 2026-10-01.\n",
      "Can't sell 1,234.5 XEQT.TO: only 20 held in this account on \(shownDay("2026-10-01", locale: locale))."
    ),
    ("Error: An account named 'Bob's TFSA' already exists.", "An account named “Bob's TFSA” already exists."),
    ("Error: Something the app doesn't know.\n", "Something the app doesn't know."), ("  No prefix ", "No prefix"),
    // An older engine, which doesn't have the command the page needs.
    ("Error: No such command 'performance'.\n", EngineMessage.outdated),
    ("Usage: marketpulse desktop [OPTIONS] COMMAND\n\nError: No such command 'invest'.\n", EngineMessage.outdated),
  ] {
    let message = EngineMessage.refusal(output, locale: locale)
    precondition(message == shown, message)
  }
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
    (
      "matured", #"{"symbol":"GIC","date":"2026-11-05","days":15}"#,
      "GIC matured on \(shownDay("2026-11-05", locale: locale)).", nil
    ),
    ("maturing_soon", #"{"symbol":"GIC","date":"2026-11-21","days":1}"#, "GIC matures tomorrow.", nil),
    (
      "maturing_soon", #"{"symbol":"GIC","date":"2026-12-05","days":15}"#,
      "GIC matures on \(shownDay("2026-12-05", locale: locale)), in 15 days.", nil
    ),
    (
      "valuation_old", #"{"symbol":"HOUSE","date":"2025-01-02","days":687}"#,
      "HOUSE was last valued on \(shownDay("2025-01-02", locale: locale)).", nil
    ),
    (
      "off_target", #"{"bucket":"fixed_income","drift":-7.25,"classes":1}"#,
      "Fixed Income is 7.2 points below its target.", "Fixed Income is below its target."
    ),
    (
      "off_target", #"{"bucket":"etf","drift":17.6378,"classes":3}"#,
      "3 asset classes are off target. The furthest, ETF, is 17.6 points above its target.",
      "3 asset classes are off target. The furthest, ETF, is above its target."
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
    // The Holdings page doesn't list what's in an archived account.
    (
      "holdings_excluded", #"{"count":1,"archived":0}"#,
      "1 holding has no price, so your money-weighted return can't be worked out."
    ),
    (
      "holdings_excluded", #"{"count":0,"archived":1}"#,
      "1 holding in an archived account has no price, so your money-weighted return can't be worked out."
    ),
    (
      "holdings_excluded", #"{"count":0,"archived":2}"#,
      "2 holdings in archived accounts have no price, so your money-weighted return can't be worked out."
    ),
    (
      "holdings_excluded", #"{"count":1,"archived":1}"#,
      "2 holdings have no price, counting archived accounts, so your money-weighted return can't be worked out."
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
      "Time-weighted returns start on \(shownDay("2026-03-02", locale: locale)), when more money was added or taken out than the portfolio was worth."
    ),
    (
      "time_weighted_starts_later", #"{"date":"2026-03-02","reason":"later"}"#,
      "Time-weighted returns start on \(shownDay("2026-03-02", locale: locale))."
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

  // The day's movers and the rest add up to the day's change, to the cent. A saved price moved as much as net worth
  // says it did.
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
  precondition(movers.rows.map(\.symbol) == ["CACHED", "DOWN", "MID"] && movers.others == 30.4)
  precondition(Movers(securities, total: nil, limit: 3).others == nil)
  let none = Movers(securities, total: 12.5, limit: 0)
  precondition(none.rows.isEmpty && none.others == 12.5)
  // Without one of the prices, what the rest did isn't known.
  let unpriced: DesktopSecurity = try make(
    holdings[0], ["symbol": .text("GONE"), "day_change": .null, "held": .bool(true)])
  let some = Movers(securities + [unpriced], total: 800.15, limit: 1)
  precondition(some.rows.map(\.symbol) == ["DOWN"] && some.others == nil)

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
  precondition(margin.value == 250 && margin.gain == 50 && margin.weight == 25)
  precondition(margin.valued == 2 && margin.unvalued == 2 && margin.dayChange == positions[0].dayChange)
  precondition(AccountHoldings.grouped(positions, cash: [], accounts: accounts, netWorth: nil)[1].total.value == 300)

  let ledger = try entries([
    (6, "2026-11-20", "DIVIDEND", "XEQT.TO", 5, ""), (5, "2026-11-10", "BUY", "AAPL", 5, ""),
    (4, "2026-11-10", "DIVIDEND", "XEQT.TO", 5, ""), (3, "2026-11-01", "DRIP", "XEQT.TO", 5, ""),
    (2, "2026-11-01", "INTEREST", "", 5, ""), (1, "2026-10-31", "BUY", "XEQT.TO", 5, ""),
  ])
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

  // An entry dated Feb 1 and made on Mar 5: a change over both days has its money, on the day the ledger says.
  // One over a single one of them doesn't, or has it from a day the ledger says nothing of.
  let late = [LedgerFlow(date: "2026-02-01", value: -400), LedgerFlow(date: "2026-03-05", value: 400)]
  let money = MoneyMoved(flows: flows, late: late)
  precondition(money.added(after: "2026-01-05", at: 10_000, through: "2026-04-01") == -499.8)
  precondition(money.added(after: "2026-02-10", at: 10_000, through: "2026-04-01") == nil)
  precondition(money.isLate(after: "2026-02-10", at: 10_000, through: "2026-04-01"))
  precondition(money.added(after: "2026-01-05", at: 10_000, through: "2026-03-01") == nil)
  precondition(money.added(after: "2026-03-05", at: 10_000, through: "2026-04-01") == 0)
  // Too little of the value to matter; an engine that doesn't say; and no flows to go by.
  precondition(money.added(after: "2026-02-10", at: 100_000, through: "2026-04-01") == -500)
  precondition(
    MoneyMoved(flows: flows, late: nil).added(after: "2026-02-10", at: 10_000, through: "2026-04-01") == -500)
  precondition(MoneyMoved(flows: nil, late: []).added(after: "2026-02-10", at: 10_000, through: "2026-04-01") == nil)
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
      "fees": .number(0),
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
  // The fee on a trade moved too, so what's left is the account's cash: $785.02.
  func traded(_ type: String, _ direction: Double, _ value: Double, fees: Double) throws -> DesktopTransaction {
    try entry([
      "type": .text(type), "direction": .number(direction), "value": .number(value), "currency": .text("CAD"),
      "fees": .number(fees),
    ])
  }
  let trades = try [
    traded("DEPOSIT", 1, 1_000, fees: 0), traded("BUY", -1, 420, fees: 9.99), traded("SELL", 1, 225, fees: 9.99),
  ]
  let withFees = ActivitySum(trades)
  precondition(abs(withFees.moneyIn! - 1_215.01) < 1e-9 && abs(withFees.moneyOut! - 429.99) < 1e-9)
  precondition(withFees.withFees && !sum.withFees)
  // A sale for less than its fee took money out.
  let small = try ActivitySum([traded("SELL", 1, 5, fees: 9.99)])
  precondition(small.moneyIn == 0 && abs(small.moneyOut! - 4.99) < 1e-9)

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
  // over and under it. What's in a currency without a rate is in none of the figures, and the note says so.
  func paid(_ symbol: String, _ trailing: Double, _ total: Double, _ missing: [String] = []) throws -> DesktopSecurity {
    try make(
      holdings[0],
      [
        "symbol": .text(symbol), "income_trailing": .number(trailing), "income_total": .number(total),
        "unconverted": .array(missing.map(JSON.text)), "income_unconverted": .array(missing.map(JSON.text)),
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
  let part = IncomeSources(
    try [paid("A", 5, 10, ["NOK"]), paid("B", 150, 200), paid("C", 0, 0, ["NOK"])], other: [interest])
  precondition(part.rows.map(\.id) == ["B", "A", "C", "interest"] && part.unconverted == ["NOK"])
  // No part of C's income is known, which isn't zero.
  precondition(part.rows[1].trailing == 5 && part.rows[2].trailing == nil && part.rows[2].share == nil)
  precondition(part.trailing == 205 && part.total == 290)
  let unknown = IncomeSources(try [paid("C", 0, 0, ["NOK"])], other: [])
  precondition(unknown.rows.count == 1 && unknown.trailing == nil && unknown.total == nil)
  precondition(IncomeSources([], other: []).trailing == 0)
  // A gain in krone says nothing about the income, unless the engine is too old to tell them apart.
  let sold: [String: JSON] = [
    "symbol": .text("FJORD.OL"), "income_trailing": .number(0), "income_total": .number(0),
    "unconverted": .array([.text("NOK")]), "income_unconverted": .array([]),
    "realized_unconverted": .array([.text("NOK")]),
  ]
  let unrated: DesktopSecurity = try make(holdings[0], sold)
  precondition(unrated.realizedUnrated == ["NOK"] && unrated.incomeUnrated.isEmpty)
  let gain = IncomeSources([unrated], other: [])
  precondition(gain == IncomeSources([], other: []))
  let older = IncomeSources([try make(holdings[0], sold.merging(["income_unconverted": .null]) { $1 })], other: [])
  precondition(older.unconverted == ["NOK"] && older.rows.count == 1)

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
  let smallMove = try alert("up_pct", 0.001)
  precondition(smallMove.words.contains("0.001%"))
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

/// The Holdings table and its details, on a fictional portfolio: two accounts, a listing they both have, one
/// without a price, a GIC, an asset valued by its owner, cash in two currencies and a symbol that was sold.
private func checkHoldings(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  var json = try JSONDecoder().decode(JSON.self, from: data)
  guard case .array(let holdings) = json["securities"], case .array(let held) = json["positions"],
    case .array(let owned) = json["accounts"], case .array(let things) = json["assets"],
    case .array(let entries) = json["activity"], case .array(let waiting) = json["alerts"]
  else { preconditionFailure("The payload has no holdings, accounts, assets, activity or alerts") }
  func made(_ template: JSON, _ fields: [String: JSON]) -> JSON {
    fields.reduce(into: template) { $0[$1.key] = $1.value }
  }
  func position(
    _ account: Double, _ symbol: String, _ value: Double?, gain: Double = 0, today: Double? = 0,
    _ more: [String: JSON] = [:]
  ) -> JSON {
    let fields: [String: JSON] = [
      "id": .text("\(Int(account)):\(symbol)"), "account_id": .number(account), "symbol": .text(symbol),
      "account": .text(account == 1 ? "Everyday TFSA" : "Fictional Margin"), "name": .text("\(symbol) Fund"),
      "asset_class": .text("ETF"), "currency": .text("CAD"), "quantity": .number(10), "stale": .bool(false),
      "price": value.map { .number($0 / 10) } ?? .null, "value": value.map(JSON.number) ?? .null,
      "gain": value == nil ? .null : .number(gain), "book": value.map { .number($0 - gain) } ?? .null,
      "gain_pct": .number(7), "day_change_pct": .number(3),
      "day_change": value == nil ? .null : today.map(JSON.number) ?? .null,
      "weight": .number((value ?? 0) / 100), "quote_source": .text(""),
    ]
    return made(held[0], fields.merging(more) { $1 })
  }
  func security(_ symbol: String, _ value: Double?, accounts: Double = 1, _ more: [String: JSON] = [:]) -> JSON {
    let fields: [String: JSON] = [
      "symbol": .text(symbol), "name": .text("\(symbol) Fund"), "kind": .text("market"), "held": .bool(accounts > 0),
      "accounts": .number(accounts), "value": value.map(JSON.number) ?? .null, "currency": .text("CAD"),
      "weight": value.map { .number($0 / 100) } ?? .null,
    ]
    return made(holdings[0], fields.merging(more) { $1 })
  }
  var status = json["status"]
  status["net_worth"] = .number(10_000)
  status["unrealized"] = .number(321)
  status["day_change"] = .number(-12)
  status["base"] = .text("CAD")
  status["privacy"] = .bool(false)
  json["status"] = status
  // The engine's own totals are a cent off the sum of the rounded rows. With a price missing, it has only the value of
  // the rest, under `status`.
  status["accounts"] = .array(
    [("Fictional Margin", 5088.41, 50.884), ("Everyday TFSA", 2000.01, 20)].map { name, value, weight in
      .object([
        "name": .text(name), "type": .text("MARGIN"), "value": .number(value), "day_change": .number(4.01),
        "day_change_pct": .number(0.2), "weight": .number(weight),
      ])
    })
  json["status"] = status
  json["accounts"] = .array([
    made(
      owned[0],
      [
        "id": .number(1), "name": .text("Everyday TFSA"), "value": .number(2000.01), "gain": .number(100.01),
        "day_change": .number(4.01), "weight": .number(20.0001),
      ]),
    made(
      owned[0],
      [
        "id": .number(3), "name": .text("Fictional Margin"), "value": .null, "gain": .null, "day_change": .null,
        "weight": .null,
      ]),
  ])
  json["positions"] = .array([
    // Bought in 2024, and some of it moved to another account in 2026.
    position(1, "BOTH", 1000, gain: 100, today: -5, ["held_since": .text("2024-05-06")]),
    position(1, "SMALL", 50, today: 9, ["held_since": .null, "first_date": .text("2025-02-03")]),
    position(1, "GIC", 500),
    position(
      3, "BOTH", 3000, gain: 200, today: -15,
      ["held_since": .text("2024-05-06"), "first_date": .text("2026-02-02")]),
    position(3, "NONE", nil),
    position(3, "HOME", 2000, today: nil, ["asset_class": .text("Real Estate")]),
  ])
  json["securities"] = .array([
    security("BOTH", 4000, accounts: 2, ["gain": .number(300)]),
    security("GIC", 500, ["kind": .text("fixed_income"), "gain": .number(0)]),
    security("HOME", 2000, ["kind": .text("manual")]), security("NONE", nil),
    security("SMALL", 50, ["gain": .number(0)]),
    security("SOLD", nil, accounts: 0, ["realized": .number(75), "price": .null]),
  ])
  json["cash"] = .array([
    .object([
      "account_id": .number(1), "currency": .text("CAD"), "amount": .number(450), "value": .number(450),
      "rate": .number(1),
    ]),
    .object([
      "account_id": .number(3), "currency": .text("CAD"), "amount": .number(-50), "value": .number(-50),
      "rate": .number(1),
    ]),
    .object([
      "account_id": .number(3), "currency": .text("USD"), "amount": .number(100), "value": .number(138.4),
      "rate": .number(1.384),
    ]),
    .object([
      "account_id": .number(3), "currency": .text("EUR"), "amount": .number(0), "value": .number(0), "rate": .null,
    ]),
  ])
  func asset(_ symbol: String, _ kind: String, _ more: [String: JSON]) -> JSON {
    made(things[0], ["symbol": .text(symbol), "kind": .text(kind)].merging(more) { $1 })
  }
  json["assets"] = .array([
    asset("GIC", "fixed_income", ["rate": .number(4.2), "maturity_date": .text("2029-04-16")]),
    asset("HOME", "manual", ["valued_on": .text("2026-06-01")]),
  ])
  json["activity"] = .array(
    (1...12).reversed().map { id in
      made(
        entries[0],
        ["id": .number(Double(id)), "symbol": .text(id == 5 ? "SOLD" : "BOTH"), "account_id": .number(id == 5 ? 3 : 1)])
    })
  json["alerts"] = .array([made(waiting[0], ["symbol": .text("BOTH")]), made(waiting[0], ["symbol": .text("OTHER")])])

  func book() throws -> HoldingsBook {
    let payload = try decoder.decode(DesktopPayload.self, from: JSONEncoder().encode(json))
    let key = HoldingsBook.Key(ledger: 1, values: 1, privacy: payload.status.privacy)
    return HoldingsBook(payload, index: ActivityIndex(payload) { $0 }, key: key) { $0 }
  }
  func names(_ table: HoldingsTable) -> [String] {
    table.rows.map { $0.isCash ? "\($0.title) \($0.detail)" : $0.title }
  }
  let whole = try book()

  // By account, the largest first; the holdings as sorted, those without a price last; cash under them.
  let table = whole.table(HoldingsFilter())
  precondition(
    names(table) == [
      "Fictional Margin", "BOTH", "HOME", "NONE", "Cash US dollars", "Cash Canadian dollars",
      "Everyday TFSA", "BOTH", "GIC", "SMALL", "Cash Canadian dollars",
    ], "\(names(table))")
  let margin = table.rows[0]
  precondition(margin.value == 5088.41 && margin.gain == nil && margin.dayChange == nil && margin.unvalued == 1)
  let tfsa = table.rows[6]
  precondition(tfsa.value == 2000.01 && tfsa.gain == 100.01 && tfsa.dayChange == 4.01 && tfsa.unvalued == 0)
  precondition(table.rows[3].missing == .price && table.rows[3].weight == nil && table.rows[3].value == nil)
  // No percentage under a dash.
  precondition(table.rows[3].gainPct == nil && table.rows[3].dayChangePct == nil && table.rows[1].gainPct == 7)
  precondition(!whole.payload.complete && whole.payload.accounts.map(whole.payload.countsAll) == [true, false])
  precondition(table.rows[2].detail == "HOME Fund · valued 2026-06-01")
  precondition(table.rows[8].detail == "4.2%, matures Apr 2029 · GIC Fund", table.rows[8].detail)
  precondition(table.rows[4].price == 1.384 && table.rows[4].currency == "CAD" && table.rows[5].price == nil)
  // The total is the portfolio's own, not a sum of the rounded rows.
  precondition(table.total.value == 10_000 && table.total.gain == 321 && table.total.dayChange == -12)
  precondition(table.total.unvalued == 1 && table.total.weight == nil)

  // Not grouped, a symbol is one row with its accounts named, and each currency of cash is another.
  let merged = whole.table(HoldingsFilter(grouped: false))
  precondition(
    names(merged) == ["BOTH", "HOME", "GIC", "SMALL", "NONE", "Cash Canadian dollars", "Cash US dollars"],
    "\(names(merged))")
  precondition(merged.rows[0].value == 4000 && merged.rows[0].detail == "Everyday TFSA, Fictional Margin · BOTH Fund")
  precondition(merged.rows[5].value == 400 && merged.rows[5].quantity == 400)
  let row = HoldingsRow.ID.position(account: 1, symbol: "BOTH")
  precondition(merged.counterpart(of: row) == .security("BOTH") && table.counterpart(of: row) == row)
  // Cash comes after the holdings, sorted like them.
  let least = whole.table(HoldingsFilter(grouped: false, sort: LedgerSort(column: .value, order: .forward)))
  precondition(
    names(least) == ["SMALL", "GIC", "HOME", "BOTH", "NONE", "Cash US dollars", "Cash Canadian dollars"],
    "\(names(least))")
  let backwards = whole.table(HoldingsFilter(grouped: false, sort: LedgerSort(column: .symbol, order: .reverse)))
  precondition(names(backwards).suffix(2) == ["Cash US dollars", "Cash Canadian dollars"])
  // Under a search for an account, a row is what that account has: the same total however it's grouped.
  let part = whole.table(HoldingsFilter(search: "everyday", grouped: false))
  let parts = whole.table(HoldingsFilter(search: "everyday"))
  precondition(names(part) == ["BOTH", "GIC", "SMALL", "Cash Canadian dollars"], "\(names(part))")
  let ours = part.rows[0]
  precondition(ours.value == 1000 && ours.quantity == 10 && ours.weight == 10 && ours.dayChange == -5)
  precondition(ours.gain == 100 && ours.gainPct.map { abs($0 - 100 / 9) < 1e-9 } == true)
  precondition(ours.detail == "Everyday TFSA · BOTH Fund" && ours.dayChangePct == merged.rows[0].dayChangePct)
  precondition(part.total.value == 2000 && part.total.value == parts.total.value)
  precondition(part.total.gain == parts.total.gain && part.total.weight == parts.total.weight)
  // The largest of the two is the one a symbol opened from elsewhere selects.
  precondition(table.row(symbol: "BOTH") == .position(account: 3, symbol: "BOTH") && table.row(symbol: "SOLD") == nil)
  precondition(merged.counterpart(of: .cash(account: 3, currency: "USD")) == .cash(account: 0, currency: "USD"))

  // Inside the groups, today's change sorts in money; a holding without one goes last.
  let today = whole.table(HoldingsFilter(sort: LedgerSort(column: .today, order: .reverse)))
  precondition(names(today)[1...3] == ["BOTH", "HOME", "NONE"] && names(today)[7...9] == ["SMALL", "GIC", "BOTH"])

  // The same totals as on the other pages, which read them from the payload.
  let owners = whole.payload.accountsByValue
  precondition(owners.map(\.id) == [3, 1] && owners.map(whole.payload.value) == [5088.41, 2000.01])
  precondition(owners.map(whole.payload.dayPct) == [nil, 0.2])
  // An entry that names a symbol starts in the only account that holds it.
  precondition(
    ["GIC", "HOME", "BOTH", ""].map { whole.payload.usualAccount(for: $0, narrowedTo: 3) } == ["1", "3", "3", "3"])
  precondition(whole.payload.usualAccount(for: "BOTH", narrowedTo: 1) == "1")
  precondition(owners.map(whole.payload.share) == ["50.9%", "20.0%"] && whole.payload.sharesTotal == "100%")

  // Filtered, the total is of the rows shown, with their part of net worth.
  let account = whole.table(HoldingsFilter(account: 1))
  precondition(names(account) == ["BOTH", "GIC", "SMALL", "Cash Canadian dollars"])
  // Its cash is sorted like its holdings.
  for (order, currencies) in [(SortOrder.reverse, ["US", "Canadian"]), (.forward, ["Canadian", "US"])] {
    let sorted = whole.table(HoldingsFilter(account: 3, sort: LedgerSort(column: .value, order: order)))
    precondition(Array(names(sorted).suffix(2)) == currencies.map { "Cash \($0) dollars" }, "\(names(sorted))")
  }
  precondition(account.total.value == 2000.01 && account.total.weight == 20 && account.total.dayChange == 4.01)
  let found = whole.table(HoldingsFilter(search: "both", account: 1))
  precondition(found.total.value == 1000 && found.total.gain == 100 && found.total.dayChange == -5)
  precondition(names(whole.table(HoldingsFilter(search: " small "))) == ["Everyday TFSA", "SMALL"])
  precondition(names(whole.table(HoldingsFilter(search: "usd"))) == ["Fictional Margin", "Cash US dollars"])
  precondition(names(whole.table(HoldingsFilter(assetClass: "real_estate"))) == ["Fictional Margin", "HOME"])
  precondition(whole.table(HoldingsFilter(assetClass: "cash")).rows.filter(\.isCash).count == 3)
  precondition(whole.table(HoldingsFilter(search: "nothing")).rows.isEmpty)
  precondition(whole.classes.map(\.key) == ["etf", "cash", "real_estate"])

  // The details: every account's part, the latest entries, the alerts on it, and a symbol that was sold.
  let both = whole.subject("BOTH")!
  precondition(both.positions.map(\.accountId) == [3, 1] && both.entryCount == 11 && both.alerts.count == 1)
  precondition(both.entries.map(\.id) == [12, 11, 10, 9, 8, 7, 6, 4])
  precondition(both.since == "2024-05-06" && whole.subject("SMALL")?.since == "2025-02-03")  // an older engine's
  let sold = whole.subject("SOLD")!
  precondition(!sold.security.held && sold.positions.isEmpty && sold.entries.map(\.id) == [5])
  precondition(whole.subject("NEVER") == nil)
  precondition(whole.balance(account: 0, currency: "CAD")?.value == 400)
  precondition(whole.balance(account: 1, currency: "CAD")?.value == 450)
  // What's selected stays while the ledger has it: a symbol that was sold still has its gain and its entries.
  precondition(whole.payload.still([4, 12, 99]) == [4, 12] && whole.payload.still([]).isEmpty)
  let kept: [HoldingsRow.ID] = [
    .account(1), .position(account: 1, symbol: "SOLD"), .security("BOTH"), .cash(account: 0, currency: "CAD"),
    .cash(account: 1, currency: "CAD"), .total,
  ]
  precondition(kept.allSatisfy(whole.payload.has))
  let gone: [HoldingsRow.ID] = [.account(9), .security("NEVER"), .cash(account: 1, currency: "EUR")]
  precondition(!gone.contains(where: whole.payload.has))

  // Two accounts can have a symbol in different currencies, or GICs at their own prices: a row for one of them
  // has that one's.
  let listed = (json["positions"], json["securities"])
  json["positions"] = .array([
    position(1, "BOTH", 1000), position(3, "BOTH", 1384, ["currency": .text("USD"), "price": .number(80)]),
    position(1, "GIC", 500), position(3, "GIC", 900),
  ])
  json["securities"] = .array([
    security("BOTH", 2384, accounts: 2, ["currency": .null, "price": .null]),
    security("GIC", 1400, accounts: 2, ["price": .number(70)]),
  ])
  let mixed = try book()
  for (search, prices) in [
    ("", [nil, 70]), ("everyday", [100, 50]), ("margin", [80, 90]),
  ] as [(String, [Double?])] {
    let rows = mixed.table(HoldingsFilter(search: search, grouped: false)).rows.filter { !$0.isCash }
    precondition(rows.map(\.title) == ["BOTH", "GIC"] && rows.map(\.price) == prices, "\(search): \(rows)")
    precondition(rows[0].currency == ["": "", "everyday": "CAD", "margin": "USD"][search])
  }
  (json["positions"], json["securities"]) = listed

  // Money without an exchange rate is still in its own currency.
  json["cash"] = .array([
    .object([
      "account_id": .number(3), "currency": .text("EUR"), "amount": .number(320), "value": .null, "rate": .null,
    ])
  ])
  let euros = try book().balance(account: 3, currency: "EUR")!
  precondition(euros.missing == .rate && euros.currency == "EUR" && euros.price == nil && euros.value == nil)

  // In privacy mode, what one costs is masked when that's the owner's own figure. In debt, shares mean nothing.
  status["privacy"] = .bool(true)
  status["net_worth"] = .number(-10)
  json["status"] = status
  let masked = try book().table(HoldingsFilter())
  precondition(masked.rows.filter(\.masksPrice).map(\.title) == ["BOTH", "HOME", "BOTH", "GIC", "SMALL"])
  precondition(masked.rows.allSatisfy { $0.weight == nil })
  status["net_worth"] = .number(10_000)
  json["status"] = status
  let hidden = try book().payload
  precondition(hidden.shownShare(50) == Format.mask && hidden.sharesTotal == Format.mask)
  precondition(hidden.accounts.allSatisfy { hidden.share(of: $0) == Format.mask })
  status["net_worth"] = .number(-10)
  json["status"] = status
  let debtor = try book().payload
  precondition(debtor.accounts.allSatisfy { debtor.share(of: $0) == nil } && debtor.sharesTotal == nil)

  // Today's price and the cost on the year's range. A price past it is its new end; a cost past it stays at the end.
  func range(_ price: JSON, _ low: JSON, _ high: JSON, cost: JSON = .number(12)) throws -> PriceRange? {
    PriceRange(
      try decoder.decode(
        DesktopSecurity.self,
        from: JSONEncoder().encode(
          security("BOTH", 1, ["price": price, "week52_low": low, "week52_high": high, "average_cost": cost]))))
  }
  let year = try range(.number(15), .number(10), .number(20))!
  precondition(year.place(year.price) == 0.5 && year.place(year.cost!) == 0.2 && !year.costIsOutside)
  let past = try range(.number(30), .number(10), .number(20), cost: .number(5))!
  precondition(past.high == 30 && past.place(past.price) == 1 && past.costIsOutside && past.place(past.cost!) == 0)
  for (price, low, high) in [
    (JSON.number(15), JSON.null, JSON.null), (.null, .number(10), .number(20)), (.number(10), .number(10), .number(10)),
  ] {
    let unknown = try range(price, low, high)
    precondition(unknown == nil)
  }
}

/// Net worth, today's change and the last 30 days, in the window, the popover and the menu bar.
private func checkToday(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  var json = try JSONDecoder().decode(JSON.self, from: data)
  guard case .array(let entries) = json["activity"], case .array(let holdings) = json["securities"] else {
    preconditionFailure("The payload has no activity or securities")
  }
  func payload(_ status: [String: JSON] = [:], _ more: [String: JSON] = [:]) throws -> DesktopPayload {
    var json = more.reduce(into: json) { $0[$1.key] = $1.value }
    json["status"] = status.reduce(into: json["status"]) { $0[$1.key] = $1.value }
    return try decoder.decode(DesktopPayload.self, from: JSONEncoder().encode(json))
  }
  func point(_ date: String, _ value: Double) -> JSON { .object(["date": .text(date), "value": .number(value)]) }
  var status = json["status"]
  for (key, value) in [
    "base": .text("CAD"), "privacy": .bool(false), "net_worth": .number(15_100), "day_change": .number(100),
    "day_change_pct": .number(0.6667), "title": .text("▲ +0.67%"), "market_state": .text("REGULAR"),
    "history": .array([
      point("2026-11-20", 9_000), point("2026-11-30", 9_900), point("2026-12-11", 10_000), point("2026-12-21", 15_000),
      point("2026-12-22", 14_950), point("2026-12-23", 15_090),
    ]),
  ] as [String: JSON] {
    status[key] = value
  }
  json["status"] = status
  json["flows"] = .array([point("2026-12-21", 5_000)])
  json["late_flows"] = .array([])
  let now = DayNumber.of("2026-12-23")!

  // Each day in the popover says what the window says: money added is no gain, a change over days isn't that day's,
  // and today is today's.
  let usual = try payload()
  let days = GlanceDays(usual.status, money: usual.moneyMoved, now: now)
  precondition(
    days.shown.map { $0.change?.words } == [
      "Up CA$900.00 (10.00%) since \(shownDay("2026-11-20"))", "Up CA$100.00 (1.01%) since \(shownDay("2026-11-30"))",
      "Up CA$5,000.00 since \(shownDay("2026-12-11")), with CA$5,000 added", "Down CA$50.00 (0.33%) that day",
      "Up CA$100.00 (0.67%) today",
    ], "\(days.shown)")
  precondition(days.shown.map { $0.change?.moved } == [false, false, true, false, false])
  precondition(days.shown.map(\.value) == [9_900, 10_000, 15_000, 14_950, 15_100])
  let ends = "\(Spoken.day("2026-11-30")) to CA$15,090 on \(Spoken.day("2026-12-23"))"
  precondition(
    days.spoken
      == "CA$9,900 on \(ends). Up CA$5,190.00 since \(shownDay("2026-11-30")), with CA$5,000 added. Low CA$9,900, high CA$15,090.",
    days.spoken)
  // From `status --json`, which doesn't know what was added.
  let alone = GlanceDays(usual.status, money: MoneyMoved(flows: nil, late: nil), now: now)
  precondition(alone.shown[2].change?.words == "Up CA$5,000.00 since \(shownDay("2026-12-11"))")
  precondition(alone.shown[2].change?.moved == true && alone.shown[4].change?.moved == false)
  // The first day ever saved changed nothing, and privacy mode has no line.
  let fresh = try payload(["history": .array([point("2026-12-22", 100), point("2026-12-23", 101)])]).status
  precondition(GlanceDays(fresh, money: usual.moneyMoved, now: now).shown.map { $0.change == nil } == [true, false])
  let hidden = try payload(["privacy": .bool(true)]).status
  precondition(GlanceDays(hidden, money: usual.moneyMoved, now: now).shown.isEmpty)
  precondition(ValueChange(todayIn: hidden).words == "Up 0.67% today")

  // More owed than held: a gain has no percentage, in the account, the total or the menu bar.
  let debt = try payload([
    "net_worth": .number(-3_780), "day_change": .number(110), "day_change_pct": .number(-2.8278),
    "title": .text("▲ -2.83%"),
  ]).status
  precondition(debt.dayPct == nil && ValueChange(todayIn: debt).words == "Up CA$110.00 today")
  precondition(debt.menuTitle(for: "day_pct") == "▲ —" && debt.menuTitle(for: "day_pct", english: false) == "▲ —")
  precondition(debt.menuTitle(for: nil) == "▲ -2.83%" && debt.menuTitle(for: "net_worth") == "▲ -2.83%")
  precondition(dayPercent(-0.2, of: 10, to: -5_000) == nil && dayPercent(1, of: 10, to: 10) == nil)
  precondition(dayPercent(0.2, of: 10, to: 5_000) == 0.2 && dayPercent(0, of: nil, to: 5_000) == nil)
  precondition(usual.status.dayPct == 0.6667 && usual.status.menuTitle(for: "day_pct") == "▲ +0.67%")
  precondition(usual.status.menuTitle(for: "day_pct", english: false) == "▲ +0.67%")
  precondition(usual.status.menuTitle(for: "net_worth", english: false) == "CA$15.1K")
  var masked = debt
  masked.title = Format.mask
  precondition(masked.menuTitle(for: "day_pct") == Format.mask)
  var privateTitle = hidden
  privateTitle.title = "English"
  precondition(privateTitle.menuTitle(for: "day_pct", english: false) == "▲ +0.67%")
  precondition(privateTitle.menuTitle(for: "day_change", english: false) == "English")
  privateTitle.title = Format.mask
  precondition(privateTitle.menuTitle(for: "day_pct", english: false) == Format.mask)

  // Bought on the day today's change is of, and only that: Friday's over a weekend, the day before's until the market
  // opens. December 23, 2026 is a Wednesday.
  func bought(_ date: String, _ type: String = "BUY", today: String, state: String = "REGULAR", change: Double = 5)
    throws -> Set<String>
  {
    let entry = ["date": JSON.text(date), "type": .text(type), "symbol": .text("XEQT.TO")]
    let holding: [String: JSON] = [
      "symbol": .text("XEQT.TO"), "kind": .text("market"), "held": .bool(true), "day_change": .number(change),
    ]
    return try payload(
      ["market_state": .text(state)],
      [
        "activity": .array([entry.reduce(into: entries[0]) { $0[$1.key] = $1.value }]),
        "securities": .array([holding.reduce(into: holdings[0]) { $0[$1.key] = $1.value }]),
      ]
    ).justBought(today: DayNumber.of(today)!)
  }
  for (date, today, state, expected) in [
    ("2026-12-23", "2026-12-23", "REGULAR", true), ("2026-12-22", "2026-12-23", "REGULAR", false),
    ("2026-12-22", "2026-12-23", "PRE", true), ("2026-12-18", "2026-12-20", "CLOSED", true),
    ("2026-12-18", "2026-12-21", "PRE", true), ("2026-12-18", "2026-12-21", "REGULAR", false),
  ] {
    let found = try bought(date, today: today, state: state)
    precondition(found == (expected ? ["XEQT.TO"] : []), "\(date), \(today), \(state)")
  }
  let (sold, still) = try (
    bought("2026-12-23", "SELL", today: "2026-12-23"), bought("2026-12-23", today: "2026-12-23", change: 0)
  )
  precondition(sold.isEmpty && still.isEmpty)

  // Four digits of a small number, wherever it is.
  let counts = [40, 12.34567, 0.12346, 0.00004]
  precondition(counts.map { Format.units($0) } == ["40", "12.3457", "0.1235", "0.00004"])
  precondition(counts.map { Format.units($0, decimals: 6) } == ["40", "12.34567", "0.12346", "0.00004"])
  precondition([132.956, 0.345, 0.0000183, 0].map(Format.unitPrice) == ["132.96", "0.3450", "0.0000183", "0.0000"])
  precondition([1.384, 0.009245, 0.00097].map(Format.rate) == ["1.3840", "0.009245", "0.00097"])
  precondition(Format.unitMoney(0.1, "CAD", privacy: false) == "CA$0.10")
  precondition(Format.unitMoney(1_500, "CAD", privacy: false) == "CA$1,500.00")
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
  /// The fields filled in for each way it can be read, in this order: type, quantity, symbol, price, amount,
  /// currency, account, date.
  func parse(_ text: String, _ language: String = "en_CA", _ accounts: [DesktopAccount]? = nil) -> [[String]] {
    TypedEntry.parse(text, accounts: accounts ?? mine, symbols: symbols, locale: Locale(identifier: language)).map {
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
    ("buy 10 120 xeqt", ["BUY", "10", "XEQT.TO", "120", "", "", "", ""]),  // no thousands with a space here
    ("buy de 10", ["BUY", "10", "DE", "", "", "", "", ""]),
    ("deposit 500 $", ["DEPOSIT", "", "", "", "500", "", "", ""]),
    // The app's own words for an entry (`sentence`).
    ("dividend 50 from xeqt", ["DIVIDEND", "", "XEQT.TO", "", "50", "", "", ""]),
    ("dividend of 50 from xeqt in everyday", ["DIVIDEND", "", "XEQT.TO", "", "50", "", "1", ""]),
    ("dividend xeqt 50 from everyday", ["DIVIDEND", "", "XEQT.TO", "", "50", "", "1", ""]),
    ("dividend 50 from everyday xeqt", ["DIVIDEND", "", "XEQT.TO", "", "50", "", "1", ""]),
    ("dividend of 50", ["DIVIDEND", "", "", "", "50", "", "", ""]),
    ("dividende de 50", ["DIVIDEND", "", "", "", "50", "", "", ""]),
    ("interest of 12", ["INTEREST", "", "", "", "12", "", "", ""]),
    ("fee of 5", ["FEE", "", "", "", "5", "", "", ""]),
    // Account types have both languages' names in either.
    ("deposit 500 reer", ["DEPOSIT", "", "", "", "500", "", "3", ""]),
    ("deposit 500 in celi", ["DEPOSIT", "", "", "", "500", "", "1", ""]),
  ] {
    precondition(parse(text) == [fields], "\(text): \(parse(text))")
  }
  for (text, fields) in [
    ("acheter 10 actions de xeqt à 35,10", ["BUY", "10", "XEQT.TO", "35,10", "", "", "", ""]),
    ("Vendre 5 vfv 120,5 dans epargne-retraite", ["SELL", "5", "VFV.TO", "120,5", "", "", "3", ""]),
    ("dépôt 250 le 2026-11-05", ["DEPOSIT", "", "", "", "250", "", "", "2026-11-05"]),
    ("dépôt 500 $ everyday", ["DEPOSIT", "", "", "", "500", "", "1", ""]),
    ("dépôt 500$", ["DEPOSIT", "", "", "", "500", "", "", ""]),
    ("acheter 10 xeqt à 35,10 $", ["BUY", "10", "XEQT.TO", "35,10", "", "", "", ""]),
    ("dépôt 500 rrsp", ["DEPOSIT", "", "", "", "500", "", "3", ""]),
    // Thousands are written with a space: joined when what follows can't be another number.
    ("dépôt 1 000", ["DEPOSIT", "", "", "", "1000", "", "", ""]),
    ("dépôt 1\u{a0}250\u{202f}000,50 $", ["DEPOSIT", "", "", "", "1250000,50", "", "", ""]),
    ("acheter 1 000 xeqt", ["BUY", "1000", "XEQT.TO", "", "", "", "", ""]),
    ("acheter 1 050 xeqt 35,10", ["BUY", "1050", "XEQT.TO", "35,10", "", "", "", ""]),
    ("vendre 1 250 xeqt à 35,10", ["SELL", "1250", "XEQT.TO", "35,10", "", "", "", ""]),
    ("vendre 10 xeqt à 1 250 $", ["SELL", "10", "XEQT.TO", "1250", "", "", "", ""]),
    ("acheter 1250 120 xeqt", ["BUY", "1250", "XEQT.TO", "120", "", "", "", ""]),
  ] {
    precondition(parse(text, "fr_CA") == [fields], "\(text): \(parse(text, "fr_CA"))")
  }
  // One entry for each way it can be meant: a number of thousands or a quantity and a price, and either TFSA.
  let numbers = parse("vendre 1 250 xeqt", "fr_CA")
  precondition(
    numbers == [["SELL", "1250", "XEQT.TO", "", "", "", "", ""], ["SELL", "1", "XEQT.TO", "250", "", "", "", ""]],
    "\(numbers)")
  precondition(parse("dépôt" + String(repeating: " 111", count: 40), "fr_CA").count <= 1)
  let twice = try accounts([(1, "At one", "TFSA"), (2, "Elsewhere", "TFSA"), (3, "Savings", "RRSP")])
  for text in ["deposit 500 in tfsa", "deposit 500 celi"] {
    precondition(parse(text, "en_CA", twice).map { $0[6] } == ["1", "2"], "\(text): \(parse(text, "en_CA", twice))")
  }
  precondition(parse("deposit 500 in savings", "en_CA", twice).map { $0[6] } == ["3"])
  for text in [
    "", "   ", "xeqt", "holdings", "10 xeqt", "split 2 xeqt", "buy 10 xeqt 35 40", "buy 10 xeqt in nowhere",
    "deposit 500 at 5", "deposit 500 lunch", "buy 10 xeqt 35 on 2026-02-30", "buy 10 xeqt at", "buy 10 @ xeqt",
    "deposit 5 cad usd", "deposit 5 in everyday tfsa", "deposit 500 from xeqt", "$ 500 deposit",
  ] {
    precondition(parse(text).isEmpty, "\(text): \(parse(text))")
  }
}

// MARK: The forms

/// What a command records, read from its arguments alone, as the CLI reads them.
private struct Recorded {
  var type = ""
  var (account, target, date, symbol, currency) = ("", "", "", "", "")
  var (quantity, price, amount, fees) = (0.0, 0.0, 0.0, 0.0)
  var ratio = ""
  private(set) var options: [String: String] = [:]

  /// The arguments of `buy`, `deposit`, `asset fixed`…, `words` of which name the command.
  init(_ arguments: [String], words: Int = 1) {
    guard let end = arguments.firstIndex(of: "--") else { preconditionFailure("No -- in \(arguments)") }
    var rest = arguments[words..<end]
    while let option = rest.popFirst() { options[option] = rest.popFirst() }
    var values = arguments[(end + 1)...]
    func number(_ text: String?) -> Double {
      guard let value = text.flatMap(Double.init) else { preconditionFailure("Not a number in \(arguments)") }
      return value
    }
    let command = arguments[words - 1]
    type =
      [
        "buy": "BUY", "sell": "SELL", "deposit": "DEPOSIT", "withdraw": "WITHDRAWAL", "dividend": "DIVIDEND",
        "interest": "INTEREST", "fee": "FEE", "drip": "DRIP", "transfer": "TRANSFER", "split": "SPLIT", "roc": "ROC",
        "fixed": "FIXED", "manual": "MANUAL", "value": "VALUE",
      ][command] ?? command
    account = options["--account"] ?? options["--from"] ?? ""
    target = options["--to"] ?? ""
    date = options["--date"] ?? options["--start"] ?? ""
    currency = options["--currency"] ?? ""
    symbol = options["--symbol"] ?? ""
    if !["DEPOSIT", "WITHDRAWAL", "INTEREST", "FEE"].contains(type) { symbol = values.popFirst() ?? "" }
    fees = options["--fees"].map(number) ?? 0
    price = options["--price"].map(number) ?? 0
    switch type {
    case "BUY", "SELL", "DRIP": (quantity, price) = (number(values.popFirst()), number(values.popFirst()))
    case "TRANSFER": quantity = number(values.popFirst())
    case "SPLIT": ratio = values.popFirst() ?? ""
    default: amount = number(values.popFirst())
    }
    precondition(values.isEmpty, "\(arguments)")
  }

  /// What `txn edit` leaves of an entry.
  init(_ arguments: [String], editing t: DesktopTransaction) {
    (type, account, date, symbol) = (t.type, String(t.accountId), t.date, t.symbol)
    (quantity, price, amount, fees, currency) = (t.quantity, t.price, t.amount, t.fees, t.currency)
    precondition(Array(arguments.prefix(2)) == ["txn", "edit"] && Array(arguments.suffix(2)) == ["--", String(t.id)])
    var rest = arguments[2..<(arguments.count - 2)]
    while let option = rest.popFirst(), let value = rest.popFirst() {
      options[option] = value
      switch option {
      case "--account": account = value
      case "--date": date = value
      case "--symbol": symbol = value
      case "--currency": currency = value
      case "--quantity": quantity = Double(value)!
      case "--price": price = Double(value)!
      case "--amount": amount = Double(value)!
      case "--fees": fees = Double(value)!
      default: precondition(["--note", "--fx-rate"].contains(option), option)
      }
    }
  }

  /// What a form has to say before it sends this: the sentence, the account and day, and the total.
  func said(_ accounts: [String: String], currency known: String? = nil) -> [String?] {
    func number(_ value: Double, _ decimals: Int) -> String {
      value.formatted(.number.precision(.fractionLength(decimals...8)))
    }
    func money(_ text: String) -> String { (known ?? currency).isEmpty ? text : "\(text) \(known ?? currency)" }
    func total(_ value: Double) -> String { money(value.formatted(.number.precision(.fractionLength(2)))) }
    let day = shownDay(date)
    let place = [accounts[account], day].compactMap { $0 }.joined(separator: ", ")
    let trade = "\(number(quantity, 0)) \(symbol) at \(money(number(price, 2)))"
    let given = money(number(amount, 2))
    let fee = number(fees, 2)
    switch type {
    case "BUY":
      return [fees == 0 ? "Buy \(trade)" : "Buy \(trade) + \(fee) fee", place, total(quantity * price + fees)]
    case "SELL":
      return [fees == 0 ? "Sell \(trade)" : "Sell \(trade) - \(fee) fee", place, total(quantity * price - fees)]
    case "DRIP": return ["Reinvested dividend, \(trade)", place, total(quantity * price)]
    case "TRANSFER":
      let move = "From \(accounts[account]!) to \(accounts[target] ?? "an archived account"), \(day)"
      let shares = "\(number(quantity, 0)) \(symbol)"
      return price == 0
        ? ["Transfer \(shares) at their cost base", move, nil]
        : ["Transfer \(shares) at a market price of \(money(number(price, 2)))", move, total(quantity * price)]
    case "SPLIT":
      return ["Split \(symbol), \(ratio == "0.1" ? "1 for 10" : "\(Int(Double(ratio)!)) for 1")", place, nil]
    case "ROC": return ["Return of capital on \(symbol)", place, given]
    case "DIVIDEND": return ["Dividend from \(symbol)", place, given]
    case "INTEREST": return [symbol.isEmpty ? "Interest" : "Interest from \(symbol)", place, given]
    case "DEPOSIT": return ["Deposit", place, given]
    case "WITHDRAWAL": return ["Withdrawal", place, given]
    case "FEE": return ["Fee", place, given]
    case "FIXED":
      let rate = (Double(options["--rate"]!)! / 100).formatted(.percent.precision(.fractionLength(0...8)))
      return ["Buy \(symbol), earning \(rate) until \(shownDay(options["--maturity"]!))", place, given]
    case "MANUAL": return ["Add \(symbol)", place, given]
    case "VALUE": return ["Value of \(symbol)", place, given]
    default: preconditionFailure(type)
    }
  }
}

/// What a form's summary says is what its command records, for every type of entry, new, edited and duplicated.
private func checkForms(_ data: Data) throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  var json = try JSONDecoder().decode(JSON.self, from: data)
  guard case .array(let accounts) = json["accounts"], case .array(let positions) = json["positions"],
    case .array(let assets) = json["assets"], case .array(let activity) = json["activity"],
    case .array(let quotes) = json["status"]["watchlist"]
  else { preconditionFailure("The payload has no accounts, positions, assets, entries or watchlist") }
  func made(_ template: JSON, _ fields: [String: JSON]) -> JSON {
    fields.reduce(into: template) { $0[$1.key] = $1.value }
  }
  func account(_ id: Double, _ name: String, _ type: String, _ currency: String = "CAD") -> JSON {
    made(
      accounts[0],
      [
        "id": .number(id), "name": .text(name), "type": .text(type), "currency": .text(currency),
        "registered": .bool(type != "NONREG"), "closed_currencies": .null,
      ])
  }
  func position(_ symbol: String, _ currency: String, _ kind: String = "market", in account: Double = 2) -> JSON {
    made(
      positions[0],
      [
        "id": .text("\(account):\(symbol)"), "account_id": .number(account), "symbol": .text(symbol),
        "name": .text(symbol), "currency": .text(currency), "kind": .text(kind), "quantity": .number(100),
        "price": .number(50), "listing": .null,
      ])
  }
  json["accounts"] = .array([
    account(1, "Everyday", "TFSA"), account(2, "Trading", "NONREG"), account(3, "Dollars", "NONREG", "USD"),
  ])
  json["positions"] = .array([
    // Recorded in US dollars and never quoted, and a US listing recorded in Canadian ones.
    position("TWTR", "USD"),
    made(position("MSFT", "CAD"), ["listing": .object(["price": .number(37), "currency": .text("USD")])]),
    position("XEQT.TO", "CAD"),
    position("GIC-9", "USD", "fixed_income"),
  ])
  json["assets"] = .array([
    made(assets[0], ["symbol": .text("GIC-9"), "kind": .text("fixed_income"), "currency": .text("")])
  ])
  json["status"]["watchlist"] = .array([
    made(quotes[0], ["symbol": .text("XEQT.TO"), "currency": .text("CAD"), "price": .number(35.1)]),
    made(quotes[0], ["symbol": .text("AAPL"), "currency": .text("USD"), "price": .number(228.4)]),
    made(quotes[0], ["symbol": .text("SHIB-CAD"), "currency": .text("CAD"), "price": .number(0.00001832)]),
  ])
  let desktop = try decoder.decode(DesktopPayload.self, from: JSONEncoder().encode(json))
  // An alert uses the listing even when a transaction uses the position's converted price.
  let microsoft = KnownSymbol("MSFT", in: desktop)
  precondition(microsoft?.listing == ListingQuote(price: 37, currency: "USD"))
  precondition(microsoft?.price == 50 && microsoft?.priceCurrency == "CAD")
  precondition(KnownSymbol("AAPL", in: desktop)?.listing == ListingQuote(price: 228.4, currency: "USD"))
  precondition(KnownSymbol("TWTR", in: desktop)?.listing == nil)
  let names = ["1": "Everyday", "2": "Trading", "3": "Dollars"]
  func reading(
    _ draft: TransactionSheetDraft, _ t: DesktopTransaction? = nil, in payload: DesktopPayload? = nil,
    privacy: Bool = false
  ) -> TransactionReading {
    TransactionReading(draft, editing: t, desktop: payload ?? desktop, privacy: privacy)
  }
  func shown(_ summary: FormSummary?) -> [String?] { summary.map { [$0.text, $0.place, $0.total] } ?? [] }

  // New entries, as they're filled in: the currency each is recorded in, or nil where only the engine knows.
  var kinds: Set<String> = []
  for (fields, currency) in [
    (["BUY", "2", "twtr", "5", "54.20", ""], "USD"), (["BUY", "2", "MSFT", "10", "560", "9.99"], "CAD"),
    (["BUY", "2", "NEW", "10", "238", "0"], nil), (["BUY", "2", "AAPL", "1.25", "228.4", "0"], "USD"),
    (["BUY", "1", "MSFT", "1", "400", ""], nil), (["BUY", "2", "GIC-9", "1", "1000", ""], "USD"),
    (["SELL", "2", "TWTR", "5", "54.2", "1"], "USD"), (["SELL", "2", "MSFT", "3", "560.125", ""], "CAD"),
    (["DRIP", "2", "XEQT.TO", "0.5", "35", ""], "CAD"), (["DRIP", "2", "MSFT", "0.123456", "560", ""], "CAD"),
    (["TRANSFER", "2", "MSFT", "4", "560", ""], "CAD"), (["TRANSFER", "3", "AAPL", "4", "", ""], "USD"),
    (["SPLIT", "2", "XEQT.TO", "", "", ""], ""), (["ROC", "2", "TWTR", "12.5", "", ""], "USD"),
    (["DIVIDEND", "2", "TWTR", "7.5", "", ""], "USD"), (["DIVIDEND", "2", "MSFT", "7.5", "", ""], "CAD"),
    (["DEPOSIT", "2", "", "1000", "", ""], "CAD"), (["DEPOSIT", "3", "", "0.01", "", ""], "USD"),
    (["WITHDRAWAL", "3", "", "20", "", ""], "USD"), (["INTEREST", "1", "", "3.21", "", ""], "CAD"),
    (["FEE", "2", "", "4", "", ""], "CAD"),
  ] as [([String], String?)] {
    let draft = TransactionSheetDraft()
    let entry = TransactionEntry(type: fields[0], account: fields[1], date: "2026-06-02", splitNew: "1", splitOld: "10")
    draft.start(entry, in: desktop, accountFilter: 0)
    (draft.symbol, draft.quantity, draft.price) = (fields[2], fields[3], fields[4])
    (draft.amount, draft.fees) = (fields[3], fields[5])
    if fields[0] == "TRANSFER" { draft.target = fields[1] == "2" ? "1" : "2" }
    let form = reading(draft)
    precondition(form.problems.isEmpty, "\(fields): \(form.problems)")
    let sent = Recorded(form.entry.arguments())
    precondition(sent.type == fields[0] && sent.currency == currency ?? "", "\(fields): \(sent)")
    precondition(shown(form.summary) == sent.said(names), "\(fields): \(shown(form.summary)) for \(sent)")
    precondition(form.currencyUnknown == (currency == nil), "\(fields)")
    let hidden = reading(draft, privacy: true).summary
    precondition(fields[0] == "SPLIT" || hidden?.text.contains(where: \.isNumber) == (fields[2] == "GIC-9"))
    kinds.insert(sent.type)
  }
  precondition(kinds == Set(TransactionEntry.types))

  // A currency typed is the one that's sent, with its exchange rate, and warned about where it isn't the holding's.
  let draft = TransactionSheetDraft()
  draft.start(TransactionEntry(type: "BUY", account: "2", symbol: "MSFT"), in: desktop, accountFilter: 0)
  (draft.quantity, draft.price) = ("2", "400")
  precondition(reading(draft).showsCurrency && reading(draft).heldIn == "Trading holds MSFT in CAD.")
  precondition(reading(draft).mixes == nil)
  draft.typedCurrency = "usd"
  draft.fxRate = "1.3612"
  let mixed = reading(draft)
  let dollars = Recorded(mixed.entry.arguments())
  precondition(dollars.currency == "USD" && dollars.options["--fx-rate"] == "1.3612")
  precondition(shown(mixed.summary) == dollars.said(names) && mixed.mixes?.contains("isn't converted") == true)
  // Its field stays while the code in it is replaced.
  draft.fxRate = ""
  draft.symbol = "XEQT.TO"
  for typed in ["us", "", "e", "eur"] {
    draft.typedCurrency = typed
    precondition(reading(draft).showsCurrency, typed)
  }
  let plain = TransactionSheetDraft()
  plain.start(TransactionEntry(type: "BUY", account: "2", symbol: "XEQT.TO"), in: desktop, accountFilter: 0)
  precondition(!reading(plain).showsCurrency && reading(plain).heldIn == nil)
  // Today's price is offered in full, however small.
  precondition(reading(plain).suggestedPrice == "35.10")
  plain.symbol = "SHIB-CAD"
  precondition(reading(plain).suggestedPrice == "0.00001832")

  // Edits, and duplicates of the same entries.
  func recorded(_ fields: [String: JSON]) throws -> DesktopTransaction {
    let usual: [String: JSON] = [
      "id": .number(7), "account_id": .number(2), "date": .text("2026-06-02"), "symbol": .text(""),
      "quantity": .number(0), "price": .number(0), "amount": .number(0), "fees": .number(0), "currency": .text("CAD"),
      "note": .text("Fictional"), "ratio": .number(0), "fx_rate": .null, "target_account": .text(""),
      "target_account_id": .null, "next_book_currency": .null,
    ]
    let entry = made(activity[0], usual.merging(fields) { $1 })
    return try decoder.decode(DesktopTransaction.self, from: JSONEncoder().encode(entry))
  }
  func trade(_ type: String, _ symbol: String, _ currency: String, _ fields: [String: JSON] = [:]) throws
    -> DesktopTransaction
  {
    let trade: [String: JSON] = [
      "type": .text(type), "symbol": .text(symbol), "quantity": .number(4), "price": .number(31.5),
      "currency": .text(currency),
    ]
    return try recorded(trade.merging(fields) { $1 })
  }
  func paid(_ type: String, _ symbol: String, _ currency: String) throws -> DesktopTransaction {
    try recorded([
      "type": .text(type), "symbol": .text(symbol), "amount": .number(1234.5), "currency": .text(currency),
    ])
  }
  let moved = try trade(
    "TRANSFER", "XEQT.TO", "CAD", ["target_account_id": .number(1), "target_account": .text("Everyday")])
  // A zero trade price must survive Duplicate all the way to the command. A transfer can omit its price.
  for type in ["BUY", "SELL", "DRIP"] {
    let free = try trade(type, "XEQT.TO", "CAD", ["price": .number(0)])
    let copy = TransactionSheetDraft()
    copy.start(TransactionEntry(again: free), in: desktop, accountFilter: 0)
    let form = reading(copy)
    precondition(form.problems.isEmpty && form.entry.price == "0")
    precondition(Recorded(form.entry.arguments()).price == 0)
  }
  let unpriced = try trade("TRANSFER", "XEQT.TO", "CAD", ["price": .number(0), "target_account_id": .number(3)])
  precondition(TransactionEntry(again: unpriced)?.price == "")
  // Its receiving account is archived, so it has no name.
  let away = try trade("TRANSFER", "XEQT.TO", "CAD", ["target_account_id": .number(9)])
  let lent = try paid("INTEREST", "XEQT.TO", "CAD")
  for t in [
    try trade("BUY", "MSFT", "CAD", ["fees": .number(9.99)]),
    try trade("BUY", "MSFT", "USD", ["fx_rate": .number(1.36)]),
    try trade("SELL", "TWTR", "USD"), try paid("DIVIDEND", "TWTR", "USD"), lent, try paid("INTEREST", "", "USD"),
    try paid("DEPOSIT", "", "USD"), try paid("WITHDRAWAL", "", "CAD"), try paid("FEE", "", "CAD"), moved, away,
  ] {
    let draft = TransactionSheetDraft()
    draft.load(t)
    precondition(!draft.asksCurrency)
    let form = reading(draft, t)
    let untouched = form.entry.editArguments(id: t.id, revision: [])
    var kept = Recorded(untouched, editing: t)
    kept.target = t.targetAccountId.map(String.init) ?? ""
    precondition(form.problems.isEmpty && kept.currency == t.currency, "\(t.type): \(form.problems)")
    precondition(shown(form.summary) == kept.said(names), "\(shown(form.summary)) for \(kept)")
    if t.type == "TRANSFER" { continue }
    // A symbol typed over and put back leaves the entry as it was, its currency and exchange rate included.
    if form.entry.needsSymbol {
      for symbol in [t.symbol + "X", "XEQT.TO", t.symbol] {
        draft.symbol = symbol
        draft.symbolChanged()
        precondition(symbol == t.symbol || draft.currency == "", symbol)
      }
    }
    precondition(reading(draft, t).entry.editArguments(id: t.id, revision: []) == untouched, t.type)
    // The same again.
    let copy = TransactionSheetDraft()
    copy.start(TransactionEntry(again: t), in: desktop, accountFilter: 0)
    let again = reading(copy)
    let sent = Recorded(again.entry.arguments())
    precondition(sent.type == t.type && sent.symbol == t.symbol && sent.currency == t.currency, "\(sent)")
    precondition(again.problems.isEmpty && shown(again.summary) == sent.said(names), "\(shown(again.summary))")
  }
  // A currency typed for another symbol isn't replaced.
  let another = TransactionSheetDraft()
  another.load(try trade("BUY", "MSFT", "CAD"))
  another.symbol = "TWTR"
  another.symbolChanged()
  another.typedCurrency = "GBP"
  another.symbol = "MSFT"
  another.symbolChanged()
  precondition(another.currency == "GBP")

  // One typed in the palette before the symbol is that symbol's.
  for (type, currency, symbol) in [("BUY", "CAD", "GOOG"), ("DIVIDEND", "USD", "XEQT.TO")] {
    let typed = TransactionSheetDraft()
    typed.start(
      TransactionEntry(type: type, account: "2", quantity: "10", price: "560", amount: "50", currency: currency),
      in: desktop, accountFilter: 0)
    for text in [String(symbol.prefix(1)), symbol] {
      typed.symbol = text
      typed.symbolChanged()
    }
    let form = reading(typed)
    let sent = Recorded(form.entry.arguments())
    precondition(sent.currency == currency && sent.symbol == symbol, "\(sent)")
    precondition(shown(form.summary) == sent.said(names), "\(shown(form.summary))")
  }

  // An entry in another currency than what it adds to or takes from is warned about, whatever's left of it.
  func with(_ entries: [DesktopTransaction]) throws -> DesktopPayload {
    decoder.userInfo[.knownActivity] = Array(entries.reversed())
    defer { decoder.userInfo[.knownActivity] = nil }
    return try decoder.decode(DesktopPayload.self, from: JSONEncoder().encode(json))
  }
  func entered(_ type: String, _ symbol: String, _ currency: String = "", target: String = "")
    -> TransactionSheetDraft
  {
    let draft = TransactionSheetDraft()
    draft.start(
      TransactionEntry(type: type, account: "2", target: target, symbol: symbol, quantity: "3", price: "560"),
      in: desktop, accountFilter: 0)
    if !currency.isEmpty { draft.typedCurrency = currency }
    return draft
  }
  let (first, second) = (
    try trade("BUY", "MSFT", "CAD", ["id": .number(1)]), try trade("BUY", "MSFT", "CAD", ["id": .number(2)])
  )
  let fix = TransactionSheetDraft()
  fix.load(first)
  fix.typedCurrency = "USD"
  // The only purchase isn't in another currency than itself.
  let alone = reading(fix, first, in: try with([first]))
  precondition(alone.mixes == nil && alone.heldIn == nil && alone.showsCurrency)
  let among = reading(fix, first, in: try with([first, second]))
  precondition(among.mixes?.contains("holds MSFT in CAD. An entry in USD isn't converted") == true)
  // Later ones were right all along.
  let right = try trade("BUY", "MSFT", "USD", ["id": .number(3)])
  let righted = try with([first, right])
  precondition(reading(fix, first, in: righted).mixes == nil)

  // All of it sold, and what was bought in kind sold after it moved.
  let old = try trade("BUY", "GOOG", "CAD", ["id": .number(4)])
  let sold = try with([old, try trade("SELL", "GOOG", "CAD", ["id": .number(5)])])
  for typed in ["", "USD"] {
    let again = reading(entered("BUY", "GOOG", typed), in: sold)
    precondition(again.mixes?.hasPrefix("Trading has GOOG recorded in CAD.") == true && again.showsCurrency, typed)
  }
  precondition(reading(entered("BUY", "GOOG", "CAD"), in: sold).mixes == nil)
  let dollar = try with([try trade("BUY", "GOOG", "USD"), try trade("SELL", "GOOG", "USD")])
  precondition(reading(entered("BUY", "GOOG"), in: dollar).mixes == nil)
  precondition(reading(entered("BUY", "GOOG", "CAD"), in: dollar).mixes != nil)
  let elsewhere = try trade("BUY", "GOOG", "CAD", ["account_id": .number(1)])
  let inKind: [String: JSON] = ["account_id": .number(1), "target_account_id": .number(2)]
  let came = try with([elsewhere, try trade("TRANSFER", "GOOG", "USD", inKind)])
  precondition(reading(entered("BUY", "GOOG", "USD"), in: came).mixes?.contains("recorded in CAD") == true)

  // Moved in kind to an account that has it in another currency.
  for (symbol, theirs, warned) in [("MSFT", "USD", true), ("MSFT", "CAD", false), ("XEQT.TO", "", false)] {
    let there = try trade("BUY", "MSFT", theirs, ["account_id": .number(1)])
    let form = reading(entered("TRANSFER", symbol, target: "1"), in: try with([there]))
    precondition((form.mixesTarget?.hasPrefix("Everyday has MSFT recorded in USD.") == true) == warned, symbol)
    precondition(form.mixes == nil)
  }
  precondition(reading(entered("TRANSFER", "MSFT", target: "3")).mixesTarget == nil)

  // The purchase and transfers may all belong to archived accounts. The last sale alone doesn't
  // establish the book currency. A new purchase, a sale edit and a transfer in all use the ledger's.
  let previous = json["accounts"]
  json["accounts"] = .array([
    made(account(1, "Everyday", "TFSA"), ["closed_currencies": .object(["MSFT": .text("USD"), "GOOG": .text("USD")])]),
    made(account(2, "Trading", "NONREG"), ["closed_currencies": .object(["GOOG": .text("CAD")])]),
  ])
  let sale = try trade("SELL", "GOOG", "USD")
  let received = try with([sale])
  precondition(reading(entered("BUY", "GOOG", "USD"), in: received).mixes != nil)
  precondition(reading(entered("BUY", "GOOG", "CAD"), in: received).mixes == nil)
  let correction = TransactionSheetDraft()
  correction.load(sale)
  precondition(reading(correction, sale, in: received).mixes != nil)
  precondition(reading(entered("TRANSFER", "MSFT", target: "1"), in: received).mixesTarget != nil)
  // No quote for a previously sold US stock in a CAD account. The engine would default to CAD offline.
  for type in ["BUY", "SELL", "DRIP", "ROC"] {
    let again = entered(type, "GOOG")
    again.account = "1"
    again.amount = "25"
    let form = reading(again, in: received)
    precondition(form.problems.isEmpty && form.showsCurrency && form.code == "USD" && form.mixes == nil)
    precondition(Recorded(form.entry.arguments()).currency == "USD")
    again.typedCurrency = "CAD"
    precondition(reading(again, in: received).mixes != nil)
  }
  // The first purchase can itself be corrected. A subsequent transfer can be invisible in Activity.
  for (next, warned) in [("", false), ("USD", false), ("CAD", true)] {
    let purchase = try trade("BUY", "MSFT", "CAD", ["next_book_currency": .text(next)])
    let draft = TransactionSheetDraft()
    draft.load(purchase)
    draft.typedCurrency = "USD"
    let form = reading(draft, purchase, in: try with([purchase]))
    precondition((form.mixes != nil) == warned)
  }
  json["accounts"] = previous

  // The security that paid interest goes with it, but not one left from another type.
  let interest = TransactionSheetDraft()
  interest.start(TransactionEntry(again: lent), in: desktop, accountFilter: 0)
  interest.chosenType = "DEPOSIT"
  interest.chosenType = "INTEREST"
  precondition(Recorded(reading(interest).entry.arguments()).symbol == "")
  let changed = TransactionSheetDraft()
  changed.start(TransactionEntry(type: "BUY", account: "2", symbol: "TWTR"), in: desktop, accountFilter: 0)
  changed.chosenType = "INTEREST"
  changed.amount = "5"
  let general = reading(changed)
  precondition(Recorded(general.entry.arguments()).symbol == "" && general.summary?.text == "Interest")
  precondition(general.code == "CAD")

  // An archived account isn't chosen, nor saved to: the form asks for one.
  let archived = TransactionSheetDraft()
  archived.start(TransactionEntry(again: away), in: desktop, accountFilter: 0)
  precondition(archived.target == "" && archived.account == "2")
  precondition(reading(archived).problems[.target] != nil && reading(archived).summary == nil)
  archived.target = "9"  // archived with the form open
  precondition(reading(archived).problems[.target] != nil)
  let gone = TransactionSheetDraft()
  gone.start(
    TransactionEntry(again: try trade("BUY", "XEQT.TO", "CAD", ["account_id": .number(9)])), in: desktop,
    accountFilter: 2)
  precondition(gone.account == "" && reading(gone).problems[.account] != nil)

  // The assets' forms.
  let listed = desktop.accounts
  for (entry, code) in [
    (
      AssetEntry(
        kind: "FIXED", account: "1", symbol: "gic-2", value: "5000", rate: "4.125", date: "2026-01-05",
        maturity: "2028-01-05"), "CAD"
    ),
    (AssetEntry(kind: "MANUAL", account: "2", symbol: "COTTAGE", value: "350000", date: "2024-05-01"), "CAD"),
    (
      AssetEntry(kind: "MANUAL", account: "2", symbol: "CABIN", value: "1.5", date: "2024-05-01", currency: "usd"),
      "USD"
    ),
    (AssetEntry(kind: "VALUE", symbol: "COTTAGE", value: "0", date: "2026-05-01"), "CAD"),
  ] {
    let sent = Recorded(entry.arguments(), words: AssetEntry.commandWords)
    let summary = FormSummary.asset(entry, accounts: listed, code: code, privacy: false)
    precondition(sent.type == entry.kind && (sent.currency.isEmpty || sent.currency == code), "\(sent)")
    precondition(shown(summary) == sent.said(names, currency: code), "\(shown(summary)) for \(sent)")
  }
}

// MARK: The menu bar's colours

private func checkTheme() {
  func theme(_ background: String) -> ThemeInfo {
    ThemeInfo(
      name: "", dark: true, accent: "", up: "", down: "", background: background, foreground: "", muted: "")
  }
  // A terminal's muted grey is made readable, by as little as it takes, and what can be read stays as it is.
  for (paper, ink) in [("#1a1b26", "#565f89"), ("#fdf6e3", "#93a1a1"), ("#ffffff", "#ffffff"), ("#777777", "#777777")] {
    let readable = theme(paper).readable(ink)
    let contrast = ThemeInfo.contrast(readable, paper)
    precondition(contrast >= 4.5 && contrast < 6, "\(ink) on \(paper): \(readable), \(contrast)")
  }
  precondition(theme("#1a1b26").readable("#9ece6a") == "#9ece6a")
  precondition(ThemeInfo.contrast(theme("#ffffff").readable("#ededed"), "#ffffff") >= 4.5)
  precondition(abs(ThemeInfo.contrast("#000000", "#ffffff") - 21) < 0.001)
}

// MARK: The command palette

private func checkPalette(_ data: Data) throws {
  let rows = [
    PaletteNames("Holdings", also: ["positions"]),
    PaletteNames("Overview"),
    PaletteNames("NVDA", "NVIDIA Corporation"),
    PaletteNames("XEQT.TO", "iShares Core Equity ETF Portfolio"),
    PaletteNames("Épargne retraite", "Non-registered"),
    PaletteNames("NVDA above 164.00"),
    PaletteNames("Back up now", also: ["save a copy"]),
    PaletteNames("Record a purchase…", also: ["buy", "acheter"]),
  ]
  func found(_ text: String, recent: [Int] = []) -> [Int] {
    PaletteQuery(text).ranked(rows, recent: recent).map(\.row)
  }
  // A whole title, the start of a word in it, in what follows it or in what it's also called, then inside
  // a word, then letters in order.
  precondition(PaletteQuery("nvda").match(rows[2]) == .whole && PaletteQuery("nvda").match(rows[5]) == .word)
  precondition(PaletteQuery("corp").match(rows[2]) == .name && PaletteQuery("vid").match(rows[2]) == .inside)
  precondition(PaletteQuery("to").match(rows[3]) == .inside && PaletteQuery("buy").match(rows[7]) == .alias)
  precondition(PaletteQuery("hldg").match(rows[0]) == .letters && PaletteQuery("bun").match(rows[6]) == .letters)
  for (text, expected) in [
    ("nv", [2, 5]), ("vi", [1, 2]), ("NVDA", [2, 5]), ("epargne", [4]), ("ÉPARGNE", [4]), ("xeqt.to", [3]),
    ("record purch", [7]), ("purch record", [7]), ("nvda above", [5]), ("164", [5]), ("164.0", [5]),
    ("o", [1]),  // one letter only starts a word
    ("to", [3]),  // inside XEQT.TO: .TO isn't a word of its own
    ("buy", [7]), ("uy", []), ("acheter", [7]),  // a word the row doesn't show counts from its start
    ("rec", [7]), ("reg", [4]), ("re", [4, 7, 3]), ("co", [2, 3, 6, 7]), ("e", [4, 3]), ("position", [0]),
    ("nvda zzz", []), ("gdlh", []),
    ("ndab", [5]), ("nvdz", []), ("", []), ("  ", []),
  ] {
    precondition(found(text) == expected, "\(text): \(found(text))")
  }
  // What was used last comes first among equals, and never before a better match.
  precondition(found("co", recent: [7, 3]) == [3, 2, 6, 7] && found("e", recent: [3]) == [4, 3])
  precondition(found("nv", recent: [5]) == [5, 2] && found("nvda", recent: [5]) == [2, 5])

  // Two letters are inside too much to list where they start a word; letters apart are a last resort.
  for (text, best, loosest) in [
    ("nv", PaletteMatch.word, PaletteMatch.word), ("nv", .whole, .word), ("nv", .alias, .inside),
    ("nv", .letters, .letters),
    ("nv", .name, .name), ("nvd", .word, .inside), ("nvd", .inside, .inside), ("nvd", .letters, .letters),
  ] {
    precondition(PaletteQuery(text).loosest(best: best) == loosest, text)
  }

  precondition(PaletteRecents.adding("b", to: ["a", "b", "c"]) == ["b", "a", "c"])
  precondition(PaletteRecents.adding("new", to: (0..<30).map(String.init)).count == PaletteRecents.limit)

  // What a typed entry says in the list, before the form opens with it.
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let accounts = try decoder.decode(DesktopPayload.self, from: data).accounts
  let name = accounts[0].name
  let locale = Locale(identifier: "en_CA")
  for (text, sentence) in [
    ("buy 10 xeqt 35.10", "Buy 10 XEQT.TO at 35.10"), ("sell 5 nvda", "Sell 5 NVDA"), ("buy xeqt", "Buy XEQT.TO"),
    ("buy 10 xeqt @35 cad in \(name)", "Buy 10 XEQT.TO at 35 CAD in \(name)"),
    ("deposit 500 usd in \(name)", "Deposit 500 USD in \(name)"), ("withdraw 20", "Withdraw 20"),
    ("dividend 12.34 xeqt", "Dividend of 12.34 from XEQT.TO"), ("dividend xeqt", "Dividend from XEQT.TO"),
    ("interest 3 on 2026-11-05", "Interest of 3 on \(shownDay("2026-11-05", locale: locale))"), ("fee 10", "Fee of 10"),
    ("drip 0.5 xeqt 34", "Reinvest 0.5 XEQT.TO at 34"), ("deposit in \(name)", "Deposit in \(name)"),
  ] {
    let entries = TypedEntry.parse(text, accounts: accounts, symbols: ["XEQT.TO", "NVDA"], locale: locale)
    let said = entries.map { $0.sentence(accounts: accounts, locale: locale) }
    precondition(said == [sentence], "\(text): \(said)")
    // It can be typed again as it's said.
    let again = TypedEntry.parse(sentence, accounts: accounts, symbols: ["XEQT.TO", "NVDA"], locale: locale)
    let readable = ["Buy", "Sell", "Dividend", "Deposit", "Withdraw"].contains { sentence.hasPrefix($0) }
    precondition(!readable || again.map { $0.sentence(accounts: accounts, locale: locale) } == [sentence], sentence)
  }
  precondition(TypedEntry.parse("buy", accounts: [], symbols: []).map { $0.sentence(accounts: []) } == [nil])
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
  let figures = PerformanceFigures(report)
  precondition(figures.lines.worth.count == report.points.count && figures.measures.count == 4)
  if let statement = report.statement {
    let lines = statement.lines(report.baseCurrency, privacy: false)
    precondition(abs(lines.reduce(0) { $0 + $1.amount } - statement.value) < 0.005)
  }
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
  try checkHoldings(full)
  try checkToday(full)
  try checkTypedEntries(full)
  try checkForms(full)
  try checkPalette(full)
  checkTheme()
  checkDates()
  checkValueLine()
  try checkPerformanceFigures()
}
