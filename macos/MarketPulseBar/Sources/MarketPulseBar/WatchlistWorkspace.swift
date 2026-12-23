import SwiftUI

final class WatchlistDraft: ObservableObject {
  @Published var selection: String?
  @Published var alertSelection: Int?
  /// The symbol being typed.
  @Published var symbol = ""
  /// The suggestion chosen with the arrow keys.
  @Published var suggestion: String?
  /// The order a row was just dropped into, shown until the engine has saved it.
  @Published var order: [String]?
  @Published var deletingAlert: DesktopAlert?
}

private enum WatchlistColumn { case symbol, owned, alert, today, price }
private enum AlertsColumn { case condition, price, state }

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
  let editAlert: (DesktopAlert) -> Void
  let show: (Place) -> Void
  @FocusState private var adding: Bool

  private var room: CGFloat { width - 2 * Studio.margin }
  private static let todayWidth: CGFloat = 148
  private static let priceWidth: CGFloat = 92

  /// Every watched symbol in its saved order, with its quote once there is one.
  private var entries: [WatchlistEntry] {
    let priced = Dictionary(quotes.map { ($0.symbol, $0) }) { first, _ in first }
    let saved = payload.watchlistSymbols ?? quotes.map(\.symbol)
    let order = draft.order.flatMap { Set($0) == Set(saved) ? $0 : nil } ?? saved
    let owned = Dictionary((payload.securities ?? []).filter(\.held).map { ($0.symbol, $0.quantity) }) { a, _ in a }
    return order.map { symbol in
      WatchlistEntry(
        symbol: symbol, quote: priced[symbol], owned: owned[symbol],
        alert: AlertDistance(payload.alerts, symbol: symbol, price: priced[symbol]?.price))
    }
  }

  var body: some View {
    LedgerPage {
      symbols
      alerts
    }
    .confirmationDialog(
      "Delete this alert?",
      isPresented: Binding(get: { draft.deletingAlert != nil }, set: { if !$0 { draft.deletingAlert = nil } }),
      presenting: draft.deletingAlert
    ) { alert in
      Button("Delete", role: .destructive) {
        Task {
          await model.perform(["alerts", "rm", String(alert.id)], success: String(localized: "Alert deleted"))
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { alert in
      Text(verbatim: alert.words)
    }
  }

  // MARK: Symbols

  private var symbols: some View {
    let entries = self.entries
    var all: [LedgerColumn<WatchlistColumn>] = [.text(.symbol, String(localized: "Symbol"))]
    // Without a column that would be empty all the way down.
    if entries.contains(where: { $0.alert != nil }) {
      all.append(.text(.alert, String(localized: "Alert"), width: min(340, max(200, room * 0.3)), from: 640))
    }
    if entries.contains(where: { $0.owned != nil }) {
      all.append(.figure(.owned, String(localized: "You own"), width: 72, from: 760))
    }
    all += [
      .figure(.today, String(localized: "Today"), width: Self.todayWidth),
      .figure(.price, String(localized: "Price"), width: Self.priceWidth),
    ]
    let columns = LedgerColumns(all, in: room)
    let order = LedgerOrder { symbol, before in
      place(symbol, entries.map(\.symbol).placing(symbol, before: before))
    } move: { symbol, down in
      place(symbol, entries.map(\.symbol).stepping(symbol, down: down))
    }
    return VStack(alignment: .leading, spacing: 0) {
      if !entries.isEmpty {
        LedgerHeader(columns)
        LedgerList(
          entries, columns: columns, selection: $draft.selection, order: order, open: { open($0) },
          delete: { remove($0) }
        ) {
          cell($1, $0, columns: columns)
        } menu: {
          menu($0, order: order)
        }
      }
      add(empty: entries.isEmpty, last: order)
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Watchlist")
  }

  /// The list's last line, which adds to it.
  private func add(empty: Bool, last: LedgerOrder) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if empty {
        Text("Follow a symbol you don't own yet, or one you want an alert on.").foregroundStyle(Studio.muted)
      }
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 6) {
          FormSymbolField(
            text: $draft.symbol, highlight: $draft.suggestion, focus: $adding, desktop: payload, priced: true,
            excluded: Set(payload.watchlistSymbols ?? []), prompt: String(localized: "Add a symbol, such as XEQT.TO"),
            chosen: { watch($0) }
          )
          .labelsHidden().textFieldStyle(.roundedBorder).onSubmit { watch(draft.symbol) }
          .onExitCommand {
            if draft.symbol.isEmpty { adding = false } else { draft.symbol = "" }
          }
        }.frame(width: 250)
        Button("Add") { watch(draft.symbol) }
          .disabled(draft.symbol.trimmingCharacters(in: .whitespaces).isEmpty)
      }.needsEditing()
    }
    .padding(.top, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) { if !empty { Hairline(color: Studio.line) } }
    .modifier(LedgerDropLine(before: nil, order: last))
  }

  @ViewBuilder private func menu(_ entry: WatchlistEntry, order: LedgerOrder) -> some View {
    Button("New alert…") { addAlert(entry.symbol) }.needsEditing(model.menu)
    if entry.owned != nil { Button("Show in Holdings") { show(.holding(entry.symbol)) } }
    Divider()
    Button("Move up") { order.move(entry.symbol, false) }.needsEditing(model.menu)
    Button("Move down") { order.move(entry.symbol, true) }.needsEditing(model.menu)
    Divider()
    Button("Remove from watchlist") { remove(entry) }.needsEditing(model.menu)
  }

  @ViewBuilder private func cell(
    _ column: WatchlistColumn, _ entry: WatchlistEntry, columns: LedgerColumns<WatchlistColumn>
  ) -> some View {
    let quote = entry.quote
    switch column {
    case .symbol:
      let name =
        quote?.name ?? (awaitsPrices ? String(localized: "Getting its price…") : String(localized: "No price yet"))
      // What has no column of its own in a narrow window goes beside the symbol and its name.
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          LedgerCell(entry.symbol)
          if !columns.contains(.owned), let owned = entry.owned {
            LedgerCell(String(localized: "You own \(shown(owned))"), tint: Studio.muted)
          }
        }
        let alert = columns.contains(.alert) ? nil : entry.alert
        let named = alert.map { fitsName(beside: $0) } ?? true
        HStack(spacing: 0) {
          if named { Text(verbatim: name).ink(Studio.muted) }
          if let alert {
            if named { Text(verbatim: " · ").ink(Studio.muted).accessibilityHidden(true) }
            Text(verbatim: alert.words).ink(alert.isReached ? Studio.caution : Studio.muted).layoutPriority(1)
          }
        }.font(Studio.detail).monospacedDigit().lineLimit(1)
      }
    case .owned:
      if let owned = entry.owned {
        LedgerCell(shown(owned), spoken: String(localized: "You own \(shown(owned))"))
      }
    case .alert:
      if let alert = entry.alert {
        LedgerCell(alert.words, tint: alert.isReached ? Studio.caution : Studio.muted)
      }
    case .today:
      if let quote {
        HStack(spacing: 12) {
          // Today's prices, from the open.
          ValueLine(values: quote.spark).stroke(style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))
            .ink(Studio.text).frame(width: 60, height: 20).accessibilityHidden(true)
          LedgerCell.change(quote.changePct, Format.pct(quote.changePct)).frame(width: 72, alignment: .trailing)
        }
      }
    case .price:
      if let quote { LedgerCell(Format.unitPrice(quote.price), detail: quote.currency) } else { LedgerCell("—") }
    }
  }

  /// Whether a name has room for more than its first letters on the same line as an alert.
  private func fitsName(beside alert: AlertDistance) -> Bool {
    let line = room - Self.todayWidth - Self.priceWidth - 2 * LedgerColumns<WatchlistColumn>.gap
    return line - Studio.width(of: alert.words, size: 12) >= 64
  }

  private func shown(_ quantity: Double) -> String {
    payload.status.privacy ? Format.mask : Format.units(quantity)
  }

  /// Its details if it's held, else what an alert could be set on.
  private func open(_ entry: WatchlistEntry) {
    if entry.owned != nil {
      show(.holding(entry.symbol))
    } else if model.canEdit {
      addAlert(entry.symbol)
    }
  }

  private func watch(_ typed: String) {
    let symbol = typed.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard model.canEdit, !symbol.isEmpty else { return }
    let original = draft.symbol
    Task {
      guard await model.perform(["watch", "add", "--", symbol], success: String(localized: "Added to watchlist"))
      else { return }
      if draft.symbol == original { draft.symbol = "" }
      adding = true
    }
  }

  private func remove(_ entry: WatchlistEntry) {
    let symbol = entry.symbol
    let saved = payload.watchlistSymbols ?? []
    guard model.canEdit else { return }
    Task {
      await model.perform(
        ["watch", "rm", "--", symbol], success: String(localized: "\(symbol) removed from your watchlist")
      ) {
        Task { await putBack(symbol, in: saved) }
      }
    }
  }

  /// Where it was, which adding it alone doesn't do: that puts it last.
  private func putBack(_ symbol: String, in saved: [String]) async {
    guard await model.perform(["watch", "add", "--", symbol], success: nil),
      let index = saved.firstIndex(of: symbol), index < saved.count - 1
    else { return }
    await model.perform(["watch", "move", "--to", String(index + 1), "--", symbol], success: nil)
  }

  private func place(_ symbol: String, _ moved: (order: [String], position: Int)?) {
    guard let moved, model.canEdit else { return }
    draft.order = moved.order
    draft.selection = symbol
    Task {
      await model.perform(["watch", "move", "--to", String(moved.position), "--", symbol], success: nil)
      draft.order = nil
    }
  }

  // MARK: Alerts

  @ViewBuilder private var alerts: some View {
    if payload.alerts.isEmpty {
      LedgerSection(String(localized: "Alerts")) {
        EmptyLine(
          String(localized: "Get a notification when a price, or its change in a day, reaches a level you choose.")
        ) {
          Button("New alert…") { addAlert("") }.needsEditing()
        }
      }
    } else {
      alertsList
    }
  }

  private var alertsList: some View {
    let columns = LedgerColumns<AlertsColumn>(
      [
        .text(.condition, String(localized: "Alerts")),
        .figure(.price, String(localized: "Price"), width: 92, from: 560),
        .figure(.state, String(localized: "Status"), width: 172),
      ], in: room)
    let prices = Dictionary(quotes.map { ($0.symbol, $0.price) }) { first, _ in first }.merging(
      (payload.securities ?? []).compactMap { s in s.price.map { (s.symbol, $0) } }
    ) { watched, _ in watched }
    return LedgerSection(String(localized: "Alerts"), columns: columns) {
      LedgerList(
        payload.alerts, columns: columns, selection: $draft.alertSelection,
        open: { if model.canEdit { editAlert($0) } },
        delete: { if model.canEdit { draft.deletingAlert = $0 } }
      ) { alert, column in
        alertCell(column, alert, price: prices[alert.symbol])
      } menu: { alert in
        Button("Edit…") { editAlert(alert) }.needsEditing(model.menu)
        Button(alert.active ? String(localized: "Pause") : String(localized: "Resume")) { toggle(alert) }
          .needsEditing(model.menu)
        Divider()
        Button("Delete…", role: .destructive) { draft.deletingAlert = alert }.needsEditing(model.menu)
      }
      VStack(alignment: .leading, spacing: 0) {
        Hairline(color: Studio.line)
        Button("New alert…", systemImage: "plus") { addAlert("") }.needsEditing().padding(.top, 14)
      }
      LedgerNote(String(localized: "Checked at each refresh, while MarketPulse or its scheduled run is active."))
    }
  }

  @ViewBuilder private func alertCell(_ column: AlertsColumn, _ alert: DesktopAlert, price: Double?) -> some View {
    switch column {
    case .condition: LedgerCell(alert.words, detail: alert.note)
    case .price: LedgerCell(Format.unitPrice(price), tint: price == nil ? Studio.muted : Studio.text)
    case .state:
      let state = WatchlistAlertState(alert)
      HStack(spacing: 6) {
        if state.isTriggered { Image(systemName: state.icon).ink(state.color).accessibilityHidden(true) }
        LedgerCell(state.label, tint: state.color)
      }
    }
  }

  private func toggle(_ alert: DesktopAlert) {
    Task {
      await model.perform(
        ["alerts", alert.active ? "pause" : "resume", String(alert.id)],
        success: alert.active ? String(localized: "Alert paused") : String(localized: "Alert resumed"))
    }
  }
}

