import Foundation

// Where everything on a value line goes: which days it shows, its scale, the block of figures resting on
// it, its gridlines and its dates. Without a view, so scripts/check_native_models.swift can check it.
// ValueLineChart.swift draws it. All of it is worked out once per range, size or history, never per pointer move.

/// One saved value. `day` counts days from January 1, 1970: thousands are placed without a calendar.
struct ValuePoint: Equatable {
  let date: String
  let day: Int
  let value: Double

  init?(date: String, value: Double) {
    guard let day = DayNumber.of(date) else { return nil }
    (self.date, self.day, self.value) = (date, day, value)
  }

  /// A saved history, oldest first.
  static func all(_ history: [HistoryPoint]) -> [ValuePoint] {
    history.compactMap { ValuePoint(date: $0.date, value: $0.value) }
  }
}

/// Calendar days as whole numbers, in the calendar the ledger is written in.
enum DayNumber {
  static var today: Int { of(LedgerDate.string(.now)) ?? 0 }

  static func of(_ date: String) -> Int? {
    guard let parts = LedgerDate.components(Array(date.utf8)[...]), let year = parts.year, let month = parts.month,
      let day = parts.day
    else { return nil }
    return of(year: year, month: month, day: day)
  }

  static func of(year: Int, month: Int, day: Int) -> Int {
    // Years start in March here, so a leap day is the last one of its year.
    let year = month > 2 ? year : year - 1
    let days = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
    return year * 365 + year / 4 - year / 100 + year / 400 + days - 719_468
  }

  static func parts(_ number: Int) -> (year: Int, month: Int, day: Int) {
    let days = number + 719_468
    let era = days / 146_097
    let ofEra = days - era * 146_097
    let year = (ofEra - ofEra / 1_460 + ofEra / 36_524 - ofEra / 146_096) / 365
    let ofYear = ofEra - (365 * year + year / 4 - year / 100)
    let month = (5 * ofYear + 2) / 153
    let day = ofYear - (153 * month + 2) / 5 + 1
    return month < 10 ? (era * 400 + year, month + 3, day) : (era * 400 + year + 1, month - 9, day)
  }

  static func text(_ number: Int) -> String {
    let (year, month, day) = parts(number)
    return String(format: "%04d-%02d-%02d", year, month, day)
  }
}

/// The part of a history that a range shows, such as the last six months.
struct ValueSpan: Equatable {
  /// How far back the range goes: 30 for a month, 365 for a year, 0 for everything.
  let days: Int
  /// Which of the history's points are in it.
  let shown: Range<Int>
  /// The history reaches back to the start of the range. When it starts later, a change is "since" its
  /// first day rather than "over" the range.
  let covered: Bool
  /// The last value is from the last few days. When it's older (the app hasn't run), a change names both
  /// its days rather than claim the whole range.
  let recent: Bool

  init(_ points: [ValuePoint], days: Int, today: Int) {
    self.days = days
    let first = days > 0 ? points.firstPosition { $0.day >= today - days } : 0
    shown = first..<points.count
    // A few days' grace at each end: no value is saved on a day the app doesn't run, such as over a long
    // weekend.
    let grace = 4
    covered = days > 0 && shown.first.map { points[$0].day - (today - days) <= grace } == true
    recent = points.last.map { today - $0.day <= grace } == true
  }

  /// Two values at least: one alone is a dot.
  var isLine: Bool { shown.count > 1 }

  /// The point of this range nearest to `day`, by binary search: the pointer asks on every move.
  func nearest(to day: Double, in points: [ValuePoint]) -> Int? {
    guard !shown.isEmpty else { return nil }
    let after = min(max(points.firstPosition { Double($0.day) >= day }, shown.lowerBound), shown.upperBound - 1)
    guard after > shown.lowerBound else { return after }
    return day - Double(points[after - 1].day) < Double(points[after].day) - day ? after - 1 : after
  }
}

