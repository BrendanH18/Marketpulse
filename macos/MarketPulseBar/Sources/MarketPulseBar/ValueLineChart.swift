import Accessibility
import SwiftUI

// The value line (docs/design.md, "The figure on the line"): a line over time that runs from the window's
// edge to a dot at its last day, with the page's one large figure resting on it. Pointing at a day, or
// moving to it with the arrow keys, turns the figure into that day. Overview and Performance use it:
//
//   ValueLineChart(
//     [ValueLineSeries(name: String(localized: "Net worth"), color: Studio.gain, points: points)],
//     span: ValueSpan(points, days: draft.days, today: today),
//     range: $draft.days,
//     pointer: draft.pointer,
//     recorded: draft.recorded(payload.activity, ledger: ledgerVersion),
//     summary: Spoken.history(points[span.shown], change: change, base: base)
//   ) { index in
//     // What the figures say at rest (nil), or for the first line's point at `index`.
//     ValueLineText(caption: …, figure: …, notes: [.init(lead: "Up $5.00", tint: Studio.gain, rest: "today")])
//   }
//
// Give it to a `LedgerPage` as its `line`, so that it reaches the page's edges. Every line has a value for the
// same days (one that doesn't isn't drawn); the first is the one that's pointed at, and with two, each gets
// its name. Without points there's no line and no range picker, only the figures over the rule (privacy
// mode, an empty portfolio).
//
// ValueLineGeometry.swift works out the places, once per range, size or history. Moving the pointer redraws
// only the views here that observe `ValueLinePointer`: the fade, the dots with the day's label, and the
// figures.

struct ValueLineSeries: Identifiable {
  /// Already in the user's language.
  let name: String
  let color: Color
  /// The whole history, oldest first: changing the range zooms over it.
  let points: [ValuePoint]
  var id: String { name }
}

/// What the figures on the line say, already in the user's language.
struct ValueLineText {
  struct Note: Identifiable {
    /// "Up $9,141.64 (10.84%)", set apart by weight and colour. May be empty.
    var lead = ""
    var tint = Studio.text
    /// "over 6 months".
    let rest: String
    var id: String { lead + rest }
    var text: String { [lead, rest].filter { !$0.isEmpty }.joined(separator: " ") }
  }

  let caption: String
  let figure: String
  /// Side by side when there's room, else one under the other. Two at most.
  let notes: [Note]
}

/// The day pointed at, with the pointer or the keyboard. It publishes only when the day changes.
final class ValueLinePointer: ObservableObject {
  /// Its place in the first line's points, or nil at rest.
  @Published private(set) var index: Int?

  func point(at index: Int?) {
    if index != self.index { self.index = index }
  }

  /// nil too while a range that no longer holds the day is on its way in.
  func index(in span: ValueSpan) -> Int? { index.flatMap { span.shown.contains($0) ? $0 : nil } }
}

