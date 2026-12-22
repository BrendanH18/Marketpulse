import SwiftUI

final class ActivityDraft: ObservableObject {
  @Published var selection: Int?
  @Published var search = ""
  /// Newest first until a column header is clicked. The table keeps only the column clicked last.
  @Published var sort = LedgerSort<ActivityColumn>.standard
  @Published var kind = ActivityKind.all
  @Published var deleting: DesktopTransaction?

  private struct Question: Equatable {
    let ledger: Int
    let query: String
    let account: Int
    let kind: ActivityKind
    let sort: LedgerSort<ActivityColumn>
  }
  private var answer: (question: Question, rows: [DesktopTransaction])?
  private var searchText: (ledger: Int?, byEntry: [Int: String]) = (nil, [:])

  /// The entries the filters let through, sorted. Kept until something they depend on changes: selecting a
  /// row redraws the workspace, and going through thousands of entries for that would be felt.
  func rows(_ payload: DesktopPayload, ledger: Int?, account: Int) -> [DesktopTransaction] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let question = ledger.map { Question(ledger: $0, query: query, account: account, kind: kind, sort: sort) }
    if let question, let answer, answer.question == question { return answer.rows }
    let text = query.isEmpty ? [:] : searchText(payload, ledger: ledger)
    let matching = payload.activity.filter {
      (account == 0 || $0.accountId == account) && kind.includes($0.type)
        && (query.isEmpty || text[$0.id]?.localizedCaseInsensitiveContains(query) == true)
    }
    let rows = sort.sorted(matching, accounts: payload.accounts)
    answer = question.map { ($0, rows) }
    return rows
  }

  /// What a search looks through in each entry: everything its row shows, dates as shown included.
  /// Kept until the ledger changes, since writing out thousands of dates on every keystroke is slow.
  private func searchText(_ payload: DesktopPayload, ledger: Int?) -> [Int: String] {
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

struct ActivityWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  /// Not observed: the window redraws this workspace when the portfolio or `canEdit` changes.
  let model: StatusModel
  @ObservedObject var draft: ActivityDraft
  let canEdit: Bool
  @Binding var accountFilter: Int
  let edit: (DesktopTransaction) -> Void
  private var filtered: Bool {
    accountFilter != 0 || draft.kind != .all || !draft.search.trimmingCharacters(in: .whitespaces).isEmpty
  }

  /// Every column in a wide window, a line to a row. In a narrow one, the date, the entry with its account
  /// and note under it, and the amount with its FX rate: the amount stays in sight.
  private var folded: Bool { width - 2 * Studio.margin < 820 }

  private var columns: LedgerColumns<ActivityColumn> {
    let date = LedgerColumn<ActivityColumn>.text(.date, String(localized: "Date"), width: 84, sorts: .reverse)
    let amount = LedgerColumn<ActivityColumn>.figure(.amount, String(localized: "Amount"), width: 120)
    if folded {
      return LedgerColumns([date, .text(.type, String(localized: "Entry"), sorts: .forward), amount])
    }
    return LedgerColumns([
      date,
      .text(.type, String(localized: "Type"), width: 116, sorts: .forward),
      .text(.symbol, String(localized: "Symbol"), width: 84, sorts: .forward),
      .text(.account, String(localized: "Account"), sorts: .forward),
      .text(.note, String(localized: "Note")),
      // The rate the broker charged, on the entries that have one.
      .figure(.rate, String(localized: "FX rate"), width: 132),
      amount,
    ])
  }

  var body: some View {
    let rows = draft.rows(payload, ledger: model.taxKey, account: accountFilter)
    VStack(alignment: .leading, spacing: 0) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          filters
          Spacer(minLength: 12)
          search
          editButton(rows)
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 12) { filters }
          HStack(spacing: 12) {
            search
            editButton(rows)
          }
        }
      }.padding(.horizontal, Studio.margin).padding(.top, 12).padding(.bottom, 8)
      if rows.isEmpty {
        empty.padding(.horizontal, Studio.margin)
        Spacer(minLength: 0)
      } else {
        table(rows)
        LedgerNote(described(rows.count)).padding(.horizontal, Studio.margin).padding(.bottom, 10)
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

  @ViewBuilder private var filters: some View {
    AccountFilter(accounts: payload.accounts, selected: $accountFilter)
    Picker("Type", selection: $draft.kind) {
      ForEach(ActivityKind.allCases) { Text($0.label).tag($0) }
    }.labelsHidden().fixedSize()
      .help("Income includes DRIPs. Adjustments are splits, returns of capital, cost base increases and valuations.")
  }

  private var search: some View {
    LedgerSearchField(prompt: String(localized: "Search activity"), text: $draft.search)
  }

  private func editButton(_ rows: [DesktopTransaction]) -> some View {
    let selected = draft.selection.flatMap { only([$0], in: rows) }
    return Button("Edit…") {
      if let selected { edit(selected) }
    }.disabled(selected.map { !editable($0) } ?? true)
  }

  private func described(_ count: Int) -> String {
    count == 1
      ? String(localized: "1 transaction · + money in, − money out, in original currency")
      : String(localized: "\(count) transactions · + money in, − money out, in original currency")
  }

  @ViewBuilder private var empty: some View {
    if filtered {
      EmptyLine(String(localized: "No matching activity")) {
        Button("Clear filters") {
          draft.search = ""
          accountFilter = 0
          draft.kind = .all
        }
      }
    } else {
      EmptyLine(String(localized: "Record a transaction or import a CSV to see activity here."))
    }
  }

  private func table(_ rows: [DesktopTransaction]) -> some View {
    LedgerTable(rows, columns: columns, selection: $draft.selection, sort: $draft.sort) { t, column in
      cell(column, t)
    }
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
  }

  @ViewBuilder private func cell(_ column: ActivityColumn, _ t: DesktopTransaction) -> some View {
    let type = TransactionEntry.label(t.type)
    switch column {
    case .date: LedgerCell(shownDay(t.date), tint: Studio.muted)
    case .type:
      if folded {
        LedgerCell(
          t.symbol.isEmpty ? type : "\(type) \(t.symbol)",
          detail: [account(t), t.note].filter { !$0.isEmpty }.joined(separator: " · "))
      } else {
        LedgerCell(type)
      }
    case .symbol: LedgerCell(t.symbol)
    case .account: LedgerCell(account(t), tint: Studio.muted).help(account(t))
    case .note: LedgerCell(t.note, tint: Studio.muted).help(t.note)
    case .rate: LedgerCell(t.fxRateLabel ?? "", tint: Studio.muted)
    case .amount:
      // Ink whichever way the money goes: red is for losses.
      LedgerCell(
        activityAmount(t, privacy: payload.status.privacy), detail: folded ? t.fxRateLabel : nil)
    }
  }

  /// The account, and for a transfer the one it went to.
  private func account(_ t: DesktopTransaction) -> String {
    let source = accountName(t.accountId, payload)
    return t.targetAccount.isEmpty ? source : "\(source) → \(t.targetAccount)"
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
