import SwiftUI

final class HoldingsDraft: ObservableObject {
  @Published var selection: String?
  @Published var search = ""
  /// A symbol to select once the workspace has its rows.
  @Published var requested: String?

  func show(symbol: String) {
    search = ""
    requested = symbol
  }
}

/// A holding, or the account the ones under it are in.
private enum HoldingsRow: Identifiable {
  case account(id: Int, name: String, sum: HoldingsSum)
  case position(DesktopPosition)

  var id: String {
    switch self {
    case .account(let id, _, _): "account \(id)"
    case .position(let p): p.id
    }
  }

  var isAccount: Bool {
    if case .account = self { true } else { false }
  }
}

/// What some holdings add up to, in the base currency. Those without a value are left out and counted
/// instead.
private struct HoldingsSum {
  var value = 0.0
  var gain = 0.0
  var weight = 0.0
  var valued = 0
  var unvalued = 0

  init(_ rows: [DesktopPosition]) {
    for p in rows {
      guard let v = p.value else {
        unvalued += 1
        continue
      }
      valued += 1
      value += v
      gain += p.gain ?? 0
      weight += p.weight
    }
  }
}

struct HoldingsWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  let menu: MenuState
  @ObservedObject var draft: HoldingsDraft
  @Binding var accountFilter: Int
  /// Opens an asset sheet, for the given symbol where it needs one.
  let showSheet: (DesktopSheet, String) -> Void
  let openDetails: () -> Void
  /// The column headers' sort, kept across launches. Value, largest first, until one is clicked.
  @AppStorage("holdingsSort") private var sort = LedgerSort<HoldingsColumn>.standard
  @AppStorage("holdingsGrouped") private var grouped = true
  private var query: String { draft.search.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var filtered: Bool { !query.isEmpty || accountFilter != 0 }
  /// Weights are shares of net worth, so they mean something only while it's positive: at zero
  /// the engine leaves them at 0, and below it they come out negative. As in Accounts.
  private var weighted: Bool { (payload.status.netWorth ?? 0) > 0 }

  /// Filters and sorts, so `body` asks once and passes the result around.
  private func matching(_ query: String) -> [DesktopPosition] {
    payload.positions.filter {
      (accountFilter == 0 || $0.accountId == accountFilter)
        && (query.isEmpty
          || "\($0.symbol) \($0.name) \($0.account) \($0.localizedAssetClass)".localizedCaseInsensitiveContains(query))
    }
    .sorted { sort.compare($0, $1) == .orderedAscending }
  }

  /// Under their accounts, the largest account first whatever the holdings are sorted by.
  private func rows(_ positions: [DesktopPosition]) -> [HoldingsRow] {
    guard grouped && accountFilter == 0 else { return positions.map(HoldingsRow.position) }
    let accounts = Dictionary(grouping: positions, by: \.accountId).map { id, held in
      (id: id, held: held, sum: HoldingsSum(held))
    }
    var rows: [HoldingsRow] = []
    for account in accounts.sorted(by: { ($0.sum.value, $1.id) > ($1.sum.value, $0.id) }) {
      rows.append(.account(id: account.id, name: account.held[0].account, sum: account.sum))
      rows += account.held.map(HoldingsRow.position)
    }
    return rows
  }

  private var columns: LedgerColumns<HoldingsColumn> {
    LedgerColumns(
      [
        .text(.symbol, String(localized: "Holding"), sorts: .forward),
        .figure(.quantity, String(localized: "Quantity"), width: 112),
        .figure(.value, String(localized: "Value"), width: 96, sorts: .reverse),
        .figure(.gain, String(localized: "Gain on cost"), width: 96, from: 600, sorts: .reverse),
        .figure(.today, String(localized: "Today"), width: 72, sorts: .reverse),
      ], in: width - 2 * Studio.margin)
  }

  var body: some View {
    let positions = matching(query)
    VStack(alignment: .leading, spacing: 0) {
      FilterBar {
        filters
      } trailing: {
        search
        addAsset
      }.padding(.horizontal, Studio.margin).padding(.top, 12).padding(.bottom, 8)
      if positions.isEmpty {
        empty.padding(.horizontal, Studio.margin)
        Spacer(minLength: 0)
      } else {
        table(positions)
      }
    }
    .onChange(of: draft.requested, initial: true) { _, symbol in
      guard let symbol else { return }
      draft.requested = nil
      guard let position = payload.positions.first(where: { $0.symbol == symbol }) else { return }
      draft.selection = position.id
      openDetails()
    }
  }

  @ViewBuilder private var filters: some View {
    AccountFilter(accounts: payload.accounts, selected: $accountFilter)
    Picker("Grouping", selection: $grouped) {
      Text("Grouped by account").tag(true)
      Text("Not grouped").tag(false)
    }.labelsHidden().fixedSize().disabled(accountFilter != 0)
  }

  private var search: some View {
    LedgerSearchField(prompt: String(localized: "Search holdings"), text: $draft.search)
  }

  private var addAsset: some View {
    Menu {
      Button("GIC or bond…") { showSheet(.fixedAsset, "") }
      Button("Property or other asset…") { showSheet(.manualAsset, "") }
    } label: {
      Label("Add asset", systemImage: "plus")
    }.fixedSize().disabled(payload.accounts.isEmpty || payload.assets == nil).needsEditing()
      .help(
        "Add something the market can't price: a GIC or bond valued by its interest, or an asset you value yourself."
      )
  }

  @ViewBuilder private var empty: some View {
    if filtered {
      EmptyLine(String(localized: "No matching holdings")) {
        Button("Clear filters") {
          draft.search = ""
          accountFilter = 0
        }
      }
    } else {
      EmptyLine(String(localized: "Record a buy or import transactions to see your holdings."))
    }
  }

  private func table(_ positions: [DesktopPosition]) -> some View {
    let columns = self.columns
    let sum = HoldingsSum(positions)
    return LedgerTable(
      rows(positions), columns: columns, selection: $draft.selection, sort: $sort, isGroup: \.isAccount
    ) { row, column in
      switch row {
      case .account(_, let name, let sum): sumCell(column, name: name, sum: sum)
      case .position(let p): positionCell(column, p)
      }
    } total: { column in
      sumCell(column, name: String(localized: "Total"), sum: sum, total: true)
    }
    .contextMenu(forSelectionType: String.self) { ids in
      if ids.count == 1, let p = positions.first(where: { ids.contains($0.id) }) {
        HoldingActions(payload: payload, menu: menu, position: p, showSheet: showSheet)
      }
    } primaryAction: { _ in
      openDetails()
    }
    .onKeyPress(.space) {
      guard draft.selection != nil else { return .ignored }
      openDetails()
      return .handled
    }
  }

  @ViewBuilder private func positionCell(_ column: HoldingsColumn, _ p: DesktopPosition) -> some View {
    let s = payload.status
    switch column {
    case .symbol:
      let account = grouped && accountFilter == 0 ? nil : p.account
      LedgerCell(
        p.symbol,
        detail: [p.name, account, payload.asset(p.symbol)?.summary].compactMap { $0 }.filter { !$0.isEmpty }
          .joined(separator: " · ")
      ).help(p.name)
    case .quantity:
      let quantity = payload.shownQuantity(of: p)
      let price = String(localized: "at \(payload.shownPrice(of: p))")
      let note = payload.quoteNote(p)
      LedgerCell(
        quantity, detail: p.stale ? String(localized: "\(price) · cached") : price,
        detailTint: p.stale ? Studio.caution : Studio.muted,
        // In words, so a cached price never depends on its colour.
        spoken: ["\(quantity) \(price)", note].compactMap { $0 }.joined(separator: ". ")
      ).help(note ?? "")
    case .value:
      LedgerCell(Format.money(p.value, s.base, privacy: s.privacy), detail: share(p))
    case .gain:
      LedgerCell.change(
        p.gain, Format.money(p.gain, s.base, privacy: s.privacy, sign: true), detail: p.gainPct.map(Format.pct),
        privacy: s.privacy)
    case .today:
      LedgerCell.change(p.dayChangePct, p.dayChangePct.map(Format.pct) ?? "—")
    }
  }

  /// The holding's part of net worth, whatever the filter: it doesn't change with it.
  private func share(_ p: DesktopPosition) -> String? {
    guard weighted && p.value != nil else { return nil }
    return payload.status.privacy ? Format.mask : shownPercent(p.weight)
  }

  @ViewBuilder private func sumCell(
    _ column: HoldingsColumn, name: String, sum: HoldingsSum, total: Bool = false
  ) -> some View {
    let s = payload.status
    switch column {
    case .symbol: LedgerCell(name, detail: total ? unvalued(sum) : nil)
    case .value:
      if sum.valued > 0 {
        LedgerCell(
          Format.money(sum.value, s.base, privacy: s.privacy),
          detail: total && filtered && weighted ? (s.privacy ? Format.mask : shownPercent(sum.weight)) : nil)
      }
    case .gain:
      if sum.valued > 0 {
        LedgerCell.change(
          sum.gain, Format.money(sum.gain, s.base, privacy: s.privacy, sign: true), privacy: s.privacy)
      }
    case .quantity, .today: EmptyView()
    }
  }

  private func unvalued(_ sum: HoldingsSum) -> String? {
    switch sum.unvalued {
    case 0: nil
    case 1: String(localized: "1 without a value, not counted")
    default: String(localized: "\(sum.unvalued) without a value, not counted")
    }
  }
}

