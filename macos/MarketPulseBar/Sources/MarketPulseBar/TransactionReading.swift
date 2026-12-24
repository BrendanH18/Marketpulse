import Combine
import Foundation

// What the transaction form holds, and what it reads from it, without a view, so that
// scripts/check_native_models.swift can check that its summary says what its command records.

/// What the form reads from what's filled in and from the ledger, worked out once each time it redraws.
struct TransactionReading {
  let entry: TransactionEntry
  let account: DesktopAccount?
  let known: KnownSymbol?
  /// What the account holds of the symbol now.
  let held: DesktopPosition?
  /// The currency it's recorded in, when the app can tell.
  let code: String?
  /// The currency and rate fields are there when the entry or the symbol is in another currency than the
  /// account, once they've been asked for, and when there's a rate in them.
  let showsCurrency: Bool
  let showsRate: Bool
  /// What currency the account holds the symbol in, when it may not be the one the symbol trades in.
  let heldIn: String?
  /// That the entry is in another currency than the holding it changes, also one that's sold.
  let mixes: String?
  /// That a transfer's cost arrives in another currency than the receiving account has the symbol in.
  let mixesTarget: String?
  /// The app can't tell the entry's currency, so the engine works it out.
  let currencyUnknown: Bool
  let problems: [TransactionEntry.Field: String]
  let summary: FormSummary?
  /// Why tax needs a transfer's market price, when it does.
  let transferNote: String?
  /// That the account holds none of what the entry acts on.
  let notHeld: String?
  /// What a split makes of the shares held now.
  let splitResult: String?
  let suggestedPrice: String?
  private let privacy: Bool

  init(_ draft: TransactionSheetDraft, editing: DesktopTransaction?, desktop: DesktopPayload?, privacy: Bool) {
    self.privacy = privacy
    let accounts = desktop?.accounts ?? []
    var entry = draft.entry
    entry.recordedFxRate = editing?.fxRate
    entry.recordedCurrency = editing?.currency ?? ""
    let from = accounts.first { String($0.id) == entry.account }
    let to = accounts.first { String($0.id) == entry.target }
    if editing == nil {
      // Its field reads "Choose account" for one that isn't listed, such as an archived one, so none is sent.
      if from == nil { entry.account = "" }
      if to == nil { entry.target = "" }
    }
    var transferNote: String?
    if entry.type == "TRANSFER" {
      // In kind, into or out of a registered account: tax treats it as a sale or a new cost base. A transfer
      // being edited may name an archived account, which isn't listed: keep its price required.
      if let out = from?.registered, let into = to?.registered {
        entry.priceRequired = out != into
      } else {
        entry.priceRequired = editing != nil
      }
      if entry.priceRequired, let into = to?.registered {
        transferNote =
          into
          ? String(localized: "For tax, this counts as selling at the market price that day, and a loss is denied.")
          : String(localized: "For tax, the new cost base is the market price that day.")
      }
    }
    let symbol = entry.symbolCode
    let known = KnownSymbol(symbol, in: desktop)
    let held = desktop?.position(of: symbol, in: entry.account)
    // An entry being edited isn't compared with itself: its currency may be what's put right.
    let book = desktop?.bookCurrency(of: symbol, in: entry.account, besides: editing)
    let changes = ["BUY", "SELL", "DRIP", "ROC"].contains(entry.type)
    // With no quote, the CLI could otherwise fall back to the account currency on a repurchase.
    let closed = held == nil && changes && from?.closedCurrencies != nil && book != nil
    let holding = held != nil || closed ? book : nil
    var code = FormSummary.currency(of: entry, account: from, holding: holding, assets: desktop?.assets, known: known)
    // The currency on screen goes with the entry. Left to work it out, the engine could find another one, as
    // for a symbol it has no quote for.
    if entry.currencyCode.isEmpty, let code { entry.currency = code }
    // Not while it's being typed.
    if let typed = code, !CurrencyInput.isValid(typed) { code = nil }
    let converted = held.map { ($0.kind ?? "market") == "market" && $0.currency != known?.currency } ?? false
    var (heldIn, mixes, mixesTarget): (String?, String?, String?)
    if let book, let name = from?.name {
      if held == nil {
        if closed { heldIn = String(localized: "\(name) has \(symbol) recorded in \(book).") }
        if changes, code != book, code != nil || !KnownSymbol.trades(symbol, in: book) {
          mixes = String(
            localized:
              "\(name) has \(symbol) recorded in \(book). An entry in another currency isn't converted, so its gain would be wrong."
          )
        }
      } else {
        if converted { heldIn = String(localized: "\(name) holds \(symbol) in \(book).") }
        if changes, let code, code != book {
          mixes = String(
            localized:
              "\(name) holds \(symbol) in \(book). An entry in \(code) isn't converted, so its gain would be wrong.")
        }
      }
      if entry.type == "TRANSFER", let to, let other = desktop?.bookCurrency(of: symbol, in: entry.target),
        other != book
      {
        mixesTarget = String(
          localized:
            "\(to.name) has \(symbol) recorded in \(other). The cost base arrives in \(book) and isn't converted, so its gain would be wrong."
        )
      }
    }
    (self.heldIn, self.mixes, self.mixesTarget) = (heldIn, mixes, mixesTarget)
    let other = [code, known?.priceCurrency].contains { $0 != nil && $0 != from?.currency }
    showsCurrency =
      entry.usesCurrency
      && (draft.asksCurrency || converted || closed || mixes != nil || (other && from != nil) || !draft.fxRate.isEmpty)
    // There's nothing to convert in CAD.
    showsRate = showsCurrency && entry.usesFxRate && code != "CAD"
    if !showsRate { entry.fxRate = "" }
    currencyUnknown = !symbol.isEmpty && entry.usesCurrency && entry.currencyCode.isEmpty

    self.entry = entry
    account = from
    self.known = known
    self.held = held
    self.code = code
    self.transferNote = transferNote
    problems = entry.problems()
    summary = FormSummary.transaction(
      entry, accounts: accounts, code: code, privacy: privacy, target: editing?.shownTarget)

    var notHeld: String?
    if !privacy, editing == nil, ["SELL", "TRANSFER", "SPLIT", "ROC"].contains(entry.type), !symbol.isEmpty,
      held == nil, let name = from?.name
    {
      notHeld =
        entry.type == "ROC"
        ? String(
          localized:
            "\(name) holds no \(symbol) now. A return of capital only lowers the cost of shares held on its date.")
        : String(localized: "\(name) holds no \(symbol) now. An earlier date is checked against what it held then.")
    }
    self.notHeld = notHeld

    if entry.type == "SPLIT", !privacy, let ratio = entry.ratio(), ratio != 1, let held {
      let (before, after) = (Self.shares(held.quantity), Self.shares(held.quantity * ratio))
      splitResult = String(localized: "\(before) \(held.symbol) become \(after), at the same total cost base.")
    } else {
      splitResult = nil
    }

    if let price = known?.price, let currency = known?.priceCurrency, currency == code,
      LedgerDate.string(draft.date) == LedgerDate.string(.now)
    {
      suggestedPrice = price.formatted(
        .number.grouping(.never).precision(.fractionLength(2...(price < 1 ? max(6, Format.places(price)) : 4))))
    } else {
      suggestedPrice = nil
    }
  }