struct ValueLineChart: View {
  private let series: [ValueLineSeries]
  private let span: ValueSpan
  @HeldBinding private var range: Int
  private let pointer: ValueLinePointer
  private let recorded: [LedgerDay]
  private let summary: String
  private let help: String
  private let text: (Int?) -> ValueLineText
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    _ series: [ValueLineSeries], span: ValueSpan, range: Binding<Int>, pointer: ValueLinePointer,
    recorded: [LedgerDay] = [], summary: String = "", help: String = "",
    text: @escaping (Int?) -> ValueLineText
  ) {
    // Each day pointed at is one place in all of them.
    self.series = series.filter { $0.points.count == series.first?.points.count }
    self.span = span
    _range = HeldBinding(range)
    self.pointer = pointer
    self.recorded = recorded
    self.summary = summary
    self.help = help
    self.text = text
  }

  private var points: [ValuePoint] { series.first?.points ?? [] }
  /// A history that can draw a line on some range keeps the band's height on all of them.
  private var hasLine: Bool { points.count > 1 }

  var body: some View {
    let room = FigureRoom(samples.map(text), line: hasLine)
    GeometryReader { proxy in
      content(size: proxy.size, figures: room.figures(in: proxy.size.width))
    }
    .frame(height: hasLine ? 350 : room.height)
    // Behind the rest: a history of one day is a dot on this rule.
    .background(alignment: .bottom) { Hairline(color: Studio.line) }
    .overlay(alignment: .topTrailing) {
      if hasLine { ranges.padding(.top, 10).padding(.trailing, Studio.margin) }
    }
    // Another range, or a day gained or lost, moves the line under a pointer that hasn't moved.
    .onChange(of: [range, points.count, points.first?.day ?? 0, points.last?.day ?? 0]) { _, _ in
      pointer.point(at: nil)
    }
  }

  private var ranges: some View {
    Picker("History range", selection: $range) {
      Text("1M").tag(30)
      Text("3M").tag(90)
      Text("6M").tag(180)
      Text("1Y").tag(365)
      Text("All").tag(0)
    }.pickerStyle(.segmented).labelsHidden().fixedSize()
  }

  private func content(size: CGSize, figures: FigureLayout) -> some View {
    let geometry = ValueLineGeometry(series.map(\.points), shown: span.shown, size: size, block: figures.size)
    let dates = DateLabel.all(geometry)
    let days = marked(geometry)
    return ZStack(alignment: .topLeading) {
      if span.isLine {
        ValueLineAxes(geometry: geometry, dates: dates)
          .id(range).transition(.opacity)
        ValueLineTicks(geometry: geometry, days: days).id("ticks \(range)").transition(.opacity)
        ValueLineFade(pointer: pointer, span: span, x: { geometry.x(points[$0].day) }) {
          ValueLineStrokes(series: series, geometry: geometry)
        }
        if let spots = geometry.nameSpots(series.map(\.points), shown: span.shown) { names(spots) }
      }
      ValueLineDots(
        series: series, span: span, geometry: geometry, dates: dates, days: days, pointer: pointer)
      ValueLineFigures(
        layout: figures, rest: text(nil), text: text, days: days, series: series, span: span,
        summary: summary, help: help, pointer: pointer, move: move
      )
      .offset(x: geometry.block.minX, y: geometry.block.minY)
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: range)
    .contentShape(Rectangle())
    .onContinuousHover { phase in
      guard span.isLine, case .active(let at) = phase, !overRanges(at, in: size) else {
        return pointer.point(at: nil)
      }
      pointer.point(at: span.nearest(to: geometry.day(at: at.x), in: points))
    }
    // One stop for the keyboard, with its ring around the figures.
    .contentShape(.focusEffect, FocusRing(around: geometry.block.insetBy(dx: -10, dy: -6)))
    .focusable(span.isLine, interactions: .edit)
    .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end, .escape], phases: [.down, .repeat], action: press)
    .contextMenu {
      let figure = text(nil).figure
      if figure != Format.mask {
        Button("Copy \(figure)") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(figure, forType: .string)
        }
      }
    }
  }

  /// The range picker lies over the band's corner, and going to it isn't pointing at a day.
  private func overRanges(_ at: CGPoint, in size: CGSize) -> Bool {
    at.y < ValueLineGeometry.head - 6 && at.x > size.width - 260
  }

  private func press(_ press: KeyPress) -> KeyPress.Result {
    let week = press.modifiers.contains(.shift)
    switch press.key {
    case .leftArrow: move(week ? -7 : -1)
    case .rightArrow: move(week ? 7 : 1)
    case .home: pointer.point(at: span.shown.first)
    case .end: pointer.point(at: span.shown.last)
    default:
      guard pointer.index != nil else { return .ignored }
      pointer.point(at: nil)
    }
    return .handled
  }

  /// To the next saved value, or the one about a week away.
  private func move(_ days: Int) {
    guard let last = span.shown.last else { return }
    let from = pointer.index(in: span) ?? last
    let next = from + days.signum()
    guard span.shown.contains(next) else { return pointer.point(at: from) }
    let far = span.nearest(to: Double(points[from].day + days), in: points) ?? next
    pointer.point(at: days > 0 ? max(next, far) : min(next, far))
  }

  private func names(_ spots: ValueLineGeometry.NameSpots) -> some View {
    ForEach(Array(series.prefix(2).enumerated()), id: \.offset) { index, line in
      Text(verbatim: line.name).font(Studio.detail.weight(.medium)).foregroundStyle(line.color)
        .padding(.horizontal, 3).background(Studio.background)
        .position(x: spots.x, y: (index == 0) == spots.firstIsOver ? spots.over : spots.under)
        .accessibilityHidden(true)
    }
  }

  /// The days whose figures are likely the longest, to keep room for: the figures stay put while the pointer
  /// moves, and the line stays clear of all of them.
  private var samples: [Int?] {
    let shown = span.shown
    guard span.isLine else { return [nil] }
    func value(_ index: Int) -> Double { points[index].value }
    func change(_ index: Int) -> Double { value(index) - value(index - 1) }
    var days: [Int?] = [nil, shown.min { value($0) < value($1) }, shown.max { value($0) < value($1) }]
    days.append(shown.dropFirst().min { change($0) < change($1) })
    days.append(shown.dropFirst().max { change($0) < change($1) })
    for index in stride(from: shown.lowerBound + 1, to: shown.upperBound, by: max(1, shown.count / 6)) {
      days.append(index)
    }
    return days
  }

  /// The days with something recorded in the range, each at the first saved value that includes it.
  private func marked(_ geometry: ValueLineGeometry) -> [MarkedDay] {
    guard span.isLine else { return [] }
    let days = recorded.compactMap { day in DayNumber.of(day.date).map { (number: $0, day: day) } }
    let first = days.firstPosition { $0.number >= points[span.shown.lowerBound].day }
    return days[first...].compactMap { number, day in
      let index = points.firstPosition { $0.day >= number }
      return index < points.count ? MarkedDay(index: index, x: geometry.x(number), day: day) : nil
    }
  }
}

