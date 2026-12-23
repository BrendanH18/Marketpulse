import SwiftUI

/// Capital gains per tax year from `marketpulse desktop tax`: the same figures as `marketpulse tax`.
struct TaxWorkspace: View {
  /// Not observed: the window redraws this workspace when the ledger or the report changes.
  let model: StatusModel
  /// The snapshot, whose activity has the transactions an excluded sale can be fixed in.
  let payload: DesktopPayload
  let edit: (DesktopTransaction) -> Void
  @StateObject private var draft = TaxWorkspaceDraft()
  private var privacy: Bool { model.status?.privacy ?? false }
  /// Below this detail-column width the tables stack each row's amounts under its name instead of
  /// in columns: the columns need about 660 points inside a card (490 of figures, their spacing, the
  /// disclosure triangle and a name), plus the card's and the workspace's padding.
  static let compactBelow: CGFloat = 764

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if let tax = model.tax {
          report(tax)
        } else if let error = model.taxError {
          ContentUnavailableView {
            Label("Couldn't work out your capital gains", systemImage: "exclamationmark.triangle")
          } description: {
            Text(error)
          } actions: {
            Button("Try Again") { model.loadTax(force: true) }
          }
        } else {
          ProgressView("Working out your capital gains…").frame(maxWidth: .infinity, minHeight: 260)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
    .onGeometryChange(for: Bool.self, of: { $0.size.width < Self.compactBelow }, action: { draft.compact = $0 })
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
    if let property = foreignProperty.first(where: { $0.year == selectedYear }) {
      foreignPropertyReport(property)
    }
    if let year {
      yearReport(year, tax)
    } else {
      ContentUnavailableView {
        Label(
          selectedYear == nil
            ? String(localized: "No sales in taxable accounts yet")
            : String(localized: "No sales in taxable accounts this year"),
          systemImage: "percent")
      } description: {
        Text(
          "When you sell in a non-registered account, that year's capital gain or loss appears here, worked out with pooled cost base and each trade day's exchange rate. Gains in a TFSA, RRSP, or FHSA aren't taxed, so they aren't listed."
        )
      }.frame(minHeight: 220)
    }
    if let plan = tax.plan {
      planSurface(plan)
    } else if tax.planUnavailable == true {
      Surface(String(localized: "Before year end")) {
        Label(
          "Couldn't work out what selling today would do. It needs today's prices; Recalculate to try again.",
          systemImage: "exclamationmark.triangle"
        ).font(.system(size: 12)).foregroundStyle(Studio.warn).fixedSize(horizontal: false, vertical: true)
      }
    }
    if !tax.issues.isEmpty {
      Surface(String(localized: "Needs attention"), trailing: String(localized: "MAY CHANGE THESE FIGURES")) {
        ForEach(tax.issues) { issue in
          HStack(alignment: .top) {
            Text(shownDay(issue.date)).foregroundStyle(Studio.muted).frame(width: 90, alignment: .leading)
            Text(
              privacy ? String(localized: "Ledger warning details are hidden in privacy mode.") : issue.localizedMessage
            ).foregroundStyle(Studio.warn).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }.font(.system(size: 12))
        }
      }
    }
    roomSurface(tax)
    VStack(alignment: .leading, spacing: 6) {
      ForEach(tax.localizedNotes, id: \.self) { note in
        Label(note, systemImage: "info.circle")
      }
    }.font(.system(size: 11)).foregroundStyle(Studio.muted).frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func controls(years: [Int], selectedYear: Int?, year: TaxYearReport?) -> some View {
    HStack(spacing: 12) {
      if let selectedYear {
        Picker("Tax year", selection: Binding(get: { selectedYear }, set: { draft.year = $0 })) {
          ForEach(years, id: \.self) { Text(String($0)).tag($0) }
        }.frame(width: 170)
      }
      Spacer()
      if model.taxLoading { ProgressView().controlSize(.small) }
      if let error = model.taxError {
        Label("Not updated", systemImage: "exclamationmark.triangle").foregroundStyle(Studio.warn)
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
    }.font(.system(size: 11))
  }

  private func foreignPropertyReport(_ year: ForeignPropertyYear) -> some View {
    Surface(String(localized: "Foreign property (T1135)")) {
      VStack(alignment: .leading, spacing: 8) {
        Text(privacy ? Format.mask : foreignPropertyAssessment(year))
          .font(.system(size: 13, weight: .medium))
        Text("Peak recorded cost of \(Format.money(year.maxCost, year.currency, privacy: privacy)) in CAD")
          .font(.system(size: 12)).foregroundStyle(Studio.muted)
        if year.incomplete {
          Label(
            "The estimate is incomplete because an exchange rate is missing.",
            systemImage: "exclamationmark.triangle"
          ).font(.system(size: 12)).foregroundStyle(Studio.warn)
        }
        Text("Based on the adjusted cost base in your non-registered accounts. Estimate only.")
          .font(.system(size: 11)).foregroundStyle(Studio.muted)
      }.fixedSize(horizontal: false, vertical: true)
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
    HStack(spacing: 14) {
      let proceeds = Format.money(year.proceeds, base, privacy: privacy, decimals: 0)
      let cost = Format.money(year.acb, base, privacy: privacy, decimals: 0)
      Metric(
        title: String(localized: "Net capital gain"),
        value: Format.money(year.netGain, base, privacy: privacy, sign: true),
        detail: String(localized: "Proceeds \(proceeds) · Cost \(cost)"),
        color: Studio.trend(year.netGain))
      Metric(
        title: String(localized: "Taxable capital gain"),
        value: Format.money(year.taxable, base, privacy: privacy),
        detail: year.netGain < 0
          ? String(localized: "A net loss isn't taxable; it can be carried to other years")
          : String(localized: "\(percent(year.inclusionRate)) of the net gain is included"))
      Metric(
        title: String(localized: "Denied losses"),
        value: Format.money(year.denied, base, privacy: privacy),
        detail: year.denied > 0
          ? String(localized: "Don't reduce this year's gains") : String(localized: "None this year"),
        color: year.denied > 0 ? Studio.warn : Studio.text)
    }.accessibilityElement(children: .contain)
    if year.missingFx > 0 {
      missingFxLabel(year.missingFx, year.missing).font(.system(size: 11)).foregroundStyle(Studio.warn)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    let sales = Dictionary(grouping: year.rows, by: \.symbol)
    let sources = Set(year.rows.flatMap { $0.missingSources ?? [] }.compactMap(\.transactionId))
    let entries = payload.activity.withIDs(sources)
    Surface(
      String(localized: "Realized gains by security"),
      trailing: String(localized: "\(String(year.year)) · \(base) · POOLED COST BASE")
    ) {
      if !draft.compact { securityHeader }
      ForEach(year.securities) { security in
        DisclosureGroup(
          isExpanded: Binding(
            get: { draft.expanded.contains(security.symbol) },
            set: { open in
              if open { draft.expanded.insert(security.symbol) } else { draft.expanded.remove(security.symbol) }
            })
        ) {
          // Lazy: an active trader's security has hundreds of sales in a year.
          LazyVStack(spacing: 8) {
            ForEach(sales[security.symbol] ?? []) { row in
              dispositionRow(row, base, entries)
            }
          }.padding(.top, 6)
        } label: {
          securityRow(security, base)
        }
        Divider().overlay(Studio.line)
      }
    }
    let denied = year.rows.filter { ($0.denied ?? 0) > 0 }
    if !denied.isEmpty {
      Surface(String(localized: "Denied losses"), trailing: String(localized: "WHY A LOSS DOESN'T COUNT")) {
        ForEach(denied) { row in
          HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Studio.warn).accessibilityHidden(true)
            Text(explanation(row, base)).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
          }
        }
        if denied.contains(where: \.superficial) {
          Text(
            "A superficial loss is added to the cost base of the shares you bought back in taxable accounts, so it lowers your gain when you sell them. Shares bought back in a TFSA, RRSP, or FHSA don't get it, and the loss is lost."
          ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  /// Sales left out of a total because an exchange rate or a transfer price is missing: the year's, or
  /// the plan's gain so far.
  private func missingFxLabel(_ count: Int, _ missing: TaxMissingInput) -> some View {
    Label(missing.excluded(count), systemImage: "exclamationmark.triangle")
  }

  private var securityHeader: some View {
    HStack {
      Text("SECURITY").frame(maxWidth: .infinity, alignment: .leading)
      Text("SALES").frame(width: 50, alignment: .trailing)
      Text("PROCEEDS").frame(width: 115, alignment: .trailing)
      Text("COST BASE").frame(width: 115, alignment: .trailing)
      Text("DENIED").frame(width: 95, alignment: .trailing)
      Text("GAIN / LOSS").frame(width: 115, alignment: .trailing)
    }.font(.system(size: 9, weight: .medium)).tracking(1.1).foregroundStyle(Studio.muted)
      .padding(.leading, 20)
  }

  private func securityRow(_ s: TaxSecurity, _ base: String) -> some View {
    securityCells(s, base).font(.system(size: 12)).monospacedDigit().padding(.vertical, 4)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        [
          s.symbol, s.dispositions == 1 ? String(localized: "1 sale") : String(localized: "\(s.dispositions) sales"),
          s.missingFx > 0 ? s.missing.spoken : nil,
          spokenProceeds(s.proceeds, base), spokenCost(s.acb, base),
          s.denied > 0 ? spokenDenied(s.denied, base) : nil,
          spokenGain(s.netGain, base),
        ].compactMap { $0 }.joined(separator: ", "))
  }

  @ViewBuilder private func securityCells(_ s: TaxSecurity, _ base: String) -> some View {
    let name = HStack(spacing: 6) {
      Text(s.symbol).font(.system(size: 13, weight: .medium))
      if s.missingFx > 0 {
        Image(systemName: "exclamationmark.triangle").foregroundStyle(Studio.warn)
          .help(s.missing.help)
          .accessibilityLabel(s.missing.title)
      }
    }
    let gain = Text(Format.money(s.netGain, base, privacy: privacy, sign: true))
      .foregroundStyle(Studio.trend(s.netGain))
    if draft.compact {
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline) {
          name.layoutPriority(1)
          Spacer(minLength: 8)
          gain.layoutPriority(2)
        }
        let sales = s.dispositions == 1 ? String(localized: "1 sale") : String(localized: "\(s.dispositions) sales")
        let proceeds = Format.money(s.proceeds, base, privacy: privacy)
        let cost = Format.money(s.acb, base, privacy: privacy)
        Text(verbatim: sales + " · " + String(localized: "Proceeds \(proceeds) · Cost \(cost)"))
          .font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
        if s.denied > 0 {
          Text("Denied \(Format.money(s.denied, base, privacy: privacy))").font(.system(size: 11))
            .foregroundStyle(Studio.warn)
        }
      }
    } else {
      HStack {
        name.frame(maxWidth: .infinity, alignment: .leading)
        Text("\(s.dispositions)").foregroundStyle(Studio.muted).frame(width: 50, alignment: .trailing)
        Text(Format.money(s.proceeds, base, privacy: privacy)).frame(width: 115, alignment: .trailing)
        Text(Format.money(s.acb, base, privacy: privacy)).foregroundStyle(Studio.muted)
          .frame(width: 115, alignment: .trailing)
        Text(s.denied > 0 ? Format.money(s.denied, base, privacy: privacy) : "—")
          .foregroundStyle(s.denied > 0 ? Studio.warn : Studio.muted).frame(width: 95, alignment: .trailing)
        gain.frame(width: 115, alignment: .trailing)
      }
    }
  }

  /// `entries` are the transactions the year's excluded sales can be fixed in, by id.
  private func dispositionRow(_ r: TaxDisposition, _ base: String, _ entries: [Int: DesktopTransaction]) -> some View {
    let missing = r.complete ? [] : missingLines(r, base, entries)
    return VStack(alignment: .leading, spacing: 3) {
      dispositionAmounts(r, base, missing: missing.map(\.text))
      ForEach(Array(missing.enumerated()), id: \.offset) { _, line in
        HStack(spacing: 6) {
          Text(line.text).foregroundStyle(Studio.warn).fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)  // the row's label reads it
          if let t = line.transaction {
            Button("Edit…") { edit(t) }.controlSize(.mini).needsEditing()
              .accessibilityLabel(String(localized: "Edit transaction #\(t.id)"))
          }
        }.font(.system(size: 10)).padding(.leading, 20)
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
    dispositionCells(r, base).font(.system(size: 11)).monospacedDigit().padding(.leading, 20)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        [
          "\(shownDay(r.date)), \(r.accountLabel)", detail(r),
          spokenProceeds(r.proceeds, base), spokenCost(r.acb, base),
          (r.denied ?? 0) > 0 ? spokenDenied(r.denied, base) : nil,
          spokenGain(r.allowedGain, base),
        ].compactMap { $0 }.joined(separator: ", ") + missing.map { ". " + $0 }.joined())
  }

  @ViewBuilder private func dispositionCells(_ r: TaxDisposition, _ base: String) -> some View {
    let sale = VStack(alignment: .leading, spacing: 3) {
      Text("\(shownDay(r.date)) · \(r.accountLabel)").font(.system(size: 11, weight: .medium))
      Text(detail(r)).font(.system(size: 10)).foregroundStyle(Studio.muted)
    }
    let gain = Text(Format.money(r.allowedGain, base, privacy: privacy, sign: true))
      .foregroundStyle(r.complete ? Studio.trend(r.allowedGain) : Studio.muted)
    let denied = r.denied ?? 0
    if draft.compact {
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline) {
          sale.layoutPriority(1)
          Spacer(minLength: 8)
          gain.layoutPriority(2)
        }
        let proceeds = Format.money(r.proceeds, base, privacy: privacy)
        let cost = Format.money(r.acb, base, privacy: privacy)
        Text("Proceeds \(proceeds) · Cost \(cost)").font(.system(size: 10)).foregroundStyle(Studio.muted)
          .fixedSize(horizontal: false, vertical: true)
        if denied > 0 {
          Text("Denied \(Format.money(r.denied, base, privacy: privacy))").font(.system(size: 10))
            .foregroundStyle(Studio.warn)
        }
      }
    } else {
      HStack(alignment: .firstTextBaseline) {
        sale.frame(maxWidth: .infinity, alignment: .leading)
        Text(Format.money(r.proceeds, base, privacy: privacy)).frame(width: 115, alignment: .trailing)
        Text(Format.money(r.acb, base, privacy: privacy)).foregroundStyle(Studio.muted)
          .frame(width: 115, alignment: .trailing)
        Text(denied > 0 ? Format.money(r.denied, base, privacy: privacy) : "—")
          .foregroundStyle(denied > 0 ? Studio.warn : Studio.muted).frame(width: 95, alignment: .trailing)
        gain.frame(width: 115, alignment: .trailing)
      }
    }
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
  private func planSurface(_ plan: TaxPlan) -> some View {
    let base = plan.base
    let year = String(plan.year)  // a year, never "2,026"
    let net = Format.money(plan.realizedNetGain, base, privacy: privacy, sign: true)
    let lastSaleDay = shownDay(plan.lastSaleDay)
    let buyBack = shownDay(plan.buyBackDate)
    let trailing = String(localized: "IF YOU SOLD EVERYTHING TODAY · \(base)")
    return Surface(String(localized: "Before year end"), trailing: trailing) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Last day to sell for \(year): \(lastSaleDay)").font(.system(size: 13, weight: .medium))
        Text("To keep a loss you take today, don't buy the same shares in any account before \(buyBack).")
          .font(.system(size: 12)).foregroundStyle(Studio.muted)
        Text("\(year) so far: net gain \(net)").font(.system(size: 12)).foregroundStyle(Studio.muted)
        if plan.realizedMissingFx > 0 {
          missingFxLabel(plan.realizedMissingFx, plan.realizedMissing)
            .font(.system(size: 11)).foregroundStyle(Studio.warn)
        }
      }.fixedSize(horizontal: false, vertical: true)
      if plan.sales.isEmpty {
        Text("No market-priced holdings in taxable accounts.").font(.system(size: 12)).foregroundStyle(Studio.muted)
      } else {
        VStack(spacing: 0) {
          if !draft.compact { planHeader }
          ForEach(plan.sales) { sale in
            planRow(sale, base)
            Divider().overlay(Studio.line)
          }
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        if plan.sales.contains(where: { $0.denied > 0 }) {
          Text("Denied: the part you can't claim, because you bought the same shares in the last 30 days.")
            .foregroundStyle(Studio.muted)
        }
        if plan.sales.contains(where: \.stale) {
          Label("Some prices are cached, so these gains may be out of date.", systemImage: "clock")
            .foregroundStyle(Studio.warn)
        }
        Text("Worked out from prices when this report loaded; Recalculate for fresh ones. Nothing is sold or recorded.")
          .foregroundStyle(Studio.muted)
      }.font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var planHeader: some View {
    HStack {
      Text("SECURITY").frame(maxWidth: .infinity, alignment: .leading)
      Text("COST BASE").frame(width: 115, alignment: .trailing)
      Text("GAIN / LOSS").frame(width: 115, alignment: .trailing)
      Text("DENIED").frame(width: 95, alignment: .trailing)
      Text("FULL LOSS FROM").frame(width: 115, alignment: .trailing)
    }.font(.system(size: 9, weight: .medium)).tracking(1.1).foregroundStyle(Studio.muted)
      .padding(.bottom, 6)
  }

  private func planRow(_ s: PlannedSale, _ base: String) -> some View {
    let quantity = unitCount(s.quantity, units(s.quantity), privacy: privacy)
    return planCells(s, base, quantity: quantity).font(.system(size: 12)).monospacedDigit().padding(.vertical, 6)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        [
          s.label, quantity, s.stale ? String(localized: "cached price") : nil,
          spokenCost(s.acb, base), s.gain == nil ? plannedGain(s, base) : spokenGain(s.gain, base),
          s.denied > 0 ? spokenDenied(s.denied, base) : nil,
          s.clearDate.map { String(localized: "full loss from \(shownDay($0))") },
        ].compactMap { $0 }.joined(separator: ", "))
  }

  @ViewBuilder private func planCells(_ s: PlannedSale, _ base: String, quantity: String) -> some View {
    let name = HStack(spacing: 6) {
      Text(s.label).font(.system(size: 13, weight: .medium))
      if s.stale {
        Image(systemName: "clock").foregroundStyle(Studio.warn)
          .help("Priced from a cached quote, so this may be out of date")
          .accessibilityHidden(true)
      }
    }
    let gain = Text(plannedGain(s, base)).foregroundStyle(s.gain == nil ? Studio.warn : Studio.trend(s.gain))
    if draft.compact {
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline) {
          name.layoutPriority(1)
          Spacer(minLength: 8)
          gain.layoutPriority(2)
        }
        let cost = String(localized: "Cost base \(Format.money(s.acb, base, privacy: privacy))")
        Text(verbatim: quantity + " · " + cost)
          .font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
        let caution = [
          s.denied > 0 ? String(localized: "Denied \(Format.money(s.denied, base, privacy: privacy))") : nil,
          s.clearDate.map { String(localized: "Full loss from \(shownDay($0))") },
        ].compactMap { $0 }
        if !caution.isEmpty {
          Text(verbatim: caution.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(Studio.warn)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    } else {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 3) {
          name
          Text(quantity).font(.system(size: 10)).foregroundStyle(Studio.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Text(Format.money(s.acb, base, privacy: privacy)).foregroundStyle(Studio.muted)
          .frame(width: 115, alignment: .trailing)
        gain.frame(width: 115, alignment: .trailing)
        Text(s.denied > 0 ? Format.money(s.denied, base, privacy: privacy) : "—")
          .foregroundStyle(s.denied > 0 ? Studio.warn : Studio.muted).frame(width: 95, alignment: .trailing)
        Text(s.clearDate.map(shownDay) ?? "—")
          .foregroundStyle(s.clearDate == nil ? Studio.muted : Studio.warn).frame(width: 115, alignment: .trailing)
      }
    }
  }

  /// The gain or loss selling today would bring, or why it isn't known.
  private func plannedGain(_ s: PlannedSale, _ base: String) -> String {
    if s.gain != nil { return Format.money(s.gain, base, privacy: privacy, sign: true) }
    return s.value == nil ? String(localized: "No price") : String(localized: "No exchange rate for the cost")
  }

  @ViewBuilder private func roomSurface(_ tax: TaxPayload) -> some View {
    Surface(String(localized: "Contribution room"), trailing: String(localized: "IN CAD · FROM THE ROOM YOU ENTERED")) {
      if tax.room.isEmpty {
        Text("Enter your TFSA, RRSP, or FHSA room in Accounts to see what's left.").foregroundStyle(Studio.muted)
      }
      ForEach(tax.room) { r in
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 4) {
            Text(DesktopAccount.typeLabel(r.accountType)).font(.system(size: 13, weight: .medium))
            Text(roomWorking(r)).font(.system(size: 11)).foregroundStyle(Studio.muted)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer()
          RoomRemaining(room: r, privacy: privacy).font(.system(size: 15, weight: .medium))
        }
      }
      if !tax.room.isEmpty {
        Text("Confirm the figures against CRA My Account before contributing.").font(.system(size: 11))
          .foregroundStyle(Studio.muted)
      }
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

private final class TaxWorkspaceDraft: ObservableObject {
  /// nil shows the newest year.
  @Published var year: Int?
  @Published var expanded: Set<String> = []
  /// The window is narrower than `TaxWorkspace.compactBelow`.
  @Published var compact = false
}
