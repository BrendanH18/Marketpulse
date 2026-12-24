import Foundation

/// One immutable save intent. An uncertain attempt always retries these exact arguments and ID.
struct TransactionSaveRequest {
  let id: String
  let arguments: [String]
  var statusArguments: [String] { ["desktop", "transaction-status", id] }

  /// `commandWords` is how many leading arguments name the command (2 for `asset fixed`): the
  /// request ID goes right after them.
  init(arguments: [String], id: String = UUID().uuidString, commandWords: Int = 1) {
    self.id = id
    self.arguments = Array(arguments.prefix(commandWords)) + ["--request-id", id] + arguments.dropFirst(commandWords)
  }

  func submit(using run: ([String]) async throws -> Data) async -> TransactionSaveResult {
    do {
      _ = try await run(arguments)
      return .recorded
    } catch {
      let failure = error.localizedDescription
      do {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(TransactionSaveStatus.self, from: await run(statusArguments))
        if status.recorded && status.transactionId != nil { return .recovered }
        if !status.recorded && status.transactionId == nil { return .notRecorded(failure) }
      } catch {
        // A failed/malformed receipt check is an unknown outcome, never permission to create a new request.
      }
      return .unknown(
        String(
          localized:
            "\(failure)\nCouldn't confirm whether this transaction was saved. Retry save to check the same request safely."
        )
      )
    }
  }
}

enum TransactionSaveResult: Equatable {
  case recorded
  case recovered
  case notRecorded(String)
  case unknown(String)

  var privateError: String? {
    switch self {
    case .recorded, .recovered: return nil
    case .notRecorded: return Self.privateRejection
    case .unknown:
      return String(
        localized: "Couldn't confirm whether this transaction was saved. Retry save to check the same request safely.")
    }
  }

  static var privateRejection: String { String(localized: "Check the transaction details and try again.") }
}

private struct TransactionSaveStatus: Decodable {
  let recorded: Bool
  let transactionId: Int?
}

/// The transaction form's fields as typed, and the CLI command they become.
struct TransactionEntry {
  /// Every type the form records. The first four are the ones people record most, so the form shows them and
  /// keeps the others in a menu.
  static let types = [
    "BUY", "SELL", "DIVIDEND", "DEPOSIT", "WITHDRAWAL", "INTEREST", "FEE", "DRIP", "TRANSFER", "SPLIT", "ROC",
  ]
  static let usualTypes = Array(types.prefix(4))
  /// The ones it can also edit; the others can be deleted and recorded again. Of a transfer, only
  /// its market price, the price's currency and the FX rate (`editArguments`).
  static let editableTypes = ["BUY", "SELL", "DEPOSIT", "WITHDRAWAL", "DIVIDEND", "INTEREST", "FEE", "TRANSFER"]
  /// The types that can record the FX rate the broker charged (`TxnType.uses_fx_rate`).
  static let fxRateTypes = ["BUY", "SELL", "DRIP", "DEPOSIT", "WITHDRAWAL", "ROC", "ACB_INCREASE", "TRANSFER"]
  /// For lists and confirmations, where space is short. Display only: commands and
  /// comparisons use the type itself.
  static func label(_ type: String) -> String {
    switch type {
    case "BUY": return String(localized: "Buy")
    case "SELL": return String(localized: "Sell")
    case "DEPOSIT": return String(localized: "Deposit")
    case "WITHDRAWAL": return String(localized: "Withdrawal")
    case "DIVIDEND": return String(localized: "Dividend")
    case "INTEREST": return String(localized: "Interest")
    case "FEE": return String(localized: "Fee")
    case "DRIP": return String(localized: "DRIP")
    case "TRANSFER": return String(localized: "Transfer")
    case "SPLIT": return String(localized: "Split")
    case "ROC": return String(localized: "ROC")
    case "VALUATION": return String(localized: "Valuation")
    case "ACB_INCREASE": return String(localized: "ACB increase")
    default: return type.capitalized
    }
  }
  /// For a table with room for it: `label` without its abbreviations.
  static func words(_ type: String) -> String {
    switch type {
    case "DRIP": return String(localized: "Reinvested dividend")
    case "ROC": return String(localized: "Return of capital")
    case "ACB_INCREASE": return String(localized: "Cost base increase")
    default: return label(type)
    }
  }
  /// `words`, unless they're too long for a column, as some are in French.
  static func column(_ type: String) -> String {
    let words = words(type)
    return words.count > 20 ? label(type) : words
  }
  /// For the form's type picker.
  static func title(_ type: String) -> String {
    switch type {
    case "DRIP": return String(localized: "Reinvested dividend (DRIP)")
    case "TRANSFER": return String(localized: "Transfer in kind")
    case "SPLIT": return String(localized: "Stock split")
    default: return words(type)
    }
  }

  var type = "BUY"
  /// Account id; for a transfer, the account the shares leave.
  var account = ""
  /// Transfer destination account id.
  var target = ""
  /// `yyyy-MM-dd`
  var date = ""
  var symbol = ""
  var quantity = ""
  var price = ""
  var amount = ""
  var fees = "0"
  var currency = ""
  /// The FX rate the broker charged, in CAD per unit of `currency`; blank for none.
  var fxRate = ""
  var note = ""
  /// A split of `splitNew` shares for every `splitOld`: 2 and 1 for a 2-for-1, 1 and 10 for a consolidation.
  var splitNew = "2"
  var splitOld = "1"
  /// A transfer between a registered and a non-registered account: tax needs its market value.
  var priceRequired = false
  /// The FX rate stored on the entry being edited, and the currency it converts.
  var recordedFxRate: Double? = nil
  var recordedCurrency = ""

  var trade: Bool { type == "BUY" || type == "SELL" }
  var needsSymbol: Bool { !["DEPOSIT", "WITHDRAWAL", "INTEREST", "FEE"].contains(type) }
  /// Splits move no money, so they have no currency.
  var usesCurrency: Bool { type != "SPLIT" }
  var symbolCode: String { symbol.trimmingCharacters(in: .whitespaces).uppercased() }
  var currencyCode: String { CurrencyInput.normalize(currency) }
  var usesFxRate: Bool { Self.fxRateTypes.contains(type) }
  /// An entry in CAD has nothing to convert, so it can't have a rate. A blank currency may be
  /// another one (a US listing), so the field shows until the currency reads CAD.
  var showsFxRate: Bool { usesFxRate && currencyCode != "CAD" }
  /// The FX rate to send, or nil when the field is hidden or blank.
  func fxRateArgument(locale: Locale = .current) -> String? {
    guard showsFxRate, !fxRate.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    return NumberInput.cli(fxRate, locale: locale)
  }
  func ratio(locale: Locale = .current) -> Double? {
    guard let new = NumberInput.parse(splitNew, locale: locale), let old = NumberInput.parse(splitOld, locale: locale),
      new > 0, old > 0
    else { return nil }
    return new / old
  }

  /// A part of the form, in the order they're filled in.
  enum Field: CaseIterable { case account, target, symbol, quantity, price, fees, ratio, amount, currency, fxRate }

  func isValid(locale: Locale = .current) -> Bool { problems(locale: locale).isEmpty }

  /// What has to change before the entry can be saved, by the field it's about.
  func problems(locale: Locale = .current) -> [Field: String] {
    func positive(_ value: String) -> Bool { (NumberInput.parse(value, locale: locale) ?? 0) > 0 }
    func nonnegative(_ value: String) -> Bool { (NumberInput.parse(value, locale: locale) ?? -1) >= 0 }
    var problems: [Field: String] = [:]
    if account.isEmpty { problems[.account] = String(localized: "Choose an account for this transaction.") }
    if type == "TRANSFER" && (target.isEmpty || target == account) {
      problems[.target] = String(localized: "Choose a different account to receive the shares.")
    }
    if needsSymbol && symbolCode.isEmpty { problems[.symbol] = String(localized: "Enter the asset symbol.") }
    if usesCurrency && !currencyCode.isEmpty && !CurrencyInput.isValid(currencyCode) {
      problems[.currency] = String(localized: "Enter a three-letter currency code or leave it blank.")
    }
    problems[.fxRate] = fxRateMessage(locale: locale)
    switch type {
    case "BUY", "SELL", "DRIP", "TRANSFER":
      if !positive(quantity) { problems[.quantity] = String(localized: "Enter a quantity greater than zero.") }
      if type == "TRANSFER" && priceRequired {
        if !positive(price) { problems[.price] = String(localized: "Enter a price greater than zero.") }
      } else if !(type == "TRANSFER" && price.trimmingCharacters(in: .whitespaces).isEmpty) && !nonnegative(price) {
        problems[.price] = String(localized: "Enter a price of zero or more.")
      }
      if trade && !nonnegative(fees) { problems[.fees] = String(localized: "Enter fees of zero or more.") }
    case "SPLIT":
      if (ratio(locale: locale) ?? 1) == 1 {
        problems[.ratio] = String(localized: "Enter two different, positive share counts.")
      }
    default:
      if !positive(amount) { problems[.amount] = String(localized: "Enter an amount greater than zero.") }
    }
    return problems
  }

  /// Why the FX rate can't be saved as typed, as the engine would refuse it, or nil.
  private func fxRateMessage(locale: Locale) -> String? {
    guard showsFxRate, !fxRate.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    guard let rate = NumberInput.parse(fxRate, locale: locale), rate > 0 else {
      return EngineMessage.fxRateNotPositive
    }
    // The rate is per unit of the entry's currency, so the form needs to know which one that is.
    if currencyCode.isEmpty {
      return String(localized: "Enter the currency this exchange rate converts, or clear the rate.")
    }
    // `txn edit` would refuse a recorded rate carried to another currency (fx_rate_currency_changed),
    // in English: say so here, before saving.
    let original = CurrencyInput.normalize(recordedCurrency)
    if rate == recordedFxRate && !original.isEmpty && original != currencyCode {
      return EngineMessage.fxRateCurrencyChanged(from: original, to: currencyCode)
    }
    return nil
  }

