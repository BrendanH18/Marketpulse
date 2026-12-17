import SwiftUI

struct HoldingsWorkspace: View {
  @StateObject private var draft = HoldingsWorkspaceDraft()
  let payload: DesktopPayload
  @Binding var search: String
  @Binding var accountFilter: Int
  let canEdit: Bool
  /// Opens an asset sheet, for the given symbol where it needs one.
  let showSheet: (DesktopSheet, String) -> Void
  private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// Filters and sorts, so `body` asks once and passes the result around.
  private func matching(_ query: String) -> [DesktopPosition] {
    payload.positions.filter {
      (accountFilter == 0 || $0.accountId == accountFilter)
        && (query.isEmpty
          || "\($0.symbol) \($0.name) \($0.account) \($0.localizedAssetClass)".localizedCaseInsensitiveContains(query))
    }
    .sorted { draft.sortByValue ? ($0.value ?? 0) > ($1.value ?? 0) : $0.symbol < $1.symbol }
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

  var body: some View {
    let query = self.query
    let rows = matching(query)
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        AccountFilter(accounts: payload.accounts, selected: $accountFilter)
        Spacer()
        if let p = rows.first(where: { $0.id == draft.selection }) {
          Menu {
            positionActions(p)
          } label: {
            Image(systemName: "ellipsis.circle")
          }.fixedSize().accessibilityLabel("Actions for \(p.symbol)").help("Actions for \(p.symbol)")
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
        Button(draft.sortByValue ? String(localized: "Sort: value ↓") : String(localized: "Sort: symbol A–Z")) {
          draft.sortByValue.toggle()
        }.buttonStyle(.bordered)
        Text(rows.count == 1 ? String(localized: "1 position") : String(localized: "\(rows.count) positions"))
          .foregroundStyle(Studio.muted)
      }.font(.system(size: 11)).padding(.horizontal, 30)
      Table(rows, selection: $draft.selection) {
        TableColumn("Asset") { p in
          VStack(alignment: .leading, spacing: 3) {
            Text(p.symbol).fontWeight(.medium)
            Text(p.name).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
            if let summary = asset(p.symbol)?.summary {
              Text(summary).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
            }
          }.padding(.vertical, 6).accessibilityElement(children: .combine)
        }.width(min: 140, ideal: 190)
        TableColumn("Account", value: \.account).width(min: 100, ideal: 140)
        TableColumn("Quantity") { p in
          Text(
            payload.status.privacy
              ? Format.mask : p.quantity.formatted(.number.precision(.fractionLength(0...4)))
          ).monospacedDigit()
        }.width(80)
        TableColumn("Price") { p in
          // A manual price or accrued GIC price can be the entire asset value.
          let shown = payload.masksPrice(of: p) ? Format.mask : "\(Format.price(p.price)) \(p.currency)"
          let note = quoteNote(p)
          Text(p.stale ? String(localized: "\(shown) · cached") : shown)
            .modifier(RowTint(Studio.muted)).monospacedDigit()
            .help(note ?? "")
            // Spoken in words, so a cached price never depends on the muted tint or the dot.
            .accessibilityLabel(note.map { "\(shown). \($0)" } ?? shown)
        }.width(125)
        TableColumn("Value (\(payload.status.base))") { p in
          Text(Format.money(p.value, payload.status.base, privacy: payload.status.privacy))
            .monospacedDigit()
        }.width(120)
        TableColumn("Gain") { p in
          Text(
            Format.money(p.gain, payload.status.base, privacy: payload.status.privacy, sign: true)
          ).modifier(RowTint(Studio.trend(p.gain))).monospacedDigit()
        }.width(110)
        TableColumn("Today") { p in
          Text(p.dayChangePct.map(Format.pct) ?? "—").modifier(RowTint(Studio.trend(p.dayChangePct)))
            .monospacedDigit()
        }.width(75)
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
  @Published var sortByValue = true
  @Published var selection: String?
}
