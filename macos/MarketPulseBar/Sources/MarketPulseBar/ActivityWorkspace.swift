import SwiftUI

final class ActivityDraft: ObservableObject {
  @Published var selection: Set<Int> = []
  @Published var search = ""
  /// The search the rows show: the field's, once the typing pauses.
  @Published var shownSearch = ""
  /// Newest first until a column header is clicked. The table keeps only the column clicked last.
  @Published var sort = LedgerSort<ActivityColumn>.standard
  @Published var kind = ActivityKind.all
  @Published var period = ActivityPeriod.all
  /// What the confirmation over the table is about, and the one over the details, which may be in a sheet.
  @Published var deleting: DesktopTransaction?
  @Published var deletingShown: DesktopTransaction?
  /// An entry to select once the workspace has its rows, then to scroll to.
  @Published var requested: Int?
  @Published var revealed: Int?

  func show(transaction id: Int) {
    show()
    requested = id
  }

  /// The entries that match, whatever was filtered before.
  func show(search text: String = "", kind: ActivityKind = .all) {
    search = text
    shownSearch = text
    self.kind = kind
    period = .all
    selection = []
    revealed = nil
  }

  var query: String { shownSearch.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// What the rows shown are made from.
  private struct RowsKey: Equatable {
    let ledger: Int
    let query: String
    let account: Int
    let kind: ActivityKind
    let after: String?
    let through: String?
    let sort: LedgerSort<ActivityColumn>
  }
  struct Shown {
    let rows: [DesktopTransaction]
    let sum: ActivitySum
    /// One of them has a quantity, so the table has a column for them. Income has none.
    let counted: Bool
    /// The same for a note.
    let noted: Bool
    /// They may be in different accounts, so it has one for that too.
    let placed: Bool
  }
  private var kept: (key: RowsKey, shown: Shown)?
  private var keptYears: (ledger: Int, years: [Int])?

  /// The entries the search and the filters let through, sorted. Kept until one of those or the ledger
  /// changes, so that selecting a row doesn't go through the whole ledger again.
  @MainActor func shown(_ payload: DesktopPayload, model: StatusModel, account: Int) -> Shown {
    let days = period.days(today: Format.isoDay(.now))
    let key = RowsKey(
      ledger: model.ledgerVersion, query: query, account: account, kind: kind, after: days?.after,
      through: days?.through, sort: sort)
    if let kept, kept.key == key { return kept.shown }
    let found = query.isEmpty ? payload.activity : model.activityIndex?.matches(query, in: payload.activity) ?? []
    let matching = found.filter { t in
      (account == 0 || t.accountId == account || t.targetAccountId == account) && kind.includes(t.type)
        && (days.map { $0.after < t.date && t.date <= $0.through } ?? true)
    }
    let shown = Shown(
      rows: sort.sorted(matching, accounts: payload.accounts), sum: ActivitySum(matching),
      counted: matching.contains { $0.quantity != 0 || $0.type == "SPLIT" },
      noted: matching.contains { !$0.note.isEmpty },
      placed: (account == 0 && payload.accounts.count > 1) || matching.contains { $0.type == "TRANSFER" })
    kept = (key, shown)
    return shown
  }

  @MainActor func years(_ payload: DesktopPayload, model: StatusModel) -> [Int] {
    if let keptYears, keptYears.ledger == model.ledgerVersion { return keptYears.years }
    let years = ActivityPeriod.years(in: payload.activity)
    keptYears = (model.ledgerVersion, years)
    return years
  }
}

/// What Activity asks of the window about one entry.
struct ActivityActions {
  let edit: (DesktopTransaction) -> Void
  /// Opens the form filled in like an entry, for today.
  let duplicate: (DesktopTransaction) -> Void
  let show: (Place) -> Void
  let openDetails: () -> Void
  let toggleDetails: () -> Void
  let closeDetails: () -> Void
}

struct ActivityWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  /// Not observed: the window redraws this workspace when the ledger changes.
  let model: StatusModel
  @ObservedObject var draft: ActivityDraft
  @Binding var accountFilter: Int
  let actions: ActivityActions

