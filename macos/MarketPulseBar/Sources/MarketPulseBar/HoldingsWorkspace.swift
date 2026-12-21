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
      // On one line where it fits, the totals under the controls in a narrow window.
      ViewThatFits(in: .horizontal) {
        HStack {
          controls(selected)
          totals.foregroundStyle(Studio.muted).lineLimit(1)
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack { controls(selected) }
          totals.foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
        }
      }.font(.system(size: 11)).padding(.horizontal, 30)
      Table(rows, selection: $draft.selection, sortOrder: sortOrder) {
        TableColumn("Asset", sortUsing: HoldingsOrder(.symbol)) { p in
          VStack(alignment: .leading, spacing: 3) {
            Text(p.symbol).fontWeight(.medium)
            Text(p.name).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
            if let summary = asset(p.symbol)?.summary {
              Text(summary).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
            }
          }.padding(.vertical, 6).accessibilityElement(children: .combine)
        }.width(min: 140, ideal: 190)
        TableColumn("Account", sortUsing: HoldingsOrder(.account)) { p in Text(p.account) }.width(min: 100, ideal: 140)
        TableColumn("Quantity") { p in
          Text(
            payload.status.privacy
              ? Format.mask : p.quantity.formatted(.number.precision(.fractionLength(0...4)))
          ).monospacedDigit()
        }.width(min: 70, ideal: 80)
        TableColumn("Price") { p in
          // A manual price or accrued GIC price can be the entire asset value.
          let shown = payload.masksPrice(of: p) ? Format.mask : "\(Format.price(p.price)) \(p.currency)"
          let note = quoteNote(p)
          Text(p.stale ? String(localized: "\(shown) · cached") : shown)
            .modifier(RowTint(Studio.muted)).monospacedDigit()
            .help(note ?? "")
            // Spoken in words, so a cached price never depends on the muted tint or the dot.
            .accessibilityLabel(note.map { "\(shown). \($0)" } ?? shown)
        }.width(min: 110, ideal: 125)
        TableColumn("Value (\(payload.status.base))", sortUsing: HoldingsOrder(.value, .reverse)) { p in
          Text(Format.money(p.value, payload.status.base, privacy: payload.status.privacy))
            .monospacedDigit()
        }.width(min: 105, ideal: 120)
        // Of the whole portfolio, whatever the filter: a position's weight doesn't change with it.
        TableColumn("Weight", sortUsing: HoldingsOrder(.weight, .reverse)) { p in
          let known = weighted && p.value != nil
          let shown = !known ? "—" : payload.status.privacy ? Format.mask : shownPercent(p.weight)
          Text(shown).monospacedDigit()
            .accessibilityLabel(known ? String(localized: "\(shown) of portfolio") : shown)
        }.width(min: 60, ideal: 70)
        TableColumn("Gain", sortUsing: HoldingsOrder(.gain, .reverse)) { p in
          Text(
            Format.money(p.gain, payload.status.base, privacy: payload.status.privacy, sign: true)
          ).modifier(RowTint(Studio.trend(p.gain))).monospacedDigit()
        }.width(min: 95, ideal: 110)
        TableColumn("Today", sortUsing: HoldingsOrder(.today, .reverse)) { p in
          Text(p.dayChangePct.map(Format.pct) ?? "—").modifier(RowTint(Studio.trend(p.dayChangePct)))
            .monospacedDigit()
        }.width(min: 65, ideal: 75)
      }.scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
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
  }
}

private final class HoldingsWorkspaceDraft: ObservableObject {
  @Published var selection: String?
}
