import Charts
import SwiftUI

/// The net worth chart. Its range is its own state, so picking another redraws only the chart.
/// The day under the pointer is kept apart, in an object only the chart and the line above it
/// observe: moving the pointer redraws those two and never works the range out again.
struct PortfolioValue: View {
  @StateObject private var draft = PortfolioValueDraft()
  let history: [HistoryPoint]
  let base: String
  let privacy: Bool

  var body: some View {
    let shown = privacy ? nil : Shown(history, days: draft.days)
    Surface(String(localized: "Portfolio value"), trailing: String(localized: "\(base) · DAILY SNAPSHOTS")) {
      // The change beside the range picker when there's room for a date range, else above it.
      // Chosen by width alone, so the layout stays put while the pointer moves.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) {
          summary(shown).frame(maxWidth: .infinity, alignment: .leading)
          range
        }.frame(idealWidth: 720, maxWidth: .infinity)
        VStack(alignment: .leading, spacing: 12) {
          summary(shown)
          range
        }
      }
      if let shown {
        chart(shown)
      } else {
        ContentUnavailableView("Chart hidden in privacy mode", systemImage: "eye.slash").frame(
          height: 215)
      }
    }
    // Privacy mode hides the chart, so when it shows again the pointer has long left it.
    .onChange(of: privacy) { _, _ in draft.hover.clear() }
  }

  private var range: some View {
    Picker("History range", selection: $draft.days) {
      Text("1M").tag(30)
      Text("3M").tag(90)
      Text("6M").tag(180)
      Text("1Y").tag(365)
      Text("ALL").tag(0)
    }.pickerStyle(.segmented).labelsHidden().fixedSize()
  }

  @ViewBuilder private func summary(_ shown: Shown?) -> some View {
    if let shown {
      ValueChange(shown: shown, base: base, hover: draft.hover)
    } else {
      Text("Values hidden").font(.system(size: 12)).foregroundStyle(Studio.muted)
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
      ValueChart(shown: shown, base: base, hover: draft.hover)
    }
  }
}

/// The points in the chosen range, worked out once per range or history, never per pointer move.
private struct Shown {
  struct Point: Identifiable {
    let id: String
    let date: Date
    let value: Double
  }
  let days: Int
  let points: [HistoryPoint]
  /// `points`, thinned to about what the chart has room to show, oldest first.
  let drawn: [Point]
  let bounds: ClosedRange<Double>
  /// History reaches back to the start of the range. When it starts later, the change is "since"
  /// its first day rather than "over" the range.
  let covered: Bool
  /// The last snapshot is from the last few days. When it's older (the app hasn't run), the change
  /// names both days rather than claim the whole range.
  let recent: Bool
  /// Which days are shown. A day picked under the pointer belongs to these days only: another
  /// range, or history gaining or losing a day, moves the chart under a pointer that hasn't moved.
  let domain: String

  init(_ history: [HistoryPoint], days: Int) {
    self.days = days
    var shown = history
    var start: Date?
    if days > 0 {
      // Snapshot dates are local calendar days; compare in local time, not UTC.
      let since = Format.isoDay(Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .now)
      shown = history.filter { $0.date >= since }
      start = Format.noon(since)
    }
    let last = shown.count - 1
    let step = max(1, (shown.count + 399) / 400)
    points = shown
    // Counted back from the end and keeping the first, so the line always spans the whole range.
    drawn = shown.enumerated().compactMap { index, point -> Point? in
      guard index == 0 || (last - index) % step == 0, let date = Format.noon(point.date) else { return nil }
      return Point(id: point.date, date: date, value: point.value)
    }
    let values = shown.map(\.value)
    let low = (values.min() ?? 0) * 0.97
    bounds = low...max(low + 1, (values.max() ?? 1) * 1.02)
    // A few days' grace at each end: no snapshot is saved on a day the app doesn't run, such as a
    // long weekend.
    let grace: TimeInterval = 4 * 86_400
    if let start, let first = drawn.first?.date {
      covered = first.timeIntervalSince(start) <= grace
    } else {
      covered = false
    }
    if let today = Format.noon(Format.isoDay(.now)), let end = drawn.last?.date {
      recent = today.timeIntervalSince(end) <= grace
    } else {
      recent = false
    }
    domain = "\(days) \(shown.count) \(shown.first?.date ?? "") \(shown.last?.date ?? "")"
  }

  /// The drawn point nearest `date`, by binary search: the pointer asks on every move.
  func nearest(to date: Date) -> Point? {
    guard !drawn.isEmpty else { return nil }
    var low = 0
    var high = drawn.count - 1
    while low < high {
      let middle = (low + high) / 2
      if drawn[middle].date < date {
        low = middle + 1
      } else {
        high = middle
      }
    }
    // `low` is the first point on or after `date`; the one before it may be nearer.
    if low > 0, date.timeIntervalSince(drawn[low - 1].date) < drawn[low].date.timeIntervalSince(date) {
      return drawn[low - 1]
    }
    return drawn[low]
  }

  /// "over 6 months"; "since Mar 4, 2025" when history starts inside the range; or "from Mar 4 to
  /// Mar 14, 2025" when the last snapshot is days old, so a change over ten days never reads as one
  /// over a month.
  func period(from first: Point, to last: Point) -> String {
    guard recent else {
      return String(localized: "from \(ChartDay.short(first.date)) to \(ChartDay.short(last.date))")
    }
    guard covered else { return String(localized: "since \(ChartDay.short(first.date))") }
    return switch days {
    case 30: String(localized: "over 1 month")
    case 365: String(localized: "over 1 year")
    default: String(localized: "over \(days / 30) months")
    }
  }
}