  /// The command that records this entry. User text and numbers go after `--`.
  func arguments(locale: Locale = .current) -> [String] {
    func number(_ value: String) -> String { NumberInput.cli(value, locale: locale) }
    let common = ["--date", date, "--note", note]
    // Blank lets the CLI infer the listing currency, so a USD stock in a CAD account stays USD.
    let currency = currencyCode.isEmpty || !usesCurrency ? [] : ["--currency", currencyCode]
    let rate: [String] = fxRateArgument(locale: locale).map { ["--fx-rate", $0] } ?? []
    switch type {
    case "TRANSFER":
      let price = self.price.trimmingCharacters(in: .whitespaces).isEmpty ? [] : ["--price", number(self.price)]
      return ["transfer", "--from", account, "--to", target] + common + price + currency + rate
        + ["--", symbolCode, number(quantity)]
    case "SPLIT":
      return ["split", "--account", account] + common + [
        "--", symbolCode, ratio(locale: locale).map { String($0) } ?? "",
      ]
    case "DRIP":
      return ["drip", "--account", account] + common + currency + rate
        + ["--", symbolCode, number(quantity), number(price)]
    case "ROC":
      return ["roc", "--account", account] + common + currency + rate + ["--", symbolCode, number(amount)]
    default:
      let command = [
        "BUY": "buy", "SELL": "sell", "DEPOSIT": "deposit", "WITHDRAWAL": "withdraw",
        "DIVIDEND": "dividend", "INTEREST": "interest", "FEE": "fee",
      ][type]!
      let fees = trade ? ["--fees", number(self.fees)] : []
      // The security that paid it, if any.
      let payer = type == "INTEREST" && !symbolCode.isEmpty ? ["--symbol", symbolCode] : []
      let values = (needsSymbol ? [symbolCode] : []) + (trade ? [quantity, price] : [amount]).map(number)
      return [command, "--account", account] + common + fees + payer + currency + rate + ["--"] + values
    }
  }

  /// `txn edit` for an editable type, with every field the form shows, so the stored entry ends up
  /// exactly as the form reads. A blank currency is sent too: the CLI then works it out as for a new entry.
  /// So is a blank or hidden FX rate when the entry has one recorded, which removes it. With neither a
  /// rate typed nor one recorded, `--fx-rate` is left out, so an engine older than the option still edits.
  /// A transfer sends only its price, currency and rate; a blank price stores none (0), as `transfer` does.
  func editArguments(id: Int, revision: [String], locale: Locale = .current) -> [String] {
    func number(_ value: String) -> String { NumberInput.cli(value, locale: locale) }
    let rate = fxRateArgument(locale: locale)
    let fxRate = usesFxRate && (rate != nil || recordedFxRate != nil) ? ["--fx-rate", rate ?? ""] : []
    if type == "TRANSFER" {
      let price = self.price.trimmingCharacters(in: .whitespaces).isEmpty ? "0" : self.price
      return ["txn", "edit", "--price", number(price), "--currency", currencyCode] + fxRate + revision
        + ["--", String(id)]
    }
    var options =
      ["txn", "edit", "--account", account, "--date", date, "--currency", currencyCode, "--note", note] + fxRate
    if needsSymbol { options += ["--symbol", symbolCode] }
    if trade {
      options += ["--quantity", number(quantity), "--price", number(price), "--fees", number(fees)]
    } else {
      options += ["--amount", number(amount)]
    }
    return options + revision + ["--", String(id)]
  }
}

/// The asset forms (`marketpulse asset fixed|manual|value`) as typed, and the command they become.
struct AssetEntry {
  /// A GIC or bond valued by accrual; an asset valued by hand; a new valuation of one.
  static let kinds = ["FIXED", "MANUAL", "VALUE"]
  /// As `marketpulse asset fixed --compounding` accepts them.
  static let compoundings = ["annual", "semiannual", "quarterly", "monthly", "simple"]
  /// A compounding as the app shows it; the CLI gets the value itself.
  static func compoundingLabel(_ compounding: String) -> String {
    switch compounding {
    case "annual": return String(localized: "annual")
    case "semiannual": return String(localized: "semiannual")
    case "quarterly": return String(localized: "quarterly")
    case "monthly": return String(localized: "monthly")
    case "simple": return String(localized: "simple")
    default: return compounding
    }
  }
  /// `asset fixed`, `asset manual`, `asset value`: the request ID goes after both words.
  static let commandWords = 2

  var kind = "FIXED"
  /// Account id; not used for a valuation, which applies to the asset wherever it's held.
  var account = ""
  var symbol = ""
  var name = ""
  /// The principal (FIXED), the value (MANUAL), or the new value (VALUE).
  var value = ""
  /// Annual rate in percent.
  var rate = ""
  /// `yyyy-MM-dd`: the start (FIXED), acquisition (MANUAL) or valuation (VALUE) date.
  var date = ""
  /// `yyyy-MM-dd`, FIXED only.
  var maturity = ""
  var compounding = "annual"
  /// An `AssetClassOption` key, MANUAL only.
  var assetClass = "real_estate"
  /// Blank uses the account's currency. Not used for a valuation, which is in the holding's.
  var currency = ""

  var symbolCode: String { symbol.trimmingCharacters(in: .whitespaces).uppercased() }
  var currencyCode: String { CurrencyInput.normalize(currency) }
  var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

  func isValid(locale: Locale = .current) -> Bool {
    guard !symbolCode.isEmpty, let amount = NumberInput.parse(value, locale: locale) else { return false }
    switch kind {
    // Something can become worthless; what's bought costs something.
    case "VALUE": return amount >= 0
    case _ where amount <= 0: return false
    case "FIXED":
      guard let rate = NumberInput.parse(rate, locale: locale), rate >= 0 else { return false }
      return !account.isEmpty && validCurrency && AssetEntry.compoundings.contains(compounding)
        && !maturity.isEmpty && maturity > date
    default:
      return !account.isEmpty && validCurrency && AssetClassOption.all.contains { $0.key == assetClass }
    }
  }

  private var validCurrency: Bool { currencyCode.isEmpty || CurrencyInput.isValid(currencyCode) }

  /// The command that records this entry. User text and numbers go after `--`.
  func arguments(locale: Locale = .current) -> [String] {
    func number(_ value: String) -> String { NumberInput.cli(value, locale: locale) }
    let currency = currencyCode.isEmpty ? [] : ["--currency", currencyCode]
    switch kind {
    case "VALUE":
      return ["asset", "value", "--date", date, "--", symbolCode, number(value)]
    case "FIXED":
      return [
        "asset", "fixed", "--account", account, "--start", date, "--maturity", maturity, "--rate", number(rate),
        "--compounding", compounding, "--name", trimmedName,
      ] + currency + ["--", symbolCode, number(value)]
    default:
      return ["asset", "manual", "--account", account, "--date", date, "--class", assetClass, "--name", trimmedName]
        + currency + ["--", symbolCode, number(value)]
    }
  }
}

/// An asset class, as `marketpulse allocation --target` and `asset classify` name it.
struct AssetClassOption: Identifiable, Equatable {
  var id: String { key }
  let key: String
  /// The engine's English label (`AssetClass.label`), which positions report as their class:
  /// compare with this one, and show `localizedLabel`.
  let label: String
  /// `label` in the user's language.
  var localizedLabel: String { Loc.backend(label) }
  /// In place of a target. Its own key: French agrees with what there's none of.
  static var noTarget: String { String(localized: "None (target)", defaultValue: "None") }
  /// Python's `AssetClass`, in its order; scripts/check_native_bridge.py checks they match.
  static let all = [
    AssetClassOption(key: "equity", label: "Equity"),
    AssetClassOption(key: "etf", label: "ETF"),
    AssetClassOption(key: "fund", label: "Fund"),
    AssetClassOption(key: "crypto", label: "Crypto"),
    AssetClassOption(key: "fixed_income", label: "Fixed Income"),
    AssetClassOption(key: "cash", label: "Cash"),
    AssetClassOption(key: "real_estate", label: "Real Estate"),
    AssetClassOption(key: "commodity", label: "Commodity"),
    AssetClassOption(key: "alternative", label: "Alternative"),
    AssetClassOption(key: "other", label: "Other"),
  ]

  /// A class in the user's language. `engine` is the English to translate for a key the app doesn't know.
  static func localizedLabel(_ key: String, engine: String? = nil) -> String {
    all.first { $0.key == key }?.localizedLabel ?? Loc.backend(engine ?? key)
  }
}

/// The targets form: a percentage per asset class as typed, blank for none.
struct TargetsEntry {
  var weights: [String: String] = [:]

  func percent(_ key: String, locale: Locale = .current) -> Double? {
    NumberInput.parse(weights[key] ?? "", locale: locale)
  }
  func total(locale: Locale = .current) -> Double {
    AssetClassOption.all.compactMap { percent($0.key, locale: locale) }.reduce(0, +)
  }

  /// Each entry blank or 0–100, and no more than 100% in all (the CLI's own limit).
  func isValid(locale: Locale = .current) -> Bool {
    for option in AssetClassOption.all {
      let text = (weights[option.key] ?? "").trimmingCharacters(in: .whitespaces)
      if text.isEmpty { continue }
      guard let value = NumberInput.parse(text, locale: locale), (0...100).contains(value) else { return false }
    }
    return total(locale: locale) <= 100.0001
  }

  /// Replaces every saved target with these, without pricing holdings. Zero and blank mean none.
  func arguments(locale: Locale = .current) -> [String] {
    ["allocation", "--quiet", "--clear-targets"]
      + AssetClassOption.all.flatMap { option -> [String] in
        guard let value = percent(option.key, locale: locale), value > 0 else { return [] }
        return ["--target", "\(option.key)=\(value)"]
      }
  }
}

