import SwiftUI

// The Tax page's tables: the sales a year is made of, the ones left out of it, the losses that don't
// count, and what could still be sold before it ends.

private enum TaxColumn { case name, sales, proceeds, value, cost, gain, denied, clear }

/// What a section comes down to, before its rows: the answer, and what to know about it.
private struct TaxAnswer: View {
  let text: String
  var detail: String?

  init(_ text: String, detail: String? = nil) {
    self.text = text
    self.detail = detail
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: text).fontWeight(.medium)
      if let detail { Text(verbatim: detail).foregroundStyle(Studio.muted) }
    }
    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 640, alignment: .leading)
    .padding(.top, 10).padding(.bottom, 12).textSelection(.enabled)
    .accessibilityElement(children: .combine)
  }
}

extension TaxPage {
  /// A security's or a sale's figures on one line, under its name.
  fileprivate func folding(_ first: [String], _ proceeds: Double?, _ cost: Double?, _ denied: Double) -> String {
    var parts =
      first + [String(localized: "Proceeds \(money(proceeds))"), String(localized: "Cost base \(money(cost))")]
    if denied > 0 { parts.append(String(localized: "Denied \(money(denied))")) }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder fileprivate func deniedCell(_ denied: Double) -> some View {
    LedgerCell(denied > 0 ? money(denied) : "—", tint: Studio.muted)
  }

  // What VoiceOver reads for each amount in a security or sale row.
  fileprivate func spokenProceeds(_ v: Double?) -> String { String(localized: "proceeds \(money(v))") }
  fileprivate func spokenCost(_ v: Double?) -> String { String(localized: "cost base \(money(v))") }
  fileprivate func spokenDenied(_ v: Double?) -> String { String(localized: "denied \(money(v))") }
  fileprivate func spokenGain(_ v: Double?) -> String {
    let amount = money(v, sign: true)
    return (v ?? 0) < 0 ? String(localized: "loss \(amount)") : String(localized: "gain \(amount)")
  }
}

/// A security per row, whose sales show under it.
struct TaxSales: View {
  let year: TaxYearReport
  let page: TaxPage
  @ObservedObject var draft: TaxDraft

  /// How far in a security's sales are: the room its triangle takes.
  private static let indent: CGFloat = 20

  var body: some View {
    let sales = Dictionary(grouping: year.rows, by: \.symbol)
    LedgerSection(String(localized: "Sales by security")) {
      if let answer { TaxAnswer(answer) }
      LedgerHeader(columns).padding(.top, answer == nil ? 8 : 0)
      ForEach(year.securities) { security in
        let open = draft.expanded.contains(security.symbol)
        row(security, open: open)
        if open {
          // Lazy: an active trader's security has hundreds of sales in a year.
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(sales[security.symbol] ?? []) { row($0) }
          }
          // Every other column is measured from the right, so this moves the name alone.
          .padding(.leading, Self.indent)
        }
      }
    }
  }

  /// What was made and what was lost, when there's some of each.
  private var answer: String? {
    let gains = year.securities.map(\.netGain).filter { $0 > 0 }.reduce(0, +)
    let losses = year.securities.map(\.netGain).filter { $0 < 0 }.reduce(0, +)
    guard gains > 0, losses < 0 else { return nil }
    return String(localized: "\(page.money(gains)) in gains, less \(page.money(-losses)) in losses.")
  }

  private var columns: LedgerColumns<TaxColumn> {
    var columns: [LedgerColumn<TaxColumn>] = [
      .text(.name, String(localized: "Security")),
      .figure(.sales, String(localized: "Sales"), width: 44, from: 660),
      .figure(.proceeds, String(localized: "Proceeds"), width: 104, from: 660),
      .figure(.cost, String(localized: "Cost base"), width: 104, from: 660),
    ]
    if year.denied > 0 { columns.append(.figure(.denied, String(localized: "Denied"), width: 84, from: 660)) }
    columns.append(.figure(.gain, String(localized: "Gain or loss"), width: 104))
    return LedgerColumns(columns, in: page.width)
  }

