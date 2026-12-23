import SwiftUI

/// The selected holding, beside the table or over it. A security is shown across every account that has it;
/// one that was sold still has its gain, its income and its entries.
struct HoldingDetails: View {
  let book: HoldingsBook
  let menu: MenuState
  @ObservedObject var draft: HoldingsDraft
  let actions: HoldingsActions

  /// The draft also changes with every letter of a search, which leaves the details as they are.
  private struct Key: Equatable, Sendable {
    let book: HoldingsBook.Key
    let symbol: String
    let account: Int?
  }

  var body: some View {
    if let symbol = draft.closed ?? draft.selection?.symbol, let subject = book.subject(symbol) {
      let account = draft.closed == nil ? draft.selection?.account : nil
      Gate(key: Key(book: book.key, symbol: symbol, account: account)) {
        SecurityDetails(book: book, menu: menu, subject: subject, account: account, actions: actions)
      }
      // Another symbol starts at the top, with none of its entries open.
      .equatable().id(symbol)
    } else if case .cash(let account, let currency) = draft.selection,
      let cash = book.balance(account: account, currency: currency)
    {
      CashDetails(book: book, cash: cash, account: account, currency: currency, actions: actions)
    } else {
      VStack(spacing: 0) {
        EmptyLine(String(localized: "Select a holding to see its details.")).padding(20)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        DetailsFooter {}
      }
    }
  }
}

extension HoldingsRow.ID {
  /// The account it's in, or nil across accounts.
  var account: Int? {
    switch self {
    case .account(let id), .position(let id, _): id
    case .cash(let id, _): id == 0 ? nil : id
    case .security, .total: nil
    }
  }
}

/// A selection's sections, scrolling over what can be done with it.
private struct DetailsColumn<Content: View, Actions: View>: View {
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) { content }
          .font(Studio.body).frame(maxWidth: .infinity, alignment: .leading).padding(20)
      }
      DetailsFooter { actions }
    }
  }
}

/// What's selected and where it is, over what it's worth.
private struct DetailsTitle<Content: View>: View {
  let name: String
  let place: String?
  /// nil for something that's no longer held.
  let value: String?
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: name).font(Studio.sectionTitle).fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
      if let place {
        Text(verbatim: place).font(Studio.detail).foregroundStyle(Studio.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let value {
        Text(verbatim: value).font(Studio.panelFigure).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
          .padding(.top, 8)
      }
      content
    }.textSelection(.enabled)
  }
}

/// A line under a figure, about it.
private struct DetailsNote: View {
  let text: String
  var tint = Studio.muted

  var body: some View {
    Text(verbatim: text).font(Studio.detail).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
  }
}

private struct SecurityDetails: View {
  @StateObject private var entries = OpenEntries()
  let book: HoldingsBook
  let menu: MenuState
  let subject: HoldingSubject
  /// The account of the selected row, which a trade starts in.
  let account: Int?
  let actions: HoldingsActions

  private var s: DesktopSecurity { subject.security }
  private var base: String { book.payload.status.base }
  private var privacy: Bool { book.payload.status.privacy }
  private var quoted: Bool { s.kind == "market" }

  var body: some View {
    DetailsColumn {
      header
      if quoted, let range = PriceRange(s), let currency = s.currency {
        RangeGauge(range: range, currency: currency, privacy: privacy)
      }
      VStack(spacing: 0) { if s.held { heldFacts } else { closedFacts } }
      if subject.positions.count > 1 { byAccount }
      if subject.entryCount > 0 { activity }
      if !subject.alerts.isEmpty { alerts }
    } actions: {
      footer
    }
  }

  // MARK: Header

  private var header: some View {
    DetailsTitle(name: s.name, place: holders, value: s.held ? money(s.value) : nil) {
      if !s.held {
        Text("You no longer hold this.").padding(.top, 8)
      } else if let missing {
        DetailsNote(text: missing)
      } else {
        change
      }
      if let note = subject.positions.first.flatMap(book.payload.quoteNote) {
        DetailsNote(text: note, tint: s.stale ? Studio.caution : Studio.muted)
      }
    }
  }

  /// Why it has no value, when it's held without one.
  private var missing: String? {
    guard s.held, s.value == nil else { return nil }
    let missing: HoldingsRow.Missing = subject.positions.contains { $0.price == nil } ? .price : .rate
    return missing.explanation(s.symbol)
  }

