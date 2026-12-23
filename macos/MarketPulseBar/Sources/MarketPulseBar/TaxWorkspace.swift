import SwiftUI

final class TaxDraft: ObservableObject {
  /// nil shows the newest year.
  @Published var year: Int?
  /// The securities whose sales are listed.
  @Published var expanded: Set<String> = []
}

/// One year's capital gains from `marketpulse desktop tax`, the same figures as `marketpulse tax`: the
/// year's statement first, then what it's made of and what can still change it.
struct TaxWorkspace: View {
  @Environment(\.detailWidth) private var width
  /// The snapshot, whose activity has the transactions an excluded sale can be fixed in.
  let payload: DesktopPayload
  let report: OnDemandReport<TaxPayload>
  /// Not observed: for actions only.
  let model: StatusModel
  @ObservedObject var draft: TaxDraft
  let edit: (DesktopTransaction) -> Void

  var body: some View {
    LedgerPage {
      if let tax = report.value {
        figures(tax)
      } else if let error = report.error {
        VStack(alignment: .leading, spacing: 0) {
          Text("Couldn't work out your capital gains").font(Studio.sectionTitle)
          EmptyLine(error) {
            Button("Try again") { model.loadTax(force: true) }
          }
        }
      } else {
        ProgressView("Working out your capital gains…").frame(maxWidth: .infinity, minHeight: 260)
      }
    }
    .onAppear { model.loadTax() }
    .onChange(of: model.ledgerKey) { _, _ in model.loadTax() }
  }

  @ViewBuilder private func figures(_ tax: TaxPayload) -> some View {
    let foreignProperty = tax.foreignProperty ?? []
    let years = Set(tax.years.map(\.year) + foreignProperty.map(\.year)).sorted(by: >)
    let selected = years.first { $0 == draft.year } ?? tax.years.first?.year ?? years.first
    let year = tax.years.first { $0.year == selected }
    let property = foreignProperty.first { $0.year == selected }
    let page = TaxPage(base: tax.baseCurrency, privacy: payload.status.privacy, width: width - 2 * Studio.margin)

    // In a narrow window the buttons show only their icons; VoiceOver still reads their names.
    ViewThatFits(in: .horizontal) {
      controls(years: years, selected: selected, year: year)
      controls(years: years, selected: selected, year: year).labelStyle(.iconOnly)
    }
    if width < Studio.twoColumns {
      statement(year, selected: selected, page)
      issues(tax.issues)
      sales(tax, year, page)
      if let property { TaxForeignProperty(year: property, privacy: page.privacy) }
      room(tax, page)
    } else {
      HStack(alignment: .top, spacing: Studio.gap) {
        statement(year, selected: selected, page)
        VStack(alignment: .leading, spacing: 36) {
          if let property { TaxForeignProperty(year: property, privacy: page.privacy) }
          room(tax, page)
        }.frame(width: ((page.width - Studio.gap) * 0.46).rounded())
      }
      issues(tax.issues)
      sales(tax, year, page)
    }
    VStack(alignment: .leading, spacing: 0) {
      ForEach(tax.localizedNotes, id: \.self) { LedgerNote($0) }
    }
  }

  // MARK: The year

  private func controls(years: [Int], selected: Int?, year: TaxYearReport?) -> some View {
    HStack(spacing: 12) {
      if let selected {
        Picker("Tax year", selection: Binding(get: { selected }, set: { draft.year = $0 })) {
          ForEach(years, id: \.self) { Text(String($0)).tag($0) }
        }.fixedSize()
      }
      Spacer()
      if report.loading { ProgressView().controlSize(.small) }
      if let error = report.error {
        Label("Not updated", systemImage: "exclamationmark.triangle").foregroundStyle(Studio.caution)
          .help(error)
      }
      Button("Recalculate", systemImage: "arrow.clockwise") { model.loadTax(force: true) }
        .disabled(report.loading)
        .help("Work the figures out again, with fresh exchange rates")
      if let year {
        Button("Export CSV…", systemImage: "square.and.arrow.up") { model.exportTax(year: year.year) }
          .disabled(payload.demo)
          .help(
            payload.demo
              ? String(localized: "Export is available for your own portfolio.")
              : String(localized: "Save \(String(year.year))'s sales as a spreadsheet for your accountant"))
      }
    }
  }

