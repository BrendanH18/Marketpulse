import SwiftUI

final class OverviewDraft: ObservableObject {
  /// The value line's range, in days, or 0 for all of the history.
  @Published var days = 180
  /// "Worth a look" shows all it has.
  @Published var showsAllNotices = false
  /// Not published: only what shows the day pointed at observes it.
  let pointer = ValueLinePointer()

  private var recorded: (ledger: Int, days: [LedgerDay])?

  /// The days with an entry, for the ticks under the line. Worked out once per ledger: it goes through every
  /// entry, and prices alone change every minute.
  func recordedDays(_ activity: [DesktopTransaction], ledger: Int) -> [LedgerDay] {
    if let recorded, recorded.ledger == ledger { return recorded.days }
    let days = activity.byDay(from: activity.last?.date ?? "", through: activity.first?.date ?? "")
    recorded = (ledger, days)
    return days
  }
}

/// Net worth over time, with the figure on its line: today's, or the day's pointed at.
struct NetWorthLine: View {
  let history: [HistoryPoint]
  let netWorth: Double?
  let dayChange: Double?
  let dayChangePct: Double
  let money: MoneyMoved
  let recorded: [LedgerDay]
  let base: String
  let privacy: Bool
  @ObservedObject var draft: OverviewDraft

  var body: some View {
    // Privacy mode has no line at all: its shape says a lot.
    let points = privacy ? [] : ValuePoint.all(history)
    let now = DayNumber.of(LedgerDate.string(.now)) ?? 0
    let span = ValueSpan(points, days: draft.days, today: now)
    ValueLineChart(
      [ValueLineSeries(name: String(localized: "Net worth"), color: Studio.gain, points: points)],
      span: span, range: $draft.days, pointer: draft.pointer, recorded: recorded,
      summary: Spoken.history(span.shown.map { history[$0] }, base: base), help: help(points, span)
    ) { index in
      index.map { pointed($0, points, span, now: now) } ?? today(points, span)
    }
  }

  private func help(_ points: [ValuePoint], _ span: ValueSpan) -> String {
    if netWorth == nil || dayChange == nil { return LedgerCell.whyUnknown }
    guard span.isLine, let first = span.shown.first, let last = span.shown.last else { return "" }
    if money.flows == nil {
      return String(
        localized:
          "Changes include money you added or took out. How much can't be worked out here: an exchange rate is missing, or an account with deposits doesn't track its cash."
      )
    }
    guard money.isLate(after: points[first].date, at: points[first].value, through: points[last].date) else {
      return ""
    }
    return String(
      localized:
        "Changes include money you added or took out. How much can't be worked out here: some entries were recorded or changed after their date."
    )
  }

  private func today(_ points: [ValuePoint], _ span: ValueSpan) -> ValueLineText {
    var notes: [ValueLineText.Note] = []
    if netWorth != nil && !history.isEmpty { notes.append(todaysChange) }
    if let first = span.shown.first, let last = span.shown.last, span.isLine {
      notes.append(note(change(points[first], points[last], period: span.period(points))))
    } else if privacy {
      notes.append(.init(rest: String(localized: "Chart hidden in privacy mode")))
    } else if points.count > 1 {
      notes.append(.init(rest: String(localized: "Not enough history yet")))
    }
    return ValueLineText(
      caption: String(localized: "Net worth"), figure: Format.money(netWorth, base, privacy: privacy), notes: notes)
  }

  /// What today's prices did, as in the tables under the line.
  private var todaysChange: ValueLineText.Note {
    note(
      ValueChange(
        dayChange, percent: dayChange == nil ? nil : dayChangePct, period: String(localized: "today"),
        currency: base, privacy: privacy))
  }

  /// That day's value, its change from the value saved before it, and the change since the range began.
  private func pointed(_ index: Int, _ points: [ValuePoint], _ span: ValueSpan, now: Int) -> ValueLineText {
    let point = points[index]
    var value = point.value
    var notes: [ValueLineText.Note] = []
    if let netWorth, point.day == now {
      // Today reads as it does at rest. Its saved value can be a few minutes old, and the one saved
      // yesterday isn't yesterday's close.
      value = netWorth
      notes.append(todaysChange)
    } else if index > 0 {
      let before = points[index - 1]
      let period =
        point.day - before.day == 1
        ? String(localized: "that day") : String(localized: "since \(shownDay(before.date))")
      notes.append(note(change(before, point, period: period)))
    }
    if let first = span.shown.first, index > first + 1 {
      let start = points[first]
      notes.append(note(change(start, point, period: String(localized: "since \(shownDay(start.date))"))))
    }
    return ValueLineText(
      caption: LedgerDate.full(point.date), figure: Format.money(value, base, privacy: privacy), notes: notes)
  }

  private func change(_ from: ValuePoint, _ to: ValuePoint, period: String) -> ValueChange {
    ValueChange(
      from: from.value, to: to.value, added: money.added(after: from.date, at: from.value, through: to.date),
      period: period, currency: base)
  }

  /// Green or red for a change the markets made. One that's mostly a deposit or a withdrawal, or may be, is ink.
  private func note(_ change: ValueChange) -> ValueLineText.Note {
    let tint = change.moved || change.direction == 0 ? Studio.text : change.direction > 0 ? Studio.gain : Studio.loss
    return .init(lead: change.amount, tint: tint, rest: change.period)
  }
}
