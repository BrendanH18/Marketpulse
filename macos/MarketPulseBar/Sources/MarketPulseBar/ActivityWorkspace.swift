import SwiftUI

struct ActivityWorkspace: View {
  let payload: DesktopPayload
  /// Not observed: the window redraws this workspace when the portfolio or `canEdit` changes.
  let model: StatusModel
  let canEdit: Bool
  @Binding var search: String
  @Binding var accountFilter: Int
  let edit: (DesktopTransaction) -> Void
  @StateObject private var draft = ActivityWorkspaceDraft()
  private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var filtered: Bool { !query.isEmpty || accountFilter != 0 || draft.kind != .all }
  /// Goes through the whole ledger, so `body` asks once and passes the result around.
  private func matching(_ query: String) -> [DesktopTransaction] {
    let searchText = query.isEmpty ? [:] : draft.searchText(payload, ledger: model.taxKey)
    let kind = draft.kind
    let rows = payload.activity.filter {
      (accountFilter == 0 || $0.accountId == accountFilter) && kind.includes($0.type)
        && (query.isEmpty || searchText[$0.id]?.localizedCaseInsensitiveContains(query) == true)
    }
    return draft.order.sorted(rows, accounts: payload.accounts)
  }

  /// The account and type filters, and Edit for the selected entry.
  @ViewBuilder private func filters(_ selected: DesktopTransaction?) -> some View {
    AccountFilter(accounts: payload.accounts, selected: $accountFilter)
    typeFilter
    editButton(selected)
  }

  @ViewBuilder private func editButton(_ selected: DesktopTransaction?) -> some View {
    if let t = selected {
      Button("Edit…") { edit(t) }.disabled(!editable(t))
    } else {
      // Keeps the button's room, so selecting a row never rewraps the bar.
      Button("Edit…") {}.hidden().accessibilityHidden(true)
    }
  }

  private var typeFilter: some View {
    Picker("Type", selection: $draft.kind) {
      ForEach(ActivityKind.allCases) { Text($0.label).tag($0) }
    }.fixedSize()
      .help("Income includes DRIPs. Adjustments are splits, returns of capital, cost base increases and valuations.")
  }

