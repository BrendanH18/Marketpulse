import Foundation

// The checks of the value line (ValueLineGeometry.swift, ValueLineWords.swift): above all, that the line never
// runs into the figures resting on it. Compiled with check_native_bridge.swift. All data here is fictional.

func checkValueLine() {
  checkDayNumbers()
  checkSpans()
  checkClearance()
  checkAxes()
  checkChanges()
  checkShownDays()
  checkTold()
}

/// A value for each day up to today, `count` in all.
private func history(_ count: Int, _ value: (Int) -> Double) -> [ValuePoint] {
  let today = DayNumber.of(year: 2026, month: 12, day: 22)
  return (0..<count).map { ValuePoint(date: DayNumber.text(today - count + 1 + $0), value: value($0))! }
}

private func checkDayNumbers() {
  precondition(DayNumber.of("1970-01-01") == 0 && DayNumber.of("2026-12-22") == 20_809)
  precondition(DayNumber.of("2026-02-29") == nil && DayNumber.of("yesterday") == nil)
  for number in stride(from: -40_000, through: 40_000, by: 13) {
    let text = DayNumber.text(number)
    precondition(DayNumber.of(text) == number, text)
  }
  for text in ["2000-02-29", "2023-12-31", "2024-01-01", "2024-02-29", "2024-03-01"] {
    precondition(DayNumber.of(text).map(DayNumber.text) == text)
    precondition(
      DayNumber.of(text)! + 1
        == LedgerDate.calendar.date(byAdding: .day, value: 1, to: LedgerDate.date(text)!)
        .flatMap { DayNumber.of(LedgerDate.string($0)) }, text)
  }
}

private func checkSpans() {
  let points = history(400) { Double($0) }
  let today = points.last!.day
  let year = ValueSpan(points, days: 365, today: today)
  precondition(year.shown == 34..<400 && year.covered && year.recent && year.isLine)
  let all = ValueSpan(points, days: 0, today: today)
  precondition(all.shown == 0..<400 && !all.covered && all.period(points) == "since \(shownDay("2025-11-18"))")
  precondition(ValueSpan(points, days: 30, today: today).period(points) == "over 1 month")
  precondition(ValueSpan(points, days: 180, today: today).period(points) == "over 6 months")
  precondition(ValueSpan(points, days: 365, today: today).period(points) == "over 1 year")
  // The app hasn't run for ten days, then since before the range began.
  let late = ValueSpan(points, days: 30, today: today + 10)
  precondition(!late.recent && late.period(points).hasPrefix("from ") && late.shown.count == 21)
  precondition(ValueSpan(points, days: 30, today: today + 60).shown.isEmpty)
  precondition(!ValueSpan(Array(points.prefix(1)), days: 0, today: today).isLine)
  // It starts inside the range.
  let young = Array(points.suffix(40))
  precondition(ValueSpan(young, days: 90, today: today).period(young).hasPrefix("since "))

  // The nearest saved day, over a gap, and never one outside the range.
  let gap = [points[0], points[1], points[11], points[12]]
  let span = ValueSpan(gap, days: 0, today: today)
  let start = Double(points[0].day)
  for (day, index) in [(-5.0, 0), (0.4, 0), (0.6, 1), (5.9, 1), (6.1, 2), (11.4, 2), (40, 3)] {
    precondition(span.nearest(to: start + day, in: gap) == index, "\(day)")
  }
  precondition(year.nearest(to: start, in: points) == 34)
  precondition(ValueSpan([], days: 30, today: today).nearest(to: start, in: []) == nil)
}

