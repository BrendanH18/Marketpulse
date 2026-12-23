import Accessibility
import SwiftUI

/// Records an entry, or changes one. It shows only the fields the type uses, and what Save would record.
struct TransactionSheet: View {
  @StateObject private var draft = TransactionSheetDraft()
  @ObservedObject var model: StatusModel
  /// An existing entry to change with `marketpulse txn edit`, instead of recording a new one.
  var editing: DesktopTransaction? = nil
  /// What a new entry starts with: typed in search, or taken from a holding.
  var prefill: TransactionEntry? = nil
  /// The account Holdings and Activity are narrowed to, or 0.
  var accountFilter = 0
  @Environment(\.dismiss) private var dismiss
  @FocusState private var symbolFocused: Bool
  @FocusState private var focus: TransactionEntry.Field?

  private var accounts: [DesktopAccount] { model.desktop?.accounts ?? [] }
  private var privacy: Bool { model.status?.privacy == true }
  /// Editing a transfer changes only its market price, the price's currency and the FX rate.
  private var priceOnly: Bool { editing?.type == "TRANSFER" }
  /// Being saved, or saved with an outcome that isn't known.
  private var locked: Bool { model.saving || draft.request != nil }

  var body: some View {
    let form = TransactionReading(draft, editing: editing, desktop: model.desktop, privacy: privacy)
    SheetLayout(
      title: editing == nil ? String(localized: "Record a transaction") : String(localized: "Edit transaction"),
      subtitle: priceOnly
        ? String(
          localized:
            "Only the market price, its currency and the exchange rate can change. To change anything else, delete this transfer and record a new one."
        ) : nil,
      model: model
    ) {
      Group {
        if editing == nil { TransactionTypePicker(type: $draft.type) }
        FormGroup { whereAndWhat(form) }
        FormGroup { figures(form) }
        FormGroup { whenAndWhy }
      }.disabled(locked)
      FormTotal(summary: form.summary)
      if draft.request != nil && !model.saving {
        FormMessage(
          String(localized: "The save outcome is unknown. Retry the same entry before changing or closing it."))
      } else if let saved = draft.saved, !model.saving {
        Label("Saved: \(saved)", systemImage: "checkmark").font(Studio.detail).foregroundStyle(Studio.muted)
      }
    } buttons: {
      FormButtons(
        draft.request != nil
          ? String(localized: "Retry save")
          : editing == nil ? String(localized: "Save transaction") : String(localized: "Save changes"),
        model: model, returns: draft.suggestion == nil, pending: draft.request != nil
      ) {
        save(form)
      } others: {
        if editing == nil {
          Button("Save and add another") { save(form, another: true) }
            .keyboardShortcut(.return, modifiers: [.command, .shift]).help("Save and add another (⇧⌘Return)")
            .disabled(!model.canEdit || draft.request != nil)
        }
      }
    }
    .interactiveDismissDisabled(locked)
    .onAppear(perform: start)
    .onChange(of: draft.symbol) { _, _ in
      // The original currency belongs to the original symbol: work it out again for a new one, unless the
      // user typed a currency themselves.
      let original = editing.map { ($0.symbol, $0.currency) } ?? prefill.map { ($0.symbolCode, $0.currencyCode) }
      if let (symbol, currency) = original, draft.entry.symbolCode != symbol, draft.entry.currencyCode == currency {
        draft.currency = ""
      }
    }
    .onChange(of: draft.account) { _, _ in chooseTarget() }
    .onChange(of: draft.type) { _, _ in
      chooseTarget()
      // The field being typed in may be gone.
      if symbolFocused || focus != nil { goToFirstEmpty() }
    }
  }

  // MARK: Fields