  /// "NVDA, in US Investing", or how many accounts have it. Without a name, the symbol is the title already.
  private var holders: String? {
    let (symbol, count) = (s.name == s.symbol ? nil : s.symbol, subject.positions.count)
    switch count {
    case 0: return symbol
    case 1:
      let account = subject.positions[0].account
      return symbol.map { String(localized: "\($0), in \(account)") } ?? String(localized: "In \(account)")
    default:
      return symbol.map { String(localized: "\($0), in \(count) accounts") }
        ?? String(localized: "In \(count) accounts")
    }
  }

  @ViewBuilder private var change: some View {
    if let change = s.dayChange, let percent = s.dayChangePct {
      if change == 0 && percent == 0 {
        Text("No change today").foregroundStyle(Studio.muted)
      } else {
        let up = change == 0 ? percent > 0 : change > 0
        // One text, so that it wraps as a sentence.
        (Text(verbatim: moved(up: up, by: abs(change), abs(percent))).fontWeight(.medium)
          .foregroundStyle(up ? Studio.gain : Studio.loss)
          + Text(verbatim: " ") + Text("today").foregroundStyle(Studio.muted))
          .monospacedDigit().fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// The words say which way it went, so the figures need no sign. A percentage alone in privacy mode.
  private func moved(up: Bool, by change: Double, _ percent: Double) -> String {
    let part = (percent / 100).formatted(.percent.precision(.fractionLength(2)))
    if privacy { return up ? String(localized: "Up \(part)") : String(localized: "Down \(part)") }
    let amount = money(change)
    return up ? String(localized: "Up \(amount) (\(part))") : String(localized: "Down \(amount) (\(part))")
  }

  // MARK: Facts

  private func money(_ value: Double?, sign: Bool = false) -> String {
    Format.money(value, base, privacy: privacy, sign: sign)
  }

  /// What the cost was worked out with, or why there isn't one.
  private var costNote: String {
    missing
      ?? (s.currency == base
        ? ""
        : String(
          localized: "What you paid, at today's exchange rate, so the gain leaves out what the currency itself did."))
  }

  @ViewBuilder private var heldFacts: some View {
    let masked = privacy && !quoted
    let price = s.price.map { masked ? Format.mask : "\(Format.unitPrice($0)) \(s.currency ?? "")" }
    let quantity = privacy ? Format.mask : Format.units(s.quantity)
    LedgerFact(
      name: String(localized: "Quantity"), value: price.map { String(localized: "\(quantity) at \($0)") } ?? quantity)
    if quoted {
      LedgerFact(
        name: String(localized: "Average cost per unit"),
        value: privacy ? Format.mask : s.averageCost.map { "\(Format.unitPrice($0)) \(s.currency ?? "")" } ?? "—"
      ).help(
        s.averageCost == nil
          ? String(localized: "Your accounts recorded it in different currencies, so there's no single cost.") : "")
    }
    LedgerFact(
      name: s.currency == base ? String(localized: "Cost") : String(localized: "Cost at today's rate"),
      value: money(s.book)
    ).help(costNote)
    LedgerFact(
      name: String(localized: "Gain on cost"),
      value: [money(s.gain, sign: true), s.gainPct.map { "(\(Format.pct($0)))" }].compactMap { $0 }
        .joined(separator: " "),
      tint: Studio.change(s.gain, privacy: privacy)
    ).help(missing ?? "")
    if let weight = s.weight, (book.payload.status.netWorth ?? 0) > 0 {
      LedgerFact(name: String(localized: "Share of net worth"), value: shownPercent(weight))
    }
    if quoted || s.incomeTrailing != 0 {
      income(String(localized: "Income, last 12 months"), s.incomeTrailing)
      if let yield = s.yieldOnCostPct, yield > 0 {
        LedgerFact(name: String(localized: "Yield on cost"), value: shownPercent(yield))
          .help("The last 12 months' income, as a part of what you paid.")
      }
    }
    realized
    if let asset = subject.asset, asset.fixedIncome {
      LedgerFact(
        name: String(localized: "Interest"),
        value: "\(asset.shownRate) \(AssetEntry.compoundingLabel(asset.compounding))")
      if !asset.maturityDate.isEmpty {
        LedgerFact(name: String(localized: "Matures"), value: shownDay(asset.maturityDate))
      }
    }
    if let asset = subject.asset, asset.manual, let day = asset.valuedOn {
      LedgerFact(name: String(localized: "Last valued"), value: shownDay(day))
    }
    if let since = subject.since {
      LedgerFact(name: String(localized: "Held since"), value: shownDay(since))
    }
    LedgerFact(
      name: String(localized: "Asset class"),
      value: s.assetClass.map { AssetClassOption.localizedLabel($0) } ?? "—")
  }

  @ViewBuilder private var closedFacts: some View {
    realized
    income(String(localized: "Income received"), s.incomeTotal)
    if let first = s.firstDate { LedgerFact(name: String(localized: "First entry"), value: shownDay(first)) }
    if let last = s.lastDate { LedgerFact(name: String(localized: "Last entry"), value: shownDay(last)) }
  }

  /// Without a rate for one of its currencies, a sum would leave that part out and still look complete.
  private var unconverted: String? {
    s.unconverted.isEmpty
      ? nil
      : String(
        localized: "There's no exchange rate for \(s.unconverted.joined(separator: ", ")), so it can't be added up.")
  }

  private func income(_ name: String, _ amount: Double) -> some View {
    LedgerFact(
      name: name, value: unconverted != nil ? "—" : amount == 0 && !privacy ? String(localized: "None") : money(amount)
    ).help(unconverted ?? "")
  }

  @ViewBuilder private var realized: some View {
    if s.realized != 0 || !s.held {
      LedgerFact(
        name: String(localized: "Realized gain"), value: unconverted != nil ? "—" : money(s.realized, sign: true),
        tint: unconverted != nil ? Studio.text : Studio.change(s.realized, privacy: privacy)
      ).help(
        unconverted
          ?? String(
            localized:
              "What past sales made over each account's average cost, at today's exchange rate. Tax uses the rate on the day of each sale and counts your taxable accounts together, so its figure is different."
          ))
    }
  }

  // MARK: Sections

  private enum AccountColumn { case name, value }

  private var byAccount: some View {
    let columns = LedgerColumns<AccountColumn>([
      .text(.name, String(localized: "Account")), .figure(.value, String(localized: "Value"), width: 88),
    ])
    return LedgerSection(String(localized: "By account"), columns: columns) {
      ForEach(subject.positions) { p in
        LedgerRow(columns) { column in
          switch column {
          case .name: LedgerCell(p.account, detail: held(p), detailLines: 2)
          case .value:
            LedgerCell(
              money(p.value), detail: money(p.gain, sign: true),
              detailTint: Studio.change(p.gain, privacy: privacy) == Studio.loss ? Studio.loss : Studio.muted
            ).help("Its value, and its gain on cost")
          }
        }
      }
    }
  }

  /// "180, cost 31.04 CAD each"
  private func held(_ p: DesktopPosition) -> String {
    if privacy { return Format.mask }
    let quantity = Format.units(p.quantity)
    guard let cost = p.averageCost.map({ "\(Format.unitPrice($0)) \(p.currency)" }) else { return quantity }
    return String(localized: "\(quantity), cost \(cost) each")
  }

  private var activity: some View {
    // Two accounts can have the same dividend on the same day.
    let several = Set(subject.entries.map(\.accountId)).count > 1
    return LedgerSection(String(localized: "Activity")) {
      ForEach(subject.entries) { entry in
        EntryLine(
          entry: entry, account: book.accountName(entry.accountId), accountShown: several, privacy: privacy,
          open: entries.open.contains(entry.id), toggle: { entries.toggle(entry.id) },
          edit: { actions.editEntry(entry) }, show: { actions.show(.transaction(entry.id)) })
      }
    } trailing: {
      if subject.entryCount > subject.entries.count {
        Button("Show all \(subject.entryCount)") { actions.show(.activity(s.symbol)) }.linkButton()
      }
    }
  }

  private var alerts: some View {
    LedgerSection(subject.alerts.count == 1 ? String(localized: "Alert") : String(localized: "Alerts")) {
      ForEach(subject.alerts) { alert in
        let state = WatchlistAlertState(alert)
        LedgerLine {
          LedgerLabel(alert.shownCondition(in: s.currency), detail: alert.note)
          Spacer(minLength: 0)
          Label(state.label, systemImage: state.icon).font(Studio.detail).foregroundStyle(state.color).fixedSize()
        }.accessibilityElement(children: .combine)
      }
    }
  }

  private func trade() { actions.record(book.trade(s.symbol, account: account)) }

  @ViewBuilder private var footer: some View {
    let manual = subject.asset?.manual == true
    if manual {
      Button("Update value…") { actions.editAsset(.valuation, s.symbol) }.needsEditing()
    } else {
      Button("Record trade…", action: trade).needsEditing()
      if quoted {
        Button("New alert…") { actions.addAlert(s.symbol) }.needsEditing()
      }
    }
    IconMenu(name: String(localized: "More"), icon: "ellipsis") {
      if manual {
        Button("Record trade…", action: trade).needsEditing(menu)
      }
      AssetActions(book: book, menu: menu, symbol: s.symbol, actions: actions)
    }
  }
}

/// Which entries are open in the details.
private final class OpenEntries: ObservableObject {
  @Published private(set) var open: Set<Int> = []
  func toggle(_ id: Int) { if open.remove(id) == nil { open.insert(id) } }
}

/// One entry in a line: its day and what happened. It opens to say where, and to be edited.
private struct EntryLine: View {
  let entry: DesktopTransaction
  let account: String
  /// The security's entries are in several accounts, so each line says which one.
  let accountShown: Bool
  let privacy: Bool
  let open: Bool
  let toggle: () -> Void
  let edit: () -> Void
  let show: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button(action: toggle) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: shownDay(entry.date)).foregroundStyle(Studio.muted).fixedSize()
              // In the margin, so the days line up with the facts over them.
              .overlay(alignment: .leading) {
                Image(systemName: "chevron.right").font(Studio.caption).imageScale(.small).foregroundStyle(Studio.muted)
                  .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10).offset(x: -14)
              }
            Spacer(minLength: 0)
            Text(verbatim: entry.shownEvent(privacy: privacy)).multilineTextAlignment(.trailing)
          }.monospacedDigit()
          if accountShown {
            Text(verbatim: account).font(Studio.detail).foregroundStyle(Studio.muted)
          }
        }.contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        [shownDay(entry.date), entry.shownEvent(privacy: privacy), accountShown ? account : nil].compactMap { $0 }
          .joined(separator: ", ")
      )
      .accessibilityValue(open ? String(localized: "Expanded") : String(localized: "Collapsed"))
      if open { opened }
    }
    .padding(.vertical, 6)
    .overlay(alignment: .top) { Hairline(color: Studio.line) }
  }

  private var opened: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !accountShown { Text(verbatim: account) }
      if entry.fees != 0 {
        Text("Fee of \(Format.money(entry.fees, entry.currency, privacy: privacy))")
      }
      if let rate = entry.fxRateLabel { Text(verbatim: rate) }
      if !entry.note.isEmpty { Text(verbatim: entry.note).fixedSize(horizontal: false, vertical: true) }
      HStack(spacing: 12) {
        if TransactionEntry.editableTypes.contains(entry.type) {
          Button("Edit…", action: edit).linkButton().needsEditing()
        }
        Button("Show in Activity", action: show).linkButton()
      }.padding(.top, 2)
    }
    .font(Studio.detail).foregroundStyle(Studio.muted).textSelection(.enabled)
    .padding(.bottom, 4)
  }
}

