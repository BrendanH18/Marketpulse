import SwiftUI

final class TaxDraft: ObservableObject {
  /// nil shows the newest year.
  @Published var year: Int?
  @Published var expanded: Set<String> = []
}

private enum TaxColumn { case name, sales, proceeds, cost, gain, denied, clear }

/// Capital gains per tax year from `marketpulse desktop tax`: the same figures as `marketpulse tax`.
struct TaxWorkspace: View {
  @Environment(\.detailWidth) private var width
  /// Not observed: the window redraws this workspace when the ledger or the report changes.
  let model: StatusModel
  /// The snapshot, whose activity has the transactions an excluded sale can be fixed in.
  let payload: DesktopPayload
  @ObservedObject var draft: TaxDraft
  let edit: (DesktopTransaction) -> Void
  private var privacy: Bool { model.status?.privacy ?? false }
  /// Too narrow for every figure's column: they go on the name's second line.
  private var folded: Bool { width - 2 * Studio.margin < 660 }

  var body: some View {
    LedgerPage {
      if let tax = model.tax {
        report(tax)
      } else if let error = model.taxError {
        VStack(alignment: .leading, spacing: 0) {
          Text("Couldn't work out your capital gains").font(Studio.sectionTitle)
          EmptyLine(error) {
            Button("Try Again") { model.loadTax(force: true) }
          }
        }
      } else {
        ProgressView("Working out your capital gains…").frame(maxWidth: .infinity, minHeight: 260)
      }
    }
    .onAppear { model.loadTax() }
    .onChange(of: model.ledgerKey) { _, _ in model.loadTax() }
  }

