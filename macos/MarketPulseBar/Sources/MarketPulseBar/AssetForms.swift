import SwiftUI

/// A GIC or bond (`asset fixed`), an asset valued by hand (`asset manual`), or a new valuation
/// of one (`asset value`). Each records a ledger entry, so it saves with a request ID like a transaction.
struct AssetSheet: View {
  private enum Field: CaseIterable { case account, symbol, value, rate, maturity, currency }
  @StateObject private var draft = AssetSheetDraft()
  @ObservedObject var model: StatusModel
  /// An `AssetEntry.kinds` value.
  let kind: String
  /// The asset a valuation is for.
  var symbol = ""
  /// The account the window is narrowed to, if any: a new asset starts there.
  var accountFilter = 0
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focus: Field?

  private var entry: AssetEntry {
    AssetEntry(
      kind: kind, account: draft.account, symbol: kind == "VALUE" ? symbol : draft.symbol, name: draft.name,
      value: draft.value, rate: draft.rate, date: LedgerDate.string(draft.date),
      maturity: LedgerDate.string(draft.maturity), compounding: draft.compounding, assetClass: draft.assetClass,
      currency: draft.currency)
  }
  private var accounts: [DesktopAccount] { model.desktop?.accounts ?? [] }
  private var privacy: Bool { model.status?.privacy ?? false }
  private var locked: Bool { model.saving || draft.request != nil }
  private var held: DesktopPosition? { model.desktop?.positions.first(where: { $0.symbol == symbol }) }
  /// What the entry's figures are in.
  private var code: String? {
    if kind == "VALUE" { return held?.currency }
    if !entry.currencyCode.isEmpty { return CurrencyInput.isValid(entry.currencyCode) ? entry.currencyCode : nil }
    return accounts.first { String($0.id) == draft.account }?.currency
  }
  /// A new asset can't reuse a symbol: its details would replace the other one's.
  private var taken: Bool {
    guard kind != "VALUE", !entry.symbolCode.isEmpty, let desktop = model.desktop else { return false }
    return desktop.assets?.contains { $0.symbol == entry.symbolCode } == true
      || desktop.positions.contains { $0.symbol == entry.symbolCode }
  }
  private var title: String {
    switch kind {
    case "FIXED": return String(localized: "Add a GIC or bond")
    case "MANUAL": return String(localized: "Add an asset you value yourself")
    default: return String(localized: "Update value")
    }
  }

  var body: some View {
    let problems = problems
    SheetLayout(title: title, model: model) {
      Group {
        if kind == "VALUE" {
          valuation(problems)
        } else {
          FormGroup { identity(problems) }
          FormGroup {
            if kind == "FIXED" { fixedIncome(problems) } else { manual(problems) }
            FormRow(String(localized: "Currency"), note: note(.currency, problems)) {
              Spacer(minLength: 0)
              FormText(
                String(localized: "Currency"), text: $draft.currency, prompt: code ?? String(localized: "Automatic")
              )
              .multilineTextAlignment(.trailing).frame(width: 130).focused($focus, equals: .currency)
            }
          }
        }
      }.disabled(locked)
      FormTotal(summary: summary)
      if draft.request != nil && !model.saving {
        FormMessage(
          String(localized: "The save outcome is unknown. Retry the same entry before changing or closing it."))
      }
    } buttons: {
      FormButtons(
        draft.request != nil
          ? String(localized: "Retry save")
          : kind == "VALUE" ? String(localized: "Save value") : String(localized: "Add asset"),
        model: model, pending: draft.request != nil, save: save)
    }
    .interactiveDismissDisabled(locked)
    .onAppear {
      guard !draft.loaded else { return }
      draft.loaded = true
      draft.account = model.desktop?.usualAccount(for: symbol, narrowedTo: accountFilter) ?? ""
      DispatchQueue.main.async { focus = kind == "VALUE" ? .value : .symbol }
    }
  }

  // MARK: Fields

