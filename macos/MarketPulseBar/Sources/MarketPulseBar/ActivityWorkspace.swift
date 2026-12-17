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
  /// Goes through the whole ledger, so `body` asks once and passes the result around.
  private func matching(_ query: String) -> [DesktopTransaction] {
    let searchText = query.isEmpty ? [:] : draft.searchText(payload, ledger: model.taxKey)
    return payload.activity.filter {
      (accountFilter == 0 || $0.accountId == accountFilter)
        && (query.isEmpty || searchText[$0.id]?.localizedCaseInsensitiveContains(query) == true)
    }
  }
  var body: some View {
    let query = self.query
    let rows = matching(query)
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        AccountFilter(accounts: payload.accounts, selected: $accountFilter)
        if let id = draft.selection, let t = only([id], in: rows) {
          Button("Edit…") { edit(t) }.disabled(!editable(t))
        }
        Spacer()
        Text(
          rows.count == 1
            ? String(localized: "1 transaction · + money in, − money out, in original currency")
            : String(localized: "\(rows.count) transactions · + money in, − money out, in original currency")
        ).font(
          .system(size: 11)
        )
        .foregroundStyle(Studio.muted)
      }.padding(.horizontal, 30)
      Table(rows, selection: $draft.selection) {
        TableColumn("Date") { t in Text(shownDay(t.date)) }.width(100)
        TableColumn("Type") { t in Text(TransactionEntry.label(t.type)).modifier(RowTint(Studio.mint)) }.width(115)
        TableColumn("Symbol", value: \.symbol).width(85)
        TableColumn("Account") { t in
          let source = accountName(t.accountId, payload)
          let account = t.targetAccount.isEmpty ? source : "\(source) → \(t.targetAccount)"
          Text(verbatim: account)
        }.width(min: 220, ideal: 235)
        TableColumn("Amount") { t in
          Text(activityAmount(t, privacy: payload.status.privacy)).monospacedDigit()
            .modifier(RowTint(activityColor(t)))
        }.width(120)
        // The rate the broker charged, on the entries that have one.
        TableColumn("FX rate") { t in Text(t.fxRateLabel ?? "") }.width(min: 90, ideal: 130)
        TableColumn("Note", value: \.note)
      }.scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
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
            if query.isEmpty && accountFilter == 0 {
              ContentUnavailableView(
                "No transactions yet", systemImage: "arrow.left.arrow.right",
                description: Text("Record a transaction or import a CSV to see activity here."))
            } else {
              NoFilterResults(
                title: String(localized: "No matching activity"), search: $search, account: $accountFilter)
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