/// Versioned `marketpulse desktop snapshot`; separate from the stable status API.
/// A listing that shares another's ACB pool (`marketpulse tax link`). Tax reads its settings,
/// such as whether it's T1135 foreign property, from the pool symbol.
struct IdenticalLink: Decodable, Hashable {
  let symbol: String
  let pool: String
  /// The symbol whose tax settings apply to `symbol`: its pool when it's linked, else itself.
  static func pool(of symbol: String, in links: [IdenticalLink]?) -> String {
    links?.first { $0.symbol == symbol }?.pool ?? symbol
  }
}

struct DesktopPayload: Decodable {
  let version: Int
  let demo: Bool
  /// Read with the prices already saved (`--cached`), so a refresh has yet to bring new ones.
  /// Absent from older engines.
  let cached: Bool?
  var status: StatusPayload
  /// Saved order, including symbols without quotes. Absent from older engines.
  let watchlistSymbols: [String]?
  let accounts: [DesktopAccount]
  /// Only Settings › Data lists these, to unarchive them. Absent from older engines.
  let archivedAccounts: [ArchivedAccount]?
  let positions: [DesktopPosition]
  /// Every symbol recorded in an active account, held ones first. Absent from older engines, like the
  /// five after it.
  let securities: [DesktopSecurity]?
  /// Income that belongs to no symbol in `securities`.
  let incomeOther: [DesktopIncomeOther]?
  /// Each cash balance, by account and currency.
  let cash: [DesktopCash]?
  /// What the user should look at, worst first.
  let attention: [AttentionItem]?
  /// Money put in and taken out, per day. nil too when it can't be trusted: a flow has no exchange
  /// rate, or an account whose cash isn't tracked has deposits or withdrawals.
  let flows: [LedgerFlow]?
  /// Where the saved values and the ledger's dates differ (`MoneyMoved`). nil when that can't be told, and
  /// from older engines.
  let lateFlows: [LedgerFlow]?
  /// Newest first. Entries the app already holds aren't decoded again (LedgerSnapshot.swift).
  @KnownActivity var activity: [DesktopTransaction]
  /// The engine left `activity` out, because the ledger is still at the `--known-revision` it was
  /// given. Absent from engines older than that option.
  let activityUnchanged: Bool?
  let allocation: [AllocationBucket]
  /// Asset-class targets, and how far the portfolio is from them (empty without targets).
  /// Absent from older engines.
  let targets: [AllocationTarget]?
  let rebalance: [RebalanceRow]?
  /// Saved asset details: GICs and bonds, assets valued by hand, and class overrides.
  /// Absent from older engines.
  let assets: [DesktopAsset]?
  /// Listings linked into one ACB pool (`marketpulse tax link`). Absent from older engines.
  let identicalProperty: [IdenticalLink]?
  let incomeMonths: [HistoryPoint]
  let room: [ContributionRoom]
  let alerts: [DesktopAlert]
  let automation: AutomationReport
  /// Recent automation runs and their totals (AutomationModels.swift). Absent from older engines.
  let automationHistory: AutomationHistory?
  /// Where quotes come from: the primary provider, then the fallback when one is configured.
  /// Absent from older engines and may be absent from the demo.
  let providers: [QuoteProvider]?
  /// Absent from older engines (e.g. an old CLI behind MARKETPULSE_CLI).
  let backend: BackendInfo?
  /// Absent from older engines.
  let storage: StorageInfo?
  /// Absent from older engines; the Settings window then edits only the app's own preferences.
  let settings: SettingsInfo?
  /// Changes whenever anything a tax report reads does, archived accounts' entries included.
  /// Absent from older engines.
  let ledgerRevision: String?
  let warnings: [String]
  /// `warnings` with a code for each, in the same order. Absent from older engines.
  let warningItems: [DesktopWarning]?

  /// Legacy snapshots may have asset definitions but no quote source. With neither field,
  /// a listed market mover is still identifiable as publicly priced.
  func masksPrice(of position: DesktopPosition) -> Bool {
    guard status.privacy, position.price != nil else { return false }
    if let source = position.quoteSource { return source.isEmpty }
    if let assets { return assets.first { $0.symbol == position.symbol }.map { $0.kind != "market" } ?? false }
    return !position.stale && !status.movers.contains { $0.symbol == position.symbol }
  }

  /// `warnings` in the user's language: worded from each one's code, else the English.
  var localizedWarnings: [String] {
    if status.privacy && !warnings.isEmpty {
      return [String(localized: "Ledger warning details are hidden in privacy mode.")]
    }
    return localizedWarnings()
  }

  func localizedWarnings(locale: Locale = .current) -> [String] {
    guard let items = warningItems, items.count == warnings.count else { return warnings }
    return items.map { $0.localized(locale: locale) }
  }

  /// Nobody has used this ledger yet, so the app offers its welcome. Older engines don't
  /// report archived accounts, so fall back to what the window can see.
  var ledgerEmpty: Bool { storage?.empty ?? (accounts.isEmpty && activity.isEmpty) }

  /// The primary provider's name, or nil when the engine doesn't report providers.
  var primaryProvider: String? { providers?.first { $0.primary }?.name }

  /// A provider's display name: from the status list, else the providers the engine offers.
  func providerLabel(_ name: String) -> String {
    providers?.first { $0.name == name }?.label
      ?? settings?.quoteProvidersAvailable?.first { $0.name == name }?.label ?? name
  }
}

/// One quote provider and how its last refresh went.
struct QuoteProvider: Decodable, Identifiable {
  var id: String { name }
  let name: String
  let label: String
  /// "primary" or "fallback".
  let role: String
  /// For a fallback, whether its API key is set. The primary needs no key.
  let configured: Bool
  /// nil when it hasn't been tried yet.
  let ok: Bool?
  /// Local ISO times, e.g. "2026-11-05T14:02:11".
  let lastAttempt: String?
  let lastSuccess: String?
  /// A short reason for the last failure. Never contains the API key.
  let lastError: String?
  /// Quotes it served in the last refresh.
  let quotes: Int

  var primary: Bool { role == "primary" }
  var lastSuccessDate: Date? { lastSuccess.flatMap(BridgeDate.parse) }
  var lastAttemptDate: Date? { lastAttempt.flatMap(BridgeDate.parse) }

  enum Health: Equatable {
    case ok, failing, notTried, notConfigured
    var label: String {
      switch self {
      case .ok: return String(localized: "OK")
      case .failing: return String(localized: "Failing")
      case .notTried: return String(localized: "Not tried")
      case .notConfigured: return String(localized: "No key")
      }
    }
  }

  var health: Health {
    if !configured { return .notConfigured }
    switch ok {
    case true?: return .ok
    case false?: return .failing
    case nil: return .notTried
    }
  }

  private enum CodingKeys: String, CodingKey {
    case name, label, role, configured, ok, lastAttempt, lastSuccess, lastError, quotes
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    label = try c.decodeIfPresent(String.self, forKey: .label) ?? name
    role = try c.decodeIfPresent(String.self, forKey: .role) ?? "primary"
    configured = try c.decodeIfPresent(Bool.self, forKey: .configured) ?? true
    ok = try c.decodeIfPresent(Bool.self, forKey: .ok)
    lastAttempt = try c.decodeIfPresent(String.self, forKey: .lastAttempt)
    lastSuccess = try c.decodeIfPresent(String.self, forKey: .lastSuccess)
    lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
    quotes = try c.decodeIfPresent(Int.self, forKey: .quotes) ?? 0
  }
}

/// A fallback quote provider the engine can use once the user gives it an API key.
struct QuoteProviderOption: Decodable, Identifiable, Hashable {
  var id: String { name }
  let name: String
  let label: String
  /// Where to get a key. Absent or empty when there's nothing to link to.
  let signupUrl: String?

  var signup: URL? {
    guard let signupUrl, let url = URL(string: signupUrl), url.scheme == "https" else { return nil }
    return url
  }
}

/// Times the engine writes: local ISO times without a zone ("2026-11-05T14:02:11"), with or
/// without fractional seconds, or full ISO 8601 with an offset.
enum BridgeDate {
  static func parse(_ raw: String) -> Date? {
    let text = raw.trimmingCharacters(in: .whitespaces)
    // The engine writes its own times without a zone, and Automation shows one per run and backup:
    // reading the numbers takes a fraction of what a date formatter does.
    if let date = local(text) { return date }
    guard !text.isEmpty else { return nil }
    lock.lock()
    defer { lock.unlock() }
    return isoFormatters.lazy.compactMap { $0.date(from: text) }.first
  }

  /// For the times with a zone. Making a formatter takes far longer than using one.
  private static let isoFormatters: [ISO8601DateFormatter] = {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions.insert(.withFractionalSeconds)
    return [ISO8601DateFormatter(), fractional]
  }()
  private static let lock = NSLock()

  /// "2026-11-05T14:02:11", with or without a fraction of a second, or with a space for the T.
  private static func local(_ text: String) -> Date? {
    let characters = Array(text.utf8)
    guard characters.count >= 19, characters[10] == UInt8(ascii: "T") || characters[10] == UInt8(ascii: " "),
      characters[13] == UInt8(ascii: ":"), characters[16] == UInt8(ascii: ":"),
      let hour = LedgerDate.number(characters[11..<13]), hour < 24,
      let minute = LedgerDate.number(characters[14..<16]), minute < 60,
      let second = LedgerDate.number(characters[17..<19]), second < 60,
      var parts = LedgerDate.components(characters[..<10])
    else { return nil }
    if characters.count > 19 {
      let fraction = characters[20...]
      guard characters[19] == UInt8(ascii: "."), fraction.count <= 9, let digits = LedgerDate.number(fraction)
      else { return nil }
      parts.nanosecond = (fraction.count..<9).reduce(digits) { value, _ in value * 10 }
    }
    (parts.hour, parts.minute, parts.second) = (hour, minute, second)
    return LedgerDate.calendar.date(from: parts)
  }