  @ViewBuilder private func valuation(_ problems: [Field: String]) -> some View {
    FormGroup {
      FormFact(String(localized: "Symbol"), symbol)
      if let held {
        if !held.name.isEmpty && held.name != symbol { FormFact(String(localized: "Name"), held.name) }
        FormFact(
          String(localized: "Current value"), Format.money(held.price, held.currency, privacy: privacy),
          about: String(localized: "Its value in your portfolio uses the latest valuation."))
      }
    }
    FormGroup {
      FormNumber(
        named(String(localized: "New value")), text: $draft.value, focus: $focus, field: .value,
        problem: draft.attempted ? problems[.value] : nil)
      FormRow(String(localized: "Valued on")) {
        DatePicker("Valued on", selection: $draft.date, in: ...Date.now, displayedComponents: .date)
          .dayField($draft.date, through: .now)
      }
    }
  }

  @ViewBuilder private func identity(_ problems: [Field: String]) -> some View {
    FormRow(String(localized: "Account"), note: note(.account, problems)) {
      Picker("Account", selection: $draft.account) {
        if draft.account.isEmpty { Text("Choose account").tag("") }
        ForEach(accounts) { Text(verbatim: $0.name).tag(String($0.id)) }
      }.labelsHidden().focused($focus, equals: .account)
    }
    FormRow(
      String(localized: "Symbol"),
      note: taken && draft.request == nil
        ? .problem(problems[.symbol] ?? "")
        : note(.symbol, problems)
          ?? .help(String(localized: "A short code of your own. It names the asset in Holdings and Activity."))
    ) {
      FormText(
        String(localized: "Symbol"), text: $draft.symbol,
        prompt: kind == "FIXED" ? String(localized: "GIC-2027") : String(localized: "COTTAGE")
      ).focused($focus, equals: .symbol)
    }
    FormRow(String(localized: "Name")) {
      FormText(
        String(localized: "Name"), text: $draft.name,
        prompt: kind == "FIXED" ? String(localized: "2-year GIC") : String(localized: "Family cottage"))
    }
  }

  @ViewBuilder private func fixedIncome(_ problems: [Field: String]) -> some View {
    FormNumber(
      named(String(localized: "Principal")), text: $draft.value, focus: $focus, field: .value,
      problem: draft.attempted ? problems[.value] : nil)
    FormNumber(
      String(localized: "Annual rate (%)"), text: $draft.rate, focus: $focus, field: .rate,
      problem: draft.attempted ? problems[.rate] : nil)
    FormRow(String(localized: "Compounding")) {
      Picker("Compounding", selection: $draft.compounding) {
        ForEach(AssetEntry.compoundings, id: \.self) { Text(verbatim: Self.compoundingLabel($0)).tag($0) }
      }.labelsHidden()
    }
    FormRow(
      String(localized: "Start date"),
      about: String(localized: "The principal is recorded as a purchase on this day.")
    ) {
      DatePicker("Start date", selection: $draft.date, in: ...Date.now, displayedComponents: .date)
        .dayField($draft.date, through: .now)
    }
    FormRow(
      String(localized: "Matures on"), about: String(localized: "It earns interest until then."),
      note: problems[.maturity].map(FormNote.problem)
    ) {
      DatePicker("Matures on", selection: $draft.maturity, displayedComponents: .date)
        .focused($focus, equals: .maturity).dayField($draft.maturity)
    }
  }

  @ViewBuilder private func manual(_ problems: [Field: String]) -> some View {
    FormNumber(
      named(String(localized: "Value")), text: $draft.value, focus: $focus, field: .value,
      about: String(localized: "What it was worth when you acquired it. You can record a new value whenever you like."),
      problem: draft.attempted ? problems[.value] : nil)
    FormRow(String(localized: "Asset class")) {
      Picker("Asset class", selection: $draft.assetClass) {
        ForEach(AssetClassOption.all) { Text(verbatim: $0.localizedLabel).tag($0.key) }
      }.labelsHidden()
    }
    FormRow(String(localized: "Acquired on")) {
      DatePicker("Acquired on", selection: $draft.date, in: ...Date.now, displayedComponents: .date)
        .dayField($draft.date, through: .now)
    }
  }

  private func note(_ field: Field, _ problems: [Field: String]) -> FormNote? {
    draft.attempted ? problems[field].map(FormNote.problem) : nil
  }

  private func named(_ field: String) -> String { code.map { "\(field) (\($0))" } ?? field }

  /// The label for an `AssetEntry.compoundings` value (the value itself goes to the CLI).
  private static func compoundingLabel(_ value: String) -> String {
    switch value {
    case "annual": return String(localized: "Annual")
    case "semiannual": return String(localized: "Semiannual")
    case "quarterly": return String(localized: "Quarterly")
    case "monthly": return String(localized: "Monthly")
    case "simple": return String(localized: "Simple")
    default: return value.capitalized
    }
  }