  /// A security's totals. A click anywhere on it shows its sales, or hides them.
  private func row(_ s: TaxSecurity, open: Bool) -> some View {
    let sales = s.dispositions == 1 ? String(localized: "1 sale") : String(localized: "\(s.dispositions) sales")
    // Said in words, on the line of the sales it's about.
    let missing = s.missingFx > 0 ? s.missing.title : nil
    return Button {
      if open { draft.expanded.remove(s.symbol) } else { draft.expanded.insert(s.symbol) }
    } label: {
      LedgerRow(columns) { column in
        switch column {
        case .name:
          HStack(spacing: 0) {
            Image(systemName: "chevron.right").font(Studio.caption).foregroundStyle(Studio.muted)
              .rotationEffect(.degrees(open ? 90 : 0)).frame(width: Self.indent, alignment: .leading)
            LedgerCell(
              s.symbol,
              detail: page.folded
                ? page.folding([sales] + [missing].compactMap { $0 }, s.proceeds, s.acb, s.denied) : missing,
              detailTint: missing == nil ? Studio.muted : Studio.caution, detailLines: 2)
          }.help(s.missingFx > 0 ? s.missing.help : "")
        case .sales: LedgerCell("\(s.dispositions)", tint: Studio.muted)
        case .denied: page.deniedCell(s.denied)
        default: amount(column, s.proceeds, s.acb, s.netGain)
        }
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(open ? String(localized: "Expanded") : String(localized: "Collapsed"))
    .accessibilityLabel(
      [
        s.symbol, sales, s.missingFx > 0 ? s.missing.spoken : nil, page.spokenProceeds(s.proceeds),
        page.spokenCost(s.acb), s.denied > 0 ? page.spokenDenied(s.denied) : nil, page.spokenGain(s.netGain),
      ].compactMap { $0 }.joined(separator: ", "))
  }

  @ViewBuilder private func amount(
    _ column: TaxColumn, _ proceeds: Double?, _ cost: Double?, _ gain: Double?
  ) -> some View {
    switch column {
    case .proceeds: LedgerCell(page.money(proceeds))
    case .cost: LedgerCell(page.money(cost), tint: Studio.muted)
    case .gain: LedgerCell.change(gain, page.money(gain, sign: true), privacy: page.privacy)
    default: EmptyView()
    }
  }

  private func row(_ r: TaxDisposition) -> some View {
    let gain = r.complete ? r.allowedGain : nil
    return LedgerRow(columns, ruled: false) { column in
      switch column {
      case .name:
        LedgerCell(
          "\(shownDay(r.date)) · \(r.accountLabel)",
          detail: page.folded ? page.folding([detail(r)], r.proceeds, r.acb, r.denied ?? 0) : detail(r),
          detailTint: r.complete ? Studio.muted : Studio.caution, detailLines: 3)
      case .denied: page.deniedCell(r.denied ?? 0)
      default: amount(column, r.proceeds, r.acb, gain)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [
        "\(shownDay(r.date)), \(r.accountLabel)", detail(r), page.spokenProceeds(r.proceeds), page.spokenCost(r.acb),
        (r.denied ?? 0) > 0 ? page.spokenDenied(r.denied) : nil, gain == nil ? nil : page.spokenGain(gain),
      ].compactMap { $0 }.joined(separator: ", "))
  }

  /// Units, trading currency and rate, and any note: "20 units · USD at 1.3604 · superficial".
  private func detail(_ r: TaxDisposition) -> String {
    var parts: [String] = [r.kindLabel]
    if r.quantity > 0 { parts.append(unitCount(r.quantity, NumberInput.editable(r.quantity), privacy: page.privacy)) }
    if r.currency != page.base, let fx = r.fx {
      let rate = fx.formatted(.number.grouping(.never).precision(.fractionLength(4)))
      parts.append(String(localized: "\(r.currency) at \(rate)"))
    }
    if !r.complete {
      parts.append(r.missing.title)
    } else if !r.note.isEmpty {
      parts.append(r.localizedNote)
    }
    return parts.joined(separator: " · ")
  }
}

/// The sales the year's figures leave out, and the entries that lack something. Privacy mode shows only
/// what's missing.
struct TaxExcludedSales: View {
  let year: TaxYearReport
  let page: TaxPage
  /// The transactions the sales can be fixed in, by id: none in an archived account.
  let entries: [Int: DesktopTransaction]
  let demo: Bool
  let edit: (DesktopTransaction) -> Void

  var body: some View {
    LedgerSection(String(localized: "Sales left out")) {
      Text(year.missing.excluded(year.missingFx)).foregroundStyle(Studio.caution).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 10).padding(.bottom, 12)
      ForEach(year.rows.filter { !$0.complete }) { sale in
        VStack(alignment: .leading, spacing: 6) {
          LedgerLabel("\(sale.symbol) · \(shownDay(sale.date)) · \(sale.accountLabel)")
          ForEach(Array(lines(sale).enumerated()), id: \.offset) { _, line in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
              Text(verbatim: line.text).font(Studio.detail).foregroundStyle(Studio.muted).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
              if let entry = line.entry {
                Button("Edit…") { edit(entry) }.controlSize(.small).needsEditing()
                  .accessibilityLabel(String(localized: "Edit transaction #\(entry.id)"))
              }
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        .overlay(alignment: .top) { Hairline(color: Studio.line) }
      }
    }
  }

  /// Each transaction to fix, with the entry to edit when the app can edit it.
  private func lines(_ sale: TaxDisposition) -> [(text: String, entry: DesktopTransaction?)] {
    let sources = sale.missingSources ?? []
    if page.privacy || sources.isEmpty { return [(sale.missing.title, nil)] }
    return sources.map { source in
      let entry = source.transactionId.flatMap { entries[$0] }
      let editable = entry.flatMap { !demo && TransactionEntry.editableTypes.contains($0.type) ? $0 : nil }
      return (source.line(day: shownDay(source.date), base: page.base), editable)
    }
  }
}

/// Why each loss that doesn't count doesn't.
struct TaxDeniedLosses: View {
  let year: TaxYearReport
  let page: TaxPage

  var body: some View {
    let denied = year.rows.filter { ($0.denied ?? 0) > 0 }
    LedgerSection(String(localized: "Denied losses")) {
      // Lazy: an active trader has dozens, and text that can be selected takes the longest to put on the page.
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(denied) { row in
          LedgerLine {
            LedgerLabel(title(row), detail: reason(row))
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
              Text(verbatim: page.money(row.denied)).monospacedDigit()
              if row.superficial, let gain = row.gain {
                Text("of a \(page.money(-gain)) loss").font(Studio.detail).foregroundStyle(Studio.muted)
              }
            }.fixedSize()
          }.textSelection(.enabled).accessibilityElement(children: .combine)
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

  private func title(_ r: TaxDisposition) -> String {
    let date = shownDay(r.date)
    return r.deniedReason == "registered"
      ? String(localized: "\(r.symbol), moved \(date)") : String(localized: "\(r.symbol), sold \(date)")
  }

  private func reason(_ r: TaxDisposition) -> String {
    if r.deniedReason == "registered" {
      let account = r.archived ? String(localized: "an archived account") : r.accountLabel
      return String(localized: "A loss on moving shares from \(account) into a registered account is never allowed.")
    }
    if page.privacy {
      return String(localized: "The same shares were bought within 30 days before or after the sale.")
    }
    let sold = NumberInput.editable(r.quantity)
    let bought = NumberInput.editable(r.acquiredInWindow)
    let held = NumberInput.editable(r.heldAfterWindow)
    return r.windowOpen
      ? String(
        localized:
          "You sold \(sold), bought \(bought) within 30 days before or after, and now hold \(held). The 30 days aren't over yet, so this can still change."
      )
      : String(
        localized:
          "You sold \(sold), bought \(bought) within 30 days before or after, and still held \(held) at the end.")
  }
}

/// What selling each taxable holding today would do, worded as `marketpulse tax plan` words it.
struct TaxPlanSection: View {
  let plan: TaxPlan
  let page: TaxPage
  /// The year whose statement is on the page.
  let shownYear: Int?

  var body: some View {
    let stale = plan.sales.filter(\.stale).count
    LedgerSection(String(localized: "Before year end")) {
      TaxAnswer(
        String(localized: "Last day to sell for \(String(plan.year)): \(shownDay(plan.lastSaleDay))"), detail: advice)
      // Its statement says as much when that's the year on the page.
      if plan.year != shownYear { soFar }
      if plan.sales.isEmpty {
        EmptyLine(String(localized: "No market-priced holdings in taxable accounts."))
      } else {
        LedgerHeader(columns)
        // Marked where it tells rows apart; the note under the table speaks for all of them.
        ForEach(plan.sales) { row($0, marksStale: stale < plan.sales.count) }
      }
      if plan.sales.contains(where: { $0.denied > 0 }) {
        LedgerNote(
          String(
            localized: "Denied: the part you can't claim, because you bought the same shares in the last 30 days."))
      }
      if stale > 0 {
        LedgerNote(
          String(localized: "Some prices are cached, so these gains may be out of date."), tint: Studio.caution)
      }
      LedgerNote(
        String(
          localized:
            "Worked out from prices when this report loaded; Recalculate for fresh ones. Nothing is sold or recorded."))
    } trailing: {
      if !plan.sales.isEmpty { Text("If you sold everything today") }
    }
  }

  /// Whether there's a loss to take, and how to keep it. Privacy mode doesn't say whether there is.
  private var advice: String? {
    let buyBack = String(
      localized:
        "To keep a loss you take today, don't buy the same shares in any account before \(shownDay(plan.buyBackDate)).")
    if page.privacy { return buyBack }
    if plan.sales.isEmpty { return nil }
    let losses = plan.sales.filter { ($0.gain ?? 0) < 0 }
    switch losses.count {
    case 0:
      // An unknown gain could be a loss.
      return plan.sales.contains { $0.gain == nil }
        ? buyBack : String(localized: "Nothing you hold in a taxable account is at a loss today.")
    case 1: return String(localized: "\(losses[0].label) is at a loss today.") + " " + buyBack
    default: return String(localized: "\(losses.count) of your holdings are at a loss today.") + " " + buyBack
    }
  }

  private var soFar: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("\(String(plan.year)) so far: net gain \(page.money(plan.realizedNetGain, sign: true))")
        .foregroundStyle(Studio.muted)
      if plan.realizedMissingFx > 0 {
        Text(plan.realizedMissing.excluded(plan.realizedMissingFx)).foregroundStyle(Studio.caution)
      }
    }.fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
  }

  private var columns: LedgerColumns<TaxColumn> {
    let denied = plan.sales.contains { $0.denied > 0 }
    var columns: [LedgerColumn<TaxColumn>] = [
      .text(.name, String(localized: "Security")),
      .figure(.value, String(localized: "Value"), width: 104, from: denied ? 800 : 660),
      .figure(.cost, String(localized: "Cost base"), width: 104, from: 660),
    ]
    if denied { columns.append(.figure(.denied, String(localized: "Denied"), width: 84, from: 660)) }
    columns.append(.figure(.gain, String(localized: "Gain or loss"), width: 104))
    if denied { columns.append(.figure(.clear, String(localized: "Full loss from"), width: 110, from: 660)) }
    return LedgerColumns(columns, in: page.width)
  }

  private func row(_ s: PlannedSale, marksStale: Bool) -> some View {
    let units = unitCount(s.quantity, NumberInput.editable(s.quantity), privacy: page.privacy)
    let cached = s.stale ? String(localized: "cached price") : nil
    let quantity = [units, marksStale ? cached : nil].compactMap { $0 }.joined(separator: " · ")
    return LedgerRow(columns) { column in
      switch column {
      case .name: LedgerCell(s.label, detail: page.folded ? folding(s, quantity) : quantity, detailLines: 2)
      case .value: LedgerCell(page.money(s.value))
      case .cost: LedgerCell(page.money(s.acb), tint: Studio.muted)
      case .denied: page.deniedCell(s.denied)
      case .gain:
        LedgerCell(gain(s), tint: s.gain == nil ? Studio.caution : Studio.change(s.gain, privacy: page.privacy))
      case .clear: LedgerCell(s.clearDate.map { shownDay($0) } ?? "—", tint: Studio.muted)
      case .sales, .proceeds: EmptyView()
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [
        s.label, units, cached, page.spokenCost(s.acb), s.gain == nil ? gain(s) : page.spokenGain(s.gain),
        s.denied > 0 ? page.spokenDenied(s.denied) : nil,
        s.clearDate.map { String(localized: "full loss from \(shownDay($0))") },
      ].compactMap { $0 }.joined(separator: ", "))
  }

  private func folding(_ s: PlannedSale, _ quantity: String) -> String {
    [
      quantity, String(localized: "Cost base \(page.money(s.acb))"),
      s.denied > 0 ? String(localized: "Denied \(page.money(s.denied))") : nil,
      s.clearDate.map { String(localized: "Full loss from \(shownDay($0))") },
    ].compactMap { $0 }.joined(separator: " · ")
  }

  /// The gain or loss selling today would bring, or why it isn't known.
  private func gain(_ s: PlannedSale) -> String {
    if s.gain != nil { return page.money(s.gain, sign: true) }
    return s.value == nil ? String(localized: "No price") : String(localized: "No exchange rate for the cost")
  }
}
