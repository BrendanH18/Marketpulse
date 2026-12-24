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
        if editing == nil { TransactionTypePicker(type: $draft.chosenType) }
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
    .onChange(of: draft.symbol) { _, _ in draft.symbolChanged() }
    // What was saved has its figures in it.
    .onChange(of: privacy) { _, _ in draft.saved = nil }
    .onChange(of: draft.account) { _, _ in chooseTarget() }
    .onChange(of: draft.type) { _, _ in
      chooseTarget()
      // The field being typed in may be gone. The symbol stays, and typing in it isn't interrupted.
      if focus != nil || (symbolFocused && !draft.entry.needsSymbol) { goToFirstEmpty() }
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
        accountPicker(accountName, selection: $draft.account, .account, from: accounts)
      }
      if transfer {
        FormRow(String(localized: "To account"), note: note(.target, form) ?? form.mixesTarget.map(FormNote.caution)) {
          accountPicker(
            String(localized: "To account"), selection: $draft.target, .target,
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
      } else if !form.entry.symbol.isEmpty {
        FormFact(String(localized: "Symbol"), form.entry.symbolCode)
      }
    }
  }

  private func accountPicker(
    _ name: String, selection: Binding<String>, _ field: TransactionEntry.Field, from accounts: [DesktopAccount]
  ) -> some View {
    Picker(name, selection: selection) {
      if !accounts.contains(where: { String($0.id) == selection.wrappedValue }) {
        Text("Choose account").tag(selection.wrappedValue)
      }
      ForEach(accounts) { Text(verbatim: $0.name).tag(String($0.id)) }
    }.labelsHidden().focused($focus, equals: field)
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
            "Leave blank to use the currency shown. Trades and returns of capital keep the original currency even after a sale. A new symbol uses its listing currency. Without a symbol, the account's currency applies."
        ),
        note: note(.currency, form) ?? form.mixes.map(FormNote.caution) ?? form.heldIn.map(FormNote.help)
      ) {
        Spacer(minLength: 0)
        FormText(name, text: $draft.typedCurrency, prompt: form.code ?? String(localized: "Automatic"))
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
      // Once the symbol is typed: it's unknown on the way to a known one too.
      let unknown = form.currencyUnknown && !symbolFocused
      FormRow("", note: unknown ? .help(String(localized: "Its currency is looked up when you save.")) : nil) {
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
      // French counts them: "1 détenue", "2 détenues".
      Text(
        verbatim: NumberInput.parse(draft.splitOld) == 1
          ? String(localized: "held (1 share)", defaultValue: "held") : String(localized: "held"))
    }
  }

  @ViewBuilder private var whenAndWhy: some View {
    if let editing, priceOnly {
      FormFact(String(localized: "Date"), shownDay(editing.date))
      if !editing.note.isEmpty { FormFact(String(localized: "Note"), editing.note) }
    } else {
      FormRow(String(localized: "Date")) {
        DatePicker("Date", selection: $draft.date, in: ...Date.now, displayedComponents: .date)
          .dayField($draft.date, through: .now)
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
    draft.start(prefill, in: model.desktop, accountFilter: accountFilter)
    goToFirstEmpty()
  }

  private func chooseTarget() {
    if editing == nil { draft.chooseTarget(among: accounts) }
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
      announce(form.problems[field])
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
        // Filled like the chosen segment when it holds the choice. The system's own menu can't be.
        HStack(spacing: 10) {
          Text(verbatim: chosen ?? String(localized: "More")).font(Studio.body)
          Image(systemName: "chevron.down").font(Studio.caption.weight(.semibold)).imageScale(.small)
        }
        .foregroundStyle(chosen == nil ? Studio.text : Color(nsColor: .alternateSelectedControlTextColor))
        .padding(.horizontal, 12).frame(height: 24)
        .background(chosen == nil ? Studio.text.opacity(0.08) : .accentColor, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .fixedSize().help("Other types of transaction").accessibilityLabel("Other types of transaction")
      .accessibilityValue(usual.contains(type) ? "" : TransactionEntry.title(type))
    }
  }
}
