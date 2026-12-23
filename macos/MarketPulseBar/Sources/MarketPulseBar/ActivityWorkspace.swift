import SwiftUI

struct ActivityWorkspace: View {
  let payload: DesktopPayload
  /// Not observed: the window redraws this workspace when the ledger changes.
  let model: StatusModel
  @Binding var search: String
  @Binding var accountFilter: Int
  let edit: (DesktopTransaction) -> Void
  @StateObject private var draft = ActivityWorkspaceDraft()
  private var query: String { (draft.search ?? search).trimmingCharacters(in: .whitespacesAndNewlines) }
  private var filtered: Bool { !query.isEmpty || accountFilter != 0 || draft.kind != .all }
  /// The rows to show. Kept until the ledger, the search, a filter or the order changes, so that
  /// selecting a row doesn't go through the whole ledger again.
  private func matching(_ query: String) -> [DesktopTransaction] {
    let kind = draft.kind
    let key = ActivityWorkspaceDraft.RowsKey(
      ledger: model.ledgerVersion, query: query, account: accountFilter, kind: kind, order: draft.order)
    return draft.rows(key) {
      let found =
        query.isEmpty ? payload.activity : model.activityIndex?.matches(query, in: payload.activity) ?? []
      let rows = found.filter { (accountFilter == 0 || $0.accountId == accountFilter) && kind.includes($0.type) }
      return draft.order.sorted(rows, accounts: payload.accounts)
    }
  }

  @ViewBuilder private func editButton(_ selected: DesktopTransaction?) -> some View {
    if let t = selected {
      Button("Edit…") { edit(t) }.disabled(!editable(t)).needsEditing()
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
      SideBySide(gap: 16) {
        SideBySide {
          AccountFilter(accounts: payload.accounts, selected: $accountFilter)
          HStack {
            typeFilter
            editButton(selected)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        count
      }.padding(.horizontal, 30)
      table(rows).scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: DesktopTransaction.ID.self) { ids in
          if let t = only(ids, in: rows) {
            Button("Edit…") { edit(t) }.disabled(!editable(t)).needsEditing(model.menu)
            Button("Delete…", role: .destructive) { draft.deleting = t }.needsEditing(model.menu)
          }
        } primaryAction: { ids in
          if let t = only(ids, in: rows), model.canEdit, editable(t) { edit(t) }
        }
        .onDeleteCommand {
          if model.canEdit, let id = draft.selection, let t = only([id], in: rows) { draft.deleting = t }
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
    .task(id: search) {
      // Filling the table is slow in a long ledger, so it waits for a pause in the typing. The first search,
      // left from the last visit, and a cleared one show at once.
      if draft.search != nil && !search.isEmpty {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
      if draft.search != search { draft.search = search }
    }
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
        TableColumn("FX rate") { t in Text(t.fxRateLabel ?? "") }.width(min: 80, ideal: 125)
        TableColumn("Note") { t in Text(t.note) }.width(min: 80, ideal: 95)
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
    TransactionEntry.editableTypes.contains(t.type)
  }
  private func describe(_ t: DesktopTransaction) -> String {
    [
      shownDay(t.date), [TransactionEntry.label(t.type), t.symbol].filter { !$0.isEmpty }.joined(separator: " "),
      activityAmount(t, privacy: payload.status.privacy), t.fxRateLabel ?? "", accountName(t.accountId, payload),
    ].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

private final class ActivityWorkspaceDraft: ObservableObject {
  /// What the rows shown are made from.
  struct RowsKey: Equatable {
    let ledger: Int
    let query: String
    let account: Int
    let kind: ActivityKind
    let order: ActivityOrder
  }

  /// The search the rows show: the field's, once the typing pauses. nil until the workspace has opened.
  @Published var search: String?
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
  private var kept: (key: RowsKey, rows: [DesktopTransaction])?

  func rows(_ key: RowsKey, made: () -> [DesktopTransaction]) -> [DesktopTransaction] {
    if let kept, kept.key == key { return kept.rows }
    let rows = made()
    kept = (key, rows)
    return rows
  }
}
