import SwiftUI

struct WatchlistWorkspace: View {
  @StateObject private var draft = WatchlistWorkspaceDraft()
  @ObservedObject var model: StatusModel
  let addAlert: () -> Void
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
  /// Symbols with no price yet: just added, or ones no quote has been found for.
  private var unpriced: [String] {
    let priced = Set((model.status?.watchlist ?? []).map(\.symbol))
    return (model.desktop?.watchlistSymbols ?? []).filter { !priced.contains($0) }
  }
  private func removeButton(_ symbol: String) -> some View {
    Button {
      Task {
        await model.perform(["watch", "rm", "--", symbol], success: String(localized: "Removed from watchlist"))
      }
    } label: {
      Image(systemName: "minus.circle")
    }.buttonStyle(.plain).disabled(!model.canEdit).help("Remove \(symbol)")
      .accessibilityLabel("Remove \(symbol) from watchlist")
  }
  var body: some View {
    let unpriced = self.unpriced
    ScrollView {
      VStack(spacing: 18) {
        HStack {
          TextField("Symbol, e.g. XEQT.TO", text: $draft.symbol).textFieldStyle(.roundedBorder)
            .frame(width: 240)
            .onSubmit(watch)
          Button("Watch", systemImage: "plus", action: watch)
            .disabled(!model.canEdit || draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Spacer()
          Button("Create alert", systemImage: "bell", action: addAlert).disabled(!model.canEdit)
        }
        ForEach(model.status?.watchlist ?? []) { q in
          Surface(q.symbol, trailing: q.currency) {
            HStack {
              Text(q.name).foregroundStyle(Studio.muted).frame(
                maxWidth: .infinity, alignment: .leading)
              Sparkline(values: q.spark, color: Studio.trend(q.changePct)).frame(
                width: 100, height: 32)
              Text(Format.price(q.price)).monospacedDigit().frame(width: 90)
              Text(Format.pct(q.changePct)).monospacedDigit().foregroundStyle(
                Studio.trend(q.changePct)
              ).frame(width: 80)
              removeButton(q.symbol)
            }
          }
        }
        ForEach(unpriced, id: \.self) { symbol in
          Surface(symbol) {
            HStack {
              Text(model.loading ? String(localized: "Getting its price…") : String(localized: "No price yet"))
                .foregroundStyle(Studio.muted)
              Spacer()
              removeButton(symbol)
            }
          }
        }
        if (model.status?.watchlist.isEmpty ?? true) && unpriced.isEmpty {
          ContentUnavailableView(
            "Follow your next idea", systemImage: "star",
            description: Text(
              "Add a symbol to start your watchlist. Quote failures appear in Automation."))
        }
        Surface(String(localized: "Price alerts"), trailing: String(localized: "CHECKED ON EACH REFRESH")) {
          if model.desktop?.alerts.isEmpty ?? true {
            Text(
              "Create an alert to get notified when a price or daily change meets your threshold."
            ).foregroundStyle(Studio.muted)
          }
          ForEach(model.desktop?.alerts ?? []) { a in
            HStack {
              Image(systemName: a.triggeredAt.isEmpty ? "bell" : "bell.badge").foregroundStyle(
                Studio.mint
              ).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                Text(a.localizedDescription)
                if !a.note.isEmpty {
                  Text(a.note).font(.system(size: 11)).foregroundStyle(Studio.muted)
                }
              }
              Spacer()
              Text(
                !a.active
                  ? String(localized: "Disabled")
                  : a.triggeredAt.isEmpty ? String(localized: "Watching") : String(localized: "Triggered")
              ).font(
                .system(size: 11)
              ).foregroundStyle(Studio.muted)
              Button {
                Task {
                  await model.perform(["alerts", "rm", String(a.id)], success: String(localized: "Alert removed"))
                }
              } label: {
                Image(systemName: "trash")
              }.buttonStyle(.plain).disabled(!model.canEdit).help("Delete alert")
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