/// How close the line comes to the block of figures, on any range of any history at any width.
private func checkClearance() {
  var noise: UInt64 = 7
  func random() -> Double {
    noise = noise &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Double(noise >> 40) / Double(1 << 24) - 0.5
  }
  var walk = 50_000.0
  let shapes: [(String, (Int, Int) -> Double)] = [
    (
      "walk",
      { _, _ in
        walk = max(walk * (1 + random() * 0.03), 100)
        return walk
      }
    ),
    ("equal", { _, _ in 12_345.67 }), ("zero", { _, _ in 0 }), ("rising", { day, _ in 1_000 + 40 * Double(day) }),
    ("falling", { day, count in 90_000 - 80_000 * Double(day) / Double(count) }),
    ("a peak at the start", { day, _ in day == 0 ? 100_000 : 40_000 + Double(day % 7) }),
    ("a peak in the middle", { day, count in day == count / 2 ? 100_000 : 40_000 }),
    ("a deposit", { day, count in day < count * 2 / 5 ? 2_000 : 85_000 }),
    ("in debt", { day, count in -80_000 + 90_000 * Double(day) / Double(count) }),
    ("deeper in debt", { day, count in -1_000 - 90_000 * Double(day) / Double(count) }),
    ("cents", { day, _ in 0.01 * Double(day % 3) }), ("millions", { day, _ in 4_000_000 + 900 * sin(Double(day)) }),
  ]
  // As narrow and as wide as the figures get, with their notes on one line or on two.
  let blocks = [(180.0, 87.0), (262, 106), (420, 95), (520, 114)].map { CGSize(width: $0, height: $1) }
  for (name, shape) in shapes {
    for count in [1, 2, 30, 400, 1_825] {
      let points = history(count) { shape($0, count) }
      let second = points.map { ValuePoint(date: $0.date, value: $0.value * 0.7 + 500)! }
      for days in [30, 90, 180, 365, 0] where days == 0 || days / 2 < count {
        let shown = ValueSpan(points, days: days, today: points.last!.day).shown
        for width in stride(from: 560.0, through: 1_240, by: 85) {
          for (index, block) in blocks.enumerated() {
            let lines = index % 2 == 0 ? [points] : [points, second]
            check(
              lines, shown, CGSize(width: width, height: 350), block, "\(name), \(count) values, \(days) days, \(width)"
            )
          }
        }
      }
    }
  }
  // Nothing in the range at all.
  _ = ValueLineGeometry([[]], shown: 0..<0, size: CGSize(width: 900, height: 120), block: blocks[0])
}

private func check(_ lines: [[ValuePoint]], _ shown: Range<Int>, _ size: CGSize, _ block: CGSize, _ name: String) {
  let geometry = ValueLineGeometry(lines, shown: shown, size: size, block: block)
  let figures = geometry.block
  precondition(figures.minX == 28 && (12...42).contains(figures.minY) && figures.size == block, name)
  precondition(geometry.scale.low < geometry.scale.high, name)
  let start = geometry.x(lines[0][shown.lowerBound].day)
  precondition(abs(start - (shown.count > 1 ? 0 : geometry.plot.maxX)) < 0.01, name)
  precondition(abs(geometry.x(lines[0][shown.upperBound - 1].day) - geometry.plot.maxX) < 0.01, name)
  for line in lines {
    var last: CGPoint?
    for point in line[shown] {
      let place = CGPoint(x: geometry.x(point.day), y: geometry.y(point.value))
      precondition(place.y >= geometry.plot.minY - 0.01 && place.y <= geometry.plot.maxY + 0.01, name)
      if shown.count > 1 {
        let near = distance(from: last ?? place, to: place, figures)
        precondition(near >= 14, "\(name): \(near) points from the figures")
      }
      last = place
    }
  }
}

/// Between a segment and a rectangle, or 0 when they touch.
private func distance(from a: CGPoint, to b: CGPoint, _ box: CGRect) -> CGFloat {
  func outside(_ part: CGFloat) -> CGFloat {
    let (x, y) = (a.x + (b.x - a.x) * part, a.y + (b.y - a.y) * part)
    let (dx, dy) = (max(box.minX - x, 0, x - box.maxX), max(box.minY - y, 0, y - box.maxY))
    return (dx * dx + dy * dy).squareRoot()
  }
  // The distance to a box has one low along a segment: close in on it.
  var (low, high): (CGFloat, CGFloat) = (0, 1)
  let flat = max(a.y, b.y) < box.minY || min(a.y, b.y) > box.maxY + 60 || min(a.x, b.x) > box.maxX + 60
  for _ in 0..<(flat ? 0 : 24) {
    let (left, right) = (low + (high - low) / 3, high - (high - low) / 3)
    if outside(left) < outside(right) { high = right } else { low = left }
  }
  return min(outside(0), outside(1), outside(low))
}