/// A watched symbol: its quote once there is one, how many you own, and the alert it's nearest to.
private struct WatchlistEntry: Identifiable {
  let symbol: String
  let quote: WatchRow?
  let owned: Double?
  let alert: AlertDistance?
  var id: String { symbol }
}

extension AlertDistance {
  fileprivate var isReached: Bool {
    if case .reached = self { true } else { false }
  }

  /// "4.9% below your 150.00 alert".
  fileprivate var words: String {
    switch self {
    case .reached(let alert):
      return ["above", "below"].contains(alert.condition)
        ? String(localized: "Reached your \(Format.unitPrice(alert.threshold)) alert")
        : String(localized: "Moved past your \(Self.percent(alert.threshold)) alert")
    case .away(let alert, let percent, let below):
      let (distance, price) = (shownPercent(percent), Format.unitPrice(alert.threshold))
      return below
        ? String(localized: "\(distance) below your \(price) alert")
        : String(localized: "\(distance) above your \(price) alert")
    case .move(let alert):
      let percent = Self.percent(alert.threshold)
      return alert.condition == "up_pct"
        ? String(localized: "Alert if up \(percent) in a day") : String(localized: "Alert if down \(percent) in a day")
    }
  }

  private static func percent(_ value: Double) -> String {
    (value / 100).formatted(.percent.precision(.fractionLength(0...2)))
  }
}

/// Where an alert stands. One that was triggered says when, in the caution colour, so that it stands out from
/// the ones still watching.
enum WatchlistAlertState {
  case watching, paused
  case triggered(String)

  init(_ alert: DesktopAlert) {
    if !alert.active {
      self = .paused
    } else {
      self = alert.triggeredAt.isEmpty ? .watching : .triggered(String(alert.triggeredAt.prefix(10)))
    }
  }

  var isTriggered: Bool {
    if case .triggered = self { true } else { false }
  }

  var label: String {
    switch self {
    case .watching: String(localized: "Watching")
    case .paused: String(localized: "Paused")
    case .triggered(let day):
      day == Format.isoDay(.now)
        ? String(localized: "Triggered today") : String(localized: "Triggered \(shownDay(day))")
    }
  }

  var color: Color { isTriggered ? Studio.caution : Studio.muted }

  var icon: String {
    switch self {
    case .watching: "bell"
    case .paused: "bell.slash"
    case .triggered: "bell.badge"
    }
  }
}