/// What can be changed about a holding's asset: in the table's context menu and in the details.
struct HoldingActions: View {
  let payload: DesktopPayload
  let menu: MenuState
  let position: DesktopPosition
  let showSheet: (DesktopSheet, String) -> Void

  var body: some View {
    if payload.asset(position.symbol)?.manual == true {
      Button("Record a valuation…") { showSheet(.valuation, position.symbol) }.needsEditing(menu)
    }
    Button("Change asset class…") { showSheet(.assetClass, position.symbol) }
      .disabled(payload.assets == nil).needsEditing(menu)
    Button("Foreign property (T1135)…") { showSheet(.foreignProperty, position.symbol) }
      .disabled(payload.assets == nil).needsEditing(menu)
  }
}

/// The selected holding, beside the table or over it.
struct HoldingDetails: View {
  let payload: DesktopPayload
  let menu: MenuState
  @ObservedObject var draft: HoldingsDraft
  let showSheet: (DesktopSheet, String) -> Void

  var body: some View {
    if let p = payload.positions.first(where: { $0.id == draft.selection }) {
      let s = payload.status
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: p.name.isEmpty ? p.symbol : p.name).font(Studio.sectionTitle)
              .accessibilityAddTraits(.isHeader)
            Text("\(p.symbol), in \(p.account)").font(Studio.detail).foregroundStyle(Studio.muted)
            Text(verbatim: Format.money(p.value, s.base, privacy: s.privacy))
              .font(Studio.panelFigure).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).padding(.top, 8)
            if let change = p.dayChangePct {
              HStack(spacing: 4) {
                ChangeText(change, Format.pct(change)).fontWeight(.medium)
                Text("today").foregroundStyle(Studio.muted)
              }.font(Studio.body)
            }
          }.textSelection(.enabled)
          VStack(spacing: 0) { facts(p) }
          VStack(alignment: .leading, spacing: 8) {
            HoldingActions(payload: payload, menu: menu, position: p, showSheet: showSheet)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
      }
    } else {
      EmptyLine(String(localized: "Select a holding to see its details.")).padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  @ViewBuilder private func facts(_ p: DesktopPosition) -> some View {
    let s = payload.status
    LedgerFact(name: String(localized: "Quantity"), value: payload.shownQuantity(of: p))
    LedgerFact(name: String(localized: "Price"), value: payload.shownPrice(of: p), detail: payload.quoteNote(p))
    LedgerFact(
      name: String(localized: "Cost at today's rate"), value: Format.money(p.book, s.base, privacy: s.privacy))
    LedgerFact(
      name: String(localized: "Gain on cost"),
      value: [Format.money(p.gain, s.base, privacy: s.privacy, sign: true), p.gainPct.map { "(\(Format.pct($0)))" }]
        .compactMap { $0 }.joined(separator: " "),
      tint: Studio.change(p.gain))
    if (s.netWorth ?? 0) > 0 && p.value != nil {
      LedgerFact(
        name: String(localized: "Share of net worth"), value: s.privacy ? Format.mask : shownPercent(p.weight))
    }
    LedgerFact(
      name: String(localized: "Asset class"), value: p.localizedAssetClass, detail: payload.asset(p.symbol)?.summary)
  }
}

