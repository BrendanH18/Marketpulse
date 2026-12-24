import SwiftUI

final class AllocationDraft: ObservableObject {
  /// The planner's fields, as typed.
  @Published var amount = ""
  @Published var fromCash = false
  /// The last answer. It stays while the next one is worked out, so the rows don't flicker while typing.
  @Published private(set) var plan: InvestPlan?
  /// Why there's no plan for what's typed.
  @Published private(set) var problem: String?

  /// What a plan is worked out from.
  struct Question: Equatable {
    let amount: String
    let fromCash: Bool
    let ledger: Int
    let values: Int
  }
  private var answered: Question?

  /// Works out the plan, a moment after the last change. Cancelled by the next one.
  @MainActor func answer(_ question: Question, model: StatusModel) async {
    guard question != answered else { return }
    if question.amount.isEmpty || NumberInput.parse(question.amount) == nil {
      return keep(nil, problem: NumberInput.hint(question.amount), for: question)
    }
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled else { return }
    let answer = await model.investPlan(amount: question.amount, fromCash: question.fromCash)
    guard !Task.isCancelled else { return }
    switch answer {
    case .success(let plan): keep(plan, problem: nil, for: question)
    case .failure(let error): keep(nil, problem: error.localizedDescription, for: question)
    }
  }

  /// For another portfolio: an amount typed for one says nothing about the other.
  func clear() { (amount, fromCash, plan, problem, answered) = ("", false, nil, nil, nil) }

  private func keep(_ plan: InvestPlan?, problem: String?, for question: Question) {
    answered = question
    // The page opens with nothing typed and so nothing to say, which isn't worth drawing the planner again for.
    if plan != nil || self.plan != nil { self.plan = plan }
    if problem != self.problem { self.problem = problem }
  }
}

/// Where an amount would bring the portfolio closest to its targets without selling anything
/// (`marketpulse desktop invest`). It records nothing.
struct InvestPlanner: View {
  private enum Column { case name, invest, now, after, target, record }
  /// The asset classes in the order of the table above.
  let classes: [String]
  let base: String
  /// Inside the page's margins.
  let width: CGFloat
  /// The last column's width, as in the table above.
  let last: CGFloat
  let ledger: Int
  let values: Int
  /// Not observed: for actions only.
  let model: StatusModel
  @ObservedObject var draft: AllocationDraft
  let record: (TransactionEntry) -> Void

  static var buy: String { String(localized: "Record a purchase…") }

  private var plan: InvestPlan? { draft.plan?.baseCurrency == base ? draft.plan : nil }

  var body: some View {
    LedgerSection(String(localized: "Put new money to work")) {
      SideBySide(gap: 20, lineSpacing: 10) {
        HStack(spacing: 12) {
          amount
          Picker("Where the money comes from", selection: $draft.fromCash) {
            Text("New money").tag(false)
            Text("From my cash").tag(true)
          }.pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        message
      }.padding(.vertical, 14)
      if let plan { table(plan) }
    }
    .task(id: question) { await draft.answer(question, model: model) }
  }

  private var question: AllocationDraft.Question {
    AllocationDraft.Question(
      amount: draft.amount.trimmingCharacters(in: .whitespaces), fromCash: draft.fromCash, ledger: ledger,
      values: values)
  }

  private var amount: some View {
    HStack(spacing: 6) {
      TextField("Amount to invest", text: $draft.amount, prompt: Text("Amount"))
        .textFieldStyle(.plain).monospacedDigit().multilineTextAlignment(.trailing).labelsHidden()
        .accessibilityLabel("Amount to invest")
        .onExitCommand { draft.amount = "" }
      Text(verbatim: base).foregroundStyle(Studio.muted).accessibilityHidden(true)
    }
    .font(Studio.body).padding(.horizontal, 8).padding(.vertical, 5).frame(width: 150)
    .fieldEdge()
  }

  @ViewBuilder private var message: some View {
    if let problem = draft.problem {
      Text(verbatim: problem).foregroundStyle(Studio.caution).fixedSize(horizontal: false, vertical: true)
    } else if let plan {
      Text(verbatim: plan.outcome).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
    } else {
      Text("Shows which classes to buy to get closest to your targets, without selling anything.")
        .foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
    }
  }

  private func money(_ value: Double) -> String { Format.money(value, base, privacy: false) }

  @ViewBuilder private func table(_ plan: InvestPlan) -> some View {
    let rows = plan.rows(like: classes)
    let columns = LedgerColumns<Column>(
      [
        .text(.name, String(localized: "Asset class")),
        .figure(.invest, String(localized: "Put in"), fitting: rows.map { money($0.invest) } + [money(plan.amount)]),
        .figure(.now, String(localized: "Now"), width: 64),
        .figure(.after, String(localized: "After"), width: 64),
        // As wide as the column over it.
        .figure(.target, String(localized: "Target"), width: 84),
        .figure(.record, "", width: last),
      ], in: width, text: 130, dropping: [.now])
    LedgerHeader(columns).padding(.top, 4)
    ForEach(rows) { row in
      LedgerRow(columns, combined: false) { column in
        switch column {
        case .name: ClassCell(key: row.bucket, name: row.localizedLabel)
        case .invest: LedgerCell(money(row.invest), tint: row.invest > 0 ? Studio.text : Studio.muted)
        case .now: LedgerCell(shownPercent(row.weight))
        case .after: LedgerCell(shownPercent(row.weightAfter))
        case .target:
          row.target > 0
            ? LedgerCell(shownPercent(row.target)) : LedgerCell(AssetClassOption.noTarget, tint: Studio.muted)
        case .record:
          // Cash isn't bought.
          if row.invest > 0 && row.bucket != "cash" {
            Button(Self.buy) { record(TransactionEntry(type: "BUY")) }.linkButton().needsEditing()
              .accessibilityLabel("\(Self.buy) \(row.localizedLabel)")
          }
        }
      }
    }
    if plan.unassigned > 0 {
      LedgerRow(columns) { column in
        switch column {
        case .name: LedgerCell(plan.fromCash ? String(localized: "Stays in cash") : String(localized: "No target"))
        case .invest: LedgerCell(money(plan.unassigned))
        // From cash, the cash row counts it.
        case .after:
          LedgerCell(plan.fromCash ? "" : shownPercent(plan.unassigned / plan.valueAfter * 100))
        case .now, .target, .record: LedgerCell("")
        }
      }
    }
    LedgerTotalRow(columns) { column in
      switch column {
      case .name: LedgerCell(String(localized: "Total"))
      case .invest: LedgerCell(money(plan.amount))
      case .now: LedgerCell(shownPercent(rows.reduce(0) { $0 + $1.weight }))
      case .after:
        LedgerCell(
          shownPercent(
            rows.reduce(0) { $0 + $1.weightAfter }
              + (plan.fromCash ? 0 : plan.unassigned / plan.valueAfter * 100)))
      case .target: LedgerCell(shownPercent(plan.targetsTotal))
      case .record: LedgerCell("")
      }
    }
    if let leftOver = plan.leftOver { LedgerNote(leftOver) }
    if !plan.complete { IncompleteNote() }
    if plan.stale {
      LedgerNote(
        String(localized: "Some prices are out of date, so these amounts may be too."), tint: Studio.caution)
    }
  }
}