  @ViewBuilder private func whereAndWhat(_ form: TransactionReading) -> some View {
    let transfer = draft.type == "TRANSFER"
    let accountName = transfer ? String(localized: "From account") : String(localized: "Account")
    if let editing {
      FormFact(
        String(localized: "Type"), TransactionEntry.title(editing.type),
        about: String(localized: "To change the type, delete this entry and record a new one."))
    }
    if let editing, priceOnly {
      FormFact(accountName, form.account?.name ?? String(localized: "Archived account"))
      FormFact(String(localized: "To account"), editing.shownTarget)
      FormFact(String(localized: "Symbol"), editing.symbol)
    } else {
      FormRow(accountName, note: note(.account, form)) {
        accountPicker(accountName, selection: $draft.account, from: accounts)
      }
      if transfer {
        FormRow(String(localized: "To account"), note: note(.target, form)) {
          accountPicker(
            String(localized: "To account"), selection: $draft.target,
            from: accounts.filter { String($0.id) != draft.account })
        }
      }
      if form.entry.needsSymbol {
        FormRow(String(localized: "Symbol"), note: note(.symbol, form) ?? symbolNote(form)) {
          VStack(alignment: .leading, spacing: 5) {
            FormSymbolField(
              text: $draft.symbol, highlight: $draft.suggestion, focus: $symbolFocused, desktop: model.desktop,
              account: draft.account)
          }
        }
      }
    }
  }

  private func accountPicker(_ name: String, selection: Binding<String>, from accounts: [DesktopAccount]) -> some View {
    Picker(name, selection: selection) {
      if !accounts.contains(where: { String($0.id) == selection.wrappedValue }) {
        Text("Choose account").tag(selection.wrappedValue)
      }
      ForEach(accounts) { Text(verbatim: $0.name).tag(String($0.id)) }
    }.labelsHidden()
  }

  @ViewBuilder private func figures(_ form: TransactionReading) -> some View {
    switch draft.type {
    case "BUY", "SELL":
      number(String(localized: "Quantity"), $draft.quantity, .quantity, form) { quantityHeld(form) }
      number(form.named(String(localized: "Price")), $draft.price, .price, form) { suggestedPrice(form) }
      number(form.named(String(localized: "Fees")), $draft.fees, .fees, form, prompt: Self.noFees)
    case "DRIP":
      number(
        String(localized: "New shares"), $draft.quantity, .quantity, form,
        about: String(
          localized: "The reinvested dividend counts as income and adds to the cost base. No cash moves."))
      number(form.named(String(localized: "Price")), $draft.price, .price, form) { suggestedPrice(form) }
    case "TRANSFER":
      if let editing, priceOnly {
        FormFact(String(localized: "Quantity"), form.shares(editing.quantity))
      } else {
        number(String(localized: "Quantity"), $draft.quantity, .quantity, form) { quantityHeld(form) }
      }
      number(
        form.named(String(localized: "Market price")), $draft.price, .price, form,
        prompt: form.entry.priceRequired ? "" : String(localized: "Optional"),
        about: String(
          localized:
            "The shares move at their cost base. A price is only needed between a registered and a non-registered account."
        ),
        note: form.transferNote.map(FormNote.help)
      ) { suggestedPrice(form) }
    case "SPLIT":
      split(form)
    case "ROC":
      number(
        form.named(String(localized: "Amount")), $draft.amount, .amount, form,
        note: .help(
          String(
            localized:
              "Funds and ETFs report it in box 42 of the T3 slip. It lowers the cost base; once that reaches zero, the rest counts as a capital gain."
          )))
    default:
      number(form.named(String(localized: "Amount")), $draft.amount, .amount, form)
    }
    if form.showsCurrency {
      let name = draft.type == "TRANSFER" ? String(localized: "Currency of the price") : String(localized: "Currency")
      FormRow(
        name,
        about: String(
          localized:
            "Leave blank to use the symbol's listing currency (or the account's for cash entries). Enter one if the price is in another currency."
        ), note: note(.currency, form)
      ) {
        Spacer(minLength: 0)
        FormText(name, text: $draft.currency, prompt: form.code ?? String(localized: "Automatic"))
          .multilineTextAlignment(.trailing).frame(width: 130).focused($focus, equals: .currency)
      }
      if form.showsRate {
        number(
          String(localized: "Exchange rate to CAD"), $draft.fxRate, .fxRate, form,
          prompt: String(localized: "Optional"),
          about: String(
            localized:
              "Contribution room and the T1135 estimate use it instead of the day's rate, and so do capital gains when your base currency is CAD."
          ),
          note: .help(
            String(localized: "What your broker charged in CAD for 1 \(form.code ?? String(localized: "unit")).")))
      }
    } else if form.entry.usesCurrency {
      FormRow("") {
        Button("Different currency or rate") {
          draft.asksCurrency = true
          go(to: .currency)
        }.linkButton()
      }
    }
  }

