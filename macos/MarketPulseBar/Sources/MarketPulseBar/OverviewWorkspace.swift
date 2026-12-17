import Charts
import SwiftUI

struct OverviewWorkspace: View {
  let payload: DesktopPayload
  let newAccount: () -> Void
  let newTransaction: () -> Void
  let welcome: () -> Void
  let canEdit: Bool
  private var s: StatusPayload { payload.status }
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if payload.accounts.isEmpty {
          ContentUnavailableView {
            Label("Make room for your first investment", systemImage: "leaf")
          } description: {
            Text("Create an account, then record a transaction or import your broker's CSV.")
          } actions: {
            Button("Create an account", action: newAccount).buttonStyle(.borderedProminent).tint(Studio.fill)
              .disabled(!canEdit)
            Button("Other ways to start…", action: welcome)
          }
        }
        HStack(spacing: 14) {
          Metric(
            title: String(localized: "Net worth"), value: Format.money(s.netWorth, s.base, privacy: s.privacy),
            detail: payload.accounts.count == 1
              ? String(localized: "Across 1 account") : String(localized: "Across \(payload.accounts.count) accounts"))
          Metric(
            title: String(localized: "Today's change"),
            value: Format.money(s.dayChange, s.base, privacy: s.privacy, sign: true),
            detail: String(localized: "\(Format.pct(s.dayChangePct)) today"), color: Studio.trend(s.dayChange))
          Metric(
            title: String(localized: "Unrealized gain"),
            value: Format.money(s.unrealized, s.base, privacy: s.privacy, sign: true),
            detail: String(localized: "\(Format.pct(s.unrealizedPct)) on cost"), color: Studio.trend(s.unrealized))
        }.accessibilityElement(children: .contain)
        PortfolioValue(history: s.history, base: s.base, privacy: s.privacy)
        HStack(alignment: .top, spacing: 20) {
          Surface(String(localized: "Allocation"), trailing: String(localized: "BY ASSET CLASS")) {
            if s.privacy || payload.allocation.isEmpty {
              Text(
                s.privacy
                  ? String(localized: "Allocation values hidden")
                  : String(localized: "Your allocation will appear after your first transaction.")
              ).foregroundStyle(Studio.muted).frame(height: 180)
            } else {
              HStack(spacing: 20) {
                Chart(payload.allocation.filter { $0.value > 0 }) { b in
                  SectorMark(
                    angle: .value("Value", b.value), innerRadius: .ratio(0.74), angularInset: 3
                  )
                  .foregroundStyle(
                    Studio.colors[
                      payload.allocation.firstIndex(where: { $0.id == b.id })! % Studio.colors.count
                    ]
                  )
                  .accessibilityLabel(b.localizedLabel)
                  .accessibilityValue(shownPercent(b.weight))
                }.frame(width: 150, height: 150)
                  .accessibilityLabel("Allocation chart, \(payload.positions.count) positions")
                  .chartBackground { _ in
                    VStack(spacing: 4) {
                      Text("\(payload.positions.count)").font(.system(size: 24, weight: .medium))
                      Text("positions").font(.system(size: 10)).foregroundStyle(Studio.muted)
                    }
                  }
                VStack(spacing: 13) {
                  ForEach(Array(payload.allocation.enumerated()), id: \.element.id) { i, bucket in
                    HStack {
                      Circle().fill(Studio.colors[i % Studio.colors.count]).frame(
                        width: 6, height: 6)
                      Text(bucket.localizedLabel).font(.system(size: 11))
                      Spacer()
                      Text(shownPercent(bucket.weight)).font(.system(size: 11))
                        .monospacedDigit().foregroundStyle(Studio.muted)
                    }.accessibilityElement(children: .combine)
                  }
                }
              }.padding(.vertical, 10)
            }
          }
          Surface(String(localized: "Your accounts"), trailing: String(localized: "\(payload.accounts.count) TOTAL")) {
            if payload.accounts.isEmpty {
              Button("Add your first account", action: newAccount).disabled(!canEdit)
            }
            ForEach(payload.accounts) { account in
              let value = s.accounts.first(where: { $0.name == account.name })?.value ?? 0
              HStack(spacing: 12) {
                Image(systemName: "building.columns").foregroundStyle(Studio.mint).frame(
                  width: 32, height: 32
                ).background(Studio.mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                  .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                  Text(account.name).font(.system(size: 12, weight: .medium))
                  Text(
                    account.institution.isEmpty
                      ? DesktopAccount.typeLabel(account.type)
                      : "\(DesktopAccount.typeLabel(account.type)) · \(account.institution)"
                  ).font(.system(size: 10)).foregroundStyle(Studio.muted)
                }
                Spacer()
                Text(Format.money(value, s.base, privacy: s.privacy, decimals: 0)).font(
                  .system(size: 12)
                ).monospacedDigit()
              }.accessibilityElement(children: .combine)
            }
          }
        }
        Surface(String(localized: "Recent activity"), trailing: String(localized: "YOUR RECORDED TRANSACTIONS")) {
          if payload.activity.isEmpty {
            Button("Record a transaction", action: newTransaction).disabled(
              !canEdit || payload.accounts.isEmpty)
          }
          ForEach(payload.activity.prefix(4)) { t in
            HStack {
              Text(TransactionEntry.label(t.type)).font(.system(size: 10, weight: .medium)).foregroundStyle(
                Studio.mint
              ).frame(width: 75, alignment: .leading)
              Text(t.symbol.isEmpty ? accountName(t.accountId, payload) : t.symbol).font(
                .system(size: 12, weight: .medium))
              Text(accountName(t.accountId, payload)).font(.system(size: 11)).foregroundStyle(
                Studio.muted)
              Spacer()
              Text(shownDay(t.date)).font(.system(size: 10)).foregroundStyle(Studio.muted)
              Text(activityAmount(t, privacy: s.privacy)).font(.system(size: 12))
                .monospacedDigit().foregroundStyle(activityColor(t))
                .frame(width: 120, alignment: .trailing)
            }.accessibilityElement(children: .combine)
          }
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}

/// The net worth chart. Its range is its own state, so picking another redraws only the chart.
private struct PortfolioValue: View {
  @StateObject private var draft = PortfolioValueDraft()
  let history: [HistoryPoint]
  let base: String
  let privacy: Bool

