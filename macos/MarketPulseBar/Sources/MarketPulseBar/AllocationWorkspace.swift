import SwiftUI

/// The mix by asset class against the targets, and where new money would go (`marketpulse allocation`).
/// Suggestions only.
struct AllocationWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  /// The versions of the ledger and the prices, which a plan is worked out again for.
  let ledger: Int
  let values: Int
  /// Not observed: for actions only.
  let model: StatusModel
  let draft: AllocationDraft
  let setTargets: () -> Void
  let show: (Place) -> Void
  let record: (TransactionEntry) -> Void
  private var s: StatusPayload { payload.status }

  var body: some View {
    let rows = payload.rebalance ?? []
    LedgerPage {
      if payload.targets == nil {
        EmptyLine(String(localized: "This version of the engine doesn't report allocation targets."))
      } else if s.privacy {
        EmptyLine(String(localized: "Allocation hidden in privacy mode")) {
          if !rows.isEmpty { changeTargets }
        }
      } else if rows.isEmpty {
        withoutTargets
      } else {
        VStack(alignment: .leading, spacing: 20) {
          lead(rows)
          if rows.fitBars { bars(rows) }
        }
        ClassTable(rows: rows, complete: payload.complete, base: s.base, width: width - 2 * Studio.margin, show: show)
        VStack(alignment: .leading, spacing: 8) {
          InvestPlanner(
            classes: rows.map(\.bucket), base: s.base, width: width - 2 * Studio.margin,
            last: ClassTable.lastColumn(rows, base: s.base), ledger: ledger, values: values, model: model, draft: draft,
            record: record)
          LedgerNote(
            String(
              localized:
                "Suggestions only: MarketPulse never places trades. Amounts use today's prices and exchange rates, and leave out fees and taxes. A symbol's class comes from its listing; to change it, right-click it in Holdings."
            ))
        }
      }
    }
  }

  private var changeTargets: some View {
    Button("Change targets…", action: setTargets).linkButton().needsEditing()
  }

  /// How far off, as the page's one large figure, and what that means.
  private func lead(_ rows: [RebalanceRow]) -> some View {
    let off = OffTarget(rows)
    let figure =
      rows.holdNothing
      ? "—" : off.isNone ? String(localized: "On target") : String(localized: "\(off.points) points off")
    return LedgerFigure(title: String(localized: "Against your targets"), value: figure) {
      if rows.holdNothing {
        Text("Nothing is held in any class yet.").foregroundStyle(Studio.muted)
      } else if rows.targeted < 99.95 {
        let (total, rest) = (percent(rows.targeted), percent(100 - rows.targeted))
        Text("Your targets add up to \(total). The other \(rest) has none.").foregroundStyle(Studio.muted)
      } else if !off.isNone {
        Text("\(off.share) of your portfolio would have to move to another class to match them.")
          .foregroundStyle(Studio.muted)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .topTrailing) { changeTargets }
  }

  private func percent(_ value: Double) -> String {
    (value / 100).formatted(.percent.precision(.fractionLength(0...1)))
  }

  /// The mix now over the mix aimed for, on one scale.
  private func bars(_ rows: [RebalanceRow]) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
      GridRow {
        Text("Now")
        ClassBar(parts: rows.map { .init(id: $0.bucket, share: $0.weight) }, height: 20)
      }
      GridRow {
        Text("Target")
        ClassBar(parts: rows.map { .init(id: $0.bucket, share: $0.target) }, height: 20)
      }
    }.font(Studio.detail).foregroundStyle(Studio.muted)
  }

  // MARK: Without targets

  @ViewBuilder private var withoutTargets: some View {
    let ask = String(
      localized:
        "Give each asset class a target, and MarketPulse shows how far your portfolio is from it and where new money should go."
    )
    if payload.allocation.isEmpty {
      EmptyLine(ask) { chooseTargets }
    } else {
      MixTable(mix: payload.allocation, complete: payload.complete, base: s.base, show: show)
      LedgerSection(String(localized: "Put new money to work")) {
        EmptyLine(ask) { chooseTargets }
      }
    }
  }

  private var chooseTargets: some View {
    Button("Set targets…", action: setTargets).prominentButton().needsEditing()
  }
}

/// An asset class at the start of a row, after its colour.
struct ClassCell: View {
  let key: String
  let name: String
  var detail: String?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      ClassSwatch(key)
      LedgerCell(name, detail: detail)
    }
  }
}

/// A class's row, which opens its holdings when there are any.
private struct ClassLink<Row: View>: View {
  let bucket: String
  let held: Bool
  let show: (Place) -> Void
  @ViewBuilder let row: Row

  var body: some View {
    if held {
      LedgerLink(String(localized: "Show in Holdings")) {
        show(.assetClass(bucket))
      } row: {
        row
      }
    } else {
      row
    }
  }
}

/// Under a total that isn't the whole net worth.
struct IncompleteNote: View {
  var body: some View {
    LedgerNote(String(localized: "What has no price or no exchange rate isn't counted here."), tint: Studio.caution)
  }
}

// MARK: - Against the targets