  /// How a row is laid out: each part of an entry in a column; its type and symbol in one, without the price
  /// and the note; or, in the narrowest windows, two lines.
  private enum Shape { case columns, short, folded }

  private var shape: Shape {
    switch width - 2 * Studio.margin {
    case 800...: .columns
    case 600...: .short
    default: .folded
    }
  }

  private func columns(_ shape: Shape, _ shown: ActivityDraft.Shown) -> LedgerColumns<ActivityColumn> {
    let room = width - 2 * Studio.margin
    let date = LedgerColumn<ActivityColumn>.text(.date, String(localized: "Date"), width: 84, sorts: .reverse)
    let entry = LedgerColumn<ActivityColumn>.text(.type, String(localized: "Entry"), sorts: .forward)
    func quantity(_ width: CGFloat) -> [LedgerColumn<ActivityColumn>] {
      shown.counted ? [.figure(.quantity, String(localized: "Quantity"), width: width)] : []
    }
    let amount = LedgerColumn<ActivityColumn>.figure(.amount, String(localized: "Amount"), width: 112)
    func account(_ width: CGFloat?) -> [LedgerColumn<ActivityColumn>] {
      shown.placed ? [.text(.account, String(localized: "Account"), width: width, sorts: .forward)] : []
    }
    switch shape {
    case .folded: return LedgerColumns([date, entry, amount])
    case .short: return LedgerColumns([date, entry] + account(104) + quantity(76) + [amount])
    case .columns:
      // The last one with words takes what the others leave: the note, else the account, else the type.
      let noted = shown.noted && room >= 900
      let type = LedgerColumn<ActivityColumn>.text(
        .type, String(localized: "Type"), width: noted || shown.placed ? 132 : nil, sorts: .forward)
      let symbol = LedgerColumn<ActivityColumn>.text(
        .symbol, String(localized: "Symbol"), width: 72, sorts: .forward)
      let note: [LedgerColumn<ActivityColumn>] = noted ? [.text(.note, String(localized: "Note"))] : []
      return LedgerColumns(
        [date, type, symbol] + quantity(128) + account(noted ? min(200, max(112, room * 0.13)) : nil) + note + [amount])
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if payload.activity.isEmpty {
        EmptyLine(String(localized: "What you record or import is listed here.")) {
          Button("Import CSV…") { model.chooseImport() }.prominentButton().needsEditing()
        }.padding(.horizontal, Studio.margin).padding(.top, 20)
        Spacer(minLength: 0)
      } else {
        let shown = draft.shown(payload, model: model, account: accountFilter)
        FilterBar(clear: accountFilter != 0 || draft.kind != .all || draft.period != .all ? clear : nil) {
          filters
        } trailing: {
          LedgerSearchField(prompt: String(localized: "Search activity"), text: $draft.search)
        }.padding(.horizontal, Studio.margin).padding(.top, 12).padding(.bottom, 8)
        if shown.rows.isEmpty {
          EmptyLine(String(localized: "No transactions match.")) {
            Button("Clear filters", action: clear)
          }.padding(.horizontal, Studio.margin)
          Spacer(minLength: 0)
        } else {
          table(shown)
          LedgerNote(summary(shown)).monospacedDigit().padding(.horizontal, Studio.margin).padding(.bottom, 12)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .modifier(DeleteEntry(payload: payload, model: model, draft: draft, entry: $draft.deleting))
    .task(id: draft.search) {
      // Filling the table is slow in a long ledger, so it waits for a pause in the typing. A cleared search
      // shows at once.
      guard draft.shownSearch != draft.search else { return }
      if !draft.search.isEmpty {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
      draft.shownSearch = draft.search
    }
    .onChange(of: draft.requested, initial: true) { _, id in
      guard let id else { return }
      draft.requested = nil
      guard payload.activity.contains(where: { $0.id == id }) else { return }
      draft.selection = [id]
      draft.revealed = id
      actions.openDetails()
    }
    // Coming back finds the table where it was left.
    .onDisappear { draft.revealed = nil }
  }

  private func clear() {
    (draft.search, draft.shownSearch, draft.kind, draft.period) = ("", "", .all, .all)
    accountFilter = 0
  }

  @ViewBuilder private var filters: some View {
    if payload.accounts.count > 1 {
      FilterMenu(
        String(localized: "Account"), selection: $accountFilter,
        options: [.init(id: 0, label: String(localized: "All accounts"))]
          + payload.accounts.map { .init(id: $0.id, label: $0.name) })
    }
    FilterMenu(
      String(localized: "Type"), selection: $draft.kind,
      options: ActivityKind.allCases.map { .init(id: $0, label: $0.label) })
    let year = Calendar(identifier: .gregorian).component(.year, from: .now)
    FilterMenu(
      String(localized: "Dates"), selection: $draft.period,
      options: [
        .init(id: .all, label: String(localized: "All dates")),
        .init(id: .year(year), label: String(localized: "This year")),
        .init(id: .lastTwelveMonths, label: String(localized: "Last 12 months")),
      ]
        + draft.years(payload, model: model).filter { $0 != year }.map { .init(id: .year($0), label: String($0)) })
  }

  /// How many entries there are, or how many are selected, and what they add up to: in one currency only.
  private func summary(_ shown: ActivityDraft.Shown) -> String {
    let all = shown.rows.count
    var (count, sum) = (
      all == 1 ? String(localized: "1 transaction") : String(localized: "\(all) transactions"), shown.sum
    )
    if draft.selection.count > 1 {
      let selected = shown.rows.filter { draft.selection.contains($0.id) }
      (count, sum) = (String(localized: "\(selected.count) of \(all) selected"), ActivitySum(selected))
    } else if sum.currencies.count > 1 {
      // Which is why there's no sum.
      count = String(localized: "\(count) recorded in \(sum.currencies.sorted().formatted(.list(type: .and)))")
    }
    return [count, sum.shown(privacy: payload.status.privacy)].compactMap { $0 }.joined(separator: " · ")
  }

  private func table(_ shown: ActivityDraft.Shown) -> some View {
    let shape = self.shape
    return LedgerTable(
      shown.rows, columns: columns(shape, shown), selection: $draft.selection, sort: $draft.sort,
      revealed: draft.revealed
    ) { t, column in
      cell(column, t, shape: shape, placed: shown.placed)
    }
    .contextMenu(forSelectionType: DesktopTransaction.ID.self) { ids in
      if let t = only(ids, in: shown.rows) {
        Button("Show details") {
          draft.selection = [t.id]
          actions.openDetails()
        }
        Divider()
        Button("Edit…") { actions.edit(t) }.disabled(!t.editable).needsEditing(model.menu)
        Button("Duplicate…") { actions.duplicate(t) }
          .disabled(!TransactionEntry.types.contains(t.type)).needsEditing(model.menu)
        Divider()
        Button("Delete…", role: .destructive) { draft.deleting = t }.needsEditing(model.menu)
      }
    } primaryAction: { ids in
      guard let t = only(ids, in: shown.rows) else { return }
      if model.canEdit && t.editable {
        actions.edit(t)
      } else {
        // They say why it can't be edited.
        draft.selection = [t.id]
        actions.openDetails()
      }
    }
    .onDeleteCommand {
      if model.canEdit, let t = only(draft.selection, in: shown.rows) { draft.deleting = t }
    }
    .onKeyPress(.space) {
      guard !draft.selection.isEmpty else { return .ignored }
      actions.toggleDetails()
      return .handled
    }
    .onExitCommand { draft.selection = [] }
  }

  @ViewBuilder private func cell(
    _ column: ActivityColumn, _ t: DesktopTransaction, shape: Shape, placed: Bool
  ) -> some View {
    let privacy = payload.status.privacy
    switch column {
    case .date: LedgerCell(shownDay(t.date), tint: Studio.muted)
    case .type:
      switch shape {
      case .columns:
        let words = TransactionEntry.words(t.type)
        LedgerCell(TransactionEntry.column(t.type), spoken: words).help(words)
      case .short:
        // A long type is cut short, not the symbol after it.
        HStack(spacing: 4) {
          LedgerCell(TransactionEntry.column(t.type), spoken: t.title)
          if !t.symbol.isEmpty { LedgerCell(t.symbol).layoutPriority(1).accessibilityHidden(true) }
        }.help(t.title)
      case .folded:
        let detail = [t.shownQuantity(privacy: privacy), placed ? t.accounts(payload) : "", t.note]
          .filter { !$0.isEmpty }.joined(separator: " · ")
        LedgerCell(t.title, detail: detail).help(detail)
      }
    case .symbol: LedgerCell(t.symbol)
    case .quantity:
      if shape == .short {
        LedgerCell(t.shownQuantity(privacy: privacy, priced: false)).help(t.shownQuantity(privacy: privacy))
      } else {
        LedgerCell(t.shownQuantity(privacy: privacy))
      }
    case .account: LedgerCell(t.accounts(payload), tint: Studio.muted).help(t.accounts(payload))
    case .note: LedgerCell(t.note, tint: Studio.muted).help(t.note)
    case .amount:
      // Ink whichever way the money goes: red is for losses. The rate the broker charged is under it.
      LedgerCell(t.shownAmount(privacy: privacy), detail: t.fxRateLabel)
    }
  }

  private func only(_ ids: Set<Int>, in rows: [DesktopTransaction]) -> DesktopTransaction? {
    ids.count == 1 ? rows.first { ids.contains($0.id) } : nil
  }
}

/// Asks before deleting `entry`, over the view it's on.
private struct DeleteEntry: ViewModifier {
  let payload: DesktopPayload
  /// Not observed: for the action only.
  let model: StatusModel
  let draft: ActivityDraft
  @Binding var entry: DesktopTransaction?
  /// Once it's gone.
  var deleted: () -> Void = {}

  func body(content: Content) -> some View {
    content.confirmationDialog(
      "Delete this transaction?", isPresented: Binding(get: { entry != nil }, set: { if !$0 { entry = nil } }),
      presenting: entry
    ) { t in
      Button("Delete", role: .destructive) {
        Task {
          guard
            await model.perform(
              ["txn", "delete", "--yes"] + t.revisionArguments + ["--", String(t.id)],
              success: String(localized: "Transaction deleted"),
              privateFailure: String(localized: "Couldn't delete this transaction. Check the ledger and try again."))
          else { return }
          draft.selection.remove(t.id)
          deleted()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { t in
      Text(
        "\(describe(t)). Holdings, cost base, and gains are worked out again without it. This can't be undone."
      )
    }
  }

  private func describe(_ t: DesktopTransaction) -> String {
    [
      shownDay(t.date), t.shortTitle, activityAmount(t, privacy: payload.status.privacy), t.fxRateLabel ?? "",
      accountName(t.accountId, payload),
    ].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

/// The selected entries, beside the table or over it: everything recorded about one, or what several add up to.
struct ActivityDetails: View {
  let payload: DesktopPayload
  /// Not observed: for actions only.
  let model: StatusModel
  @ObservedObject var draft: ActivityDraft
  let actions: ActivityActions

  var body: some View {
    let selected = payload.activity.filter { draft.selection.contains($0.id) }
    let privacy = payload.status.privacy
    if selected.count == 1 {
      details(selected[0])
    } else if selected.count > 1 {
      DetailsPage {
        let sum = ActivitySum(selected)
        DetailsHeading(
          title: String(localized: "\(selected.count) transactions"), subtitle: String(localized: "Selected"),
          figure: nil
        ) {}
        if let currency = sum.currencies.first, let moneyIn = sum.moneyIn, let moneyOut = sum.moneyOut {
          VStack(alignment: .leading, spacing: 0) {
            if moneyIn > 0 {
              LedgerFact(
                name: String(localized: "Money in"),
                value: Format.money(moneyIn, currency, privacy: privacy, sign: true))
            }
            if moneyOut > 0 {
              LedgerFact(
                name: String(localized: "Money out"),
                value: Format.money(-moneyOut, currency, privacy: privacy, sign: true))
            }
            if sum.withFees { LedgerNote(String(localized: "With the fees on your trades.")) }
          }
        } else if sum.currencies.count > 1 {
          Text("They're in more than one currency, so there's no total.").foregroundStyle(Studio.muted)
        }
      } actions: {
        EmptyView()
      }
    } else {
      DetailsPage {
        EmptyLine(String(localized: "Select a transaction to see its details."))
      } actions: {
        EmptyView()
      }
    }
  }

  private func details(_ t: DesktopTransaction) -> some View {
    let privacy = payload.status.privacy
    let amount = t.shownAmount(privacy: privacy)
    return DetailsPage {
      DetailsHeading(
        title: t.title,
        subtitle: String(localized: "\(shownDay(t.date)), in \(accountName(t.accountId, payload))"),
        figure: amount.isEmpty ? nil : amount
      ) {
        if let effect = t.effect { Text(verbatim: effect).foregroundStyle(Studio.muted) }
      }
      VStack(spacing: 0) { facts(t) }
      if !t.symbol.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          // Those sold too: Holdings has their details, without a row.
          if payload.securities?.contains(where: { $0.symbol == t.symbol }) == true {
            Button("Show \(t.symbol) in Holdings") { actions.show(.holding(t.symbol)) }.linkButton()
          }
          Button("Show all \(t.symbol) activity") { actions.show(.activity(t.symbol)) }.linkButton()
        }
      }
      if !t.editable {
        Text("This type of entry can't be edited. Delete it and record it again to change it.")
          .font(Studio.note).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
      }
    } actions: {
      Group {
        Button("Edit…") { actions.edit(t) }.disabled(!t.editable)
        Button("Duplicate…") { actions.duplicate(t) }.disabled(!TransactionEntry.types.contains(t.type))
        Button("Delete…", systemImage: "trash", role: .destructive) { draft.deletingShown = t }
          .labelStyle(.iconOnly).help("Delete this transaction…")
      }.needsEditing()
    }
    .modifier(
      DeleteEntry(
        payload: payload, model: model, draft: draft, entry: $draft.deletingShown, deleted: actions.closeDetails))
  }

  /// Every decimal recorded.
  private static func exact(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...12))) }
  private static func exact(_ price: Double, _ currency: String) -> String {
    // A transfer can have a price without a currency.
    currency.isEmpty ? exact(price) : price.formatted(.currency(code: currency).precision(.fractionLength(2...12)))
  }

  @ViewBuilder private func facts(_ t: DesktopTransaction) -> some View {
    let privacy = payload.status.privacy
    if t.type == "TRANSFER" {
      LedgerFact(name: String(localized: "From"), value: accountName(t.accountId, payload))
      LedgerFact(name: String(localized: "To"), value: t.shownTarget)
    }
    if t.quantity != 0 {
      LedgerFact(name: String(localized: "Quantity"), value: privacy ? Format.mask : Self.exact(t.quantity))
    }
    if t.type == "SPLIT" { LedgerFact(name: String(localized: "Ratio"), value: t.shownQuantity(privacy: false)) }
    if t.price != 0 && t.type != "VALUATION" {
      // Part of what it cost, so masked with it.
      LedgerFact(
        name: t.type == "TRANSFER" ? String(localized: "Market price") : String(localized: "Price"),
        value: privacy ? Format.mask : Self.exact(t.price, t.currency))
    } else if t.type == "TRANSFER" {
      LedgerFact(name: String(localized: "Market price"), value: String(localized: "Not recorded"))
    }
    if t.fees != 0 {
      LedgerFact(
        name: String(localized: "Fees"), value: Format.money(t.fees, t.currency, privacy: privacy),
        detail: String(localized: "Not in the amount above"))
    }
    if let rate = t.fxRateLabel { LedgerFact(name: String(localized: "Exchange rate"), value: rate) }
    if t.type != "SPLIT", !t.currency.isEmpty {
      LedgerFact(name: String(localized: "Currency"), value: t.currency)
    }
    if !t.note.isEmpty { LedgerFact(name: String(localized: "Note"), value: t.note) }
    LedgerFact(name: String(localized: "Entry number"), value: String(t.id))
  }
}

extension ActivitySum {
  /// "+$1,200.00 in, -$300.00 out, fees included", or the one of them there is. nil when no money moved, or in more
  /// than one currency.
  fileprivate func shown(privacy: Bool) -> String? {
    guard !privacy, let currency = currencies.first, let moneyIn, let moneyOut else { return nil }
    let received = Format.money(moneyIn, currency, privacy: false, sign: true)
    let paid = Format.money(-moneyOut, currency, privacy: false, sign: true)
    let parts = [
      moneyIn > 0 ? String(localized: "\(received) in") : nil, moneyOut > 0 ? String(localized: "\(paid) out") : nil,
    ].compactMap { $0 }
    guard !parts.isEmpty else { return nil }
    return (parts + (withFees ? [String(localized: "fees included")] : [])).joined(separator: ", ")
  }
}

// What Activity and an account's details say about an entry.
extension DesktopTransaction {
  /// DRIPs, splits and returns of capital can be deleted and recorded again, not edited; a transfer, only
  /// its price.
  var editable: Bool { TransactionEntry.editableTypes.contains(type) }

  /// "Sell INTC", "Reinvested dividend XEQT.TO".
  var title: String { [TransactionEntry.words(type), symbol].filter { !$0.isEmpty }.joined(separator: " ") }
  /// The same where there's little room: "DRIP XEQT.TO".
  var shortTitle: String { [TransactionEntry.label(type), symbol].filter { !$0.isEmpty }.joined(separator: " ") }

  /// The account, and for a transfer the one it went to.
  func accounts(_ payload: DesktopPayload) -> String {
    let source = accountName(accountId, payload)
    return type == "TRANSFER" ? "\(source) → \(shownTarget)" : source
  }

  /// "12 at 107.54", or "12" alone, or a split's "2 for 1".
  func shownQuantity(privacy: Bool, priced: Bool = true) -> String {
    if type == "SPLIT" {
      let shares = TransactionEntry.shareCounts(ratio)
      return shares.new.isEmpty ? "—" : String(localized: "\(shares.new) for \(shares.old)")
    }
    guard quantity != 0 else { return "" }
    if privacy { return Format.mask }
    let shown = Format.units(quantity)
    return price == 0 || !priced ? shown : String(localized: "\(shown) at \(Format.unitPrice(price))")
  }

  /// `activityAmount` without the quantity, which has a place of its own: empty for what has no value.
  func shownAmount(privacy: Bool) -> String {
    type == "SPLIT" || (type == "TRANSFER" && price == 0) ? "" : activityAmount(self, privacy: privacy)
  }

  /// What the entry did, where its amount alone could be read another way.
  var effect: String? {
    switch type {
    case "DRIP": String(localized: "Reinvested, without moving cash")
    case "TRANSFER": String(localized: "Moved in kind, without moving cash")
    case "ROC": String(localized: "Lowers the cost base")
    case "ACB_INCREASE": String(localized: "Raises the cost base, without moving cash")
    case "VALUATION": String(localized: "The value of one unit that day")
    case "SPLIT": String(localized: "Changes the number of shares, not what they cost")
    default: nil
    }
  }
}