  /// The points in the chosen range, worked out once per redraw.
  private struct Shown {
    struct Point: Identifiable {
      let id: String
      let date: Date
      let value: Double
    }
    let points: [HistoryPoint]
    /// `points`, thinned to about what the chart has room to show.
    let drawn: [Point]
    let bounds: ClosedRange<Double>

    init(_ history: [HistoryPoint], days: Int) {
      var shown = history
      if days > 0 {
        // Snapshot dates are local calendar days; compare in local time, not UTC.
        let since = Format.isoDay(Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .now)
        shown = history.filter { $0.date >= since }
      }
      let last = shown.count - 1
      let step = max(1, shown.count / 400)
      points = shown
      // Counted back from the end and keeping the first, so the line always spans the whole range.
      drawn = shown.enumerated().compactMap { index, point -> Point? in
        guard index == 0 || (last - index) % step == 0, let date = Format.noon(point.date) else { return nil }
        return Point(id: point.date, date: date, value: point.value)
      }
      let values = shown.map(\.value)
      let low = (values.min() ?? 0) * 0.97
      bounds = low...max(low + 1, (values.max() ?? 1) * 1.02)
    }
  }

  var body: some View {
    Surface(String(localized: "Portfolio value"), trailing: String(localized: "\(base) · DAILY SNAPSHOTS")) {
      HStack {
        Text(privacy ? String(localized: "Values hidden") : String(localized: "The bigger picture")).font(
          .system(size: 12)
        )
        .foregroundStyle(Studio.muted)
        Spacer()
        Picker("History range", selection: $draft.days) {
          Text("1M").tag(30)
          Text("3M").tag(90)
          Text("6M").tag(180)
          Text("1Y").tag(365)
          Text("ALL").tag(0)
        }.pickerStyle(.segmented).frame(width: 270)
      }
      if privacy {
        ContentUnavailableView("Chart hidden in privacy mode", systemImage: "eye.slash").frame(
          height: 215)
      } else {
        chart(Shown(history, days: draft.days))
      }
    }
  }

  @ViewBuilder private func chart(_ shown: Shown) -> some View {
    if shown.points.count < 2 {
      ContentUnavailableView(
        "Your history starts here", systemImage: "chart.xyaxis.line",
        description: Text(
          "MarketPulse saves a snapshot of your portfolio each day it runs with fresh prices. Your chart fills in from there."
        )
      ).frame(height: 215)
    } else {
      Chart(shown.drawn) { point in
        AreaMark(
          x: .value("Date", point.date), yStart: .value("Baseline", shown.bounds.lowerBound),
          yEnd: .value("Value", point.value)
        )
        .foregroundStyle(
          LinearGradient(
            colors: [Studio.mint.opacity(0.22), Studio.mint.opacity(0.01)], startPoint: .top,
            endPoint: .bottom)
        )
        .accessibilityHidden(true)
        LineMark(x: .value("Date", point.date), y: .value("Value", point.value))
          .foregroundStyle(Studio.mint).lineStyle(StrokeStyle(lineWidth: 2.5))
          .accessibilityLabel(Spoken.day(point.id))
          .accessibilityValue(Format.money(point.value, base, privacy: false, decimals: 0))
      }
      .accessibilityLabel("Portfolio value chart")
      .accessibilityValue(Spoken.history(shown.points, base: base))
      .chartYScale(domain: shown.bounds)
      .chartYAxis {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
          AxisGridLine().foregroundStyle(Studio.line)
          AxisValueLabel {
            if let v = value.as(Double.self) {
              Text(v, format: .number.notation(.compactName)).foregroundStyle(Studio.muted)
            }
          }
        }
      }
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 5)) { _ in
          AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(
            Studio.muted)
        }
      }
      .frame(height: 215)
    }
  }
}

private final class PortfolioValueDraft: ObservableObject {
  @Published var days = 180
}