  var body: some View {
    let query = self.query
    let rows = matching(query)
    let selected = draft.selection.flatMap { only([$0], in: rows) }
    let described =
      rows.count == 1
      ? String(localized: "1 transaction · + money in, − money out, in original currency")
      : String(localized: "\(rows.count) transactions · + money in, − money out, in original currency")
    let count = Text(described).font(.system(size: 11)).foregroundStyle(Studio.muted)
    VStack(alignment: .leading, spacing: 16) {
      // On one line where it fits; in a narrow window the filters wrap and the count goes under them.
      // The count wraps without `fixedSize`, for the reason given in `ShellBanner`.
      ViewThatFits(in: .horizontal) {
        HStack {
          filters(selected)
          Spacer(minLength: 16)
          count.lineLimit(1)
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack { filters(selected) }
          count
        }
        VStack(alignment: .leading, spacing: 8) {
          AccountFilter(accounts: payload.accounts, selected: $accountFilter)
          HStack {
            typeFilter
            editButton(selected)
          }
          count
        }
      }.padding(.horizontal, 30)
      table(rows).scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: DesktopTransaction.ID.self) { ids in
          if let t = only(ids, in: rows) {
            Button("Edit…") { edit(t) }.disabled(!editable(t))
            Button("Delete…", role: .destructive) { draft.deleting = t }.disabled(!canEdit)
          }
        } primaryAction: { ids in
          if let t = only(ids, in: rows), editable(t) { edit(t) }
        }
        .onDeleteCommand {
          if canEdit, let id = draft.selection, let t = only([id], in: rows) { draft.deleting = t }
        }
        .overlay {
          if rows.isEmpty {
            if !filtered {
              ContentUnavailableView(
                "No transactions yet", systemImage: "arrow.left.arrow.right",
                description: Text("Record a transaction or import a CSV to see activity here."))
            } else {
              ContentUnavailableView {
                Label("No matching activity", systemImage: "magnifyingglass")
              } description: {
                Text("Try another search, account or type.")
              } actions: {
                Button("Clear filters") {
                  search = ""
                  accountFilter = 0
                  draft.kind = .all
                }
              }
            }
          }
        }
    }
    .confirmationDialog(
      "Delete this transaction?",
      isPresented: Binding(get: { draft.deleting != nil }, set: { if !$0 { draft.deleting = nil } }),
      presenting: draft.deleting
    ) { t in
      Button("Delete", role: .destructive) {
        Task {
          await model.perform(
            ["txn", "delete", "--yes"] + t.revisionArguments + ["--", String(t.id)],
            success: String(localized: "Transaction deleted"),
            privateFailure: String(localized: "Couldn't delete this transaction. Check the ledger and try again."))
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { t in
      Text(
        "\(describe(t)). Holdings, cost base, and gains are worked out again without it. This can't be undone."
      )
    }
    .onGeometryChange(for: Bool.self, of: { $0.size.width < Self.compactBelow }, action: { draft.compact = $0 })
  }

  /// Below this width the full table's columns don't all fit, so the compact one takes its place.
  /// The window opens wide enough for the full table: 1,200 points with the sidebar showing.
  static let compactBelow: CGFloat = 930

  /// Every column in a wide window. In a narrow one, the date, the entry with its account and note
  /// under it, and the amount with its FX rate: the amount stays in sight.
  @ViewBuilder private func table(_ rows: [DesktopTransaction]) -> some View {
    if draft.compact {
      Table(rows, selection: $draft.selection, sortOrder: $draft.sortOrder) {
        TableColumn("Date", sortUsing: ActivityOrder(.date, .reverse)) { t in Text(shownDay(t.date)) }
          .width(min: 80, ideal: 90)
        TableColumn("Entry", sortUsing: ActivityOrder(.type)) { t in entryCell(t) }.width(min: 150, ideal: 220)
        // Amounts are in each entry's own currency, so they don't sort against each other.
        TableColumn("Amount") { t in
          VStack(alignment: .leading, spacing: 3) {
            amountText(t)
            if let rate = t.fxRateLabel {
              Text(rate).font(.system(size: 10)).modifier(RowTint(Studio.muted)).lineLimit(1)
            }
          }.accessibilityElement(children: .combine)
        }.width(min: 105, ideal: 130)
      }
    } else {
      Table(rows, selection: $draft.selection, sortOrder: $draft.sortOrder) {
        TableColumn("Date", sortUsing: ActivityOrder(.date, .reverse)) { t in Text(shownDay(t.date)) }
          .width(min: 85, ideal: 95)
        TableColumn("Type", sortUsing: ActivityOrder(.type)) { t in
          Text(TransactionEntry.label(t.type)).modifier(RowTint(Studio.mint))
        }.width(min: 90, ideal: 105)
        TableColumn("Symbol", sortUsing: ActivityOrder(.symbol)) { t in Text(t.symbol) }.width(min: 65, ideal: 80)
        TableColumn("Account", sortUsing: ActivityOrder(.account)) { t in Text(verbatim: account(t)) }
          .width(min: 150, ideal: 195)
        // Amounts are in each entry's own currency, so they don't sort against each other.
        TableColumn("Amount") { t in amountText(t) }.width(min: 105, ideal: 115)
        // The rate the broker charged, on the entries that have one.
        TableColumn("FX rate") { t in Text(t.fxRateLabel ?? "") }.width(min: 80, ideal: 100)
        TableColumn("Note") { t in Text(t.note) }.width(min: 80, ideal: 120)
      }
    }
  }

  /// The account, and for a transfer the one it went to.
  private func account(_ t: DesktopTransaction) -> String {
    let source = accountName(t.accountId, payload)
    return t.targetAccount.isEmpty ? source : "\(source) → \(t.targetAccount)"
  }

  private func amountText(_ t: DesktopTransaction) -> some View {
    Text(activityAmount(t, privacy: payload.status.privacy)).monospacedDigit().modifier(RowTint(activityColor(t)))
  }

  /// The compact table's entry: its type and symbol, with the account and note underneath.
  private func entryCell(_ t: DesktopTransaction) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        Text(TransactionEntry.label(t.type)).modifier(RowTint(Studio.mint))
        if !t.symbol.isEmpty { Text(t.symbol).fontWeight(.medium) }
      }
      Text(verbatim: [account(t), t.note].filter { !$0.isEmpty }.joined(separator: " · "))
        .font(.system(size: 10)).modifier(RowTint(Studio.muted)).lineLimit(1)
    }.padding(.vertical, 4).accessibilityElement(children: .combine)
  }

  private func only(_ ids: Set<Int>, in rows: [DesktopTransaction]) -> DesktopTransaction? {
    ids.count == 1 ? rows.first { ids.contains($0.id) } : nil
  }
  /// DRIPs, splits and returns of capital can be deleted and recorded again, not edited; a transfer, only its price.
  private func editable(_ t: DesktopTransaction) -> Bool {
    canEdit && TransactionEntry.editableTypes.contains(t.type)
  }
  private func describe(_ t: DesktopTransaction) -> String {
    [
      shownDay(t.date), [TransactionEntry.label(t.type), t.symbol].filter { !$0.isEmpty }.joined(separator: " "),
      activityAmount(t, privacy: payload.status.privacy), t.fxRateLabel ?? "", accountName(t.accountId, payload),
    ].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

private final class ActivityWorkspaceDraft: ObservableObject {
  @Published var selection: Int?
  /// Newest first until a column header is clicked. The table keeps only the column clicked last.
  @Published var order = ActivityOrder.standard
  @Published var kind = ActivityKind.all
  /// The window is narrower than `ActivityWorkspace.compactBelow`.
  @Published var compact = false
  var sortOrder: [ActivityOrder] {
    get { [order] }
    set { order = newValue.first ?? .standard }
  }
  @Published var deleting: DesktopTransaction?
  private var searchText: (ledger: Int?, byEntry: [Int: String]) = (nil, [:])

  /// What a search looks through in each entry: everything its row shows, dates as shown included.
  /// Kept until the ledger changes, since writing out thousands of dates on every keystroke is slow.
  func searchText(_ payload: DesktopPayload, ledger: Int?) -> [Int: String] {
    if let ledger, ledger == searchText.ledger { return searchText.byEntry }
    let accounts = Dictionary(payload.accounts.map { ($0.id, $0.name) }) { first, _ in first }
    var days: [String: String] = [:]
    var byEntry: [Int: String] = [:]
    byEntry.reserveCapacity(payload.activity.count)
    for t in payload.activity {
      let day = days[t.date] ?? shownDay(t.date)
      days[t.date] = day
      // On separate lines, so a search never matches the end of one and the start of the next.
      byEntry[t.id] = [
        "\(t.date) \(t.symbol) \(t.type) \(TransactionEntry.label(t.type)) \(t.note)",
        accounts[t.accountId] ?? accountName(t.accountId, payload), t.targetAccount, day,
      ].joined(separator: "\n")
    }
    searchText = (ledger, byEntry)
    return byEntry
  }
}
