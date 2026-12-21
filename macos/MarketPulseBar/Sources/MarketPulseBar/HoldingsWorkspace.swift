import SwiftUI

struct HoldingsWorkspace: View {
  @StateObject private var draft = HoldingsWorkspaceDraft()
  let payload: DesktopPayload
  @Binding var search: String
  @Binding var accountFilter: Int
  let canEdit: Bool
  /// Opens an asset sheet, for the given symbol where it needs one.
  let showSheet: (DesktopSheet, String) -> Void
  /// The column headers' sort, kept across launches. Value, largest first, until one is clicked.
  @AppStorage("holdingsSort") private var order = HoldingsOrder.standard
  private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// Weights are shares of net worth, so they mean something only while it's positive: at zero
  /// the engine leaves them at 0, and below it they come out negative. As in Accounts.
  private var weighted: Bool { (payload.status.netWorth ?? 0) > 0 }
  /// Filters and sorts, so `body` asks once and passes the result around.
  private func matching(_ query: String) -> [DesktopPosition] {
    let order = self.order.sorting(weighted: weighted)
    return payload.positions.filter {
      (accountFilter == 0 || $0.accountId == accountFilter)
        && (query.isEmpty
          || "\($0.symbol) \($0.name) \($0.account) \($0.localizedAssetClass)".localizedCaseInsensitiveContains(query))
    }
    .sorted { order.compare($0, $1) == .orderedAscending }
  }
  /// The table keeps only the column clicked last: each comparator breaks its own ties.
  private var sortOrder: Binding<[HoldingsOrder]> {
    Binding(get: { [order] }, set: { order = $0.first ?? .standard })
  }
  private func asset(_ symbol: String) -> DesktopAsset? { payload.assets?.first { $0.symbol == symbol } }