private func checkAxes() {
  let size = CGSize(width: 970, height: 350)
  let block = CGSize(width: 262, height: 106)
  for count in [2, 5, 12, 31, 90, 200, 397, 1_100, 1_825, 9_000] {
    let points = history(count) { 80_000 + 3_000 * sin(Double($0) / 40) + 2 * Double($0) }
    for width in [560.0, 970, 1_240] {
      let geometry = ValueLineGeometry(
        [points], shown: 0..<count, size: CGSize(width: width, height: 350), block: block)
      let dates = geometry.dates
      for (one, next) in zip(dates, dates.dropFirst()) {
        precondition(next.x - one.x >= 55, "Dates \(next.x - one.x) apart for \(count) days at \(width)")
      }
      precondition(count < 12 || dates.count > 1, "\(count) days at \(width): \(dates.count) dates")
      precondition(dates.allSatisfy { $0.x >= 0 && $0.x <= geometry.plot.maxX - 16 })
    }
  }
  let points = history(397) { 84_000 + 25 * Double($0) }
  let year = ValueLineGeometry([points], shown: 10..<397, size: size, block: block)
  precondition(year.dates.map { DayNumber.parts($0.day).day }.allSatisfy { $0 == 1 })
  let named = year.dates.filter { $0.kind == .monthAndYear }.map { DayNumber.text($0.day) }
  precondition(named == ["2026-01-01"], "\(named)")
  // A month that starts at the very edge has its name too.
  let first = points.lastIndex { $0.date.hasSuffix("-07-01") }!
  let half = ValueLineGeometry([points], shown: (first - 2)..<397, size: size, block: block)
  precondition(half.dates.first?.day == points[first].day, "\(half.dates)")

  for (low, high) in [(84_000.0, 96_000.0), (0, 1), (-5_000, 7_000), (1_234_567, 1_234_999), (99.5, 99.5), (0, 0)] {
    let line = history(60) { $0 % 2 == 0 ? low : high }
    let geometry = ValueLineGeometry([line], shown: 0..<60, size: size, block: block)
    let labels = Format.axis(geometry.gridlines.map(\.value))
    precondition((1...6).contains(labels.count) && Set(labels).count == labels.count, "\(low) to \(high): \(labels)")
    // The ones behind the figures start after them.
    for line in geometry.gridlines where line.start == 0 { precondition(line.y >= geometry.block.maxY + 16) }
    let edges = (geometry.plot.minY - 1)...(geometry.plot.maxY + 1)
    precondition(geometry.gridlines.allSatisfy { edges.contains($0.y) }, "\(low) to \(high): \(geometry)")
  }
  // Every label in a unit has the decimals that one of them needs.
  precondition(Format.axis([95_000, 1_250_000, -5_000, 0]) == ["95K", "1.25M", "-5K", "0"])
  precondition(Format.axis([10_750, 10_500, 10_250]) == ["10.75K", "10.50K", "10.25K"])
  precondition(Format.axis([0, 750_000, 1_000_000, 1_500_000]) == ["0", "750K", "1.0M", "1.5M"])
  precondition(Format.axis([]).isEmpty && Format.axis(10_500) == "10.5K")

  // Two lines are named where they're furthest apart, the upper one over it.
  let money = points.map { ValuePoint(date: $0.date, value: 70_000)! }
  let spots = ValueLineGeometry([points, money], shown: 0..<397, size: size, block: block)
  precondition(spots.nameSpots([points, money], shown: 0..<397).map { $0.firstIsOver && $0.over < $0.under } == true)
  // One along the bottom has its name over it, clear of the dates.
  let little = points.map { ValuePoint(date: $0.date, value: 1_000)! }
  let low = ValueLineGeometry([points, little], shown: 0..<397, size: size, block: block)
  let under = low.nameSpots([points, little], shown: 0..<397)!.under
  precondition(under < low.y(1_000) && under < low.plot.maxY - 10, "\(under) in \(low.plot)")
  // One that stays at its highest has its name left of the range picker, not under it.
  let rising = points.enumerated().map { ValuePoint(date: $1.date, value: min(60_000 + 200 * Double($0), 99_000))! }
  let wide = CGSize(width: 1232, height: 350)
  let high = ValueLineGeometry([rising, money], shown: 0..<397, size: wide, block: block)
  precondition(high.y(rising[396].value) < ValueLineGeometry.head + 24)
  precondition(high.nameSpots([rising, money], shown: 0..<397)!.x < wide.width - ValueLineGeometry.picker)
  precondition(spots.nameSpots([points, points], shown: 0..<397) == nil)
  precondition(spots.nameSpots([points], shown: 0..<397) == nil)
}