  @ViewBuilder private func report(_ tax: TaxPayload) -> some View {
    let foreignProperty = tax.foreignProperty ?? []
    let years = Set(tax.years.map(\.year) + foreignProperty.map(\.year)).sorted(by: >)
    let selectedYear = years.first { $0 == draft.year } ?? tax.years.first?.year ?? years.first
    let year = tax.years.first { $0.year == selectedYear }
    // In a narrow window the buttons show only their icons; VoiceOver still reads their names.
    ViewThatFits(in: .horizontal) {
      controls(years: years, selectedYear: selectedYear, year: year)
      controls(years: years, selectedYear: selectedYear, year: year).labelStyle(.iconOnly)
    }
    if let year {
      yearReport(year, tax)
    } else {
      VStack(alignment: .leading, spacing: 0) {
        Text(
          selectedYear == nil
            ? String(localized: "No sales in taxable accounts yet")
            : String(localized: "No sales in taxable accounts this year")
        ).font(Studio.sectionTitle)
        EmptyLine(
          String(
            localized:
              "When you sell in a non-registered account, that year's capital gain or loss appears here, worked out with pooled cost base and each trade day's exchange rate. Gains in a TFSA, RRSP, or FHSA aren't taxed, so they aren't listed."
          ))
      }
    }
    if let plan = tax.plan {
      planSection(plan)
    } else if tax.planUnavailable == true {
      LedgerSection(String(localized: "Before year end")) {
        Label(
          "Couldn't work out what selling today would do. It needs today's prices; Recalculate to try again.",
          systemImage: "exclamationmark.triangle"
        ).foregroundStyle(Studio.caution).fixedSize(horizontal: false, vertical: true).padding(.vertical, 12)
      }
    }
    if let property = foreignProperty.first(where: { $0.year == selectedYear }) {
      foreignPropertyReport(property)
    }
    if !tax.issues.isEmpty {
      LedgerSection(String(localized: "Needs attention")) {
        ForEach(tax.issues) { issue in
          LedgerLine {
            Text(shownDay(issue.date)).foregroundStyle(Studio.muted).frame(width: 90, alignment: .leading)
            Text(
              privacy ? String(localized: "Ledger warning details are hidden in privacy mode.") : issue.localizedMessage
            ).foregroundStyle(Studio.caution).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      } trailing: {
        Text("May change these figures")
      }
    }
    roomSection(tax)
    VStack(alignment: .leading, spacing: 6) {
      ForEach(tax.localizedNotes, id: \.self) { note in
        Label(note, systemImage: "info.circle")
      }
    }.font(Studio.note).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
  }

  private func controls(years: [Int], selectedYear: Int?, year: TaxYearReport?) -> some View {
    HStack(spacing: 12) {
      if let selectedYear {
        Picker("Tax year", selection: Binding(get: { selectedYear }, set: { draft.year = $0 })) {
          ForEach(years, id: \.self) { Text(String($0)).tag($0) }
        }.fixedSize()
      }
      Spacer()
      if model.taxLoading { ProgressView().controlSize(.small) }
      if let error = model.taxError {
        Label("Not updated", systemImage: "exclamationmark.triangle").foregroundStyle(Studio.caution)
          .help(error)
      }
      Button("Recalculate", systemImage: "arrow.clockwise") { model.loadTax(force: true) }
        .disabled(model.taxLoading)
        .help("Work the figures out again, with fresh exchange rates")
      if let year {
        Button("Export CSV…", systemImage: "square.and.arrow.up") { model.exportTax(year: year.year) }
          .disabled(model.demo || model.desktop == nil)
          .help(
            model.demo
              ? String(localized: "Export is available for your own portfolio.")
              : String(localized: "Save \(String(year.year))'s sales as a spreadsheet for your accountant"))
      }
    }
  }

  private func foreignPropertyReport(_ year: ForeignPropertyYear) -> some View {
    LedgerSection(String(localized: "Foreign property (T1135)")) {
      let peak = Format.money(year.maxCost, year.currency, privacy: privacy)
      LedgerLine {
        LedgerLabel(
          privacy ? Format.mask : foreignPropertyAssessment(year),
          detail: String(localized: "Peak recorded cost of \(peak) in CAD"))
      }
      if year.incomplete {
        Label(
          "The estimate is incomplete because an exchange rate is missing.",
          systemImage: "exclamationmark.triangle"
        ).font(Studio.detail).foregroundStyle(Studio.caution)
      }
      LedgerNote(String(localized: "Based on the adjusted cost base in your non-registered accounts. Estimate only."))
    }
  }

  private func foreignPropertyAssessment(_ year: ForeignPropertyYear) -> String {
    let fallback = year.incomplete && year.status == "not_required" ? "undetermined" : year.status
    switch year.assessment ?? fallback {
    case "detailed":
      return String(localized: "Filing likely required under the detailed method")
    case "simplified":
      return String(localized: "Filing likely required under the simplified method")
    case "not_required":
      return String(localized: "Filing likely not required")
    default:
      return String(localized: "Filing requirement undetermined")
    }
  }

  @ViewBuilder private func yearReport(_ year: TaxYearReport, _ tax: TaxPayload) -> some View {
    let base = tax.baseCurrency
    let proceeds = Format.money(year.proceeds, base, privacy: privacy, decimals: 0)
    let cost = Format.money(year.acb, base, privacy: privacy, decimals: 0)
    VStack(alignment: .leading, spacing: 20) {
      LedgerFigure(
        title: String(localized: "Net capital gain"),
        value: Format.money(year.netGain, base, privacy: privacy, sign: true)
      ) {
        Text("Proceeds \(proceeds) · Cost \(cost)").foregroundStyle(Studio.muted)
      }
      VStack(spacing: 0) {
        LedgerFact(
          name: String(localized: "Taxable capital gain"), value: Format.money(year.taxable, base, privacy: privacy),
          detail: year.netGain < 0
            ? String(localized: "A net loss isn't taxable; it can be carried to other years")
            : String(localized: "\(percent(year.inclusionRate)) of the net gain is included"))
        LedgerFact(
          name: String(localized: "Denied losses"), value: Format.money(year.denied, base, privacy: privacy),
          detail: year.denied > 0
            ? String(localized: "Don't reduce this year's gains") : String(localized: "None this year"))
      }
      if year.missingFx > 0 {
        missingFxLabel(year.missingFx, year.missing).font(Studio.detail).foregroundStyle(Studio.caution)
      }
    }
    let sales = Dictionary(grouping: year.rows, by: \.symbol)
    let sources = Set(year.rows.flatMap { $0.missingSources ?? [] }.compactMap(\.transactionId))
    let entries = payload.activity.withIDs(sources)
    LedgerSection(String(localized: "Realized gains by security")) {
      LedgerHeader(gainColumns).padding(.top, 8)
      ForEach(year.securities) { security in
        let open = draft.expanded.contains(security.symbol)
        securityRow(security, base, open: open)
        if open {
          // Lazy: an active trader's security has hundreds of sales in a year.
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(sales[security.symbol] ?? []) { dispositionRow($0, base, entries) }
          }
          // Every other column is measured from the right, so this moves the name alone.
          .padding(.leading, Self.indent)
        }
      }
    } trailing: {
      Text("\(String(year.year)), in \(base), pooled cost base")
    }
    let denied = year.rows.filter { ($0.denied ?? 0) > 0 }
    if !denied.isEmpty {
      LedgerSection(String(localized: "Denied losses")) {
        ForEach(denied) { row in
          LedgerLine {
            Text(explanation(row, base)).fixedSize(horizontal: false, vertical: true)
          }
        }
        if denied.contains(where: \.superficial) {
          LedgerNote(
            String(
              localized:
                "A superficial loss is added to the cost base of the shares you bought back in taxable accounts, so it lowers your gain when you sell them. Shares bought back in a TFSA, RRSP, or FHSA don't get it, and the loss is lost."
            ))
        }
      } trailing: {
        Text("Why a loss doesn't count")
      }
    }
  }

  /// How far in a security's sales are: the room its triangle takes.
  private static let indent: CGFloat = 20

  private var gainColumns: LedgerColumns<TaxColumn> {
    LedgerColumns(
      [
        .text(.name, String(localized: "Security")),
        .figure(.sales, String(localized: "Sales"), width: 44, from: 660),
        .figure(.proceeds, String(localized: "Proceeds"), width: 104, from: 660),
        .figure(.cost, String(localized: "Cost base"), width: 104, from: 660),
        .figure(.denied, String(localized: "Denied"), width: 84, from: 660),
        .figure(.gain, String(localized: "Gain or loss"), width: 104),
      ], in: width - 2 * Studio.margin)
  }

  private var planColumns: LedgerColumns<TaxColumn> {
    LedgerColumns(
      [
        .text(.name, String(localized: "Security")),
        .figure(.cost, String(localized: "Cost base"), width: 104, from: 660),
        .figure(.gain, String(localized: "Gain or loss"), width: 104),
        .figure(.denied, String(localized: "Denied"), width: 84, from: 660),
        .figure(.clear, String(localized: "Full loss from"), width: 110, from: 660),
      ], in: width - 2 * Studio.margin)
  }

  /// Sales left out of a total because an exchange rate or a transfer price is missing: the year's, or
  /// the plan's gain so far.
  private func missingFxLabel(_ count: Int, _ missing: TaxMissingInput) -> some View {
    Label(missing.excluded(count), systemImage: "exclamationmark.triangle")
  }

  /// A security's totals. A click anywhere on it shows its sales, or hides them.
  private func securityRow(_ s: TaxSecurity, _ base: String, open: Bool) -> some View {
    let sales = s.dispositions == 1 ? String(localized: "1 sale") : String(localized: "\(s.dispositions) sales")
    return Button {
      if open { draft.expanded.remove(s.symbol) } else { draft.expanded.insert(s.symbol) }
    } label: {
      LedgerRow(gainColumns) { column in
        switch column {
        case .name:
          HStack(spacing: 0) {
            Image(systemName: "chevron.right").font(Studio.caption).foregroundStyle(Studio.muted)
              .rotationEffect(.degrees(open ? 90 : 0)).frame(width: Self.indent, alignment: .leading)
            LedgerCell(
              s.symbol, detail: folded ? foldedAmounts([sales], s.proceeds, s.acb, s.denied, base) : nil, detailLines: 2
            )
            if s.missingFx > 0 {
              Image(systemName: "exclamationmark.triangle").foregroundStyle(Studio.caution).help(s.missing.help)
                .padding(.leading, 6)
            }
          }
        case .sales: LedgerCell("\(s.dispositions)", tint: Studio.muted)
        default: amountCell(column, s.proceeds, s.acb, s.denied, s.netGain, base)
        }
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(open ? String(localized: "Expanded") : String(localized: "Collapsed"))
    .accessibilityLabel(
      [
        s.symbol, sales, s.missingFx > 0 ? s.missing.spoken : nil,
        spokenProceeds(s.proceeds, base), spokenCost(s.acb, base),
        s.denied > 0 ? spokenDenied(s.denied, base) : nil,
        spokenGain(s.netGain, base),
      ].compactMap { $0 }.joined(separator: ", "))
  }

  /// A sale's or a security's figures, in their columns.
  @ViewBuilder private func amountCell(
    _ column: TaxColumn, _ proceeds: Double?, _ cost: Double?, _ denied: Double, _ gain: Double?, _ base: String
  ) -> some View {
    switch column {
    case .proceeds: LedgerCell(Format.money(proceeds, base, privacy: privacy))
    case .cost: LedgerCell(Format.money(cost, base, privacy: privacy), tint: Studio.muted)
    case .denied: LedgerCell(denied > 0 ? Format.money(denied, base, privacy: privacy) : "—", tint: Studio.muted)
    case .gain: LedgerCell.change(gain, Format.money(gain, base, privacy: privacy, sign: true), privacy: privacy)
    case .name, .sales, .clear: EmptyView()
    }
  }

  /// The same figures on one line, under the name.
  private func foldedAmounts(
    _ first: [String], _ proceeds: Double?, _ cost: Double?, _ denied: Double, _ base: String
  ) -> String {
    let (sold, paid) = (Format.money(proceeds, base, privacy: privacy), Format.money(cost, base, privacy: privacy))
    var parts = first + [String(localized: "Proceeds \(sold) · Cost \(paid)")]
    if denied > 0 { parts.append(String(localized: "Denied \(Format.money(denied, base, privacy: privacy))")) }
    return parts.joined(separator: " · ")
  }

  /// `entries` are the transactions the year's excluded sales can be fixed in, by id.
  private func dispositionRow(_ r: TaxDisposition, _ base: String, _ entries: [Int: DesktopTransaction]) -> some View {
    let missing = r.complete ? [] : missingLines(r, base, entries)
    return VStack(alignment: .leading, spacing: 3) {
      dispositionAmounts(r, base, missing: missing.map(\.text))
      ForEach(Array(missing.enumerated()), id: \.offset) { _, line in
        HStack(spacing: 6) {
          Text(line.text).foregroundStyle(Studio.caution).fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)  // the row's label reads it
          if let t = line.transaction {
            Button("Edit…") { edit(t) }.controlSize(.mini).needsEditing()
              .accessibilityLabel(String(localized: "Edit transaction #\(t.id)"))
          }
        }.font(Studio.detail)
      }
    }
  }

  /// What an excluded sale lacks: each transaction to fix, with the entry to edit when the app can
  /// edit it (none in an archived account). Privacy mode shows only what's missing.
  private func missingLines(
    _ r: TaxDisposition, _ base: String, _ entries: [Int: DesktopTransaction]
  ) -> [(text: String, transaction: DesktopTransaction?)] {
    let sources = r.missingSources ?? []
    if privacy || sources.isEmpty {
      return r.missingRate == nil && r.missingPrice == nil ? [] : [(r.missing.title, nil)]
    }
    return sources.map { source in
      let entry = source.transactionId.flatMap { entries[$0] }
      let editable = entry.flatMap { !model.demo && TransactionEntry.editableTypes.contains($0.type) ? $0 : nil }
      return (source.line(day: shownDay(source.date), base: base), editable)
    }
  }

  private func dispositionAmounts(_ r: TaxDisposition, _ base: String, missing: [String]) -> some View {
    LedgerRow(gainColumns, ruled: false) { column in
      switch column {
      case .name:
        LedgerCell(
          "\(shownDay(r.date)) · \(r.accountLabel)",
          detail: folded ? foldedAmounts([detail(r)], r.proceeds, r.acb, r.denied ?? 0, base) : detail(r),
          detailLines: 3)
      default: amountCell(column, r.proceeds, r.acb, r.denied ?? 0, r.complete ? r.allowedGain : nil, base)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [
        "\(shownDay(r.date)), \(r.accountLabel)", detail(r),
        spokenProceeds(r.proceeds, base), spokenCost(r.acb, base),
        (r.denied ?? 0) > 0 ? spokenDenied(r.denied, base) : nil,
        spokenGain(r.allowedGain, base),
      ].compactMap { $0 }.joined(separator: ", ") + missing.map { ". " + $0 }.joined())
  }

  // What VoiceOver reads for each amount in a security or sale row.
  private func spokenProceeds(_ v: Double?, _ base: String) -> String {
    String(localized: "proceeds \(Format.money(v, base, privacy: privacy))")
  }
  private func spokenCost(_ v: Double?, _ base: String) -> String {
    String(localized: "cost base \(Format.money(v, base, privacy: privacy))")
  }
  private func spokenDenied(_ v: Double?, _ base: String) -> String {
    String(localized: "denied \(Format.money(v, base, privacy: privacy))")
  }
  private func spokenGain(_ v: Double?, _ base: String) -> String {
    let amount = Format.money(v, base, privacy: privacy, sign: true)
    return (v ?? 0) < 0 ? String(localized: "loss \(amount)") : String(localized: "gain \(amount)")
  }

  /// Units, trading currency and rate, and any note: "20 units · USD at 1.3604 · superficial".
  private func detail(_ r: TaxDisposition) -> String {
    var parts: [String] = [r.kindLabel]
    if r.quantity > 0 {
      parts.append(unitCount(r.quantity, units(r.quantity), privacy: privacy))
    }
    if r.currency != model.tax?.baseCurrency {
      parts.append(
        r.fx.map {
          String(localized: "\(r.currency) at \($0.formatted(.number.grouping(.never).precision(.fractionLength(4))))")
        } ?? String(localized: "\(r.currency), no exchange rate"))
    }
    if !r.note.isEmpty && r.complete { parts.append(r.localizedNote) }
    return parts.joined(separator: " · ")
  }

  private func explanation(_ r: TaxDisposition, _ base: String) -> String {
    let denied = Format.money(r.denied, base, privacy: privacy)
    let account = r.archived ? String(localized: "an archived account") : r.accountLabel
    let date = shownDay(r.date)
    if r.deniedReason == "registered" {
      return String(
        localized:
          "\(date) · \(r.symbol): moved from \(account) into a registered account at a loss. The \(denied) loss is never allowed."
      )
    }
    let loss = Format.money(r.gain.map { -$0 }, base, privacy: privacy)
    // One sentence each, joined: the translations keep their own word order.
    var sentences = [String(localized: "\(date) · \(r.symbol): \(denied) of a \(loss) loss is superficial.")]
    if !privacy {
      let sold = units(r.quantity)
      let bought = units(r.acquiredInWindow)
      let held = units(r.heldAfterWindow)
      sentences.append(
        String(
          localized:
            "You sold \(sold), bought \(bought) within 30 days before or after, and held \(held) 30 days later."))
    }
    if r.windowOpen { sentences.append(String(localized: "The 30 days aren't over yet, so this can still change.")) }
    return sentences.joined(separator: " ")
  }

  /// What selling each taxable holding today would do, worded as `marketpulse tax plan` words it.
  private func planSection(_ plan: TaxPlan) -> some View {
    let base = plan.base
    let year = String(plan.year)  // a year, never "2,026"
    let net = Format.money(plan.realizedNetGain, base, privacy: privacy, sign: true)
    let lastSaleDay = shownDay(plan.lastSaleDay)
    let buyBack = shownDay(plan.buyBackDate)
    return LedgerSection(String(localized: "Before year end")) {
      LedgerLine {
        VStack(alignment: .leading, spacing: 6) {
          Text("Last day to sell for \(year): \(lastSaleDay)").fontWeight(.medium)
          Text("To keep a loss you take today, don't buy the same shares in any account before \(buyBack).")
            .foregroundStyle(Studio.muted)
          Text("\(year) so far: net gain \(net)").foregroundStyle(Studio.muted)
          if plan.realizedMissingFx > 0 {
            missingFxLabel(plan.realizedMissingFx, plan.realizedMissing).foregroundStyle(Studio.caution)
          }
        }.fixedSize(horizontal: false, vertical: true)
      }
      if plan.sales.isEmpty {
        EmptyLine(String(localized: "No market-priced holdings in taxable accounts."))
      } else {
        LedgerHeader(planColumns).padding(.top, 12)
        ForEach(plan.sales) { planRow($0, base) }
      }
      if plan.sales.contains(where: { $0.denied > 0 }) {
        LedgerNote(
          String(
            localized: "Denied: the part you can't claim, because you bought the same shares in the last 30 days."))
      }
      if plan.sales.contains(where: \.stale) {
        LedgerNote(
          String(localized: "Some prices are cached, so these gains may be out of date."), tint: Studio.caution)
      }
      LedgerNote(
        String(
          localized:
            "Worked out from prices when this report loaded; Recalculate for fresh ones. Nothing is sold or recorded."))
    } trailing: {
      Text("If you sold everything today, in \(base)")
    }
  }

  private func planRow(_ s: PlannedSale, _ base: String) -> some View {
    let quantity = unitCount(s.quantity, units(s.quantity), privacy: privacy)
    return LedgerRow(planColumns) { column in
      switch column {
      case .name:
        HStack(spacing: 6) {
          LedgerCell(s.label, detail: folded ? foldedPlan(s, base, quantity: quantity) : quantity, detailLines: 2)
          if s.stale {
            Image(systemName: "clock").foregroundStyle(Studio.caution)
              .help("Priced from a cached quote, so this may be out of date")
          }
        }
      case .gain:
        LedgerCell(
          plannedGain(s, base), tint: s.gain == nil ? Studio.caution : Studio.change(s.gain, privacy: privacy))
      case .clear: LedgerCell(s.clearDate.map(shownDay) ?? "—", tint: Studio.muted)
      default: amountCell(column, nil, s.acb, s.denied, nil, base)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [
        s.label, quantity, s.stale ? String(localized: "cached price") : nil,
        spokenCost(s.acb, base), s.gain == nil ? plannedGain(s, base) : spokenGain(s.gain, base),
        s.denied > 0 ? spokenDenied(s.denied, base) : nil,
        s.clearDate.map { String(localized: "full loss from \(shownDay($0))") },
      ].compactMap { $0 }.joined(separator: ", "))
  }

  private func foldedPlan(_ s: PlannedSale, _ base: String, quantity: String) -> String {
    [
      quantity, String(localized: "Cost base \(Format.money(s.acb, base, privacy: privacy))"),
      s.denied > 0 ? String(localized: "Denied \(Format.money(s.denied, base, privacy: privacy))") : nil,
      s.clearDate.map { String(localized: "Full loss from \(shownDay($0))") },
    ].compactMap { $0 }.joined(separator: " · ")
  }

  /// The gain or loss selling today would bring, or why it isn't known.
  private func plannedGain(_ s: PlannedSale, _ base: String) -> String {
    if s.gain != nil { return Format.money(s.gain, base, privacy: privacy, sign: true) }
    return s.value == nil ? String(localized: "No price") : String(localized: "No exchange rate for the cost")
  }

  private func roomSection(_ tax: TaxPayload) -> some View {
    LedgerSection(String(localized: "Contribution room")) {
      if tax.room.isEmpty {
        EmptyLine(String(localized: "Enter your TFSA, RRSP, or FHSA room in Accounts to see what's left."))
      }
      ForEach(tax.room) { r in
        LedgerLine {
          LedgerLabel(DesktopAccount.typeLabel(r.accountType), detail: roomWorking(r))
          Spacer(minLength: 0)
          RoomRemaining(room: r, privacy: privacy)
        }
      }
      if !tax.room.isEmpty {
        LedgerNote(String(localized: "Confirm the figures against CRA My Account before contributing."))
      }
    } trailing: {
      Text("In CAD, from the room you entered")
    }
  }

  /// "7,000.00 on January 1, 2025 + 7,000.00 new room − 2,000.00 contributed": one term each.
  private func roomWorking(_ r: ContributionRoom) -> String {
    func money(_ v: Double) -> String { Format.money(v, "CAD", privacy: privacy) }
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

  private func units(_ value: Double) -> String { NumberInput.editable(value) }
  private func percent(_ rate: Double) -> String { rate.formatted(.percent.precision(.fractionLength(0...2))) }
}