// MARK: - The year's prices

/// Where today's price stands between the lowest and the highest of 52 weeks, and what the holding cost:
/// a ruler with a dot for the price and a tick for the cost.
private struct RangeGauge: View {
  let range: PriceRange
  let currency: String
  let privacy: Bool

  private var cost: Double? { privacy ? nil : range.cost }

  var body: some View {
    let price = range.place(range.price)
    VStack(alignment: .leading, spacing: 5) {
      MarkLabels(places: cost.map { [range.place($0), price] } ?? [price]) {
        if let cost {
          HStack(spacing: 2) {
            if range.costIsOutside {
              Image(systemName: cost < range.low ? "arrow.left" : "arrow.right").font(Studio.caption).imageScale(.small)
            }
            Text("Your cost \(Format.unitPrice(cost))")
          }.foregroundStyle(Studio.muted)
        }
        Text("Now \(Format.unitPrice(range.price))").fontWeight(.medium)
      }
      GeometryReader { geometry in
        track(geometry.size.width, price: price)
      }.frame(height: 12)
      HStack(spacing: 8) {
        Text(verbatim: Format.unitPrice(range.low))
        Spacer(minLength: 0)
        Text("52-week range, in \(currency)")
        Spacer(minLength: 0)
        Text(verbatim: Format.unitPrice(range.high))
      }.foregroundStyle(Studio.muted)
    }
    .font(Studio.detail).monospacedDigit().lineLimit(1)
    .accessibilityElement(children: .ignore).accessibilityLabel(spoken)
  }