  // MARK: Saving

  private var problems: [Field: String] {
    let entry = entry
    var problems: [Field: String] = [:]
    let value = NumberInput.parse(entry.value) ?? -1
    if kind == "VALUE" {
      if value < 0 { problems[.value] = String(localized: "Enter an amount of zero or more.") }
      return problems
    }
    if entry.account.isEmpty { problems[.account] = String(localized: "Choose an account.") }
    if entry.symbolCode.isEmpty {
      problems[.symbol] = String(localized: "Enter a symbol for it.")
    } else if taken {
      problems[.symbol] = String(localized: "\(entry.symbolCode) is already in your portfolio. Choose another symbol.")
    }
    if value <= 0 { problems[.value] = String(localized: "Enter an amount greater than zero.") }
    if !entry.currencyCode.isEmpty && !CurrencyInput.isValid(entry.currencyCode) {
      problems[.currency] = String(localized: "Enter a three-letter currency code or leave it blank.")
    }
    if kind == "FIXED" {
      if (NumberInput.parse(entry.rate) ?? -1) < 0 {
        problems[.rate] = String(localized: "Enter a rate of zero or more.")
      }
      if entry.maturity <= entry.date {
        problems[.maturity] = String(localized: "The maturity date must be after the start date.")
      }
    }
    return problems
  }

  private var summary: FormSummary? {
    let entry = entry
    guard problems.isEmpty, entry.isValid(), let value = NumberInput.parse(entry.value) else { return nil }
    let amount = privacy ? Format.mask : FormSummary.exact(value, minimumDecimals: 2)
    let total = code.map { "\(amount) \($0)" } ?? amount
    let day = shownDay(entry.date)
    if kind == "VALUE" {
      return FormSummary(text: String(localized: "Value of \(entry.symbolCode)"), place: day, total: total)
    }
    let account = accounts.first { String($0.id) == entry.account }?.name ?? ""
    let place = "\(account), \(day)"
    guard kind == "FIXED", let rate = NumberInput.parse(entry.rate) else {
      return FormSummary(text: String(localized: "Add \(entry.symbolCode)"), place: place, total: total)
    }
    let percent = (rate / 100).formatted(.percent.precision(.fractionLength(0...4)))
    let until = shownDay(entry.maturity)
    return FormSummary(
      text: String(localized: "Buy \(entry.symbolCode), earning \(percent) until \(until)"), place: place, total: total)
  }

  private func save() {
    // An uncertain save always retries as it was, even once a refresh shows the asset it added.
    if draft.request == nil, let field = Field.allCases.first(where: { problems[$0] != nil }) {
      draft.attempted = true
      announce(problems[field])
      focus = field
      return
    }
    let attempt =
      draft.request ?? TransactionSaveRequest(arguments: entry.arguments(), commandWords: AssetEntry.commandWords)
    draft.request = attempt
    let success =
      kind == "VALUE" ? String(localized: "Value updated") : String(localized: "\(entry.symbolCode) added")
    Task {
      switch await model.recordTransaction(attempt, success: success) {
      case .recorded, .recovered: dismiss()
      case .notRecorded: draft.request = nil
      case .unknown: break
      }
    }
  }
}

private final class AssetSheetDraft: ObservableObject {
  @Published var request: TransactionSaveRequest?
  var loaded = false
  /// Save was tried with something missing: say what, beside each field.
  @Published var attempted = false
  @Published var account = ""
  @Published var symbol = ""
  @Published var name = ""
  /// The principal (GIC or bond), value (an asset you value yourself), or new value (a valuation).
  @Published var value = ""
  @Published var rate = ""
  @Published var date = Date.now
  @Published var maturity = Calendar.current.date(byAdding: .year, value: 1, to: .now) ?? .now
  @Published var compounding = "annual"
  @Published var assetClass = "real_estate"
  @Published var currency = ""
}