  @ViewBuilder private func statement(_ year: TaxYearReport?, selected: Int?, _ page: TaxPage) -> some View {
    if let year {
      TaxStatement(year: year, page: page)
    } else {
      LedgerSection(
        selected.map { String(localized: "Capital gains in \(String($0))") } ?? String(localized: "Capital gains")
      ) {
        EmptyLine(
          (selected == nil
            ? String(localized: "No sales in taxable accounts yet.")
            : String(localized: "No sales in taxable accounts this year.")) + " "
            + String(
              localized:
                "When you sell in a non-registered account, that year's capital gain or loss appears here, worked out with pooled cost base and each trade day's exchange rate. Gains in a TFSA, RRSP, or FHSA aren't taxed, so they aren't listed."
            ))
      }
    }
  }

  /// The year's sales, the ones left out first: until they're fixed the statement isn't right.
  @ViewBuilder private func sales(_ tax: TaxPayload, _ year: TaxYearReport?, _ page: TaxPage) -> some View {
    if let year {
      if year.missingFx > 0 {
        TaxExcludedSales(
          year: year, page: page, entries: payload.activity.withIDs(sources(year)), demo: payload.demo, edit: edit)
      }
      TaxSales(year: year, page: page, draft: draft)
      if year.rows.contains(where: { ($0.denied ?? 0) > 0 }) { TaxDeniedLosses(year: year, page: page) }
    }
    if let plan = tax.plan {
      TaxPlanSection(plan: plan, page: page, shownYear: year?.year)
    } else if tax.planUnavailable == true {
      LedgerSection(String(localized: "Before year end")) {
        LedgerLine {
          Text("Couldn't work out what selling today would do. It needs today's prices; Recalculate to try again.")
            .foregroundStyle(Studio.caution).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  /// The transactions the year's excluded sales can be fixed in.
  private func sources(_ year: TaxYearReport) -> Set<Int> {
    Set(year.rows.flatMap { $0.missingSources ?? [] }.compactMap(\.transactionId))
  }

  // MARK: Around it

  /// What the ledger lacks, before the figures it could change.
  @ViewBuilder private func issues(_ issues: [TaxIssue]) -> some View {
    if !issues.isEmpty {
      LedgerSection(String(localized: "Needs attention")) {
        ForEach(issues) { issue in
          LedgerLine {
            Text(shownDay(issue.date)).foregroundStyle(Studio.muted).frame(width: 90, alignment: .leading)
            Text(
              payload.status.privacy
                ? String(localized: "Ledger warning details are hidden in privacy mode.") : issue.localizedMessage
            ).foregroundStyle(Studio.caution).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let transfer = unpriced(issue) {
              Button("Edit…") { edit(transfer) }.needsEditing()
                .accessibilityLabel(String(localized: "Edit transaction #\(transfer.id)"))
            }
          }
        }
      } trailing: {
        Text("May change these figures")
      }
    }
  }

  /// The transfer that lacks a market price, when it's plain which one the issue is about.
  private func unpriced(_ issue: TaxIssue) -> DesktopTransaction? {
    guard !payload.demo, !payload.status.privacy, issue.code?.hasSuffix("_unpriced") == true,
      let symbol = issue.args?["symbol"]?.text
    else { return nil }
    let transfers = payload.activity.filter {
      $0.type == "TRANSFER" && $0.date == issue.date && $0.symbol == symbol && $0.price == 0
    }
    return transfers.count == 1 ? transfers[0] : nil
  }

  private func room(_ tax: TaxPayload, _ page: TaxPage) -> some View {
    LedgerSection(String(localized: "Contribution room")) {
      if tax.room.isEmpty {
        EmptyLine(String(localized: "Enter your TFSA, RRSP, or FHSA room in Accounts to see what's left.")) {
          Button("Open Accounts") { model.showWorkspace(.accounts) }
        }
      }
      ForEach(tax.room) { room in
        LedgerLine {
          VStack(alignment: .leading, spacing: 3) {
            LedgerLabel(DesktopAccount.typeLabel(room.accountType), detail: working(room, page))
            ForEach(missing(room), id: \.self) {
              Text(verbatim: $0).font(Studio.detail).foregroundStyle(Studio.caution)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          Spacer(minLength: 0)
          Text(verbatim: Format.money(room.remaining, "CAD", privacy: page.privacy)).monospacedDigit()
            .foregroundStyle(Studio.change(room.remaining, privacy: page.privacy))
        }.accessibilityElement(children: .combine)
      }
      if !tax.room.isEmpty {
        LedgerNote(String(localized: "Confirm the figures against CRA My Account before contributing."))
      }
    } trailing: {
      if !tax.room.isEmpty { Text("What's left, in CAD") }
    }
  }

  /// Why what's left isn't known.
  private func missing(_ room: ContributionRoom) -> [String] {
    guard room.remaining == nil else { return [] }
    var reasons: [String] = []
    if (room.missingTransferValues ?? 0) > 0 {
      reasons.append(String(localized: "Enter the market price of its in-kind transfers."))
    }
    let rates = room.missingFx ?? []
    if reasons.isEmpty || !rates.isEmpty {
      let days = payload.status.privacy ? [] : rates.map { "\($0.currency), \(shownDay($0.date))" }
      reasons.append(
        days.isEmpty
          ? String(localized: "Some exchange rates are missing.")
          : String(localized: "Exchange rates are missing: \(days.joined(separator: "; "))."))
    }
    return reasons
  }

  /// "7,000.00 on January 1, 2025 + 7,000.00 new room − 2,000.00 contributed": one term each.
  private func working(_ r: ContributionRoom, _ page: TaxPage) -> String {
    func money(_ v: Double) -> String { Format.money(v, "CAD", privacy: page.privacy) }
    let start = money(r.startingRoom)
    var terms = [String(localized: "\(start) on January 1, \(String(r.asOfYear))")]
    if let v = r.newLimits, v > 0 { terms.append(String(localized: "+ \(money(v)) new room")) }
    if let v = r.withdrawalsAddedBack, v > 0 {
      terms.append(String(localized: "+ \(money(v)) withdrawals added back"))
    }
    if let v = r.contributions, v > 0 { terms.append(String(localized: "− \(money(v)) contributed")) }
    if let v = r.forfeited, v > 0.005 { terms.append(String(localized: "− \(money(v)) above the FHSA limits")) }
    return terms.joined(separator: " ")
  }
}

/// What the page's parts word their amounts with, and the room they have.
struct TaxPage {
  let base: String
  let privacy: Bool
  /// Without the page's margins.
  let width: CGFloat
  /// Too narrow for every figure's column: they go on the name's second line.
  var folded: Bool { width < 660 }

  func money(_ value: Double?, sign: Bool = false) -> String {
    Format.money(value, base, privacy: privacy, sign: sign)
  }
}

/// How the year's net gain comes about, ruled off as in a book, and the part of it that's taxed.
private struct TaxStatement: View {
  private enum Column { case name, amount }
  let year: TaxYearReport
  let page: TaxPage

  var body: some View {
    let proceeds = page.money(year.proceeds)
    // Taken off, so the column adds up as it reads.
    let cost = page.money(year.acb == 0 ? 0 : -year.acb)
    let denied = page.money(year.denied)
    let net = page.money(year.netGain, sign: true)
    let taxable = page.money(year.taxable)
    let widest =
      [proceeds, cost, denied, net, taxable]
      .map { Studio.width(of: $0, size: 13, weight: .semibold) }.max() ?? 0
    let columns = LedgerColumns<Column>([
      .text(.name, ""), .figure(.amount, String(localized: "Amount"), width: widest + 2),
    ])
    let counted =
      switch year.dispositions - year.missingFx {
      case 0: ""  // The total says how many are left out.
      case 1: String(localized: "1 sale, less its fees")
      case let sales: String(localized: "\(sales) sales, less their fees")
      }
    LedgerSection(String(localized: "Capital gains in \(String(year.year))")) {
      row(columns, String(localized: "Proceeds"), counted, proceeds)
      row(columns, String(localized: "Cost base"), String(localized: "What the units sold had cost you"), cost)
      row(
        columns, String(localized: "Denied losses"),
        year.denied > 0
          ? String(localized: "Added back: they don't reduce this year's gains") : String(localized: "None this year"),
        denied)
      LedgerTotalRow(columns) { column in
        switch column {
        case .name:
          LedgerCell(
            year.netGain < 0 ? String(localized: "Net capital loss") : String(localized: "Net capital gain"),
            detail: left, detailTint: Studio.caution)
        case .amount: LedgerCell(net, tint: Studio.change(year.netGain, privacy: page.privacy))
        }
      }
      LedgerRow(columns, ruled: false) { column in
        switch column {
        case .name:
          LedgerCell(
            String(localized: "Taxable capital gain"),
            detail: year.netGain < 0
              ? String(localized: "A net loss isn't taxable; it can be carried to other years")
              : String(localized: "\(percent(year.inclusionRate)) of the net gain is included"), detailLines: 2)
        case .amount: LedgerCell(taxable)
        }
      }.padding(.top, 4)
    }
  }

  private var left: String? {
    switch year.missingFx {
    case 0: nil
    case 1: String(localized: "Leaves out 1 sale")
    default: String(localized: "Leaves out \(year.missingFx) sales")
    }
  }

  private func row(_ columns: LedgerColumns<Column>, _ name: String, _ detail: String, _ amount: String) -> some View {
    LedgerRow(columns) { column in
      switch column {
      case .name: LedgerCell(name, detail: detail, detailLines: 2)
      case .amount: LedgerCell(amount)
      }
    }
  }

  private func percent(_ rate: Double) -> String { rate.formatted(.percent.precision(.fractionLength(0...2))) }
}

/// Whether the year likely needs form T1135, with the two amounts that decide it.
private struct TaxForeignProperty: View {
  /// Over this at any time in the year, the form is required (`T1135_THRESHOLD` in the engine).
  private static let threshold = 100_000.0
  let year: ForeignPropertyYear
  let privacy: Bool

  var body: some View {
    LedgerSection(String(localized: "Foreign property (T1135)")) {
      // The answer alone would give away how much there is.
      if !privacy { LedgerLine { Text(verbatim: answer).fontWeight(.medium) } }
      LedgerFact(
        name: String(localized: "Highest cost in the year"),
        value: Format.money(year.maxCost, year.currency, privacy: privacy),
        detail: year.maxCostDate.map { String(localized: "Reached on \(shownDay($0))") })
      LedgerFact(
        name: String(localized: "Filing starts above"),
        value: Format.money(Self.threshold, year.currency, privacy: false))
      if year.incomplete {
        LedgerNote(
          String(localized: "The estimate is incomplete because an exchange rate is missing."), tint: Studio.caution)
      }
      LedgerNote(String(localized: "Based on the adjusted cost base in your non-registered accounts. Estimate only."))
    }
  }

  private var answer: String {
    let fallback = year.incomplete && year.status == "not_required" ? "undetermined" : year.status
    switch year.assessment ?? fallback {
    case "detailed": return String(localized: "Filing likely required under the detailed method")
    case "simplified": return String(localized: "Filing likely required under the simplified method")
    case "not_required": return String(localized: "Filing likely not required")
    default: return String(localized: "Filing requirement undetermined")
    }
  }
}