/// A day with entries, on the rule under the line.
private struct MarkedDay {
  /// The point that names it when it's pointed at.
  let index: Int
  let x: CGFloat
  let day: LedgerDay
}

extension [MarkedDay] {
  /// What was recorded on the day pointed at: "Sep 22: bought 10 VFV.TO at $132.96".
  fileprivate func told(at index: Int) -> String? {
    self[firstPosition { $0.index >= index }...].prefix { $0.index == index }.map(\.day).told
  }
}

// MARK: - The figures

/// How the figures are set in a band of some width, and the room they keep.
private struct FigureLayout {
  let narrow: Bool
  /// One note under the other.
  let stacked: Bool
  let size: CGSize

  static let captionHeight: CGFloat = 18
  static let noteHeight: CGFloat = 19
  static let noteGap: CGFloat = 18
  static func figureHeight(narrow: Bool) -> CGFloat { narrow ? 50 : 58 }

  var figureHeight: CGFloat { Self.figureHeight(narrow: narrow) }
  var font: Font { narrow ? Studio.figureNarrow : Studio.figure }
}

/// The widest that some figures get, measured once for every size of the window.
private struct FigureRoom {
  private var wide: CGFloat = 0
  private var narrow: CGFloat = 0
  private var stacked: CGFloat = 0
  private var oneLine: CGFloat = 0
  private var notes = 0
  /// There's a line to leave room to.
  private let line: Bool

  init(_ texts: [ValueLineText], line: Bool) {
    self.line = line
    for text in texts {
      wide = max(wide, Studio.width(of: text.figure, size: 52, weight: .semibold))
      narrow = max(narrow, Studio.width(of: text.figure, size: 44, weight: .semibold))
      let widths = text.notes.map {
        Studio.width(of: $0.lead, size: 13, weight: .medium) + 4 + Studio.width(of: $0.rest, size: 13)
      }
      stacked = max(stacked, widths.max() ?? 0, Studio.width(of: text.caption, size: 13))
      oneLine = max(oneLine, widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * FigureLayout.noteGap)
      notes = max(notes, text.notes.count)
    }
  }

  /// The band's height without a line in it.
  var height: CGFloat {
    ValueLineGeometry.blockStart.y + size(narrow: false, stacked: false, width: .infinity).height + 24
  }

  func figures(in width: CGFloat) -> FigureLayout {
    let small = width < Studio.twoColumns
    // Beside each other only when they leave the line about half of the width to itself.
    let below = notes > 1 && line && (small || max(oneLine, wide) > width * 0.52)
    return FigureLayout(narrow: small, stacked: below, size: size(narrow: small, stacked: below, width: width))
  }

  private func size(narrow small: Bool, stacked below: Bool, width: CGFloat) -> CGSize {
    // A few points over: the labels that weren't measured can be a letter wider.
    let natural = max(small ? narrow : wide, below ? stacked : oneLine, stacked) + 8
    let lines = below ? notes : min(notes, 1)
    return CGSize(
      width: max(1, min(natural, width - 2 * Studio.margin)),
      height: FigureLayout.captionHeight + FigureLayout.figureHeight(narrow: small)
        + CGFloat(lines) * FigureLayout.noteHeight)
  }
}