  /// "5 minutes ago", for labels VoiceOver reads too.
  static func relative(_ date: Date, now: Date = .now) -> String {
    // A refresh moments ago (or a clock a little ahead) reads as "now", never "in 2 seconds".
    if abs(date.timeIntervalSince(now)) < 60 { return String(localized: "just now") }
    return min(date, now).formatted(.relative(presentation: .named, unitsStyle: .wide))
  }

  /// "Dec 20 at 7:56 PM", with its year when that isn't this one, like `shownDay`.
  static func shown(_ date: Date) -> String {
    let time = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
    return date.formatted(Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? time : time.year())
  }

  /// "Today at 7:56 PM", "Yesterday at 7:56 PM", or `shown`: for a table's rows.
  static func row(_ date: Date) -> String {
    let recent = Calendar.current.isDateInToday(date) || Calendar.current.isDateInYesterday(date)
    return recent ? recentFormatter.string(from: date).startingALine : shown(date)
  }

  private static let recentFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter
  }()
}

/// The engine that produced the payload.
struct BackendInfo: Decodable {
  let version: String
  let python: String
}

/// Where the engine keeps the ledger. `dataDir` is nil in the demo, whose folder is temporary.
struct StorageInfo: Decodable {
  let dataDir: String?
  /// No accounts at all, archived ones included.
  let empty: Bool
  /// Where backups are kept. Absent from older engines; nil in the demo.
  let backupDir: String?
  /// Backups the app can restore, newest first. Absent from older engines; empty in the demo.
  let backups: [BackupInfo]?
  /// Saved asset/watchlist/alert/target data; combine with ledgerRevision before a restore.
  let restoreRevision: String?
}

/// The engine configuration the Settings window edits with `marketpulse config set`.
struct SettingsInfo: Decodable, Hashable {
  let baseCurrency: String
  var privacy: Bool
  /// As written in the config: a name, id or account type. Empty for none.
  let defaultAccount: String
  /// The active account `defaultAccount` picks, if any.
  let defaultAccountId: Int?
  let menubarDisplay: String
  let menubarSymbol: String
  /// nil in the demo, whose settings are its own.
  let configPath: String?
  /// The fallback quote provider's name, "" for none. Absent from older engines.
  let quoteProvider: String?
  /// Whether its API key is saved. The key itself is never sent to the app.
  let quoteProviderKeySet: Bool?
  /// Fallback providers the engine supports. Absent from older engines.
  let quoteProvidersAvailable: [QuoteProviderOption]?
}

/// One file in the backups folder (`marketpulse backup list`).
struct BackupInfo: Decodable, Identifiable, Equatable {
  var id: String { name }
  let name: String
  /// daily, import, manual, pre-restore, or pre-vN (before a schema upgrade).
  let reason: String
  /// Local time from the file name, e.g. "2026-01-02T09:00:00".
  let takenAt: String?
  let size: Int

  var date: Date? { takenAt.flatMap(BridgeDate.parse) }

  var when: String { date.map(BridgeDate.shown) ?? name }

  /// How the app names each reason, in English; `desktop.BACKUP_REASON_LABELS` matches it
  /// (scripts/check_native_bridge.py checks), so Backend.strings translates them. "pre-v"
  /// stands for every schema upgrade (pre-v2, pre-v3, …).
  static let reasonLabels = [
    "daily": "Daily backup",
    "import": "Before an import",
    "manual": "Backed up by you",
    "pre-restore": "Before a restore",
    "pre-v": "Before an upgrade",
  ]

  var reasonLabel: String {
    let key = reason.hasPrefix("pre-v") ? "pre-v" : reason
    return BackupInfo.reasonLabels[key].map(Loc.backend) ?? reason
  }
}

/// The two ledgers in a `desktop restore-preview` comparison.
struct RestorePreview: Decodable {
  struct LedgerSummary: Decodable {
    let accounts: Int
    let transactions: Int
    let latestDate: String?
  }

  let version: Int
  let current: LedgerSummary
  let backup: LedgerSummary
  let fingerprint: String

  static func decode(_ data: Data) throws -> RestorePreview {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let preview = try decoder.decode(RestorePreview.self, from: data)
    guard preview.version == 1 else {
      throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unsupported restore preview version."))
    }
    return preview
  }
}

struct DesktopAccount: Decodable, Identifiable, Hashable {
  /// Every type `marketpulse accounts add --type` accepts.
  static let types = [
    "TFSA", "RRSP", "FHSA", "RESP", "LIRA", "RRIF", "NONREG", "MARGIN", "CRYPTO", "CASH", "OTHER",
  ]
  /// An account type as the app shows it (CELI, REER… in French). Display only: the CLI and
  /// comparisons use the type itself.
  static func typeLabel(_ type: String) -> String {
    switch type {
    case "TFSA": return String(localized: "TFSA")
    case "RRSP": return String(localized: "RRSP")
    case "FHSA": return String(localized: "FHSA")
    case "RESP": return String(localized: "RESP")
    case "LIRA": return String(localized: "LIRA")
    case "RRIF": return String(localized: "RRIF")
    case "NONREG": return String(localized: "Non-registered")
    case "MARGIN": return String(localized: "Margin")
    case "CRYPTO": return String(localized: "Crypto")
    case "CASH": return String(localized: "Cash")
    case "OTHER": return String(localized: "Other")
    default: return type
    }
  }
  let id: Int
  let name: String
  let type: String
  let currency: String
  let institution: String
  let trackCash: Bool
  /// Tax-sheltered (TFSA, RRSP, …). Absent from older engines.
  let registered: Bool?
  /// Sent back with an edit or archive, which the engine refuses if the account changed since.
  /// Absent from older engines.
  let revision: String?
  /// Book currencies by symbol after the last shares were sold or transferred out. Absent from older engines.
  let closedCurrencies: [String: String]?
  /// What it's worth, today's change, the unrealized gain and the cash, in the base currency. nil when a
  /// price or an exchange rate is missing, and from older engines.
  let value: Double?
  let dayChange: Double?
  let gain: Double?
  let gainPct: Double?
  let cash: Double?
  /// What it holds is worth, without its cash.
  let holdings: Double?
  /// Percent of net worth.
  let weight: Double?
  /// `accounts edit` options that make the change apply only to the account as shown.
  var revisionArguments: [String] { revision.map { ["--revision", $0] } ?? [] }
}

/// An archived account: hidden everywhere, left out of totals, history kept.
struct ArchivedAccount: Decodable, Identifiable, Hashable {
  let id: Int
  let name: String
  let type: String
  /// As for `DesktopAccount`: unarchiving is refused if the account changed since.
  let revision: String?
  var revisionArguments: [String] { revision.map { ["--revision", $0] } ?? [] }
}

/// A price in the listing's own currency, as checked by price alerts.
struct ListingQuote: Decodable, Hashable {
  let price: Double
  let currency: String
}

struct DesktopPosition: Decodable, Identifiable, Hashable {
  let id: String
  let accountId: Int
  let account: String
  let symbol: String
  let name: String
  let assetClass: String
  let quantity: Double
  let price: Double?
  let currency: String
  /// Before conversion to the holding's currency. Absent from older engines.
  let listing: ListingQuote?
  let value: Double?
  let book: Double?
  let gain: Double?
  let gainPct: Double?
  let dayChangePct: Double?
  let weight: Double
  let stale: Bool
  /// The provider that priced it, "" for GICs, bonds and assets valued by hand.
  /// Absent from older engines.
  let quoteSource: String?
  /// How old the quote was when the snapshot was built. Absent from older engines.
  var quoteAgeSeconds: Double?
  /// Per unit, in `currency`. Absent from older engines, like the three after it.
  let averageCost: Double?
  /// In the base currency.
  let dayChange: Double?
  /// The day it reached this account: a GIC or a bond accrues from then.
  let firstDate: String?
  /// The day the current holding was bought, in whichever account. Absent from older engines.
  let heldSince: String?
  /// market, fixed_income, manual or cash.
  let kind: String?
  /// `assetClass` (the engine's English label) in the user's language.
  var localizedAssetClass: String { Loc.backend(assetClass) }
}

struct DesktopTransaction: Decodable, Identifiable, Hashable {
  let id: Int
  let accountId: Int
  let date: String
  let type: String
  let symbol: String
  let quantity: Double
  let price: Double
  let amount: Double
  let fees: Double
  let currency: String
  let note: String
  let ratio: Double
  /// The FX rate the broker charged (CAD per unit of `currency`), if one was recorded.
  /// Absent from older engines.
  let fxRate: Double?
  /// The recorded FX rate as the app shows it ("1.3610 CAD per USD"), or nil without one.
  var fxRateLabel: String? {
    guard let fxRate else { return nil }
    let rate = fxRate.formatted(.number.precision(.fractionLength(4...max(6, Format.places(fxRate)))))
    return String(localized: "\(rate) CAD per \(currency)")
  }
  /// Unsigned headline value, computed by the Python ledger (`Transaction.gross_value`).
  let value: Double
  /// +1 money into the account, -1 money out, 0 for share-only entries (DRIP, split, transfer).
  let direction: Int
  let targetAccount: String
  /// The account a transfer went to. An archived one is hidden everywhere, so it has no name.
  var shownTarget: String { targetAccount.isEmpty ? String(localized: "an archived account") : targetAccount }
  /// A transfer's destination account id.
  let targetAccountId: Int?
  /// On a first purchase, the currency of the next acquisition or "" if it was the only one.
  /// Absent on other entries and from older engines.
  let nextBookCurrency: String?
  /// Sent back with an edit or delete, which the engine refuses if the entry changed since.
  /// Absent from older engines.
  let revision: String?
  var signedValue: Double { direction < 0 ? -value : value }
  /// `txn edit` / `txn delete` options that make the change apply only to the entry as shown.
  var revisionArguments: [String] { revision.map { ["--revision", $0] } ?? [] }
}