private struct ClassTable: View {
  private enum Column { case name, value, now, target, drift, suggestion }
  let rows: [RebalanceRow]
  /// Everything held has a price and an exchange rate, so the classes add up to the net worth.
  let complete: Bool
  let base: String
  let width: CGFloat
  let show: (Place) -> Void

  var body: some View {
    let total = Format.money(rows.reduce(0) { $0 + $1.value }, base, privacy: false)
    let columns = LedgerColumns<Column>(
      [
        .text(.name, String(localized: "Asset class")),
        .figure(.value, String(localized: "Value"), fitting: rows.map(value) + [total]),
        .figure(.now, String(localized: "Now"), width: 64),
        .figure(.target, String(localized: "Target"), width: 64),
        .figure(.drift, String(localized: "Off target"), width: 84),
        .figure(.suggestion, String(localized: "To reach the target"), width: Self.lastColumn(rows, base: base)),
      ], in: width, text: 130, dropping: [.value])
    let folded = !columns.contains(.value)
    LedgerSection(String(localized: "Asset class"), columns: columns) {
      ForEach(rows) { row in
        ClassLink(bucket: row.bucket, held: abs(row.value) >= 0.005, show: show) {
          LedgerRow(columns) { column in
            switch column {
            case .name: ClassCell(key: row.bucket, name: row.localizedLabel, detail: folded ? value(row) : nil)
            case .value: LedgerCell(value(row))
            case .now: LedgerCell(shownPercent(row.weight))
            case .target:
              row.target > 0
                ? LedgerCell(shownPercent(row.target)) : LedgerCell(AssetClassOption.noTarget, tint: Studio.muted)
            case .drift: LedgerCell(OffTarget.signed(row.drift))
            case .suggestion: LedgerCell(Self.suggestion(row, base: base))
            }
          }
        }
      }
      LedgerTotalRow(columns) { column in
        switch column {
        case .name:
          LedgerCell(
            complete ? String(localized: "Net worth") : String(localized: "Total"), detail: folded ? total : nil)
        case .value: LedgerCell(total)
        case .now: LedgerCell(shownPercent(rows.reduce(0) { $0 + $1.weight }))
        case .target: LedgerCell(shownPercent(rows.targeted))
        case .drift, .suggestion: LedgerCell("")
        }
      }
      if !complete { IncompleteNote() }
      if !rows.fitBars {
        LedgerNote(
          String(
            localized:
              "Bars are left out while a negative balance, such as overdrawn cash, makes a class's share negative or more than the whole portfolio."
          ))
      }
    }
  }

  private func value(_ row: RebalanceRow) -> String { Format.money(row.value, base, privacy: false) }

  /// The amount to buy or sell, or nothing once it's within a rounding error.
  private static func suggestion(_ row: RebalanceRow, base: String) -> String {
    if abs(row.delta) < 1 { return String(localized: "On target") }
    let amount = Format.money(abs(row.delta), base, privacy: false, decimals: 0)
    return row.delta > 0 ? String(localized: "Add \(amount)") : String(localized: "Reduce by \(amount)")
  }

  /// How wide the last column is, here and in the plan: the figures of one are then under the other's.
  static func lastColumn(_ rows: [RebalanceRow], base: String) -> CGFloat {
    let title = Studio.width(of: String(localized: "To reach the target"), size: 11, weight: .medium)
    let texts = rows.map { suggestion($0, base: base) } + [InvestPlanner.buy]
    return texts.reduce(title) { max($0, Studio.width(of: $1, size: 13)) } + 2
  }
}

// MARK: - The mix alone

private struct MixTable: View {
  private enum Column { case name, value, share }
  let mix: [AllocationBucket]
  let complete: Bool
  let base: String
  let show: (Place) -> Void

  var body: some View {
    let total = Format.money(mix.reduce(0) { $0 + $1.value }, base, privacy: false)
    let values = mix.map { Format.money($0.value, base, privacy: false) }
    let columns = LedgerColumns<Column>([
      .text(.name, String(localized: "Asset class")),
      .figure(.value, String(localized: "Value"), fitting: values + [total]),
      .figure(.share, String(localized: "Share"), width: 72),
    ])
    let drawn = mix.allSatisfy { (-0.05...100.05).contains($0.weight) }
    VStack(alignment: .leading, spacing: 20) {
      if drawn { ClassBar(parts: mix.map { .init(id: $0.key, share: $0.weight) }, height: 20) }
      LedgerSection(String(localized: "Asset class"), columns: columns) {
        ForEach(Array(zip(mix, values)), id: \.0.key) { row, value in
          ClassLink(bucket: row.key, held: true, show: show) {
            LedgerRow(columns) { column in
              switch column {
              case .name: ClassCell(key: row.key, name: row.localizedLabel)
              case .value: LedgerCell(value)
              case .share: LedgerCell(shownPercent(row.weight))
              }
            }
          }
        }
        LedgerTotalRow(columns) { column in
          switch column {
          case .name: LedgerCell(complete ? String(localized: "Net worth") : String(localized: "Total"))
          case .value: LedgerCell(total)
          case .share: LedgerCell(shownPercent(mix.reduce(0) { $0 + $1.weight }))
          }
        }
        if !complete { IncompleteNote() }
      }
    }
  }
}