/// The caption, the figure and the notes. The chart's one stop for the keyboard and for VoiceOver.
private struct ValueLineFigures: View {
  // A new chart supplies a new set of series. Moving the pointer only reevaluates this view's body.
  let audio = AudioRevision()
  let layout: FigureLayout
  let rest: ValueLineText
  let text: (Int?) -> ValueLineText
  let days: [MarkedDay]
  let series: [ValueLineSeries]
  let span: ValueSpan
  let summary: String
  let help: String
  @ObservedObject var pointer: ValueLinePointer
  let move: (Int) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var points: [ValuePoint] { series.first?.points ?? [] }

  var body: some View {
    let index = pointer.index(in: span)
    let shown = index.map(text) ?? rest
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: shown.caption).foregroundStyle(Studio.muted).frame(height: FigureLayout.captionHeight)
      Text(verbatim: shown.figure).font(layout.font).minimumScaleFactor(0.5)
        .contentTransition(.numericText())
        // Only for a new value: the digits never roll while a day is pointed at, or after.
        .animation(reduceMotion || index != nil ? nil : .easeOut(duration: 0.2), value: rest.figure)
        .frame(height: layout.figureHeight)
        .padding(.leading, -2)  // the "$" has a margin of its own at this size
      if layout.stacked {
        ForEach(shown.notes) { note($0) }
      } else {
        HStack(spacing: FigureLayout.noteGap) { ForEach(shown.notes) { note($0) } }
      }
    }
    .font(Studio.body).monospacedDigit().lineLimit(1)
    .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    // The range's animation moves the figures as a whole, never the text inside.
    .transaction { if index != nil { $0.animation = nil } }
    .modifier(
      SpokenLine(
        name: rest.caption, value: spoken(shown, at: index),
        place: Double((index ?? span.shown.upperBound - 1) - span.shown.lowerBound)
          / Double(max(1, span.shown.count - 1)),
        line: span.isLine
          ? ValueLineAudio(title: rest.caption, summary: summary, series: series, shown: span.shown, revision: audio)
          : nil,
        move: move)
    )
    .help(help)
  }

  private func note(_ note: ValueLineText.Note) -> some View {
    HStack(spacing: 4) {
      if !note.lead.isEmpty { Text(verbatim: note.lead).fontWeight(.medium).foregroundStyle(note.tint) }
      Text(verbatim: note.rest).foregroundStyle(Studio.muted)
    }
    .minimumScaleFactor(0.8).frame(height: FigureLayout.noteHeight)
  }

  private func spoken(_ text: ValueLineText, at index: Int?) -> String {
    let day = index.map { _ in text.caption }
    let recorded = index.flatMap(days.told)
    return ([day, text.figure] + text.notes.map(\.text) + [recorded]).compactMap { $0 }.joined(separator: ", ")
  }
}

/// The focus ring's place in the band.
private struct FocusRing: Shape {
  let frame: CGRect
  init(around frame: CGRect) { self.frame = frame }
  func path(in rect: CGRect) -> Path { Path(roundedRect: frame, cornerRadius: 8) }
}

/// The figures as VoiceOver has them. Where there's a line they're a slider over its days, which VoiceOver
/// knows how to move, and it can play the line.
private struct SpokenLine: ViewModifier {
  let name: String
  let value: String
  /// From 0 at the range's first day to 1 at its last.
  let place: Double
  let line: ValueLineAudio?
  let move: (Int) -> Void

  func body(content: Content) -> some View {
    if let line {
      content.accessibilityRepresentation {
        Slider(value: .constant(place)) { Text(verbatim: name) }
          .accessibilityValue(Text(verbatim: value))
          .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
          .accessibilityChartDescriptor(line)
      }
    } else {
      content.accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(Text(verbatim: name)).accessibilityValue(Text(verbatim: value))
    }
  }
}

/// The descriptor already filled with this chart's data, including all the contribution dates.
private final class AudioRevision {
  weak var descriptor: AXChartDescriptor?
}

/// The line as VoiceOver's audio graph.
private struct ValueLineAudio: AXChartDescriptorRepresentable {
  let title: String
  let summary: String
  let series: [ValueLineSeries]
  let shown: Range<Int>
  let revision: AudioRevision

  func makeChartDescriptor() -> AXChartDescriptor {
    let lines = series.map { (name: $0.name, points: $0.points[shown]) }
    let days = lines.first?.points.map(\.day) ?? []
    let values = lines.flatMap { $0.points.map(\.value) }
    let descriptor = AXChartDescriptor(
      title: title, summary: summary,
      xAxis: AXNumericDataAxisDescriptor(
        title: String(localized: "Date"), range: Double(days.first ?? 0)...Double(days.last ?? 0),
        gridlinePositions: []
      ) { shownDay(DayNumber.text(Int($0))) },
      yAxis: AXNumericDataAxisDescriptor(
        title: title, range: (values.min() ?? 0)...(values.max() ?? 0), gridlinePositions: []
      ) { Format.axis($0) },
      additionalAxes: [],
      series: lines.map { name, points in
        AXDataSeriesDescriptor(
          name: name, isContinuous: true, dataPoints: points.map { AXDataPoint(x: Double($0.day), y: $0.value) })
      })
    revision.descriptor = descriptor
    return descriptor
  }

