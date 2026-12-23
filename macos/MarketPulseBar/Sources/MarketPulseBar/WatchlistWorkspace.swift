import SwiftUI

final class WatchlistDraft: ObservableObject {
  /// The symbol being typed.
  @Published var symbol = ""
}

private enum WatchlistColumn { case symbol, line, price, today, remove }

struct WatchlistWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  let quotes: [WatchRow]
  /// The refresh that may bring a watched symbol's first price is running.
  let awaitsPrices: Bool
  /// Not observed: for actions only.
  let model: StatusModel
  @ObservedObject var draft: WatchlistDraft
  /// Opens the alert sheet, with this symbol filled in ("" for none).
  let addAlert: (String) -> Void
  private func watch() {
    let symbol = draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard model.canEdit, !symbol.isEmpty else { return }
    let original = draft.symbol
    Task {
      if await model.perform(["watch", "add", "--", symbol], success: String(localized: "Added to watchlist")),
        original == draft.symbol
      {
        draft.symbol = ""
      }
    }
  }
  private func remove(_ symbol: String) {
    Task {
      await model.perform(["watch", "rm", "--", symbol], success: String(localized: "Removed from watchlist"))
    }
  }
  /// Every watched symbol: those with a quote, then those with no price yet (just added, or ones no
  /// quote has been found for).
  private var entries: [WatchlistEntry] {
    let priced = Set(quotes.map(\.symbol))
    let unpriced = (payload.watchlistSymbols ?? []).filter { !priced.contains($0) }
    return quotes.map { WatchlistEntry(symbol: $0.symbol, quote: $0) }
      + unpriced.map { WatchlistEntry(symbol: $0, quote: nil) }
  }
  private var columns: LedgerColumns<WatchlistColumn> {
    LedgerColumns(
      [
        .text(.symbol, String(localized: "Symbol")),
        .figure(.line, "", width: 90, from: 460),
        .figure(.price, String(localized: "Price"), width: 100),
        .figure(.today, String(localized: "Today"), width: 80),
        .figure(.remove, "", width: 20),
      ], in: width - 2 * Studio.margin)
  }

  var body: some View {
    LedgerPage {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 12) {
          TextField("Symbol, e.g. XEQT.TO", text: $draft.symbol).textFieldStyle(.roundedBorder)
            .frame(minWidth: 150, idealWidth: 240, maxWidth: 240)
            .onSubmit(watch)
          Button("Watch", systemImage: "plus", action: watch)
            .disabled(draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).needsEditing()
          Spacer()
          Button("Create alert", systemImage: "bell") { addAlert("") }.needsEditing()
        }
        symbols
      }
      LedgerSection(String(localized: "Price alerts")) {
        let alerts = payload.alerts
        if alerts.isEmpty {
          EmptyLine(
            String(localized: "Create an alert to get notified when a price or daily change meets your threshold."))
        }
        ForEach(alerts) { alertRow($0) }
      } trailing: {
        Text("Checked on each refresh")
      }
    }
  }

  @ViewBuilder private var symbols: some View {
    let entries = self.entries
    let columns = self.columns
    if entries.isEmpty {
      EmptyLine(String(localized: "Add a symbol to start your watchlist. Quote failures appear in Automation."))
    } else {
      LedgerSection(String(localized: "Watchlist"), columns: columns) {
        ForEach(entries) { entry in
          // Not combined: VoiceOver has to reach the button.
          LedgerRow(columns, combined: false) { cell($0, entry) }
            .contentShape(Rectangle())
            .contextMenu {
              Button("Create Alert…") { addAlert(entry.symbol) }.needsEditing(model.menu)
              Divider()
              Button("Remove from Watchlist") { remove(entry.symbol) }.needsEditing(model.menu)
            }
        }
      }
    }
  }

  @ViewBuilder private func cell(_ column: WatchlistColumn, _ entry: WatchlistEntry) -> some View {
    let quote = entry.quote
    switch column {
    case .symbol:
      LedgerCell(
        entry.symbol,
        detail: quote?.name
          ?? (awaitsPrices
            ? String(localized: "Getting its price…") : String(localized: "No price yet")))
    case .line:
      if let quote { Sparkline(values: quote.spark, color: Studio.text).frame(height: 22) }
    case .price:
      if let quote { LedgerCell(Format.price(quote.price), detail: quote.currency) }
    case .today:
      if let quote { LedgerCell.change(quote.changePct, Format.pct(quote.changePct)) }
    case .remove:
      Button {
        remove(entry.symbol)
      } label: {
        Image(systemName: "minus.circle").foregroundStyle(Studio.muted)
      }.buttonStyle(.plain).needsEditing().help("Remove \(entry.symbol)")
        .accessibilityLabel("Remove \(entry.symbol) from watchlist")
    }
  }

  private func alertRow(_ a: DesktopAlert) -> some View {
    let state = WatchlistAlertState(a)
    return LedgerLine {
      LedgerLabel(a.localizedDescription, detail: a.note)
      Spacer(minLength: 0)
      Label(state.label, systemImage: state.icon).font(Studio.detail).foregroundStyle(state.color).fixedSize()
      Button {
        Task {
          await model.perform(["alerts", "rm", String(a.id)], success: String(localized: "Alert removed"))
        }
      } label: {
        Image(systemName: "trash").foregroundStyle(Studio.muted)
      }.buttonStyle(.plain).needsEditing().help("Delete alert")
        .accessibilityLabel("Delete alert: \(a.localizedDescription)")
    }
  }
}

/// A watched symbol, and its quote once there is one.
private struct WatchlistEntry: Identifiable {
  let symbol: String
  let quote: WatchRow?
  var id: String { symbol }
}

/// An alert's state: a triggered one is in the caution colour, so it stands out from the ones still
/// watching.
private enum WatchlistAlertState {
  case watching, triggered, disabled

  init(_ alert: DesktopAlert) {
    if !alert.active {
      self = .disabled
    } else {
      self = alert.triggeredAt.isEmpty ? .watching : .triggered
    }
  }

  var label: String {
    switch self {
    case .watching: String(localized: "Watching")
    case .triggered: String(localized: "Triggered")
    case .disabled: String(localized: "Disabled")
    }
  }

  var color: Color {
    switch self {
    case .watching, .disabled: Studio.muted
    case .triggered: Studio.caution
    }
  }

  var icon: String {
    switch self {
    case .watching: "bell"
    case .triggered: "bell.badge"
    case .disabled: "bell.slash"
    }
  }
}
