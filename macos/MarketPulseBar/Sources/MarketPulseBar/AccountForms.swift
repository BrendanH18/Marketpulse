import SwiftUI

struct AccountSheet: View {
  private enum Field { case name, currency }
  @StateObject private var draft = AccountSheetDraft()
  @ObservedObject var model: StatusModel
  /// An existing account to change with `marketpulse accounts edit`, instead of creating one.
  var editing: DesktopAccount? = nil
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focus: Field?
  private var name: String { draft.name.trimmingCharacters(in: .whitespaces) }
  private var currency: String { CurrencyInput.normalize(draft.currency) }

  var body: some View {
    SheetLayout(
      title: editing == nil ? String(localized: "New account") : String(localized: "Edit account"), model: model
    ) {
      FormGroup {
        FormRow(
          String(localized: "Name"),
          note: draft.attempted ? nameProblem.map(FormNote.problem) : nil
        ) {
          FormText(String(localized: "Name"), text: $draft.name, prompt: String(localized: "My TFSA"))
            .focused($focus, equals: .name)
        }
        FormRow(String(localized: "Type"), note: typeNote) {
          Picker("Type", selection: $draft.type) {
            ForEach(DesktopAccount.types, id: \.self) { Text(verbatim: DesktopAccount.typeLabel($0)).tag($0) }
          }.labelsHidden()
        }
        FormRow(String(localized: "Institution")) {
          FormText(
            String(localized: "Institution"), text: $draft.institution, prompt: String(localized: "Optional"))
        }
        FormRow(String(localized: "Currency"), note: currencyNote) {
          FormText(String(localized: "Currency"), text: $draft.currency).frame(width: 64)
            .focused($focus, equals: .currency)
        }
        FormRow(
          String(localized: "Cash"),
          note: .help(
            draft.cash
              ? String(localized: "Record deposits and withdrawals too: they change the balance, like buys and sells.")
              : String(localized: "Without it, only the account's holdings count."))
        ) {
          Toggle("Track cash balance", isOn: $draft.cash)
        }
      }.disabled(model.saving)
    } buttons: {
      FormButtons(
        editing == nil ? String(localized: "Create account") : String(localized: "Save changes"), model: model,
        save: save
      ) {
        if editing != nil {
          Button("Archive…") { draft.confirmArchive = true }.disabled(!model.canEdit)
            .help("Hide this account everywhere and leave it out of your totals")
        }
      }
    }
    .onAppear {
      if let editing, !draft.loaded {
        draft.load(editing)
      } else if editing == nil {
        // A new account starts at its name; an edit leaves focus alone.
        DispatchQueue.main.async { focus = .name }
      }
    }
    .confirmationDialog(
      "Archive \(editing?.name ?? "")?", isPresented: $draft.confirmArchive, presenting: editing
    ) { account in
      Button("Archive") {
        Task {
          if await model.perform(
            ["accounts", "edit", "--archive"] + account.revisionArguments + ["--", String(account.id)],
            success: String(localized: "Archived \(account.name). You can unarchive it in Settings › Data."))
          {
            dismiss()
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      // Stated whenever it might apply: the engine pauses on any non-zero cash balance in any
      // currency, which the account's net value can't show (balances can offset, or lack a rate).
      Text(
        "It will be hidden everywhere in MarketPulse and left out of your totals. Its transactions are kept, and you can unarchive it in Settings › Data. While it still holds investments or cash, daily net-worth snapshots pause until you move or sell them, or unarchive it."
      )
    }
  }

  private var nameProblem: String? { name.isEmpty ? String(localized: "Enter a name for the account.") : nil }
  private var currencyProblem: String? {
    CurrencyInput.isValid(currency) ? nil : String(localized: "Enter a three-letter currency code, like CAD.")
  }

  private var typeNote: FormNote? {
    guard let editing, draft.type != editing.type else { return nil }
    return .caution(
      String(
        localized:
          "The type decides whether gains in this account are taxable and which contribution room it counts against. Both are worked out again."
      ))
  }

  private var currencyNote: FormNote? {
    if let currencyProblem {
      // Not while the first letters are being typed.
      return draft.attempted || focus != .currency ? .problem(currencyProblem) : nil
    }
    guard let editing, currency != editing.currency, hasActivity(editing) else { return nil }
    return .caution(
      String(
        localized:
          "Entries saved without a currency of their own are read in the account's currency, so changing it can change what they're worth."
      ))
  }

  private func save() {
    if let problem = nameProblem ?? currencyProblem {
      draft.attempted = true
      announce(problem)
      focus = nameProblem != nil ? .name : .currency
      return
    }
    let success = editing == nil ? String(localized: "Account created") : String(localized: "Account updated")
    Task { if await model.perform(arguments, success: success) { dismiss() } }
  }

  private var arguments: [String] {
    guard let editing else {
      return [
        "accounts", "add", "--type", draft.type, "--currency", currency, "--institution", draft.institution,
      ] + (draft.cash ? ["--track-cash"] : []) + ["--", name]
    }
    // Every field the form shows, so the account ends up exactly as the form reads.
    return [
      "accounts", "edit", "--name", name, "--type", draft.type, "--currency", currency,
      "--institution", draft.institution, draft.cash ? "--track-cash" : "--no-track-cash",
    ] + editing.revisionArguments + ["--", String(editing.id)]
  }

  private func hasActivity(_ account: DesktopAccount) -> Bool {
    model.desktop?.activity.contains { $0.accountId == account.id } ?? false
  }
}

private final class AccountSheetDraft: ObservableObject {
  /// Whether `load` has filled in the account being edited (only once, so edits aren't reset).
  var loaded = false
  /// Save was tried with something missing: say what.
  @Published var attempted = false
  @Published var name = ""
  @Published var type = "TFSA"
  @Published var currency = "CAD"
  @Published var institution = ""
  @Published var cash = false
  @Published var confirmArchive = false

  func load(_ account: DesktopAccount) {
    loaded = true
    name = account.name
    type = account.type
    currency = account.currency
    institution = account.institution
    cash = account.trackCash
  }
}

/// Contribution room as CRA reported it on January 1 of a year (`marketpulse accounts room`).
struct RoomSheet: View {
  private enum Field { case amount }
  @StateObject private var draft = RoomSheetDraft()
  @ObservedObject var model: StatusModel
  let type: String
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focus: Field?
  private static let currentYear = Calendar.current.component(.year, from: .now)
  private var privacy: Bool { model.status?.privacy ?? false }
  private var saved: ContributionRoom? { model.desktop?.room.first { $0.accountType == draft.type } }
  private var years: [Int] {
    Array(stride(from: Self.currentYear, through: min(ContributionRoom.firstYear(draft.type), draft.year), by: -1))
  }

  var body: some View {
    SheetLayout(title: String(localized: "Contribution room"), model: model) {
      FormGroup {
        FormRow(String(localized: "Account type")) {
          Picker("Account type", selection: $draft.type) {
            ForEach(ContributionRoom.types, id: \.self) { Text(verbatim: DesktopAccount.typeLabel($0)).tag($0) }
          }.labelsHidden()
        }
        FormRow(String(localized: "On January 1,")) {
          Picker("On January 1,", selection: $draft.year) {
            ForEach(years, id: \.self) { Text(verbatim: String($0)).tag($0) }
          }.labelsHidden()
        }
        FormNumber(
          String(localized: "Room in CAD"), text: $draft.amount, focus: $focus, field: .amount,
          problem: draft.attempted ? problem : nil,
          note: .help(whence))
      }.disabled(model.saving)
      FormMessage(explanation)
    } buttons: {
      FormButtons(String(localized: "Save room"), model: model, save: save)
    }
    .onAppear {
      guard !draft.loaded else { return }
      draft.loaded = true
      draft.type = type
      load()
      DispatchQueue.main.async { focus = .amount }
    }
    .onChange(of: draft.type) { _, _ in load() }
  }

  private var problem: String? {
    NumberInput.parse(draft.amount) == nil
      ? String(localized: "Enter the amount from CRA. It can be zero or less.") : nil
  }

  /// Where the figure comes from, or the one it takes the place of.
  private var whence: String {
    guard let saved else {
      return String(localized: "It's in CRA My Account and on your notice of assessment.")
    }
    let room = Format.money(saved.startingRoom, "CAD", privacy: privacy)
    return String(localized: "Replaces the room you entered before: \(room) on January 1, \(String(saved.asOfYear)).")
  }

  /// What MarketPulse does with the figure, which differs by account type.
  private var explanation: String {
    switch draft.type {
    case "TFSA":
      return
        String(
          localized:
            "Each new year's limit is added for you, and withdrawals are added back the following January. Deposits to your TFSA accounts are subtracted. Enter a negative amount if you've over-contributed."
        )
    case "FHSA":
      return
        String(
          localized:
            "Each year's $8,000 is added for you, with up to $8,000 of unused room carried forward and the $40,000 lifetime limit applied. Deposits to your FHSA accounts are subtracted."
        )
    default:
      return
        String(
          localized:
            "RRSP room doesn't grow on its own here: enter the new figure from each year's notice of assessment. Deposits to your RRSP accounts are subtracted."
        )
    }
  }

  /// One sentence per type, so each language can name the account its own way.
  private var roomSaved: String {
    switch draft.type {
    case "TFSA": return String(localized: "TFSA contribution room saved")
    case "FHSA": return String(localized: "FHSA contribution room saved")
    case "RRSP": return String(localized: "RRSP contribution room saved")
    default: return String(localized: "Contribution room saved")
    }
  }

  private func save() {
    if let problem {
      draft.attempted = true
      announce(problem)
      focus = .amount
      return
    }
    let args = ["accounts", "room", "--", draft.type, String(draft.year), NumberInput.cli(draft.amount)]
    Task { if await model.perform(args, success: roomSaved) { dismiss() } }
  }

  /// The room saved for the chosen type, so it can be corrected; blank when there's none, or privacy mode
  /// hides it.
  private func load() {
    if let saved {
      draft.year = saved.asOfYear
      draft.amount = privacy ? "" : NumberInput.editable(saved.startingRoom)
    } else {
      draft.year = Self.currentYear
      draft.amount = ""
    }
  }
}

private final class RoomSheetDraft: ObservableObject {
  var loaded = false
  @Published var attempted = false
  @Published var type = "TFSA"
  @Published var year = Calendar.current.component(.year, from: .now)
  @Published var amount = ""
}