struct AllocationBucket: Decodable, Identifiable, Hashable {
  var id: String { key }
  let key: String
  let label: String
  let value: Double
  let weight: Double
  /// `label` (the engine's English asset class) in the user's language.
  var localizedLabel: String { Loc.backend(label) }
}

struct AllocationTarget: Decodable, Identifiable, Hashable {
  var id: String { bucket }
  /// An `AssetClassOption` key.
  let bucket: String
  /// Percent of the portfolio.
  let weight: Double
}

/// One asset class against its target, as `marketpulse allocation` shows it.
struct RebalanceRow: Decodable, Identifiable, Hashable {
  var id: String { bucket }
  let bucket: String
  let label: String
  /// Base currency.
  let value: Double
  /// Percent of the portfolio now, and the target (0 for a class without one).
  let weight: Double
  let target: Double
  /// `weight - target`, in percentage points.
  let drift: Double
  /// Base currency to buy (+) or sell (−) to reach the target. A suggestion only.
  let delta: Double
  /// `label` (the engine's English asset class) in the user's language. Found by `bucket`,
  /// since the engine titles a target class it holds nothing of from its key ("Etf").
  var localizedLabel: String { AssetClassOption.localizedLabel(bucket, engine: label) }
}

/// A symbol's saved details (`marketpulse asset list`).
struct DesktopAsset: Decodable, Identifiable, Hashable {
  var id: String { symbol }
  let symbol: String
  /// fixed_income (valued by accrual), manual (valued by hand), market (a class override), or cash.
  let kind: String
  let name: String
  /// An `AssetClassOption` key, or nil for the class the market reports.
  let assetClass: String?
  let currency: String
  /// Fixed income: annual percent, compounding, and the `yyyy-MM-dd` it matures.
  let rate: Double
  let compounding: String
  let maturityDate: String
  /// Manual: the date of the valuation (or purchase) its value rests on.
  let valuedOn: String?
  /// Form T1135: true or false when set with `marketpulse asset foreign`, nil to decide by listing.
  let foreignProperty: Bool?

  var fixedIncome: Bool { kind == "fixed_income" }
  var manual: Bool { kind == "manual" }
}

/// Room CRA works out in Canadian dollars, whatever currency totals are shown in.
struct ContributionRoom: Decodable, Identifiable, Hashable {
  struct MissingRate: Decodable, Hashable {
    let date: String
    let currency: String
  }

  /// The types the app sets room for (`marketpulse accounts room`).
  static let types = ["TFSA", "RRSP", "FHSA"]
  /// The earliest year the form offers: FHSAs began in 2023 and TFSAs in 2009. RRSP room is
  /// entered from a recent notice of assessment, so the TFSA range is plenty.
  static func firstYear(_ type: String) -> Int { type == "FHSA" ? 2023 : 2009 }
  var id: String { accountType }
  let accountType: String
  /// The user entered `startingRoom` as CRA's figure on January 1 of this year.
  let asOfYear: Int
  let startingRoom: Double
  /// Unavailable when a required exchange rate or transfer price is missing.
  let remaining: Double?
  let missingFx: [MissingRate]?
  let missingTransferValues: Int?
  /// How `remaining` was worked out: starting room + new limits + withdrawals added back
  /// − contributions − forfeited. Absent from older engines.
  let contributions: Double?
  let newLimits: Double?
  let withdrawalsAddedBack: Double?
  /// FHSA room above the carry-forward or lifetime limits, which can't be used.
  let forfeited: Double?
}

/// Versioned `marketpulse desktop tax`: capital gains for every year, as `marketpulse tax`
/// reports them. Loaded only when the Tax workspace opens, because it needs historical FX rates.
struct TaxPayload: Decodable {
  let version: Int
  let demo: Bool
  let baseCurrency: String
  let inclusionRate: Double
  /// Newest year first; only years with a disposition.
  let years: [TaxYearReport]
  let issues: [TaxIssue]
  let room: [ContributionRoom]
  /// The "not tax advice" notes the workspace must show.
  let notes: [String]
  /// Specified foreign property cost for form T1135, newest year first. Absent from older engines.
  let foreignProperty: [ForeignPropertyYear]?
  /// What selling each taxable holding today would do, from today's quotes. nil from older
  /// engines, and when the engine couldn't build it (`planUnavailable`).
  let plan: TaxPlan?
  /// The engine tried to build `plan` and couldn't (offline with no cached price, say). Absent
  /// from older engines.
  let planUnavailable: Bool?
  /// `notes` in the user's language.
  var localizedNotes: [String] { notes.map(Loc.backend) }
}

/// The year-end tax-loss plan (`marketpulse tax plan`): what selling every unit of each
/// market-priced holding in taxable accounts today would report, in `base`. Records nothing.
struct TaxPlan: Decodable {
  /// The day it was worked out, "YYYY-MM-DD".
  let today: String
  /// The tax year a sale today settles in: next year once `lastSaleDay` has passed.
  let year: Int
  /// The last trade date that settles in `year`.
  let lastSaleDay: String
  /// The first day to buy back what's sold today without making its loss superficial.
  let buyBackDate: String
  let base: String
  /// `year`'s net capital gain so far. Sales missing an FX rate or a transfer price are left out;
  /// `realizedMissingFx` counts them, and the other two how many need each (absent from older engines).
  let realizedNetGain: Double
  let realizedMissingFx: Int
  let realizedMissingRate: Int?
  let realizedMissingPrice: Int?
  var realizedMissing: TaxMissingInput { TaxMissingInput(rates: realizedMissingRate, prices: realizedMissingPrice) }
  /// Largest loss first, unknown gains last.
  let sales: [PlannedSale]
}

/// Selling every unit of one holding (one ACB pool) in taxable accounts today.
struct PlannedSale: Decodable, Identifiable {
  var id: String { symbol }
  /// The ACB pool's symbol; `symbols` are the listings sold, more than one when they're linked.
  let symbol: String
  let symbols: [String]
  let quantity: Double
  /// nil when an exchange rate in the cost is missing.
  let acb: Double?
  /// nil without a price or today's exchange rate.
  let value: Double?
  /// `value` − `acb`; nil when either is unknown. Unknown, never zero.
  let gain: Double?
  /// The gain as it would be reported: a denied loss is added back.
  let allowedGain: Double?
  /// The part of the loss a sale today couldn't claim, because of a purchase in the last 30 days.
  let denied: Double
  /// With a denied loss: the first day a sale could claim all of it.
  let clearDate: String?
  /// Priced from a cached quote, so the figures may be out of date.
  let stale: Bool

  /// "XEQT.TO", or "VEQT.TO + VEQT.NE" for linked listings.
  var label: String { symbols.isEmpty ? symbol : symbols.joined(separator: " + ") }
}

/// One year of specified foreign property (`marketpulse tax foreign-property`): cost amounts (ACB)
/// in `currency`, always CAD, held in non-registered accounts. An estimate, not tax advice.
struct ForeignPropertyYear: Decodable, Identifiable {
  var id: Int { year }
  let year: Int
  /// December 31, or today for the year in progress.
  let asOf: String
  let currency: String
  /// not_required (at or under $100,000 all year), simplified (under $250,000 all year), or detailed.
  let status: String
  let required: Bool
  /// `status`, or "undetermined" when it is not_required but an FX rate is missing (optional for older payloads).
  let assessment: String?
  /// The highest end-of-day total, and the day it was first reached (nil when nothing was held).
  let maxCost: Double
  let maxCostDate: String?
  let yearEndCost: Double
  /// Gain (loss) on the year's dispositions of foreign property.
  let gain: Double
  /// An FX rate was missing, so some cost is left out and the totals may be too low.
  let incomplete: Bool
  let holdings: [ForeignPropertyHolding]
}

struct ForeignPropertyHolding: Decodable, Identifiable {
  var id: String { symbol }
  let symbol: String
  let maxCost: Double
  let maxCostDate: String?
  let yearEndCost: Double
  let gain: Double
  let dispositions: Int
  let incomplete: Bool
}

/// One calendar year. Totals leave out rows missing an FX rate or a transfer price (`missingFx`
/// counts them; `missingRate` and `missingPrice` how many need each, absent from older engines).
struct TaxYearReport: Decodable, Identifiable {
  var id: Int { year }
  let year: Int
  let proceeds: Double
  let acb: Double
  /// Losses that don't count this year: superficial, or moved into a registered account.
  let denied: Double
  /// Gains minus allowed losses.
  let netGain: Double
  /// `netGain` times the inclusion rate; 0 for a net loss.
  let taxable: Double
  let inclusionRate: Double
  let dispositions: Int
  let missingFx: Int
  let missingRate: Int?
  let missingPrice: Int?
  let superficial: Int
  let securities: [TaxSecurity]
  let rows: [TaxDisposition]
  var missing: TaxMissingInput { TaxMissingInput(rates: missingRate, prices: missingPrice) }
}

struct TaxSecurity: Decodable, Identifiable {
  var id: String { symbol }
  let symbol: String
  let dispositions: Int
  let quantity: Double
  let proceeds: Double
  let acb: Double
  let denied: Double
  let netGain: Double
  let missingFx: Int
  let missingRate: Int?
  let missingPrice: Int?
  var missing: TaxMissingInput { TaxMissingInput(rates: missingRate, prices: missingPrice) }
}

