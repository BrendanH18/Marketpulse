import SwiftUI

/// The asset-class mix against the user's targets (`marketpulse allocation`). Suggestions only.
struct AllocationWorkspace: View {
  let payload: DesktopPayload
  let canEdit: Bool
  let setTargets: () -> Void
  let showHoldings: () -> Void
  private var s: StatusPayload { payload.status }
  private var rows: [RebalanceRow] { payload.rebalance ?? [] }
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if payload.targets == nil {
          ContentUnavailableView(
            "Update MarketPulse to set targets", systemImage: "scope",
            description: Text("This version of the engine doesn't report allocation targets."))
        } else if rows.isEmpty {
          ContentUnavailableView {
            Label("Set the mix you're aiming for", systemImage: "scope")
          } description: {
            Text(
              "Give each asset class a target percentage, and MarketPulse shows how far your portfolio is from it."
            )
          } actions: {
            Button("Set targets…", action: setTargets).buttonStyle(.borderedProminent).tint(Studio.fill)
              .disabled(!canEdit)
          }
        } else {
          Surface(
            String(localized: "Against your targets"), trailing: String(localized: "BY ASSET CLASS · \(s.base)")
          ) {
            HStack {
              Text("Allocated: \(percent(payload.targets?.map(\.weight).reduce(0, +) ?? 0))")
                .font(.system(size: 12)).foregroundStyle(Studio.muted)
              Spacer()
              Button("Change targets…", action: setTargets).disabled(!canEdit)
            }
            if s.privacy {
              ContentUnavailableView("Allocation hidden in privacy mode", systemImage: "eye.slash").frame(
                height: 160)
            } else {
              targetsGrid
            }
            Text(
              "Suggestions only: MarketPulse never places trades. Amounts use today's prices and exchange rates, and leave out fees and taxes. A symbol's class comes from its listing; to change it, right-click it in Holdings."
            ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
              Spacer()
              Button("Show Holdings", action: showHoldings)
            }
          }
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
  private var targetsGrid: some View {
    Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 12) {
      GridRow {
        heading(String(localized: "Class")).gridColumnAlignment(.leading)
        heading(String(localized: "Now"))
        heading(String(localized: "Target"))
        heading(String(localized: "Drift"))
        heading(String(localized: "To reach the target"))
      }
      Divider().overlay(Studio.line).gridCellUnsizedAxes(.horizontal)
      ForEach(rows) { row in
        GridRow {
          Text(row.localizedLabel).fontWeight(.medium)
          Text(percent(row.weight)).monospacedDigit()
          Text(row.target > 0 ? percent(row.target) : "—").monospacedDigit().foregroundStyle(Studio.muted)
          Text(drift(row.drift)).monospacedDigit()
            .foregroundStyle(abs(row.drift) >= 5 ? Studio.warn : Studio.muted)
          Text(suggestion(row)).monospacedDigit()
        }
      }
    }.font(.system(size: 12))
  }
  private func heading(_ text: String) -> some View {
    Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(Studio.muted)
  }
  private func percent(_ value: Double) -> String { shownPercent(value) }
  /// Percentage points, signed: "+2.5 pts".
  private func drift(_ value: Double) -> String {
    let points = value.formatted(
      .number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    return String(localized: "\(points) pts")
  }
  /// The amount to buy or sell, or nothing once it's within a rounding error.
  private func suggestion(_ row: RebalanceRow) -> String {
    if s.privacy { return Format.mask }
    if abs(row.delta) < 1 { return String(localized: "On target") }
    let amount = Format.money(abs(row.delta), s.base, privacy: false, decimals: 0)
    return row.delta > 0 ? String(localized: "Add \(amount)") : String(localized: "Reduce by \(amount)")
  }
}
