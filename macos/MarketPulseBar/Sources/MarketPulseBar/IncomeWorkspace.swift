import Charts
import SwiftUI

private func monthLabel(_ raw: String) -> String {
  guard let date = Format.noon(raw + "-15") else { return raw }
  return date.formatted(.dateTime.month(.abbreviated).year(.twoDigits))
}

struct IncomeWorkspace: View {
  let payload: DesktopPayload
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        Metric(
          title: String(localized: "Income this year"),
          value: Format.money(
            payload.status.incomeYtd, payload.status.base, privacy: payload.status.privacy),
          detail: String(localized: "Recorded dividends, reinvestments, and interest"))
        Surface(
          String(localized: "Monthly income"), trailing: String(localized: "LAST 12 MONTHS · \(payload.status.base)")
        ) {
          IncomeTotals(months: payload.incomeMonths, base: payload.status.base, privacy: payload.status.privacy)
          if payload.status.privacy {
            ContentUnavailableView("Income hidden", systemImage: "eye.slash").frame(height: 230)
          } else {
            IncomeChart(months: payload.incomeMonths, base: payload.status.base)
          }
          Text("Amounts use today's exchange rates. Only income you've entered is included.").font(
            .system(size: 11)
          ).foregroundStyle(Studio.muted)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}

/// The total over the months shown and the average month, above the chart. Masked in privacy mode.
private struct IncomeTotals: View {
  let months: [HistoryPoint]
  let base: String
  let privacy: Bool

  var body: some View {
    // Side by side, or one above the other in a narrow window.
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 24) { figures }
      VStack(alignment: .leading, spacing: 6) { figures }
    }
  }

  @ViewBuilder private var figures: some View {
    let total = months.reduce(0) { $0 + $1.value }
    figure(String(localized: "\(months.count)-month total"), Format.money(total, base, privacy: privacy))
    figure(
      String(localized: "Monthly average"),
      Format.money(months.isEmpty ? 0 : total / Double(months.count), base, privacy: privacy))
  }

  private func figure(_ title: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(title).font(.system(size: 11)).foregroundStyle(Studio.muted)
      Text(value).font(.system(size: 13, weight: .medium)).monospacedDigit()
    }.accessibilityElement(children: .combine)
  }
}

/// The monthly bars. Pointing at one brings it forward with its month and amount. The current
/// month is still under way, so its bar is lighter and its callout says "Month to date".
private struct IncomeChart: View {
  @StateObject private var draft = IncomeChartDraft()
  let months: [HistoryPoint]
  let base: String

  var body: some View {
    // The engine's months end with this one; an older payload's may not reach it.
    let current = String(Format.isoDay(.now).prefix(7))
    let focus = draft.label.flatMap { label in months.first { monthLabel($0.date) == label } }
    Chart(months) { month in
      if month.id == focus?.id {
        bar(month, current: current, dimmed: false)
          .annotation(
            position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
          ) {
            ChartCallout(
              title: Spoken.month(month.date), value: Format.money(month.value, base, privacy: false),
              note: month.date == current ? String(localized: "Month to date") : nil)
          }
      } else {
        bar(month, current: current, dimmed: focus != nil)
      }
    }
    .chartXSelection(value: draft.selection)
    .accessibilityLabel("Monthly income chart")
    .accessibilityValue(Spoken.income(months, base: base))
    .frame(height: 230)
  }

  private func bar(_ month: HistoryPoint, current: String, dimmed: Bool) -> some ChartContent {
    let partial = month.date == current
    return BarMark(x: .value("Month", monthLabel(month.date)), y: .value("Income", month.value))
      .foregroundStyle((partial ? Studio.mint.opacity(0.45) : Studio.mint).gradient).cornerRadius(5)
      .opacity(dimmed ? 0.4 : 1)
      .accessibilityLabel(
        partial ? String(localized: "\(Spoken.month(month.date)), month to date") : Spoken.month(month.date)
      )
      .accessibilityValue(Format.money(month.value, base, privacy: false))
  }
}

private final class IncomeChartDraft: ObservableObject {
  /// The month under the pointer, by its label on the chart's axis.
  @Published private(set) var label: String?

  var selection: Binding<String?> {
    Binding(
      get: { self.label },
      set: { value in
        if value != self.label { self.label = value }
      })
  }
}