/// One taxable event, every amount in the base currency. Amounts are nil when an FX rate they
/// depend on is missing: unknown, never zero.
struct TaxDisposition: Decodable, Identifiable {
  let id: String
  let date: String
  let accountId: Int
  /// nil for an archived account, which the app never names.
  let account: String?
  let accountType: String?
  let archived: Bool
  let symbol: String
  let quantity: Double
  /// The security's trading currency, and its rate to the base currency on the day.
  let currency: String
  let fx: Double?
  /// sale, roc (return of capital beyond ACB), or deemed (moved in kind into a registered account).
  let kind: String
  let complete: Bool
  let proceeds: Double?
  let acb: Double?
  let gain: Double?
  let denied: Double?
  /// The gain as reported: a denied loss is added back.
  let allowedGain: Double?
  /// superficial, registered, or empty.
  let deniedReason: String
  let superficial: Bool
  /// Superficial-loss working: units bought 30 days either side, and held at the end of day +30.
  let acquiredInWindow: Double
  let heldAfterWindow: Double
  /// Day +30 hasn't come yet, so the denial can still change.
  let windowOpen: Bool
  /// Short tag, as in `marketpulse tax` ("superficial", "FX missing"…); empty for an ordinary sale.
  let note: String
  let transactionId: Int?
  /// Why an incomplete row has no amounts, and the transactions to fix, oldest first. Empty or
  /// false for a complete row; absent from older engines.
  let missingRate: Bool?
  let missingPrice: Bool?
  let missingSources: [TaxMissingSource]?

  var missing: TaxMissingInput {
    TaxMissingInput(rates: missingRate == true ? 1 : 0, prices: missingPrice == true ? 1 : 0)
  }
  var accountLabel: String { account ?? String(localized: "Archived account") }
  var kindLabel: String {
    switch kind {
    case "roc": return String(localized: "Return of capital above ACB")
    case "deemed": return String(localized: "Moved to a registered account")
    default: return String(localized: "Sale")
    }
  }
  /// `note` (a fixed English tag) in the user's language; empty for an ordinary sale.
  var localizedNote: String { note.isEmpty ? "" : Loc.backend(note) }
}

/// What excluded sales lack, from the engine's counts. An engine older than them only counts sales
/// missing an exchange rate, so no transfer-price count reads as that.
enum TaxMissingInput: Equatable {
  case rate, price, both

  init(rates: Int?, prices: Int?) {
    if (prices ?? 0) == 0 {
      self = .rate
    } else {
      self = (rates ?? 0) > 0 ? .both : .price
    }
  }

  var title: String {
    switch self {
    case .rate: return String(localized: "Missing an exchange rate")
    case .price: return String(localized: "Missing a transfer price")
    case .both: return String(localized: "Missing an exchange rate and a transfer price")
    }
  }
  var help: String {
    switch self {
    case .rate: return String(localized: "Missing an exchange rate; left out of the totals")
    case .price: return String(localized: "Missing a transfer price; left out of the totals")
    case .both: return String(localized: "Missing an exchange rate and a transfer price; left out of the totals")
    }
  }
  /// For VoiceOver, inside a row's label.
  var spoken: String {
    switch self {
    case .rate: return String(localized: "missing an exchange rate")
    case .price: return String(localized: "missing a transfer price")
    case .both: return String(localized: "missing an exchange rate and a transfer price")
    }
  }

  /// Why `count` sales are left out of a total: the year's, or the year-end plan's gain so far.
  /// Going online only fixes a missing rate, so only that one says to recalculate.
  func excluded(_ count: Int) -> String {
    switch (self, count == 1) {
    case (.rate, true):
      return String(
        localized:
          "1 sale is missing an exchange rate, so it's left out of these totals. Recalculate when you're online.")
    case (.rate, false):
      return String(
        localized:
          "\(count) sales are missing an exchange rate, so they're left out of these totals. Recalculate when you're online."
      )
    case (.price, true):
      return String(
        localized:
          "1 sale depends on a transfer with no unit price, so it's left out of these totals. Record the transfer's price to include it."
      )
    case (.price, false):
      return String(
        localized:
          "\(count) sales depend on a transfer with no unit price, so they're left out of these totals. Record the transfer's price to include them."
      )
    case (.both, true):
      return String(
        localized: "1 sale is missing an exchange rate and a transfer price, so it's left out of these totals.")
    case (.both, false):
      return String(
        localized:
          "\(count) sales are missing an exchange rate or a transfer price, so they're left out of these totals.")
    }
  }
}

/// A transaction whose missing exchange rate or transfer price leaves a sale out of the totals.
struct TaxMissingSource: Decodable {
  let transactionId: Int?
  let date: String
  let symbol: String
  /// The transaction's type, as `TxnType` has it ("TRANSFER", "BUY"…).
  let type: String
  let currency: String
  let needsRate: Bool
  let needsPrice: Bool

  /// "#12 · 2026-03-01 · Transfer XEQT.TO: needs a transfer price (CAD per unit)", with `day` the
  /// date as shown and `base` the report's currency.
  func line(day: String, base: String) -> String {
    let source = [transactionId.map { "#\($0)" }, day, "\(TransactionEntry.label(type)) \(symbol)"]
      .compactMap { $0 }.joined(separator: " · ")
    switch (needsPrice, needsRate) {
    case (true, true):
      return String(
        localized: "\(source): needs a transfer price (\(currency) per unit) and a \(currency)/\(base) exchange rate")
    case (true, false):
      return String(localized: "\(source): needs a transfer price (\(currency) per unit)")
    default:
      return String(localized: "\(source): needs a \(currency)/\(base) exchange rate")
    }
  }
}

/// `marketpulse desktop tax-csv`: what the export itself wrote, and the issues that may have
/// left sales out of the file. Not the loaded report's, which can be older.
struct TaxExportResult: Decodable {
  let exported: Int
  let issues: [TaxIssue]

  /// The confirmation: what was saved, and any issue that may have left a sale out.
  func message(year: Int, file: String, privacy: Bool = false, locale: Locale = .current) -> String {
    let year = String(year)  // a year, never "2,025"
    let saved =
      switch exported {
      case 0: String(localized: "\(file) has no sales from \(year)")
      case 1: String(localized: "Saved 1 sale from \(year) to \(file)")
      default: String(localized: "Saved \(exported) sales from \(year) to \(file)")
      }
    guard let issue = issues.first else { return saved }
    let doubt =
      if issues.count > 1 {
        String(localized: "\(issues.count) issues, listed under Needs attention, may leave sales out of it.")
      } else if privacy {
        String(localized: "1 issue may leave sales out of it. Details are hidden in privacy mode.")
      } else {
        String(
          localized:
            "1 issue may leave sales out of it: \(shownDay(issue.date, locale: locale)) \(issue.localizedMessage(locale: locale))"
        )
      }
    return "\(saved). \(doubt)"
  }
}

struct TaxIssue: Decodable, Identifiable, Equatable {
  var id: String { "\(transactionId ?? 0) \(date) \(message)" }
  let transactionId: Int?
  let date: String
  /// English, as `marketpulse tax` shows it.
  let message: String
  /// Names the message, and the values that fill it in (see `EngineMessage`). Absent from
  /// older engines; "" for a message without a code.
  let code: String?
  let args: [String: MessageArg]?
  /// `message` in the user's language: worded from its code, else the English.
  var localizedMessage: String { localizedMessage() }

  func localizedMessage(locale: Locale = .current) -> String {
    EngineMessage.issue(code ?? "", args ?? [:], locale: locale) ?? message
  }
}

struct DesktopAlert: Decodable, Identifiable, Hashable {
  let id: Int
  let symbol: String
  let condition: String
  let threshold: Double
  let note: String
  let active: Bool
  let triggeredAt: String
  let description: String
  /// The listing's latest price, in the currency its threshold is in too. nil for a symbol no refresh asks
  /// about, and from older engines.
  let price: Double?
  let currency: String?
  /// What it waits for, the same wherever an alert is named: "NVDA at or above 164.00". `description` is the
  /// engine's own English, for a condition the app doesn't know.
  var words: String {
    let price = Format.unitPrice(threshold)
    let percent = EngineMessage.percent(threshold, .current)
    switch condition {
    case "above": return String(localized: "\(symbol) at or above \(price)")
    case "below": return String(localized: "\(symbol) at or below \(price)")
    case "up_pct": return String(localized: "\(symbol) up \(percent) or more in a day")
    case "down_pct": return String(localized: "\(symbol) down \(percent) or more in a day")
    default: return description
    }
  }
}

struct AutomationReport: Decodable {
  let lastRun: String
  let stale: Bool
  let snapshotDate: String?
  let backup: String?
  let fired: [String]
  /// The cycle itself failed (e.g. no backup).
  let errors: [String]
  /// Symbols or FX rates the provider couldn't quote; not a failure.
  let quoteErrors: [String]
  /// Quotes served from the offline cache, and when the oldest was fetched (a local ISO time).
  /// Absent from older engines.
  let staleCount: Int?
  let staleSince: String?
  var staleSinceDate: Date? { staleSince.flatMap(BridgeDate.parse) }
}

struct ImportPreview: Decodable, Equatable {
  let added: Int
  let duplicates: Int
  // Python emits [lineNumber, reason] tuples, which require an unkeyed decoder.
  let skipped: [ImportIssue]
  let accountsCreated: [String]
  let backup: String?
  /// Identifies the preview's inputs; the commit sends it back so nothing changed is imported.
  let fingerprint: String
  /// The broker profile that read the file (absent from older engines).
  let profile: String?
  let profileLabel: String?
  /// One per skipped line, with the field at fault; `skipped` has the same lines.
  let issues: [ImportRowIssue]?
  let duplicateRows: [ImportDuplicate]?
  /// `profileLabel` (the engine's English) in the user's language.
  var localizedProfileLabel: String? { profileLabel.map(Loc.backend) }
}

/// Broker export formats the importer reads; `marketpulse import --profile` takes the ids.
struct ImportProfile: Identifiable {
  let id: String
  /// In the user's language. Brokers' names aren't translated.
  var label: String {
    switch id {
    case "auto": return String(localized: "Auto-detect")
    case "generic": return Loc.backend("Generic CSV")  // the engine's `profile_label` for it
    case "questrade": return "Questrade"
    case "wealthsimple": return "Wealthsimple"
    default: return id
    }
  }
  static let all = [
    ImportProfile(id: "auto"), ImportProfile(id: "questrade"), ImportProfile(id: "wealthsimple"),
    ImportProfile(id: "generic"),
  ]
}