  /// It's asked with every day pointed at, and only another range or history changes the graph.
  func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
    guard revision.descriptor !== descriptor else { return }
    let new = makeChartDescriptor()
    (descriptor.xAxis, descriptor.yAxis, descriptor.series) = (new.xAxis, new.yAxis, new.series)
    descriptor.summary = new.summary
    revision.descriptor = descriptor
  }
}

// MARK: - The line

/// A line through its points, or the dot at its last one, on a scale that can glide to another one.
private struct ValueLineShape: Shape {
  let points: [ValuePoint]
  let plot: CGRect
  var scale: ValueScale
  /// The dot's radius.
  var dot: CGFloat?

  var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
    get { AnimatablePair(AnimatablePair(scale.first, scale.last), AnimatablePair(scale.low, scale.high)) }
    set {
      scale = ValueScale(
        first: newValue.first.first, last: newValue.first.second, low: newValue.second.first,
        high: newValue.second.second)
    }
  }

  func path(in rect: CGRect) -> Path {
    if let dot {
      return points.last.map(place).map {
        Path(ellipseIn: CGRect(x: $0.x - dot, y: $0.y - dot, width: 2 * dot, height: 2 * dot))
      } ?? Path()
    }
    var path = Path()
    for point in points[points.firstPosition { Double($0.day) >= scale.first }...] {
      if path.isEmpty { path.move(to: place(point)) } else { path.addLine(to: place(point)) }
      if Double(point.day) >= scale.last { break }
    }
    return path
  }

  private func place(_ point: ValuePoint) -> CGPoint {
    CGPoint(x: scale.x(Double(point.day), in: plot), y: scale.y(point.value, in: plot))
  }
}

private struct ValueLineStrokes: View {
  let series: [ValueLineSeries]
  let geometry: ValueLineGeometry

  var body: some View {
    ZStack {
      // The first line is on top.
      ForEach(Array(series.enumerated()).reversed(), id: \.offset) { index, line in
        ValueLineShape(points: line.points, plot: geometry.plot, scale: geometry.scale)
          .stroke(line.color, style: StrokeStyle(lineWidth: index == 0 ? 2.25 : 1.5, lineCap: .round, lineJoin: .round))
      }
    }
    .clipped().accessibilityHidden(true)
  }
}

/// How large the dots are: the first line's, then the others'.
private let dotRadius: (CGFloat, CGFloat) = (5, 3.5)

/// The line, pale after the day that's pointed at. It moves a mask over the line and leaves the line alone.
private struct ValueLineFade<Line: View>: View {
  @ObservedObject var pointer: ValueLinePointer
  let span: ValueSpan
  let x: (Int) -> CGFloat
  @ViewBuilder let line: Line

  var body: some View {
    let end = pointer.index(in: span).map(x)
    line.opacity(end == nil ? 1 : 0.22)
    if let end {
      line.mask(alignment: .leading) { Rectangle().frame(width: max(0, end)) }
    }
  }
}

