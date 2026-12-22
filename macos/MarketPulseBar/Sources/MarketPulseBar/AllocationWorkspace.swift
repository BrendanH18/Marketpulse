import SwiftUI

final class AllocationDraft: ObservableObject {}

private enum AllocationColumn { case name, now, target, drift, suggestion }

/// The asset-class mix against the user's targets (`marketpulse allocation`). Suggestions only.
struct AllocationWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  @ObservedObject var draft: AllocationDraft
  let canEdit: Bool
  let setTargets: () -> Void
  let showHoldings: () -> Void
  private var s: StatusPayload { payload.status }
  private var rows: [RebalanceRow] { payload.rebalance ?? [] }

  var body: some View {
    LedgerPage {
      if payload.targets == nil {
        EmptyLine(String(localized: "This version of the engine doesn't report allocation targets."))
      } else if rows.isEmpty {
        EmptyLine(
          String(
            localized:
              "Give each asset class a target percentage, and MarketPulse shows how far your portfolio is from it.")
        ) {
          Button("Set targets…", action: setTargets).prominentButton().disabled(!canEdit)
        }
      } else {
        if !s.privacy && barsFit { bars }
        LedgerSection(String(localized: "Against your targets")) {
          if s.privacy {
            EmptyLine(String(localized: "Allocation hidden in privacy mode"))
          } else {
            table
            if !barsFit {
              LedgerNote(
                String(
                  localized:
                    "Bars are left out while a negative balance, such as overdrawn cash, makes a class's share negative or more than the whole portfolio."
                ))
            }
          }
          LedgerNote(
            String(
              localized:
                "Suggestions only: MarketPulse never places trades. Amounts use today's prices and exchange rates, and leave out fees and taxes. A symbol's class comes from its listing; to change it, right-click it in Holdings."
            ))
          Button("Show Holdings", action: showHoldings).padding(.top, 12)
        } trailing: {
          HStack(spacing: 12) {
            Text("Allocated: \(shownPercent(payload.targets?.map(\.weight).reduce(0, +) ?? 0))")
            Button("Change targets…", action: setTargets).foregroundStyle(Studio.text).disabled(!canEdit)
          }
        }
      }
    }
  }

  /// The mix now over the mix aimed for, on one scale.
  private var bars: some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
      GridRow {
        Text("Now")
        ClassBar(parts: rows.map { .init(id: $0.bucket, share: $0.weight) }, height: 16)
      }
      GridRow {
        Text("Target")
        ClassBar(parts: rows.map { .init(id: $0.bucket, share: $0.target) }, height: 16)
      }
    }.font(Studio.detail).foregroundStyle(Studio.muted)
  }

  @ViewBuilder private var table: some View {
    let columns = LedgerColumns<AllocationColumn>(
      [
        .text(.name, String(localized: "Class")),
        .figure(.now, String(localized: "Now"), width: 64),
        .figure(.target, String(localized: "Target"), width: 64),
        .figure(.drift, String(localized: "Drift"), width: 84),
        .figure(.suggestion, String(localized: "To reach the target"), width: 140),
      ], in: width - 2 * Studio.margin)
    LedgerHeader(columns).padding(.top, 8)
    ForEach(rows) { row in
      LedgerRow(columns) { column in
        switch column {
        case .name:
          HStack(spacing: 8) {
            ClassSwatch(row.bucket)
            LedgerCell(row.localizedLabel)
          }
        case .now: LedgerCell(shownPercent(row.weight))
        case .target: LedgerCell(row.target > 0 ? shownPercent(row.target) : "—", tint: Studio.muted)
        case .drift: LedgerCell(drift(row.drift))
        case .suggestion: LedgerCell(suggestion(row))
        }
      }
    }
  }

  /// Bars stand for shares of a positive whole. A negative balance (overdrawn cash, a margin loan)
  /// puts a class below 0% and others above 100%, or leaves nothing positive to share, and a bar
  /// held to 0–100% would hide that drift: then the bars are left out and the numbers stand alone.
  /// Nothing held at all still draws them, empty, against the targets. The tolerance absorbs
  /// rounding left in a cash balance.
  private var barsFit: Bool {
    if rows.allSatisfy({ abs($0.value) < 0.005 }) { return true }
    return rows.map(\.value).reduce(0, +) > 0 && rows.allSatisfy { (-0.05...100.05).contains($0.weight) }
  }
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