struct ImportRowIssue: Decodable, Identifiable, Equatable {
  var id: Int { line }
  let line: Int
  /// The import field at fault (date, type, symbol, quantity, …); empty when no single one is.
  let field: String
  /// `field` as the app names it.
  var localizedField: String {
    switch field {
    case "date": return String(localized: "Date")
    case "account": return String(localized: "Account")
    case "type": return String(localized: "Type")
    case "symbol": return String(localized: "Symbol")
    case "quantity": return String(localized: "Quantity")
    case "price": return String(localized: "Price")
    case "amount": return String(localized: "Amount")
    case "fees": return String(localized: "Fees")
    case "ratio": return String(localized: "Split ratio")
    case "target_account": return String(localized: "Target account")
    case "currency": return String(localized: "Currency")
    default: return field
    }
  }
  let value: String
  /// English, as `marketpulse import` shows it.
  let reason: String
  /// Names the reason, and the values that fill it in (see `EngineMessage`). Absent from
  /// older engines; "" for a reason without a code.
  let code: String?
  let args: [String: MessageArg]?
  /// `reason` in the user's language: worded from its code, else the English.
  var localizedReason: String { localizedReason() }

  func localizedReason(locale: Locale = .current) -> String {
    // A broker activity the importer skips: its reason is fixed text, so Backend.strings has it.
    if code == "not_imported" { return Loc.backend(reason) }
    return EngineMessage.importReason(code ?? "", args ?? [:], locale: locale) ?? reason
  }
}

struct ImportDuplicate: Decodable, Identifiable, Equatable {
  var id: Int { line }
  let line: Int
  let summary: String
}

struct ImportIssue: Decodable, Identifiable, Equatable {
  var id: Int { line }
  let line: Int
  let reason: String
  init(from decoder: Decoder) throws {
    var values = try decoder.unkeyedContainer()
    line = try values.decode(Int.self)
    reason = try values.decode(String.self)
  }
}

/// Currency codes typed into forms: trimmed and uppercased; valid codes are three ASCII letters.
enum CurrencyInput {
  static func normalize(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
  }

  static func isValid(_ code: String) -> Bool {
    code.count == 3 && code.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) }
  }
}

/// Number entry in the user's own format ("12,5" in French or German) as well as "12.5".
/// The CLI always receives a plain "." decimal.
enum NumberInput {
  static func parse(_ raw: String, locale: Locale = .current) -> Double? {
    let text = raw.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    // Kept, since a form reads each of its numbers several times per keystroke. Named for its
    // separators too: System Settings can change them without changing the locale.
    let separators = (locale.decimalSeparator ?? "") + (locale.groupingSeparator ?? "")
    let formatter = Format.formatter("input" + separators, locale: locale) {
      $0.numberStyle = .decimal
      $0.locale = locale
    }
    // Locale first, so "1.000" is one thousand in German rather than 1.
    guard let value = formatter.number(from: text)?.doubleValue ?? Double(text), value.isFinite
    else { return nil }
    return value
  }

  /// Shown under a field when the entry isn't a plain number, so "1.000" or "1,000" is never
  /// read differently from what the user meant without them seeing it.
  static func hint(_ raw: String, locale: Locale = .current) -> String? {
    let text = raw.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    guard let value = parse(text, locale: locale) else {
      let example = 12.5.formatted(.number.locale(locale))
      return String(localized: "Enter a number, like \(example).")
    }
    if Double(text) == value { return nil }
    // As plain as "21.55": "21,55" where decimals follow a comma. After three of them, thousands may be meant.
    if let decimal = locale.decimalSeparator, decimal != "." {
      let parts = text.components(separatedBy: decimal)
      if parts.count == 2, parts[1].count != 3, Double(parts.joined(separator: ".")) == value { return nil }
    }
    let reading = value.formatted(.number.locale(locale).precision(.fractionLength(0...8)))
    return String(localized: "Reads as \(reading)")
  }

  static func cli(_ raw: String, locale: Locale = .current) -> String {
    parse(raw, locale: locale).map { String($0) } ?? raw
  }

  /// A stored number as the user would type it, with the fewest decimals that read back as
  /// exactly the same value, so saving an edit never rounds a field the user didn't touch.
  static func editable(_ value: Double, locale: Locale = .current) -> String {
    for digits in 0...20 {
      let text = value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...digits)))
      if parse(text, locale: locale) == value { return text }
    }
    // Swift's shortest exact form ("1e-21"), for values no plain decimal reaches.
    return String(value)
  }
}

/// Ledger dates are plain `yyyy-MM-dd` days, read and written in the user's own time zone.
enum LedgerDate {
  /// Follows the Mac's time zone, and counts years as the ledger does whatever calendar the Mac uses.
  static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .autoupdatingCurrent
    return calendar
  }()

  static func string(_ date: Date) -> String { Format.isoDay(date) }
  /// Noon on that day: midnight doesn't exist on some daylight-saving days.
  static func date(_ string: String) -> Date? {
    guard var parts = components(Array(string.utf8)[...]) else { return nil }
    parts.hour = 12
    return calendar.date(from: parts)
  }

  /// "Thursday, November 5, 2026": a day on a line of its own.
  static func full(_ string: String, locale: Locale = .current) -> String {
    guard let date = date(string) else { return string }
    let text = date.formatted(Date.FormatStyle(locale: locale).weekday(.wide).month(.wide).day().year())
    // French writes weekdays small, also where a line starts.
    return text.prefix(1).localizedUppercase + text.dropFirst()
  }

  /// The year, month and day of "2026-11-05", or nil for anything else, a day that doesn't exist included.
  static func components(_ text: ArraySlice<UInt8>) -> DateComponents? {
    let start = text.startIndex
    guard text.count == 10, text[start + 4] == UInt8(ascii: "-"), text[start + 7] == UInt8(ascii: "-"),
      let year = number(text[start..<start + 4]), year > 0, let month = number(text[start + 5..<start + 7]),
      let day = number(text[start + 8..<start + 10]), day > 0
    else { return nil }
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    guard (1...12).contains(month), day <= days[month - 1] else { return nil }
    return DateComponents(year: year, month: month, day: day)
  }

  /// The value of ASCII digits, or nil when there are none or anything else is among them.
  static func number(_ digits: ArraySlice<UInt8>) -> Int? {
    guard !digits.isEmpty else { return nil }
    var value = 0
    for digit in digits {
      guard digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "9") else { return nil }
      value = value * 10 + Int(digit - UInt8(ascii: "0"))
    }
    return value
  }
}

/// Ledger days as they're read: "Nov 5" in the year it is now, "Nov 5, 2025" in another, in the user's
/// language. Writing one out takes far longer than looking one up, and tables and the search ask for the
/// same days again and again, so each is kept.
final class ShownDays: @unchecked Sendable {
  static let shared = ShownDays()

  private let locale: Locale
  private let now: () -> Date
  private let lock = NSLock()
  private var texts: [String: String] = [:]
  /// The year `texts` were written in.
  private var year: DateInterval?

  init(locale: Locale = .current, now: @escaping () -> Date = { .now }) {
    (self.locale, self.now) = (locale, now)
  }

  /// `raw` as it is when it isn't a day.
  func text(_ raw: String) -> String {
    lock.lock()
    defer { lock.unlock() }
    let now = now()
    if year.map({ !$0.contains(now) }) ?? true {
      year = LedgerDate.calendar.dateInterval(of: .year, for: now)
      texts = [:]
    }
    if let known = texts[raw] { return known }
    guard let date = LedgerDate.date(raw) else { return raw }
    let day = Date.FormatStyle(locale: locale).month(.abbreviated).day()
    let text = date.formatted(year?.contains(date) == true ? day : day.year())
    texts[raw] = text
    return text
  }
}

/// A day of the ledger as the app writes it, but for one that has a line of its own (`LedgerDate.full`).
func shownDay(_ raw: String, locale: Locale = .current) -> String {
  (locale == .current ? ShownDays.shared : ShownDays(locale: locale)).text(raw)
}

/// A percentage given out of 100 ("12.5"), in the user's format: "12.5%", "12,5 %".
func shownPercent(_ value: Double) -> String {
  (value / 100).formatted(.percent.precision(.fractionLength(1)))
}

/// A value filling in an engine message: text (a symbol, an account, a list of them) or a number (a quantity).
enum MessageArg: Decodable, Hashable {
  case text(String)
  case number(Double)

  init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if let text = try? c.decode(String.self) {
      self = .text(text)
    } else if let names = try? c.decode([String].self) {
      self = .text(names.formatted(.list(type: .and)))
    } else {
      self = .number(try c.decode(Double.self))
    }
  }

  var text: String? {
    if case .text(let value) = self { return value }
    return nil
  }
  var number: Double? {
    if case .number(let value) = self { return value }
    return nil
  }
}

/// One of the snapshot's `warnings`, with the code the app words it from.
struct DesktopWarning: Decodable, Hashable {
  /// "" for a warning without a code: the app shows `text`.
  let code: String
  let args: [String: MessageArg]
  /// English, exactly as in `warnings`.
  let text: String