  private func track(_ width: CGFloat, price: Double) -> some View {
    ZStack(alignment: .leading) {
      Rectangle().fill(Studio.rule).frame(height: 1)
      ForEach([0, width - 1], id: \.self) { x in
        Rectangle().fill(Studio.rule).frame(width: 1, height: 7).offset(x: x)
      }
      if let cost {
        let (from, to) = (range.place(cost) * width, price * width)
        Capsule().fill(range.price < cost ? Studio.loss : Studio.gain)
          .frame(width: abs(to - from), height: 3).offset(x: min(from, to))
        if !range.costIsOutside {
          Rectangle().fill(Studio.text).frame(width: 2, height: 12).offset(x: min(width - 2, max(0, from - 1)))
        }
      }
      Circle().fill(Studio.text).frame(width: 9, height: 9).offset(x: min(width - 9, max(0, price * width - 4.5)))
    }.frame(width: width, height: 12)
  }

  private var spoken: String {
    let now = String(
      localized:
        "Now \(Format.unitPrice(range.price)) \(currency), between \(Format.unitPrice(range.low)) and \(Format.unitPrice(range.high)) in 52 weeks"
    )
    return [now, cost.map { String(localized: "Your cost \(Format.unitPrice($0))") }].compactMap { $0 }
      .joined(separator: ". ")
  }
}