  private func split(_ form: TransactionReading) -> some View {
    FormRow(
      String(localized: "Ratio"),
      note: note(.ratio, form)
        ?? .help(
          form.splitResult
            ?? String(localized: "For a 2-for-1 split, enter 2 and 1; for a 1-for-10 consolidation, 1 and 10."))
    ) {
      FormText(String(localized: "New shares"), text: $draft.splitNew).multilineTextAlignment(.trailing)
        .monospacedDigit().frame(width: 56).focused($focus, equals: .ratio)
      Text("new shares for every")
      FormText(String(localized: "Old shares"), text: $draft.splitOld).multilineTextAlignment(.trailing)
        .monospacedDigit().frame(width: 56)
      Text("held")
    }
  }

  @ViewBuilder private var whenAndWhy: some View {
    if let editing, priceOnly {
      FormFact(String(localized: "Date"), shownDay(editing.date))
      if !editing.note.isEmpty { FormFact(String(localized: "Note"), editing.note) }
    } else {
      FormRow(String(localized: "Date")) {
        DatePicker("Date", selection: $draft.date, in: ...Date.now, displayedComponents: .date).labelsHidden()
      }
      FormRow(String(localized: "Note")) {
        FormText(String(localized: "Note"), text: $draft.note, prompt: String(localized: "Optional"))
      }
    }
  }

  private func number<Context: View>(
    _ name: String, _ text: Binding<String>, _ field: TransactionEntry.Field, _ form: TransactionReading,
    prompt: String = "", about: String? = nil, note: FormNote? = nil, @ViewBuilder context: () -> Context
  ) -> some View {
    FormNumber(
      name, text: text, focus: $focus, field: field, prompt: prompt, about: about,
      problem: draft.attempted ? form.problems[field] : nil, note: note, context: context)
  }

  private func number(
    _ name: String, _ text: Binding<String>, _ field: TransactionEntry.Field, _ form: TransactionReading,
    prompt: String = "", about: String? = nil, note: FormNote? = nil
  ) -> some View {
    number(name, text, field, form, prompt: prompt, about: about, note: note) { EmptyView() }
  }

  /// What's wrong with a field, once Save has been tried.
  private func note(_ field: TransactionEntry.Field, _ form: TransactionReading) -> FormNote? {
    draft.attempted ? form.problems[field].map(FormNote.problem) : nil
  }

  /// "0.00", as it's written here.
  private static var noFees: String { 0.formatted(.number.precision(.fractionLength(2))) }

  // MARK: What the app already knows

  /// The symbol's name, or what the account holds of it when the entry acts on shares already held.
  private func symbolNote(_ form: TransactionReading) -> FormNote? {
    if let missing = form.notHeld { return .caution(missing) }
    if ["SPLIT", "ROC"].contains(draft.type), let held = form.held, !privacy {
      return .help(String(localized: "\(form.shares(held.quantity)) held"))
    }
    guard let name = form.known?.name, !name.isEmpty else { return nil }
    return .help(name)
  }

  /// How many there are to sell or move, and a way to take them all.
  @ViewBuilder private func quantityHeld(_ form: TransactionReading) -> some View {
    if ["SELL", "TRANSFER"].contains(draft.type), let held = form.held, held.quantity > 0, !privacy {
      let more = (NumberInput.parse(draft.quantity) ?? 0) > held.quantity
      Text("\(form.shares(held.quantity)) held").foregroundStyle(more ? Studio.caution : Studio.muted)
      if NumberInput.parse(draft.quantity) != held.quantity {
        Button("All") { draft.quantity = NumberInput.editable(held.quantity) }.linkButton()
          .help("Fill in all \(form.shares(held.quantity))")
      }
    }
  }

  /// The latest price the app has, to take or leave. Only for today: another day had another price.
  @ViewBuilder private func suggestedPrice(_ form: TransactionReading) -> some View {
    if let price = form.suggestedPrice, NumberInput.parse(draft.price) != NumberInput.parse(price) {
      Button("Use \(price)") { draft.price = price }.linkButton()
        .help(
          form.known?.stale == true
            ? String(localized: "The last price MarketPulse saved. It may be out of date.")
            : String(localized: "The latest price MarketPulse has"))
    }
  }