  /// A field's name with the currency it's in.
  func named(_ field: String) -> String { code.map { "\(field) (\($0))" } ?? field }

  func shares(_ quantity: Double) -> String { privacy ? Format.mask : Self.shares(quantity) }

  private static func shares(_ quantity: Double) -> String {
    Format.units(quantity, decimals: 6)
  }
}

extension DesktopPayload {
  fileprivate func position(of symbol: String, in account: String) -> DesktopPosition? {
    positions.first { String($0.accountId) == account && $0.symbol == symbol }
  }

  /// The currency the engine has an account's `symbol` in: its first purchase's, which it keeps once the last
  /// is sold. It converts no later entry to it. Nil when nothing but `edited` brought the account any.
  fileprivate func bookCurrency(
    of symbol: String, in account: String, besides edited: DesktopTransaction? = nil
  ) -> String? {
    guard !symbol.isEmpty, let id = Int(account) else { return nil }
    if let edited, edited.accountId == id, edited.symbol == symbol, let next = edited.nextBookCurrency {
      return next.isEmpty ? nil : next
    }
    if let closed = accounts.first(where: { $0.id == id })?.closedCurrencies {
      return position(of: symbol, in: account)?.currency ?? closed[symbol]
    }
    // An older engine gives only the visible activity to go by for a closed holding or a correction.
    if edited == nil, let held = position(of: symbol, in: account) { return held.currency }
    func bought(_ t: DesktopTransaction, in account: Int) -> Bool {
      t.accountId == account && t.symbol == symbol && ["BUY", "DRIP"].contains(t.type) && t.id != edited?.id
    }
    let first = activity.last {
      bought($0, in: id) || ($0.type == "TRANSFER" && $0.targetAccountId == id && $0.symbol == symbol)
    }
    guard let first else { return nil }
    // Shares moved in kind come with the currency they were bought in, whatever their market price is in.
    if first.type != "TRANSFER" { return first.currency.isEmpty ? nil : first.currency }
    if let held = position(of: symbol, in: String(first.accountId)) { return held.currency }
    let source = activity.last { bought($0, in: first.accountId) }
    return source.flatMap { $0.currency.isEmpty ? nil : $0.currency }
  }
}

final class TransactionSheetDraft: ObservableObject {
  @Published var request: TransactionSaveRequest?
  /// The symbol of the suggestion chosen with the arrow keys, if any.
  @Published var suggestion: String?
  /// Save was tried with something missing: say what, beside each field.
  @Published var attempted = false
  /// "Different currency or rate" was chosen.
  @Published var asksCurrency = false
  /// What "Save and add another" just saved.
  @Published var saved: String?
  /// Whether the sheet has been filled in (only once, so what's typed isn't reset).
  var loaded = false
  /// The symbol and currency it was filled in with, which belong together.
  private var original: (symbol: String, currency: String)?
  /// That currency, while there's another symbol.
  private var setAside: String?
  @Published var type = "BUY"
  @Published var account = ""
  @Published var target = ""
  @Published var symbol = ""
  /// The symbol on an entry that needs none: the security that paid the interest that's edited or duplicated.
  /// One typed for another type isn't kept here, so that it's never sent unseen.
  @Published private(set) var payer = ""
  @Published var quantity = ""
  @Published var price = ""
  @Published var amount = ""
  /// Blank for none.
  @Published var fees = ""
  @Published var currency = ""
  @Published var fxRate = ""
  @Published var note = ""
  @Published var date = Date.now
  @Published var splitNew = "2"
  @Published var splitOld = "1"