/// The asset class a symbol counts toward in Allocation (`marketpulse asset classify`).
struct AssetClassSheet: View {
  @StateObject private var draft = AssetClassSheetDraft()
  @ObservedObject var model: StatusModel
  let symbol: String
  @Environment(\.dismiss) private var dismiss
  /// The class shown in Holdings now: the saved one, or the one the listing reports.
  private var current: String? {
    if let saved = model.desktop?.assets?.first(where: { $0.symbol == symbol })?.assetClass { return saved }
    // Holdings carries the engine's English label; the options' labels may be translated.
    guard let label = model.desktop?.positions.first(where: { $0.symbol == symbol })?.assetClass else { return nil }
    return AssetClassOption.all.first { $0.label == label }?.key
  }

  var body: some View {
    SheetLayout(title: String(localized: "Change asset class"), model: model) {
      FormGroup {
        FormFact(String(localized: "Symbol"), symbol)
        FormRow(
          String(localized: "Asset class"),
          note: .help(String(localized: "Counts in Allocation and toward your targets, in every account."))
        ) {
          Picker("Asset class", selection: $draft.key) {
            ForEach(AssetClassOption.all) { Text(verbatim: $0.localizedLabel).tag($0.key) }
          }.labelsHidden()
        }
      }.disabled(model.saving)
    } buttons: {
      FormButtons(String(localized: "Change class"), model: model, enabled: draft.key != current, save: save)
    }
    .onAppear {
      guard !draft.loaded else { return }
      draft.loaded = true
      draft.key = current ?? "other"
    }
  }

  private func save() {
    let label = AssetClassOption.localizedLabel(draft.key)
    Task {
      let success = String(localized: "\(symbol) counts as \(label)")
      if await model.perform(["asset", "classify", "--", symbol, draft.key], success: success) { dismiss() }
    }
  }
}

private final class AssetClassSheetDraft: ObservableObject {
  var loaded = false
  @Published var key = "other"
}

/// Whether a symbol counts toward the T1135 estimate in Tax (`marketpulse asset foreign`).
struct ForeignPropertySheet: View {
  @StateObject private var draft = ForeignPropertySheetDraft()
  @ObservedObject var model: StatusModel
  let symbol: String
  @Environment(\.dismiss) private var dismiss
  /// Where the setting is saved: a linked listing's pool, since Tax judges the pool by it.
  private var pool: String { IdenticalLink.pool(of: symbol, in: model.desktop?.identicalProperty) }
  /// The saved setting as the CLI spells it: "yes", "no", or "auto" when none is saved.
  private var current: String {
    switch model.desktop?.assets?.first(where: { $0.symbol == pool })?.foreignProperty {
    case true?: return "yes"
    case false?: return "no"
    case nil: return "auto"
    }
  }

  var body: some View {
    SheetLayout(title: String(localized: "Foreign property (T1135)"), model: model) {
      FormGroup {
        FormFact(String(localized: "Symbol"), symbol)
        FormRow(
          String(localized: "In the estimate"),
          note: pool == symbol
            ? nil
            : .help(
              String(
                localized:
                  "\(symbol) shares \(pool)'s cost base, so this setting is saved on \(pool) and applies to both."))
        ) {
          Picker("In the estimate", selection: $draft.setting) {
            Text("Decide by listing").tag("auto")
            Text("Counts as foreign property").tag("yes")
            Text("Doesn't count").tag("no")
          }.pickerStyle(.radioGroup).labelsHidden()
        }
      }.disabled(model.saving)
      FormMessage(
        String(
          localized:
            "By default, what's listed outside Canada counts. GICs, assets you value yourself, crypto and cash don't. Change it for a Canadian company listed in New York, or a foreign one listed in Toronto."
        ))
    } buttons: {
      FormButtons(String(localized: "Save"), model: model, enabled: draft.setting != current, save: save)
    }
    .onAppear {
      guard !draft.loaded else { return }
      draft.loaded = true
      draft.setting = current
    }
  }

  private func save() {
    let setting = draft.setting
    Task {
      // The engine saves a linked listing's setting on its pool, as linked when it saves.
      if await model.perform(["asset", "foreign", "--", symbol, setting], success: success(setting)) { dismiss() }
    }
  }

  private func success(_ setting: String) -> String {
    switch setting {
    case "yes": return String(localized: "\(symbol) counts as foreign property")
    case "no": return String(localized: "\(symbol) doesn't count as foreign property")
    default: return String(localized: "\(symbol) follows the default rule again")
    }
  }
}

private final class ForeignPropertySheetDraft: ObservableObject {
  var loaded = false
  @Published var setting = "auto"
}