  // MARK: Opening

  private func start() {
    guard !draft.loaded else { return }
    draft.loaded = true
    if let editing {
      draft.load(editing)
      // Of a transfer, the price is what there is to change; in another entry it could be anything.
      if priceOnly { go(to: .price) }
      return
    }
    if let prefill { draft.load(prefill) }
    if draft.account.isEmpty { draft.account = model.desktop?.usualAccount(narrowedTo: accountFilter) ?? "" }
    chooseTarget()
    goToFirstEmpty()
  }

  /// With two accounts, shares can only go to the other one.
  private func chooseTarget() {
    if draft.target == draft.account { draft.target = "" }
    let others = accounts.filter { String($0.id) != draft.account }
    if draft.type == "TRANSFER", editing == nil, draft.target.isEmpty, !draft.account.isEmpty, others.count == 1 {
      draft.target = String(others[0].id)
    }
  }

  private func goToFirstEmpty() {
    let entry = draft.entry
    if entry.needsSymbol && draft.symbol.isEmpty { return go(to: .symbol) }
    switch draft.type {
    case "SPLIT": go(to: .ratio)
    case "BUY", "SELL", "DRIP", "TRANSFER": go(to: draft.quantity.isEmpty ? .quantity : .price)
    default: go(to: .amount)
    }
  }

  private func go(to field: TransactionEntry.Field) {
    // Once the fields that were just put on the screen are there.
    DispatchQueue.main.async {
      if field == .symbol { symbolFocused = true } else { focus = field }
    }
  }

  // MARK: Saving

  private func save(_ form: TransactionReading, another: Bool = false) {
    if draft.request == nil, let field = TransactionEntry.Field.allCases.first(where: { form.problems[$0] != nil }) {
      draft.attempted = true
      AccessibilityNotification.Announcement(form.problems[field] ?? "").post()
      go(to: field)
      return
    }
    draft.saved = nil
    if let editing {
      // An edit sets the same values again when repeated, so it needs no save receipt.
      let args = form.entry.editArguments(id: editing.id, revision: editing.revisionArguments)
      Task {
        if await model.perform(
          args, success: String(localized: "Transaction updated"),
          privateFailure: TransactionSaveResult.privateRejection)
        {
          dismiss()
        }
      }
      return
    }
    let attempt = draft.request ?? TransactionSaveRequest(arguments: form.entry.arguments())
    draft.request = attempt
    Task {
      switch await model.recordTransaction(attempt) {
      case .recorded, .recovered:
        guard another else { return dismiss() }
        draft.startAnother(after: form.summary)
        goToFirstEmpty()
      case .notRecorded: draft.request = nil
      case .unknown: break
      }
    }
  }
}

/// The types people record most, and the others in a menu that says which one is chosen.
private struct TransactionTypePicker: View {
  @Binding var type: String

  /// The type chosen in the menu, by its short name when the full one would push the others off the sheet.
  private var chosen: String? {
    guard !TransactionEntry.usualTypes.contains(type) else { return nil }
    let title = TransactionEntry.title(type)
    return title.count > 20 ? TransactionEntry.label(type) : title
  }

  var body: some View {
    let usual = TransactionEntry.usualTypes
    let others = TransactionEntry.types.filter { !usual.contains($0) }
    HStack(spacing: 8) {
      Picker("Type", selection: Binding(get: { usual.contains(type) ? type : nil }, set: { type = $0 ?? type })) {
        ForEach(usual, id: \.self) { Text(verbatim: TransactionEntry.label($0)).tag(String?.some($0)) }
      }.pickerStyle(.segmented).labelsHidden()
      Menu {
        Picker("Type", selection: $type) {
          ForEach(others, id: \.self) { Text(verbatim: TransactionEntry.title($0)).tag($0) }
        }.pickerStyle(.inline).labelsHidden()
      } label: {
        Text(verbatim: chosen ?? String(localized: "More"))
      }
      .fixedSize().help("Other types of transaction").accessibilityLabel("Other types of transaction")
      .accessibilityValue(usual.contains(type) ? "" : TransactionEntry.title(type))
    }
  }
}