private func checkChanges() {
  func change(_ start: Double, _ end: Double, _ added: Double?) -> String {
    let change = ValueChange(from: start, to: end, added: added, period: "over 1 year", currency: "CAD")
    return change.amount + " " + change.period
  }
  // Money added counts once it's over 0.5% of the starting value; then there's no percentage.
  precondition(change(80_000, 88_000, 0) == "Up CA$8,000.00 (10.00%) over 1 year")
  precondition(change(80_000, 88_000, 400) == "Up CA$8,000.00 (10.00%) over 1 year")
  precondition(change(80_000, 88_000, 5_000) == "Up CA$8,000.00 over 1 year, with CA$5,000 added")
  precondition(change(80_000, 72_000, -5_000) == "Down CA$8,000.00 over 1 year, with CA$5,000 taken out")
  precondition(change(0, 500, 500) == "Up CA$500.00 over 1 year, with CA$500 added")
  precondition(change(0, 500, 0) == "Up CA$500.00 over 1 year")
  precondition(change(80_000, 88_000, nil) == "Up CA$8,000.00 over 1 year")
  // A share of a debt says nothing.
  precondition(change(-1_000, -500, 0) == "Up CA$500.00 over 1 year")
  precondition(change(80_000, 80_000.004, 0) == "No change over 1 year")
  func today(_ amount: Double?, _ percent: Double?, privacy: Bool = false) -> ValueChange {
    ValueChange(amount, percent: percent, period: "today", currency: "CAD", privacy: privacy)
  }
  precondition(today(-218.32, -0.2331).amount == "Down CA$218.32 (0.23%)" && today(-218.32, -0.2331).direction == -1)
  precondition(today(-218.32, -0.2331, privacy: true).amount == "Down 0.23%")
  precondition(today(268.55, nil, privacy: true).amount == "Up \(Format.mask)")
  precondition(today(nil, nil).amount == "—" && today(nil, nil).direction == 0)
  let deposit = ValueChange(from: 1_000, to: 2_000, added: 990, period: "today", currency: "CAD")
  precondition(deposit.moved && !today(1, 1).moved)
  // Money may be all of it: no colour says the markets made it.
  let unknown = ValueChange(from: 1_000, to: 2_000, added: nil, period: "today", currency: "CAD")
  precondition(unknown.moved && unknown.direction == 1)
}

private func checkShownDays() {
  var now = LedgerDate.date("2026-12-22")!
  let days = ShownDays(locale: Locale(identifier: "en_CA"), now: { now })
  precondition(days.text("2026-12-11") == "Dec 11" && days.text("2025-12-11") == "Dec 11, 2025")
  precondition(days.text("2027-01-02") == "Jan 2, 2027" && days.text("soon") == "soon")
  // On New Year's Day, last year's get their year.
  now = LedgerDate.date("2027-01-01")!
  precondition(days.text("2026-12-11") == "Dec 11, 2026" && days.text("2027-01-02") == "Jan 2")
  let french = Locale(identifier: "fr_CA")
  precondition(ShownDays(locale: french, now: { now }).text("2026-12-11") == "11 déc. 2026")
  precondition(LedgerDate.full("2026-09-22", locale: Locale(identifier: "en_CA")) == "Tuesday, September 22, 2026")
  precondition(LedgerDate.full("2026-09-22", locale: french) == "Mardi 22 septembre 2026")
}

private func checkTold() {
  func entry(_ date: String, _ type: String, _ symbol: String, _ quantity: Double, _ price: Double, _ amount: Double)
    -> DesktopTransaction
  {
    DesktopTransaction(
      id: 1, accountId: 1, date: date, type: type, symbol: symbol, quantity: quantity, price: price, amount: amount,
      fees: 0, currency: "CAD", note: "", ratio: 2, fxRate: nil, value: amount, direction: 1, targetAccount: "",
      targetAccountId: nil, nextBookCurrency: nil, revision: nil)
  }
  let days = [
    entry("2025-11-03", "SPLIT", "XEQT.TO", 0, 0, 0), entry("2025-11-02", "DIVIDEND", "XEQT.TO", 0, 0, 12.34),
    entry("2025-11-02", "DEPOSIT", "", 0, 0, 500), entry("2025-11-01", "BUY", "XEQT.TO", 10.5, 35.1, 0),
  ].byDay(from: "", through: "9999")
  precondition(
    days.map { [$0].told } == [
      "\(shownDay("2025-11-01")): bought 10.5 XEQT.TO at CA$35.10", "\(shownDay("2025-11-02")): 2 transactions",
      "\(shownDay("2025-11-03")): XEQT.TO split 2 for 1",
    ], "\(days.map { [$0].told ?? "" })")
  // A weekend's entries are all in Monday's value.
  precondition(days.told == "\(shownDay("2025-11-03")): 4 transactions" && [LedgerDay]().told == nil)
  precondition(days[1].entries.map(\.told) == ["CA$12.34 dividend from XEQT.TO", "deposited CA$500.00"])
  // A small quantity and a small price never read as none.
  let coins = [
    entry("2025-11-04", "BUY", "BTC-CAD", 0.00004, 130_000, 0), entry("2025-11-04", "BUY", "SHIB-CAD", 5e6, 1.83e-5, 0),
  ]
  precondition(
    coins.map(\.told) == ["bought 0.00004 BTC-CAD at CA$130,000.00", "bought 5,000,000 SHIB-CAD at CA$0.0000183"])
}
