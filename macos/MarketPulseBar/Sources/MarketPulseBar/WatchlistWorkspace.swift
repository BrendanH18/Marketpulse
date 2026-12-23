import SwiftUI

struct WatchlistWorkspace: View {
  @StateObject private var draft = WatchlistWorkspaceDraft()
  /// Not observed: the window redraws this workspace when what it shows changes.
  let model: StatusModel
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
    let quotes = model.status?.watchlist ?? []
    let priced = Set(quotes.map(\.symbol))
    let unpriced = (model.desktop?.watchlistSymbols ?? []).filter { !priced.contains($0) }
    return quotes.map { WatchlistEntry(symbol: $0.symbol, quote: $0) }
      + unpriced.map { WatchlistEntry(symbol: $0, quote: nil) }
  }
  var body: some View {
    let entries = self.entries
    ScrollView {
      VStack(spacing: 18) {
        HStack {
          TextField("Symbol, e.g. XEQT.TO", text: $draft.symbol).textFieldStyle(.roundedBorder)
            .frame(minWidth: 150, idealWidth: 240, maxWidth: 240)
            .onSubmit(watch)
          Button("Watch", systemImage: "plus", action: watch)
            .disabled(draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).needsEditing()
          Spacer()
          Button("Create alert", systemImage: "bell") { addAlert("") }.needsEditing()
        }
        if entries.isEmpty {
          ContentUnavailableView(
            "Follow your next idea", systemImage: "star",
            description: Text(
              "Add a symbol to start your watchlist. Quote failures appear in Automation."))
        } else {
          let count = entries.count == 1 ? String(localized: "1 SYMBOL") : String(localized: "\(entries.count) SYMBOLS")
          Surface(String(localized: "Watchlist"), trailing: count) {
            VStack(spacing: 0) {
              ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { Divider().overlay(Studio.line).padding(.horizontal, 10) }
                WatchlistRow(
                  entry: entry,
                  status: model.awaitsWatchlistPrices
                    ? String(localized: "Getting its price…") : String(localized: "No price yet"),
                  remove: { remove(entry.symbol) }, createAlert: { addAlert(entry.symbol) })
              }
            }
            // The rows' hover highlight reaches a little into the panel's margin; their text lines up
            // with the title.
            .padding(.horizontal, -10)
          }
        }
        Surface(String(localized: "Price alerts"), trailing: String(localized: "CHECKED ON EACH REFRESH")) {
          if model.desktop?.alerts.isEmpty ?? true {
            Text(
              "Create an alert to get notified when a price or daily change meets your threshold."
            ).foregroundStyle(Studio.muted)
          }
          ForEach(model.desktop?.alerts ?? []) { a in
            let state = WatchlistAlertState(a)
            HStack {
              Image(systemName: state.icon).foregroundStyle(state.color).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                Text(a.localizedDescription)
                if !a.note.isEmpty {
                  Text(a.note).font(.system(size: 11)).foregroundStyle(Studio.muted)
                }
              }
              Spacer()
              Text(state.label).font(.system(size: 10, weight: .semibold)).foregroundStyle(state.color)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(state.color.opacity(0.1), in: Capsule())
                .fixedSize()
              Button {
                Task {
                  await model.perform(["alerts", "rm", String(a.id)], success: String(localized: "Alert removed"))
                }
              } label: {
                Image(systemName: "trash")
              }.buttonStyle(.plain).needsEditing().help("Delete alert")
                .accessibilityLabel("Delete alert: \(a.localizedDescription)")
            }
          }
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}

private final class WatchlistWorkspaceDraft: ObservableObject {
  @Published var symbol = ""
}

/// A watched symbol, and its quote once there is one.
private struct WatchlistEntry: Identifiable {
  let symbol: String
  let quote: WatchRow?
  var id: String { symbol }
}

/// One line of the watchlist: symbol and name, today's sparkline, price and change. Without a quote
/// yet, `status` takes the name's place.
private struct WatchlistRow: View {
  @StateObject private var hover = WatchlistRowHover()
  @Environment(\.canEdit) private var canEdit
  let entry: WatchlistEntry
  let status: String
  let remove: () -> Void
  let createAlert: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(entry.symbol).font(.system(size: 13, weight: .semibold))
          Text(entry.quote?.name ?? status).font(.system(size: 11)).foregroundStyle(Studio.muted).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if let q = entry.quote {
          Sparkline(values: q.spark, color: Studio.trend(q.changePct)).frame(width: 80, height: 24)
          VStack(alignment: .trailing, spacing: 2) {
            Text(Format.price(q.price)).monospacedDigit()
            Text(q.currency).font(.system(size: 10)).foregroundStyle(Studio.muted)
          }.frame(minWidth: 70, alignment: .trailing)
          Text(Format.pct(q.changePct)).monospacedDigit().foregroundStyle(Studio.trend(q.changePct))
            .frame(minWidth: 64, alignment: .trailing)
        }
      }.accessibilityElement(children: .combine)
      Button(action: remove) {
        Image(systemName: "minus.circle")
      }.buttonStyle(.plain).disabled(!canEdit).help("Remove \(entry.symbol)")
        .accessibilityLabel("Remove \(entry.symbol) from watchlist")
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(hover.inside ? Studio.muted.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    .contentShape(Rectangle())
    .onHover { hover.inside = $0 }
    .contextMenu {
      Button("Create Alert…", action: createAlert).disabled(!canEdit)
      Divider()
      Button("Remove from Watchlist", action: remove).disabled(!canEdit)
    }
  }
}

private final class WatchlistRowHover: ObservableObject {
  @Published var inside = false
}

/// An alert's state, shown as a coloured capsule: triggered ones in the caution colour, so they
/// stand out from the ones still watching.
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
    case .watching: Studio.mint
    case .triggered: Studio.warn
    case .disabled: Studio.muted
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