  /// The price's tooltip and spoken detail: how old a cached price is, and which provider
  /// served it when that isn't the primary one. nil for a fresh price from the primary.
  private func quoteNote(_ p: DesktopPosition) -> String? {
    var parts: [String] = []
    if p.stale {
      parts.append(
        p.quoteAgeSeconds.map {
          String(localized: "Cached price from \(BridgeDate.relative(Date(timeIntervalSinceNow: -$0)))")
        } ?? String(localized: "Cached price from the offline cache"))
    }
    // Without a provider list there's no telling which is primary, so say nothing.
    if let source = p.quoteSource, !source.isEmpty, let primary = payload.primaryProvider, source != primary {
      let fallback = payload.providers?.first { $0.name == source }?.role == "fallback"
      let label = payload.providerLabel(source)
      parts.append(
        fallback
          ? String(localized: "Price from \(label), the fallback provider") : String(localized: "Price from \(label)"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: ". ")
  }

  @ViewBuilder private func positionActions(_ p: DesktopPosition) -> some View {
    if asset(p.symbol)?.manual == true {
      Button("Record a valuation…") { showSheet(.valuation, p.symbol) }.disabled(!canEdit)
    }
    Button("Change asset class…") { showSheet(.assetClass, p.symbol) }
      .disabled(!canEdit || payload.assets == nil)
    Button("Foreign property (T1135)…") { showSheet(.foreignProperty, p.symbol) }
      .disabled(!canEdit || payload.assets == nil)
  }

  /// The rows' count, value and gain in the base currency, and, under a filter, their share of
  /// the portfolio when there are weights. Positions without a value are left out of the sums
  /// and counted instead.
  private func summary(_ rows: [DesktopPosition], filtered: Bool) -> Text {
    let s = payload.status
    var value = 0.0
    var gain = 0.0
    var weight = 0.0
    var unvalued = 0
    for p in rows {
      guard let v = p.value else {
        unvalued += 1
        continue
      }
      value += v
      gain += p.gain ?? 0
      weight += p.weight
    }
    let count = rows.count == 1 ? String(localized: "1 position") : String(localized: "\(rows.count) positions")
    var line = AttributedString(count)
    func add(_ part: AttributedString) { line += AttributedString(" · ") + part }
    if unvalued < rows.count {
      add(AttributedString(String(localized: "Value \(Format.money(value, s.base, privacy: s.privacy))")))
      let amount = Format.money(gain, s.base, privacy: s.privacy, sign: true)
      var gained = AttributedString(String(localized: "Gain \(amount)"))
      // Coloured like the Gain column, except in privacy mode.
      if !s.privacy, let range = gained.range(of: amount) { gained[range].foregroundColor = Studio.trend(gain) }
      add(gained)
      if filtered && weighted {
        let share = s.privacy ? Format.mask : shownPercent(weight)
        add(AttributedString(String(localized: "\(share) of portfolio")))
      }
    }
    if unvalued == 1 {
      add(AttributedString(String(localized: "1 without a value, not counted")))
    } else if unvalued > 1 {
      add(AttributedString(String(localized: "\(unvalued) without a value, not counted")))
    }
    return Text(line)
  }

  /// The account filter and the asset menus.
  @ViewBuilder private func controls(_ selected: DesktopPosition?) -> some View {
    AccountFilter(accounts: payload.accounts, selected: $accountFilter)
    Spacer(minLength: 16)
    if let p = selected {
      Menu {
        positionActions(p)
      } label: {
        Image(systemName: "ellipsis.circle")
      }.fixedSize().accessibilityLabel("Actions for \(p.symbol)").help("Actions for \(p.symbol)")
    } else {
      // Keeps the menu's room, so selecting a row never rewraps the bar.
      Menu {
        EmptyView()
      } label: {
        Image(systemName: "ellipsis.circle")
      }.fixedSize().hidden().accessibilityHidden(true)
    }
    Menu {
      Button("GIC or bond…") { showSheet(.fixedAsset, "") }
      Button("Property or other asset…") { showSheet(.manualAsset, "") }
    } label: {
      Label("Add asset", systemImage: "plus")
    }.fixedSize().disabled(!canEdit || payload.accounts.isEmpty || payload.assets == nil)
      .help(
        "Add something the market can't price: a GIC or bond valued by its interest, or an asset you value yourself."
      )
  }

  var body: some View {
    let query = self.query
    let rows = matching(query)
    let selected = rows.first { $0.id == draft.selection }
    let totals = summary(rows, filtered: !query.isEmpty || accountFilter != 0)
    let weighted = self.weighted
    VStack(alignment: .leading, spacing: 16) {
      // On one line where it fits, the totals under the controls in a narrow window. They wrap
      // without `fixedSize`, for the reason given in `ShellBanner`.
      ViewThatFits(in: .horizontal) {
        HStack {
          controls(selected)
          totals.foregroundStyle(Studio.muted).lineLimit(1)
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack { controls(selected) }
          totals.foregroundStyle(Studio.muted)
        }
      }.font(.system(size: 11)).padding(.horizontal, 30)
      table(rows, weighted: weighted).scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: DesktopPosition.ID.self) { ids in
          if ids.count == 1, let p = rows.first(where: { ids.contains($0.id) }) {
            positionActions(p)
          }
        }
        .overlay {
          if rows.isEmpty {
            if query.isEmpty && accountFilter == 0 {
              ContentUnavailableView(
                "No positions to show", systemImage: "chart.pie",
                description: Text("Record a buy or import transactions to see your holdings."))
            } else {
              NoFilterResults(
                title: String(localized: "No matching holdings"), search: $search, account: $accountFilter)
            }
          }
        }
    }
    .onGeometryChange(for: Bool.self, of: { $0.size.width < Self.compactBelow }, action: { draft.compact = $0 })
  }

  /// Below this width the full table's columns don't all fit, so the compact one takes its place.
  /// The window opens wide enough for the full table: 1,200 points with the sidebar showing.
  static let compactBelow: CGFloat = 980

  /// Every column in a wide window. In a narrow one, the asset with its account, the value with
  /// the quantity and price under it, then weight, gain and today: what matters most stays in sight.
  @ViewBuilder private func table(_ rows: [DesktopPosition], weighted: Bool) -> some View {
    if draft.compact {
      Table(rows, selection: $draft.selection, sortOrder: sortOrder) {
        // Fits the narrowest window: 800 points less the sidebar leaves about 600 for the table.
        TableColumn("Asset", sortUsing: HoldingsOrder(.symbol)) { p in assetCell(p, account: true) }
          .width(min: 120, ideal: 150)
        TableColumn("Value (\(payload.status.base))", sortUsing: HoldingsOrder(.value, .reverse)) { p in
          valueCell(p)
        }.width(min: 110, ideal: 125)
        TableColumn("Weight", sortUsing: HoldingsOrder(.weight, .reverse)) { p in weightCell(p, weighted) }
          .width(min: 50, ideal: 55)
        TableColumn("Gain", sortUsing: HoldingsOrder(.gain, .reverse)) { p in gainCell(p) }.width(min: 85, ideal: 95)
        TableColumn("Today", sortUsing: HoldingsOrder(.today, .reverse)) { p in todayCell(p) }
          .width(min: 55, ideal: 60)
      }
    } else {
      Table(rows, selection: $draft.selection, sortOrder: sortOrder) {
        TableColumn("Asset", sortUsing: HoldingsOrder(.symbol)) { p in assetCell(p, account: false) }
          .width(min: 140, ideal: 170)
        TableColumn("Account", sortUsing: HoldingsOrder(.account)) { p in Text(p.account) }.width(min: 100, ideal: 120)
        TableColumn("Quantity") { p in Text(quantity(p)).monospacedDigit() }.width(min: 70, ideal: 80)
        TableColumn("Price") { p in
          let shown = shownPrice(p)
          let note = quoteNote(p)
          Text(p.stale ? String(localized: "\(shown) · cached") : shown)
            .modifier(RowTint(Studio.muted)).monospacedDigit()
            .help(note ?? "")
            // Spoken in words, so a cached price never depends on the muted tint or the dot.
            .accessibilityLabel(note.map { "\(shown). \($0)" } ?? shown)
        }.width(min: 110, ideal: 115)
        TableColumn("Value (\(payload.status.base))", sortUsing: HoldingsOrder(.value, .reverse)) { p in
          valueText(p)
        }.width(min: 105, ideal: 115)
        // Of the whole portfolio, whatever the filter: a position's weight doesn't change with it.
        TableColumn("Weight", sortUsing: HoldingsOrder(.weight, .reverse)) { p in weightCell(p, weighted) }
          .width(min: 60, ideal: 70)
        TableColumn("Gain", sortUsing: HoldingsOrder(.gain, .reverse)) { p in gainCell(p) }.width(min: 95, ideal: 100)
        TableColumn("Today", sortUsing: HoldingsOrder(.today, .reverse)) { p in todayCell(p) }
          .width(min: 65, ideal: 75)
      }
    }
  }

  private func assetCell(_ p: DesktopPosition, account: Bool) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(p.symbol).fontWeight(.medium)
      Text(p.name).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
      let summary = asset(p.symbol)?.summary
      // The compact table has no Account column, so the account goes on the summary's line.
      let detail = [account ? p.account : nil, summary].compactMap { $0 }.joined(separator: " · ")
      if !detail.isEmpty {
        Text(detail).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
      }
    }.padding(.vertical, 6).accessibilityElement(children: .combine)
  }

  private func quantity(_ p: DesktopPosition) -> String {
    payload.status.privacy ? Format.mask : p.quantity.formatted(.number.precision(.fractionLength(0...4)))
  }

  /// The price with its currency. A manual price or accrued GIC price can be the entire asset
  /// value, so those are masked in privacy mode.
  private func shownPrice(_ p: DesktopPosition) -> String {
    payload.masksPrice(of: p) ? Format.mask : "\(Format.price(p.price)) \(p.currency)"
  }

  private func valueText(_ p: DesktopPosition) -> Text {
    Text(Format.money(p.value, payload.status.base, privacy: payload.status.privacy)).monospacedDigit()
  }

  /// The compact table's value, with the quantity and price it comes from underneath.
  private func valueCell(_ p: DesktopPosition) -> some View {
    let holding = "\(quantity(p)) × \(shownPrice(p))"
    let note = quoteNote(p)
    return VStack(alignment: .leading, spacing: 3) {
      valueText(p)
      Text(p.stale ? String(localized: "\(holding) · cached") : holding)
        .font(.system(size: 10)).modifier(RowTint(Studio.muted)).monospacedDigit().lineLimit(1)
    }
    .help(note ?? "")
    .accessibilityElement(children: .combine)
    // Spoken in words, as in the Price column.
    .accessibilityHint(note ?? "")
  }

  private func weightCell(_ p: DesktopPosition, _ weighted: Bool) -> some View {
    let known = weighted && p.value != nil
    let shown = !known ? "—" : payload.status.privacy ? Format.mask : shownPercent(p.weight)
    return Text(shown).monospacedDigit()
      .accessibilityLabel(known ? String(localized: "\(shown) of portfolio") : shown)
  }

  private func gainCell(_ p: DesktopPosition) -> some View {
    Text(Format.money(p.gain, payload.status.base, privacy: payload.status.privacy, sign: true))
      .modifier(RowTint(Studio.trend(p.gain))).monospacedDigit()
  }

  private func todayCell(_ p: DesktopPosition) -> some View {
    Text(p.dayChangePct.map(Format.pct) ?? "—").modifier(RowTint(Studio.trend(p.dayChangePct))).monospacedDigit()
  }
}

private final class HoldingsWorkspaceDraft: ObservableObject {
  @Published var selection: String?
  /// The window is narrower than `HoldingsWorkspace.compactBelow`.
  @Published var compact = false
}