  var entry: TransactionEntry {
    var entry = TransactionEntry(
      type: type, account: account, target: target, date: LedgerDate.string(date), symbol: symbol,
      quantity: quantity, price: price, amount: amount,
      fees: fees.trimmingCharacters(in: .whitespaces).isEmpty ? "0" : fees, currency: currency, fxRate: fxRate,
      note: note, splitNew: splitNew, splitOld: splitOld)
    if !entry.needsSymbol { entry.symbol = payer }
    return entry
  }

  /// The type as it's chosen by hand, which leaves the payer of another type behind.
  var chosenType: String {
    get { type }
    set {
      if newValue != type { payer = "" }
      type = newValue
    }
  }

  /// The currency as it's typed. Its field stays from then on, also while it's blank.
  var typedCurrency: String {
    get { currency }
    set {
      if newValue != currency { asksCurrency = true }
      currency = newValue
    }
  }

  /// Fills in a new entry: with `prefill`, and with what the accounts leave no doubt about.
  func start(_ prefill: TransactionEntry?, in desktop: DesktopPayload?, accountFilter: Int) {
    if let prefill { load(prefill) }
    // One that's archived is left to choose again: another in its place could go unseen.
    let named = !account.isEmpty
    let accounts = desktop?.accounts ?? []
    if !accounts.contains(where: { String($0.id) == account }) { account = "" }
    if !accounts.contains(where: { String($0.id) == target }) { target = "" }
    if !named { account = desktop?.usualAccount(for: symbol, narrowedTo: accountFilter) ?? "" }
    chooseTarget(among: accounts)
  }

  /// With two accounts, shares can only go to the other one.
  func chooseTarget(among accounts: [DesktopAccount]) {
    if target == account { target = "" }
    let others = accounts.filter { String($0.id) != account }
    if type == "TRANSFER", target.isEmpty, !account.isEmpty, others.count == 1 { target = String(others[0].id) }
  }

  /// The original currency belongs to the original symbol: work it out again for another one, unless the user
  /// typed a currency themselves, and put it back with the symbol.
  func symbolChanged() {
    guard let original else { return }
    if entry.symbolCode == original.symbol {
      if let setAside, currency.isEmpty { currency = setAside }
      setAside = nil
    } else if setAside == nil, entry.currencyCode == original.currency {
      setAside = currency
      currency = ""
    }
  }

  func load(_ t: DesktopTransaction) {
    type = t.type
    account = String(t.accountId)
    target = t.targetAccountId.map(String.init) ?? ""
    symbol = t.symbol
    payer = t.symbol
    quantity = NumberInput.editable(t.quantity)
    // A transfer without a market price stores 0: show the field blank, as when it was recorded.
    price = t.type == "TRANSFER" && t.price == 0 ? "" : NumberInput.editable(t.price)
    amount = NumberInput.editable(t.amount)
    fees = t.fees == 0 ? "" : NumberInput.editable(t.fees)
    currency = t.currency
    fxRate = t.fxRate.map { NumberInput.editable($0) } ?? ""
    note = t.note
    date = LedgerDate.date(t.date) ?? date
    original = (entry.symbolCode, entry.currencyCode)
  }

  func load(_ entry: TransactionEntry) {
    type = entry.type
    account = entry.account
    target = entry.target
    symbol = entry.symbol
    // `interest` is the only command without a symbol of its own that takes one.
    payer = entry.type == "INTEREST" ? entry.symbol : ""
    quantity = entry.quantity
    price = entry.price
    amount = entry.amount
    fees = NumberInput.parse(entry.fees) == 0 ? "" : entry.fees
    currency = entry.currency
    fxRate = entry.fxRate
    note = entry.note
    splitNew = entry.splitNew
    splitOld = entry.splitOld
    date = LedgerDate.date(entry.date) ?? date
    // One typed in the palette before its symbol ("buy 10 at 560 cad") is for whichever symbol comes next.
    if !entry.needsSymbol || !entry.symbolCode.isEmpty { original = (entry.symbolCode, entry.currencyCode) }
  }

  /// Ready for the next entry, of the same type in the same account on the same day.
  func startAnother(after summary: FormSummary?) {
    request = nil
    attempted = false
    asksCurrency = false
    saved = summary?.text
    (original, setAside) = (nil, nil)
    symbol = ""
    payer = ""
    quantity = ""
    price = ""
    amount = ""
    fees = ""
    currency = ""
    fxRate = ""
    note = ""
    splitNew = "2"
    splitOld = "1"
  }
}