/// Today's dot, or the day pointed at: its dots, a line down to the rule, and what was recorded.
private struct ValueLineDots: View {
  let series: [ValueLineSeries]
  let span: ValueSpan
  let geometry: ValueLineGeometry
  let dates: [DateLabel]
  let days: [MarkedDay]
  @ObservedObject var pointer: ValueLinePointer

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let index = pointer.index(in: span), let main = series.first?.points[index] {
        let x = geometry.x(main.day)
        let bottom = geometry.size.height - 24
        let top = geometry.y(main.value) + 9
        Rectangle().fill(Studio.rule).frame(width: 1, height: max(0, bottom - top))
          .position(x: x, y: (top + bottom) / 2)
        label(days.told(at: index) ?? shownDay(main.date), at: x)
        dots { CGPoint(x: x, y: geometry.y($0.points[index].value)) }
      } else if span.isLine {
        ForEach(Array(series.enumerated()).reversed(), id: \.offset) { index, line in
          ValueLineShape(
            points: line.points, plot: geometry.plot, scale: geometry.scale,
            dot: index == 0 ? dotRadius.0 : dotRadius.1
          ).fill(line.color)
        }
      } else if !span.shown.isEmpty {
        // One value alone has nowhere to be but on the rule.
        dots { _ in CGPoint(x: geometry.plot.maxX, y: geometry.size.height) }
      }
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }

  private func dots(at place: @escaping (ValueLineSeries) -> CGPoint) -> some View {
    ForEach(Array(series.enumerated()).reversed(), id: \.offset) { index, line in
      let size = 2 * (index == 0 ? dotRadius.0 : dotRadius.1)
      Circle().fill(line.color).frame(width: size, height: size).position(place(line))
    }
  }

  /// On the line of the dates, in place of the ones it would run into.
  @ViewBuilder private func label(_ text: String, at x: CGFloat) -> some View {
    let half = Studio.width(of: text, size: 11, weight: .medium) / 2 + 9
    let x = min(max(x, half + 6), geometry.size.width - half - 6)
    ForEach(dates.filter { abs($0.x - x) < half + $0.width / 2 + 6 }) { date in
      Rectangle().fill(Studio.background).frame(width: date.width + 2, height: 14)
        .position(x: date.x, y: geometry.size.height - 14)
    }
    Text(verbatim: text).font(Studio.caption).monospacedDigit().foregroundStyle(Studio.background).fixedSize()
      .frame(width: 2 * half, height: 20)
      .background(Studio.text, in: RoundedRectangle(cornerRadius: 7))
      .position(x: x, y: geometry.size.height - 14)
  }
}

// MARK: - The axes

private struct DateLabel: Identifiable {
  /// Its middle: the day's place, or further in for one at the left edge, so that it's whole.
  let x: CGFloat
  let width: CGFloat
  let text: String
  var id: CGFloat { x }

  static func all(_ geometry: ValueLineGeometry) -> [DateLabel] {
    let day = Date.FormatStyle.dateTime.month(.abbreviated)
    var labels = geometry.dates.compactMap { mark -> DateLabel? in
      guard let date = LedgerDate.date(DayNumber.text(mark.day)) else { return nil }
      let text =
        switch mark.kind {
        case .day: date.formatted(day.day())
        case .month: date.formatted(day)
        case .monthAndYear: date.formatted(day.year())
        case .year: date.formatted(.dateTime.year())
        }
      let width = Studio.width(of: text, size: 11, weight: .medium)
      return DateLabel(x: max(mark.x, width / 2 + 8), width: width, text: text)
    }
    if labels.count > 1, labels[1].x - labels[0].x < (labels[0].width + labels[1].width) / 2 + 12 {
      labels.removeFirst()
    }
    return labels
  }
}

/// The gridlines with their values, and the dates.
private struct ValueLineAxes: View {
  let geometry: ValueLineGeometry
  let dates: [DateLabel]

  var body: some View {
    let labels = Format.axis(geometry.gridlines.map(\.value))
    ZStack(alignment: .topLeading) {
      ForEach(Array(zip(geometry.gridlines, labels)), id: \.0.value) { line, label in
        // Where there's a debt, zero is the line that matters.
        Rectangle().fill(line.value == 0 && geometry.scale.low < 0 ? Studio.rule : Studio.line)
          .frame(width: max(0, geometry.plot.maxX - line.start), height: 1)
          .position(x: (line.start + geometry.plot.maxX) / 2, y: line.y + 0.5)
        Text(verbatim: label).monospacedDigit().fixedSize()
          .frame(width: 60, alignment: .trailing)
          .position(x: geometry.size.width - Studio.margin - 30, y: line.y)
      }
      ForEach(dates) { date in
        Text(verbatim: date.text).fixedSize().position(x: date.x, y: geometry.size.height - 14)
      }
    }
    .font(Studio.caption).foregroundStyle(Studio.muted).accessibilityHidden(true)
  }
}

/// A tick on the rule for each day with an entry: tall for money in or out and for trades, short for income.
private struct ValueLineTicks: View {
  let geometry: ValueLineGeometry
  let days: [MarkedDay]

  var body: some View {
    let height = geometry.size.height
    let ticks = days.map { day in
      let tall: CGFloat = day.day.kind == .activity ? 7 : 4
      return CGRect(x: day.x.rounded(.down), y: height - tall, width: 1, height: tall)
    }
    Path { $0.addRects(ticks) }.fill(Studio.rule).accessibilityHidden(true)
  }
}