/// One or two labels on a line, each centred on its place from 0 to 1, moved as little as it takes for them
/// not to touch each other or run off the ends.
private struct MarkLabels: Layout {
  let places: [Double]
  private let gap: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let natural = sizes.map(\.width).reduce(0, +) + gap * CGFloat(max(0, sizes.count - 1))
    return CGSize(width: proposal.width ?? natural, height: sizes.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let order = subviews.indices.filter { $0 < places.count }.sorted { places[$0] < places[$1] }
    let widths = order.map { subviews[$0].sizeThatFits(.unspecified).width }
    var starts = zip(order, widths).map { index, width in
      min(bounds.width - width, max(0, places[index] * bounds.width - width / 2))
    }
    if starts.count == 2 {
      let overlap = starts[0] + widths[0] + gap - starts[1]
      if overlap > 0 {
        let last = bounds.width - widths[1]
        starts[1] = min(last, starts[1] + overlap / 2)
        starts[0] = max(0, starts[1] - gap - widths[0])
        starts[1] = min(last, max(starts[1], starts[0] + widths[0] + gap))
      }
    }
    for (index, x) in zip(order, starts) {
      subviews[index].place(
        at: CGPoint(x: bounds.minX + x, y: bounds.maxY), anchor: .bottomLeading, proposal: .unspecified)
    }
  }
}

// MARK: - Cash

private struct CashDetails: View {
  let book: HoldingsBook
  let cash: HoldingsRow
  /// 0 across accounts.
  let account: Int
  let currency: String
  let actions: HoldingsActions

  var body: some View {
    let status = book.payload.status
    let place = account == 0 ? cash.detail : String(localized: "\(cash.detail), in \(book.accountName(account))")
    DetailsColumn {
      DetailsTitle(
        name: cash.title, place: place, value: Format.money(cash.value, status.base, privacy: status.privacy)
      ) {
        if let missing = cash.missing { DetailsNote(text: missing.explanation(cash.detail)) }
      }
      VStack(spacing: 0) {
        LedgerFact(
          name: String(localized: "Balance"),
          value: status.privacy ? Format.mask : "\(Format.grouped(cash.quantity ?? 0, decimals: 2)) \(currency)")
        if let rate = cash.shownPrice {
          LedgerFact(name: String(localized: "Exchange rate"), value: String(localized: "\(rate) per \(currency)"))
        }
        if let weight = cash.weight {
          LedgerFact(name: String(localized: "Share of net worth"), value: shownPercent(weight))
        }
      }
    } actions: {
      Button("Record deposit…") { actions.record(.deposit(currency, account: account)) }.needsEditing()
      if account != 0 {
        Button("Show account") { actions.show(.account(account)) }
      }
    }
  }
}