/// What the form reads from what's filled in and from the ledger, worked out once each time it redraws.
private struct TransactionReading {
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
    let known = entry.needsSymbol ? KnownSymbol(symbol, in: desktop) : nil
    var code = FormSummary.currency(
      of: entry, account: from, assets: desktop?.assets, known: known, storedSymbol: editing?.symbol ?? "")
    let other = [code, entry.needsSymbol ? known?.priceCurrency : nil].contains { $0 != nil && $0 != from?.currency }
    showsCurrency = entry.usesCurrency && (draft.asksCurrency || (other && from != nil) || !draft.fxRate.isEmpty)
    // There's nothing to convert in CAD.
    showsRate = showsCurrency && entry.usesFxRate && code != "CAD"
    if !showsRate {
      entry.fxRate = ""
    } else if !draft.fxRate.isEmpty && entry.currencyCode.isEmpty, let known = code {
      // The rate converts the currency on screen, so that one goes with it.
      entry.currency = known
    }
    // Not while it's being typed.
    if let typed = code, !CurrencyInput.isValid(typed) { code = nil }
    let held = desktop?.positions.first { String($0.accountId) == entry.account && $0.symbol == symbol }

    self.entry = entry
    account = from
    self.known = known
    self.held = held
    self.code = code
    self.transferNote = transferNote
    problems = entry.problems()
    summary = FormSummary.transaction(entry, accounts: accounts, code: code, privacy: privacy)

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
        .number.grouping(.never).precision(.fractionLength(2...(price < 1 ? 6 : 4))))
    } else {
      suggestedPrice = nil
    }
  }

  /// A field's name with the currency it's in.
  func named(_ field: String) -> String { code.map { "\(field) (\($0))" } ?? field }

  func shares(_ quantity: Double) -> String { privacy ? Format.mask : Self.shares(quantity) }

  private static func shares(_ quantity: Double) -> String {
    quantity.formatted(.number.precision(.fractionLength(0...6)))
  }
}

private final class TransactionSheetDraft: ObservableObject {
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
  @Published var type = "BUY"
  @Published var account = ""
  @Published var target = ""
  @Published var symbol = ""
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
    TransactionEntry(
      type: type, account: account, target: target, date: LedgerDate.string(date), symbol: symbol,
      quantity: quantity, price: price, amount: amount,
      fees: fees.trimmingCharacters(in: .whitespaces).isEmpty ? "0" : fees, currency: currency, fxRate: fxRate,
      note: note, splitNew: splitNew, splitOld: splitOld)
  }

  func load(_ t: DesktopTransaction) {
    type = t.type
    account = String(t.accountId)
    target = t.targetAccountId.map(String.init) ?? ""
    symbol = t.symbol
    quantity = NumberInput.editable(t.quantity)
    // A transfer without a market price stores 0: show the field blank, as when it was recorded.
    price = t.type == "TRANSFER" && t.price == 0 ? "" : NumberInput.editable(t.price)
    amount = NumberInput.editable(t.amount)
    fees = t.fees == 0 ? "" : NumberInput.editable(t.fees)
    currency = t.currency
    fxRate = t.fxRate.map { NumberInput.editable($0) } ?? ""
    note = t.note
    date = LedgerDate.date(t.date) ?? date
  }

  func load(_ entry: TransactionEntry) {
    type = entry.type
    account = entry.account
    target = entry.target
    symbol = entry.symbol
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
  }

  /// Ready for the next entry, of the same type in the same account on the same day.
  func startAnother(after summary: FormSummary?) {
    request = nil
    attempted = false
    asksCurrency = false
    saved = summary?.text
    symbol = ""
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

extension DesktopPayload {
  /// The account a new entry starts in: the only one, the one the window is narrowed to, the one named in
  /// Settings › Portfolio, or the one the latest entry went to.
  func usualAccount(narrowedTo filter: Int) -> String {
    if accounts.count == 1 { return String(accounts[0].id) }
    let latest = activity.max { $0.id < $1.id }?.accountId
    return [filter, settings?.defaultAccountId, latest].compactMap { $0 }
      .first { id in accounts.contains { $0.id == id } }.map(String.init) ?? ""
  }
}
