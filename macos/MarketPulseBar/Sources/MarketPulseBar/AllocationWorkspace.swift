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
              // The grid and its bars need about 680 points; in a narrower window each class gets
              // a block of its own instead.
              ViewThatFits(in: .horizontal) {
                targetsGrid
                targetsStack
              }
              if !barsFit {
                Text(
                  "Bars are left out while a negative balance, such as overdrawn cash, makes a class's share negative or more than the whole portfolio."
                ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
              }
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
    let (scale, bars) = (barScale, barsFit)
    return Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 12) {
      GridRow {
        heading(String(localized: "Class")).gridColumnAlignment(.leading)
        heading(String(localized: "Now"))
        if bars { heading(String(localized: "Now and target")).gridColumnAlignment(.leading) }
        heading(String(localized: "Target"))
        heading(String(localized: "Drift"))
        heading(String(localized: "To reach the target"))
      }
      Divider().overlay(Studio.line).gridCellUnsizedAxes(.horizontal)
      ForEach(rows) { row in
        GridRow {
          Text(row.localizedLabel).fontWeight(.medium)
          Text(percent(row.weight)).monospacedDigit()
          if bars {
            AllocationDriftBar(row: row, scale: scale, spoken: spokenRow(row))
              .frame(minWidth: 120, maxWidth: .infinity)
          }
          Text(row.target > 0 ? percent(row.target) : "—").monospacedDigit().foregroundStyle(Studio.muted)
          Text(drift(row.drift)).monospacedDigit().foregroundStyle(driftColor(row))
          Text(suggestion(row)).monospacedDigit()
        }
      }
    }.font(.system(size: 12))
  }
  /// The narrow layout: one block per class, its bar across the full width.
  private var targetsStack: some View {
    let (scale, bars) = (barScale, barsFit)
    return VStack(alignment: .leading, spacing: 12) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        if index > 0 { Divider().overlay(Studio.line) }
        VStack(alignment: .leading, spacing: 6) {
          HStack(alignment: .firstTextBaseline) {
            Text(row.localizedLabel).fontWeight(.medium)
            Spacer()
            Text(spokenRow(row)).monospacedDigit().foregroundStyle(Studio.muted).multilineTextAlignment(.trailing)
          }
          if bars { AllocationDriftBar(row: row, scale: scale, spoken: spokenRow(row)) }
          HStack(alignment: .firstTextBaseline) {
            Text(drift(row.drift)).monospacedDigit().foregroundStyle(driftColor(row))
            Spacer()
            Text(suggestion(row)).monospacedDigit().multilineTextAlignment(.trailing)
          }
        }
      }
    }.font(.system(size: 12))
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
  /// What the full width of every bar stands for: the largest weight or target, with a little room
  /// so a tick at the end stays visible. One scale for all, so the bars compare across classes.
  private var barScale: Double {
    let largest = rows.flatMap { [$0.weight, $0.target] }.max() ?? 0
    return min(100, max(largest * 1.1, 1))
  }
  /// "45.0% now, target 40.0%", or with no target for a class the targets leave out.
  private func spokenRow(_ row: RebalanceRow) -> String {
    let now = percent(row.weight)
    return row.target > 0
      ? String(localized: "\(now) now, target \(percent(row.target))")
      : String(localized: "\(now) now, no target")
  }
  private func driftColor(_ row: RebalanceRow) -> Color {
    AllocationDriftBar.offTarget(row) ? Studio.warn : Studio.muted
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

/// One class's weight as a bar, with a tick at its target (none for a class without one). Tinted
/// like the drift: the caution colour from 5 points off, mint within them.
private struct AllocationDriftBar: View {
  let row: RebalanceRow
  /// The percentage the full width stands for.
  let scale: Double
  /// What VoiceOver says for it, as the numbers beside it show it.
  let spoken: String

  static func offTarget(_ row: RebalanceRow) -> Bool { abs(row.drift) >= 5 }

  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      ZStack(alignment: .leading) {
        Capsule().fill(Studio.muted.opacity(0.18)).frame(height: 6)
        Capsule().fill(Self.offTarget(row) ? Studio.warn : Studio.mint)
          .frame(width: width * fraction(row.weight), height: 6)
        if row.target > 0 {
          RoundedRectangle(cornerRadius: 1).fill(Studio.text).frame(width: 2, height: 14)
            .offset(x: min(max(width * fraction(row.target) - 1, 0), max(width - 2, 0)))
        }
      }.frame(width: width, height: geo.size.height)
    }
    .frame(height: 14)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(String(localized: "\(row.localizedLabel) against its target"))
    .accessibilityValue(spoken)
  }

  private func fraction(_ value: Double) -> Double { scale > 0 ? min(max(value / scale, 0), 1) : 0 }
}