extension DesktopPayload {
  func asset(_ symbol: String) -> DesktopAsset? { assets?.first { $0.symbol == symbol } }

  func shownQuantity(of p: DesktopPosition) -> String {
    status.privacy ? Format.mask : p.quantity.formatted(.number.precision(.fractionLength(0...4)))
  }

  /// The price with its currency. A manual price or accrued GIC price can be the entire asset
  /// value, so those are masked in privacy mode.
  func shownPrice(of p: DesktopPosition) -> String {
    masksPrice(of: p) ? Format.mask : "\(Format.price(p.price)) \(p.currency)"
  }

  /// The price's tooltip and spoken detail: how old a cached price is, and which provider
  /// served it when that isn't the primary one. nil for a fresh price from the primary.
  func quoteNote(_ p: DesktopPosition) -> String? {
    var parts: [String] = []
    if p.stale {
      parts.append(
        p.quoteAgeSeconds.map {
          String(localized: "Cached price from \(BridgeDate.relative(Date(timeIntervalSinceNow: -$0)))")
        } ?? String(localized: "Cached price from the offline cache"))
    }
    // Without a provider list there's no telling which is primary, so say nothing.
    if let source = p.quoteSource, !source.isEmpty, let primary = primaryProvider, source != primary {
      let fallback = providers?.first { $0.name == source }?.role == "fallback"
      let label = providerLabel(source)
      parts.append(
        fallback
          ? String(localized: "Price from \(label), the fallback provider") : String(localized: "Price from \(label)"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: ". ")
  }
}
