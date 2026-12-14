import SwiftUI

struct ActivityWorkspace: View {
  let payload: DesktopPayload
  @ObservedObject var model: StatusModel
  @Binding var search: String
  @Binding var accountFilter: Int
  let edit: (DesktopTransaction) -> Void
  @StateObject private var draft = ActivityWorkspaceDraft()
  private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var rows: [DesktopTransaction] {
    return payload.activity.filter {
      (accountFilter == 0 || $0.accountId == accountFilter)
        && (query.isEmpty
          || "\($0.date) \($0.symbol) \($0.type) \(TransactionEntry.label($0.type)) \($0.note)"
            .localizedCaseInsensitiveContains(query)
          || accountName($0.accountId, payload).localizedCaseInsensitiveContains(query)
          || $0.targetAccount.localizedCaseInsensitiveContains(query)
          || shownDay($0.date).localizedCaseInsensitiveContains(query))
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        AccountFilter(accounts: payload.accounts, selected: $accountFilter)
        if let id = draft.selection, let t = only([id]) {
          Button("Edit…") { edit(t) }.disabled(!canEdit(t))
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
          if let t = only(ids) {
            Button("Edit…") { edit(t) }.disabled(!canEdit(t))
            Button("Delete…", role: .destructive) { draft.deleting = t }.disabled(!model.canEdit)
          }
        } primaryAction: { ids in
          if let t = only(ids), canEdit(t) { edit(t) }
        }
        .onDeleteCommand {
          if model.canEdit, let id = draft.selection, let t = only([id]) { draft.deleting = t }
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

  private func only(_ ids: Set<Int>) -> DesktopTransaction? {
    ids.count == 1 ? rows.first { ids.contains($0.id) } : nil
  }
  /// DRIPs, splits and returns of capital can be deleted and recorded again, not edited; a transfer, only its price.
  private func canEdit(_ t: DesktopTransaction) -> Bool {
    model.canEdit && TransactionEntry.editableTypes.contains(t.type)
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
}