/// The line above the chart: how net worth changed over the range or, while the pointer is on
/// the chart, from the range's first day to the day under it. Net worth also moves with deposits
/// and withdrawals, so this is only ever called a change, never a return or a gain.
private struct ValueChange: View {
  let shown: Shown
  let base: String
  @ObservedObject var hover: ValueHover

  var body: some View {
    line.font(.system(size: 12)).lineLimit(1)
  }

  private var line: Text {
    guard let first = shown.drawn.first, let last = shown.drawn.last, shown.drawn.count > 1 else {
      return Text("Not enough history yet").foregroundStyle(Studio.muted)
    }
    guard let day = hover.day(in: shown) else {
      return Self.change(from: first.value, to: last.value, base: base) + Text(" ")
        + Text(shown.period(from: first, to: last)).foregroundStyle(Studio.muted)
    }
    if day.id == first.id {
      return Text("Start of the range").foregroundStyle(Studio.muted)
    }
    let span = String(localized: "from \(ChartDay.short(first.date)) to \(ChartDay.short(day.date))")
    return Self.change(from: first.value, to: day.value, base: base) + Text(" ")
      + Text(span).foregroundStyle(Studio.muted)
  }

  /// "Up $12,345 (+4.20%)" in green, "Down $0.40 (-28.57%)" in red, or "No change". The words
  /// carry the direction, so it never depends on colour alone.
  static func change(from start: Double, to end: Double, base: String) -> Text {
    let delta = end - start
    // "No change" only when it's nothing to the cent; a small change shows its cents.
    guard abs(delta) >= 0.005 else { return Text("No change").foregroundStyle(Studio.muted) }
    let amount = Format.money(abs(delta), base, privacy: false, decimals: abs(delta) < 100 ? 2 : 0)
    // From zero there's no percentage, only the amount.
    let words: String
    if start == 0 {
      words = delta > 0 ? String(localized: "Up \(amount)") : String(localized: "Down \(amount)")
    } else {
      let pct = Format.pct(delta / abs(start) * 100)
      words = delta > 0 ? String(localized: "Up \(amount) (\(pct))") : String(localized: "Down \(amount) (\(pct))")
    }
    return Text(words).foregroundStyle(Studio.trend(delta))
  }
}

/// The line and area. It doesn't observe the pointer, so a pointer move never rebuilds the line's
/// marks: `ValueMarker`, laid over the chart, draws the day under the pointer.
private struct ValueChart: View {
  let shown: Shown
  let base: String
  let hover: ValueHover

  var body: some View {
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
    .chartXSelection(value: hover.selection(in: shown))
    .chartOverlay { chart in
      ValueMarker(shown: shown, base: base, chart: chart, hover: hover)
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

/// A rule, a point and a callout at the day under the pointer. Drawn over the chart rather than
/// as marks in it, so a pointer move redraws these three views, not every point of the line.
/// VoiceOver reads each day from the line's own marks, so it skips these.
private struct ValueMarker: View {
  let shown: Shown
  let base: String
  let chart: ChartProxy
  @ObservedObject var hover: ValueHover

  var body: some View {
    GeometryReader { geometry in
      if let day = hover.day(in: shown), let plot = chart.plotFrame.map({ geometry[$0] }),
        let x = chart.position(forX: day.date), let y = chart.position(forY: day.value)
      {
        Rectangle().fill(Studio.muted.opacity(0.6)).frame(width: 1, height: plot.height)
          .position(x: plot.minX + x, y: plot.midY)
        // A ring in the panel's colour lifts the point off the line it sits on.
        Circle().fill(Studio.mint).frame(width: 8, height: 8)
          .overlay(Circle().stroke(Studio.panel, lineWidth: 2))
          .position(x: plot.minX + x, y: plot.minY + y)
        ChartCalloutPlacement(x: plot.minX + x, y: plot.minY + y, area: plot) {
          ChartCallout(
            title: ChartDay.short(day.date), value: Format.money(day.value, base, privacy: false, decimals: 0))
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The day under the pointer. The chart reports every pointer move; this publishes only when the
/// nearest drawn day changes, so the chart redraws once per day crossed rather than per point moved.
private final class ValueHover: ObservableObject {
  struct Picked: Equatable {
    let date: Date
    /// `Shown.domain` when it was picked.
    let domain: String
  }
  /// The drawn day nearest the pointer, or nil when the pointer is off the chart.
  @Published private(set) var picked: Picked?
  /// Where the pointer is, as the chart reports it.
  private var pointer: Date?

  /// The day under the pointer, if it was picked on these days. After a range change or a refresh
  /// that adds a day, it's nothing until the pointer moves again.
  func day(in shown: Shown) -> Shown.Point? {
    guard let picked, picked.domain == shown.domain else { return nil }
    return shown.nearest(to: picked.date)
  }

  func selection(in shown: Shown) -> Binding<Date?> {
    Binding(
      get: { self.pointer },
      set: { value in
        self.pointer = value
        let picked = value.flatMap { shown.nearest(to: $0) }.map { Picked(date: $0.date, domain: shown.domain) }
        if picked != self.picked { self.picked = picked }
      })
  }

  func clear() {
    pointer = nil
    if picked != nil { picked = nil }
  }
}

private final class PortfolioValueDraft: ObservableObject {
  @Published var days = 180
  /// Not published: only the views that show the hovered day observe it.
  let hover = ValueHover()
}