  private enum CodingKeys: String, CodingKey { case code, args, text }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    text = try c.decode(String.self, forKey: .text)
    code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
    args = try c.decodeIfPresent([String: MessageArg].self, forKey: .args) ?? [:]
  }

  /// In the user's language: worded from the code, else the English.
  func localized(locale: Locale = .current) -> String {
    func value(_ key: String) -> String? { args[key]?.text }
    switch code {
    case "excluded_unpriced":
      guard let symbol = value("symbol") else { return text }
      return String(localized: "Excluded from totals: \(symbol)")
    case "excluded_archived_holding":
      guard let symbol = value("symbol"), let account = value("account") else { return text }
      return String(localized: "Excluded from totals: \(symbol) in archived \(account)")
    case "excluded_archived_cash":
      guard let account = value("account"), let currency = value("currency") else { return text }
      return String(localized: "Excluded from totals: \(account) cash (\(currency), archived)")
    case "excluded_unconverted_cash":
      guard let account = value("account"), let currency = value("currency") else { return text }
      return String(localized: "Excluded from totals: \(account) cash (\(currency))")
    case "archived_account_value":
      guard let account = value("account") else { return text }
      return String(
        localized:
          "Archived account \(account) still holds investments or cash. They're left out of your totals, and daily snapshots are paused. Move or sell them, or unarchive the account."
      )
    default:
      // A ledger issue, with its day first as in `warnings`.
      guard let date = value("date"), let message = EngineMessage.issue(code, args, locale: locale) else {
        return text
      }
      return String(localized: "\(shownDay(date, locale: locale)): \(message)")
    }
  }
}

extension String {
  /// With a capital first: French writes "aujourd'hui" and weekdays small, and the engine its reasons, also
  /// where they start a line.
  var startingALine: String { prefix(1).localizedUppercase + dropFirst() }
}

/// The engine's coded messages in the user's language. Each English template mirrors the
/// engine's text exactly (scripts/check_native_bridge.py checks), so an English app shows what
/// the CLI does. A code the app doesn't know, or a missing value, gives nil: show the English.
enum EngineMessage {
  /// A quantity as the engine writes it (`:,.4f`), in the user's format.
  static func quantity(_ value: Double, _ locale: Locale) -> String {
    value.formatted(.number.locale(locale).precision(.fractionLength(4)))
  }

  /// A threshold in percent (5 for 5%) as the engine writes it (`:g`), in the user's format.
  static func percent(_ value: Double, _ locale: Locale) -> String {
    // Up to six significant digits, like the engine's `{:g}`, so a threshold isn't rounded away.
    (value / 100).formatted(.percent.locale(locale).precision(.significantDigits(1...6)))
  }

  /// A ledger or tax report issue (`LedgerIssue.code`).
  static func issue(_ code: String, _ args: [String: MessageArg], locale: Locale = .current) -> String? {
    guard let symbol = args["symbol"]?.text else { return nil }
    let quantity = args["quantity"]?.number.map { self.quantity($0, locale) }
    let held = args["held"]?.number.map { self.quantity($0, locale) }
    switch code {
    case "sell_exceeds_held":
      guard let quantity, let held else { return nil }
      return String(localized: "Sell of \(quantity) \(symbol) exceeds \(held) held")
    case "transfer_exceeds_held":
      guard let quantity, let held else { return nil }
      return String(localized: "Transfer of \(quantity) \(symbol) exceeds \(held) held")
    case "split_nothing_held":
      return String(localized: "Split of \(symbol) with nothing held")
    case "transfer_nothing_held":
      return String(localized: "Transfer of \(symbol) with nothing held")
    case "transfer_to_registered_unpriced":
      return String(
        localized:
          "Transfer of \(symbol) into a registered account is a deemed sale at market value — add the price per unit to the transfer to include it in the tax report"
      )
    case "transfer_from_registered_unpriced":
      return String(
        localized:
          "Transfer of \(symbol) out of a registered account enters your cost base at market value — add the price per unit to the transfer"
      )
    default:
      return nil
    }
  }

  /// Why an import skipped a row (`RowIssue.code`).
  static func importReason(_ code: String, _ args: [String: MessageArg], locale: Locale = .current) -> String? {
    let value = args["value"]?.text
    // A transaction type by the name the app shows it; English keeps the engine's (DIVIDEND).
    let type = args["type"]?.text.map { Loc.english ? $0 : TransactionEntry.label($0) }
    let account = args["account"]?.text
    switch code {
    case "unknown_type":
      return value.map { String(localized: "unrecognized type '\($0)'") }
    case "invalid_date":
      return value.map { String(localized: "Invalid date '\($0)' — use YYYY-MM-DD.") }
    case "ambiguous_date":
      return value.map { String(localized: "Ambiguous date '\($0)' — use YYYY-MM-DD.") }
    case "unknown_account":
      return account.map { String(localized: "unknown account '\($0)'") }
    case "no_account":
      return String(localized: "no account")
    case "archived_account":
      return account.map { String(localized: "account '\($0)' is archived") }
    case "ambiguous_listing_both":
      guard let (first, second) = pair(args["symbols"]) else { return nil }
      return String(
        localized: "can't tell whether this is \(first) or \(second): the account holds both; record it by hand")
    case "ambiguous_listing_neither":
      guard let (first, second) = pair(args["symbols"]) else { return nil }
      return String(
        localized: "can't tell whether this is \(first) or \(second): the account holds neither; record it by hand")
    case "no_amount":
      return type.map { String(localized: "\($0) row has no amount") }
    case "needs_symbol":
      return type.map { String(localized: "\($0) needs a symbol.") }
    case "negative_amount":
      return type.map { String(localized: "negative amount on a \($0) (a reversal or correction?); record it by hand") }
    case "positive_amount":
      return type.map { String(localized: "positive amount on a \($0) (a reversal or correction?); record it by hand") }
    case "not_finite": return String(localized: "Transaction numbers must be finite.")
    case "quantity_not_positive": return String(localized: "Quantity must be positive.")
    case "price_negative": return String(localized: "Price cannot be negative.")
    case "amount_negative": return String(localized: "Amount cannot be negative.")
    case "fees_negative": return String(localized: "Fees cannot be negative.")
    case "ratio_not_positive": return String(localized: "Split ratio must be positive (e.g. 2 for a 2-for-1).")
    case "transfer_needs_target": return String(localized: "Transfer needs a different target account.")
    case "future_date": return String(localized: "Date cannot be in the future.")
    case "not_a_number": return String(localized: "expected a number like 1234.56")
    case "fx_rate_not_positive": return fxRateNotPositive
    case "fx_rate_unused": return type.map { String(localized: "\($0) doesn't use an exchange rate.") }
    case "fx_rate_cad_entry":
      return String(localized: "An exchange rate only applies to an entry in a currency other than CAD.")
    case "questrade_unsupported_activity":
      return value.map { String(localized: "Questrade activity type '\($0)' isn't supported") }
    case "questrade_unsupported_action":
      return value.map { String(localized: "Questrade trade action '\($0)' isn't a buy or sell") }
    case "wealthsimple_unsupported_code":
      return value.map { String(localized: "Wealthsimple transaction code '\($0)' isn't supported") }
    case "no_symbol_in_description":
      return String(localized: "couldn't read the symbol from the description")
    case "no_shares_in_description":
      return String(localized: "couldn't read the share count from the description")
    case "breaks_later_entry":
      // A row that would leave an entry already in the ledger short.
      guard let id = args["txn_id"]?.text, let date = args["date"]?.text, let inner = args["issue_code"]?.text,
        let message = issue(inner, args, locale: locale)
      else { return nil }
      return String(
        localized: "transaction #\(id) on \(shownDay(date, locale: locale)) would no longer add up (\(message))")
    case "breaks_later_row":
      // A row that would leave another row of the same file short.
      guard let line = args["line"]?.text, let date = args["date"]?.text, let inner = args["issue_code"]?.text,
        let message = issue(inner, args, locale: locale)
      else { return nil }
      return String(localized: "line \(line) on \(shownDay(date, locale: locale)) would no longer add up (\(message))")
    default:
      // A row that falls short at its own date: a ledger issue, with its day first as in `warnings`.
      guard let date = args["date"]?.text, let message = issue(code, args, locale: locale) else { return nil }
      return String(localized: "\(shownDay(date, locale: locale)): \(message)")
    }
  }

  /// `fx_rate_not_positive`, for an entry being typed too.
  static var fxRateNotPositive: String { String(localized: "Exchange rate must be a positive number.") }

  /// `fx_rate_currency_changed`: an edit that moves an entry with a recorded FX rate to another
  /// currency, keeping the rate. The CLI refuses it with the transaction's number, in English; the
  /// transaction form checks it before saving and says this instead.
  static func fxRateCurrencyChanged(from: String, to: String) -> String {
    String(
      localized:
        "This entry has an exchange rate for \(from), and this edit changes its currency to \(to). Enter a new rate, or remove it."
    )
  }

  /// For a command this engine doesn't have: one named in MARKETPULSE_CLI or found on the PATH can be older than the app.
  static var outdated: String {
    String(localized: "This version of the engine is too old for this. Update MarketPulse.")
  }

  /// What a command that failed says, without the "Error: " the CLI starts it with, and the refusals people
  /// meet most in the user's language. The others come without a code, in English.
  static func refusal(_ output: String, locale: Locale = .current) -> String {
    let message = output.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("Error: ")
    if let sale = message.wholeMatch(
      of: #/Cannot sell ([0-9.,]+) (.+) — only ([0-9.,]+) held in this account on (\d{4}-\d{2}-\d{2})\./#)
    {
      func units(_ text: Substring) -> String {
        Double(text.replacing(",", with: "")).map {
          $0.formatted(.number.locale(locale).precision(.fractionLength(0...4)))
        } ?? String(text)
      }
      let (sold, held, day) = (units(sale.1), units(sale.3), shownDay(String(sale.4), locale: locale))
      return String(localized: "Can't sell \(sold) \(String(sale.2)): only \(held) held in this account on \(day).")
    }
    if let account = message.wholeMatch(of: #/An account named '(.+)' already exists\./#) {
      return String(localized: "An account named “\(String(account.1))” already exists.")
    }
    // The CLI may print its usage first.
    if output.contains("Error: No such command") { return outdated }
    return String(message)
  }

  /// Two listings sent as "A B".
  private static func pair(_ arg: MessageArg?) -> (String, String)? {
    let symbols = (arg?.text ?? "").split(separator: " ").map(String.init)
    return symbols.count == 2 ? (symbols[0], symbols[1]) : nil
  }
}