extension Array {
  /// The first index whose element passes, or `count`. The ones that don't have to come first.
  func firstPosition(where passes: (Element) -> Bool) -> Int {
    var (low, high) = (0, count)
    while low < high {
      let middle = (low + high) / 2
      if passes(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}

/// Which days and values the edges of the plot stand for.
struct ValueScale: Equatable {
  /// The days at the left and right edges.
  var first: Double
  var last: Double
  /// The values at the bottom and the top.
  var low: Double
  var high: Double

  func x(_ day: Double, in plot: CGRect) -> CGFloat {
    last > first ? plot.minX + CGFloat((day - first) / (last - first)) * plot.width : plot.maxX
  }

  func y(_ value: Double, in plot: CGRect) -> CGFloat {
    plot.minY + CGFloat((high - value) / (high - low)) * plot.height
  }
}

/// The scale and the places of a value line in a band of a given size.
///
/// The line runs from the band's left edge to today's dot, and the block of figures rests on it: the scale
/// opens upward only as far as it takes for the line to pass under the block, and when there's room to spare
/// the block comes down to meet it. So the two never touch, whatever the range's shape.
struct ValueLineGeometry: Equatable {
  /// Right of today's dot, for the value axis: the margin and "102.5K" clear of the dot, or "102,5 k" in French.
  static let gutter: CGFloat = 80
  /// Over the plot, for the range picker.
  static let head: CGFloat = 46
  /// From the band's right edge to left of the range picker, with room for a line's name beside it.
  static let picker: CGFloat = 320
  /// Under the plot, for the dates and the ticks on the rule.
  static let foot: CGFloat = 26
  /// Where the block starts, and the highest it goes.
  static let blockStart = CGPoint(x: 28, y: 12)
  /// How far under the block the line stays, and how far right of it a steep one.
  static let clearance = CGSize(width: 26, height: 16)
  /// How far down the block may come to meet the line.
  static let drop: CGFloat = 30

  struct Gridline: Equatable {
    let value: Double
    let y: CGFloat
    /// Its left end: the band's edge, or past the block where the block is in the way.
    let start: CGFloat
  }

  struct DateMark: Equatable {
    enum Kind { case day, month, monthAndYear, year }
    let day: Int
    let x: CGFloat
    let kind: Kind
  }

  /// Where to name two lines: over the upper one and under the lower one.
  struct NameSpots: Equatable {
    let x: CGFloat
    let over: CGFloat
    let under: CGFloat
    let firstIsOver: Bool
  }

  let size: CGSize
  let plot: CGRect
  let scale: ValueScale
  let block: CGRect
  let gridlines: [Gridline]

  /// `lines` have a value for each of the same days, the main one first. `block` is the size of the figures.
  init(_ lines: [[ValuePoint]], shown: Range<Int>, size: CGSize, block: CGSize) {
    let plot = CGRect(
      x: 0, y: Self.head, width: max(1, size.width - Self.gutter), height: max(1, size.height - Self.head - Self.foot))
    let lines = lines.map { $0[shown] }.filter { !$0.isEmpty }
    let values = lines.flatMap { $0.lazy.map(\.value) }
    var (low, high) = (values.min() ?? 0, values.max() ?? 0)
    // At least 0.2% of the value from bottom to top: a quiet month reads as quiet, and the axis never needs
    // more digits than its labels have.
    let span = max(high - low, max(abs(low), abs(high)) * 0.002, 0.05)
    let spare = (span - (high - low)) / 2
    (low, high) = (low - spare, high + spare)

    let (first, last) = (Double(lines.first?.first?.day ?? 0), Double(lines.first?.last?.day ?? 0))
    var scale = ValueScale(first: first, last: last, low: low - span * 0.05, high: high + span * 0.02)
    // The highest the line gets under the block has to be this far down, as a share of the plot.
    let edge = Self.blockStart.x + block.width + Self.clearance.width
    let under = Self.blockStart.y + block.height + Self.clearance.height
    let share = Double((under - plot.minY) / plot.height)
    let peak = Self.peak(lines, before: first + Double((edge - plot.minX) / plot.width) * (last - first))
    if let peak, share > 0, share < 1 {
      scale.high = max(scale.high, (peak - share * scale.low) / (1 - share))
    }
    let room = peak.map { scale.y($0, in: plot) - under } ?? 0
    let top = Self.blockStart.y + min(max(room.rounded(.down), 0), Self.drop)
    (self.size, self.plot, self.scale) = (size, plot, scale)
    self.block = CGRect(origin: CGPoint(x: Self.blockStart.x, y: top), size: block)

    let step = Self.step(for: span)
    let clear = top + block.height + Self.clearance.height
    gridlines = stride(from: (low / step).rounded(.up), through: (high / step).rounded(.down), by: 1).map { count in
      let y = scale.y(count * step, in: plot).rounded()
      return Gridline(value: count * step, y: y, start: y < clear ? min(edge, plot.maxX) : 0)
    }
  }

  /// The highest value at or before `day`, where a line crosses that day included.
  private static func peak(_ lines: [ArraySlice<ValuePoint>], before day: Double) -> Double? {
    var peak: Double?
    for line in lines {
      var last: ValuePoint?
      for point in line {
        guard Double(point.day) > day else {
          peak = max(peak ?? point.value, point.value)
          last = point
          continue
        }
        if let last {
          let part = (day - Double(last.day)) / Double(point.day - last.day)
          peak = max(peak ?? last.value, last.value + (point.value - last.value) * part)
        }
        break
      }
    }
    return peak
  }

  /// A round number that puts at most five gridlines over `span`.
  private static func step(for span: Double) -> Double {
    let raw = span / 4.6
    let unit = pow(10, log10(raw).rounded(.down))
    return unit * ([1, 2, 2.5, 5].first { unit * $0 >= raw } ?? 10)
  }

  func x(_ day: Int) -> CGFloat { scale.x(Double(day), in: plot) }
  func y(_ value: Double) -> CGFloat { scale.y(value, in: plot) }

  /// The day under a point `x` along the band.
  func day(at x: CGFloat) -> Double {
    scale.first + Double((x - plot.minX) / plot.width) * (scale.last - scale.first)
  }

  /// The dates to name under the line: days, weeks or months, as many as there's room for.
  var dates: [DateMark] {
    let (first, last) = (Int(scale.first), Int(scale.last))
    guard last > first else { return [] }
    let perDay = plot.width / CGFloat(last - first)
    var marks: [DateMark] = []
    func mark(_ day: Int, _ kind: DateMark.Kind) {
      let x = self.x(day)
      // Whole, and clear of today's dot.
      if x >= 30 && x <= plot.maxX - 16 { marks.append(DateMark(day: day, x: x, kind: kind)) }
    }
    if perDay * 7 >= 110 {
      let weekly = perDay < 64
      // Mondays: January 5, 1970 was one.
      for day in first...last where !weekly || (day - 4) % 7 == 0 { mark(day, .day) }
      return marks
    }
    let step = [1, 2, 3, 6, 12, 24, 60].first { perDay * 30.4 * CGFloat($0) >= 64 } ?? 120
    let start = DayNumber.parts(first)
    // Months counted from year 0, so every other month is the same ones whatever the first.
    var month = start.year * 12 + start.month - 1
    month += (step - month % step) % step
    while true {
      let day = DayNumber.of(year: month / 12, month: month % 12 + 1, day: 1)
      guard day <= last else { return marks }
      mark(day, step >= 12 ? .year : month % 12 == 0 ? .monthAndYear : .month)
      month += step
    }
  }

  /// Where the first two lines are furthest apart, clear of the block and both axes. nil for one line, or
  /// when they're too close all along.
  func nameSpots(_ lines: [[ValuePoint]], shown: Range<Int>) -> NameSpots? {
    guard lines.count > 1 else { return nil }
    let (main, other) = (lines[0], lines[1])
    let start = max(size.width * 0.4, block.maxX + 80)
    func widestGap(where fits: (Int) -> Bool) -> (index: Int, gap: CGFloat)? {
      var widest: (index: Int, gap: CGFloat)?
      for index in shown {
        let x = self.x(main[index].day)
        guard x > start, x < plot.maxX - 90 else { continue }
        let gap = abs(y(main[index].value) - y(other[index].value))
        if gap > (widest?.gap ?? 24) && fits(index) { widest = (index, gap) }
      }
      return widest
    }
    // A line often ends at its highest, right under the range picker. Its name goes beside the picker then.
    let clear = widestGap { index in
      self.x(main[index].day) < size.width - Self.picker
        || min(y(main[index].value), y(other[index].value)) > Self.head + 24
    }
    guard let widest = clear ?? widestGap(where: { _ in true }) else { return nil }
    let x = self.x(main[widest.index].day)
    let near = shown.filter { abs(self.x(main[$0].day) - x) < 60 }
    func reach(_ line: [ValuePoint]) -> (top: CGFloat, bottom: CGFloat) {
      let ys = near.map { y(line[$0].value) }
      return (ys.min() ?? 0, ys.max() ?? 0)
    }
    let firstIsOver = main[widest.index].value >= other[widest.index].value
    let (upper, lower) = (reach(firstIsOver ? main : other), reach(firstIsOver ? other : main))
    // Under the lower line, or just over it when that's where the dates are.
    let under = lower.bottom + 14
    let raised = under > plot.maxY - 10 && lower.top - upper.bottom > 34
    return NameSpots(
      x: x, over: upper.top - 14, under: raised ? lower.top - 14 : min(under, plot.maxY - 4),
      firstIsOver: firstIsOver)
  }
}
