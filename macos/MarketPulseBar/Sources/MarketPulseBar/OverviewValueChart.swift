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
  let status: StatusPayload
  /// There are no accounts yet.
  let empty: Bool
  let money: MoneyMoved
  let recorded: [LedgerDay]
  /// What the figure and today's change don't say by themselves.
  let notes: String
  @ObservedObject var draft: OverviewDraft

  var body: some View {
    // Privacy mode has no line at all: its shape says a lot.
    let points = status.privacy || empty ? [] : ValuePoint.all(status.history)
    let now = DayNumber.today
    let span = ValueSpan(points, days: draft.days, today: now)
    let change = span.change(points, money: money, currency: status.base)
    ValueLineChart(
      [ValueLineSeries(name: String(localized: "Net worth"), color: Studio.gain, points: points)],
      span: span, range: $draft.days, pointer: draft.pointer, recorded: recorded,
      summary: Spoken.history(points[span.shown], change: change, base: status.base),
      help: [notes, unexplained(points, span)].filter { !$0.isEmpty }.joined(separator: "\n")
    ) { index in
      index.map { pointed($0, points, span, now: now) } ?? today(points, change)
    }
  }

  /// Why the changes don't say how much of them is money added.
  private func unexplained(_ points: [ValuePoint], _ span: ValueSpan) -> String {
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

  private func today(_ points: [ValuePoint], _ change: ValueChange?) -> ValueLineText {
    var notes: [ValueLineText.Note] = []
    if !empty && !status.history.isEmpty { notes.append(note(ValueChange(todayIn: status))) }
    if let change {
      notes.append(note(change))
    } else if status.privacy {
      notes.append(.init(rest: String(localized: "Chart hidden in privacy mode")))
    } else if points.count > 1 {
      notes.append(.init(rest: String(localized: "Not enough history yet")))
    }
    return ValueLineText(
      caption: String(localized: "Net worth"), figure: figure(empty ? 0 : status.netWorth), notes: notes)
  }

  private func figure(_ value: Double?) -> String { Format.money(value, status.base, privacy: status.privacy) }

  /// That day's value, its change from the value saved before it, and the change since the range began.
  private func pointed(_ index: Int, _ points: [ValuePoint], _ span: ValueSpan, now: Int) -> ValueLineText {
    let point = points[index]
    var value = point.value
    var notes: [ValueLineText.Note] = []
    if let netWorth = status.netWorth, point.day == now {
      // Today reads as it does at rest. Its saved value can be a few minutes old, and the one saved
      // yesterday isn't yesterday's close.
      value = netWorth
      notes.append(note(ValueChange(todayIn: status)))
    } else if index > 0 {
      notes.append(note(ValueChange(on: point, after: points[index - 1], money: money, currency: status.base)))
    }
    if let first = span.shown.first, index > first + 1 {
      let start = points[first]
      let period = String(localized: "since \(shownDay(start.date))")
      notes.append(note(ValueChange(from: start, to: point, money: money, period: period, currency: status.base)))
    }
    return ValueLineText(caption: LedgerDate.full(point.date), figure: figure(value), notes: notes)
  }

  /// Green or red for a change the markets made. One that's mostly a deposit or a withdrawal, or may be, is ink.
  private func note(_ change: ValueChange) -> ValueLineText.Note {
    let tint = change.moved || change.direction == 0 ? Studio.text : change.direction > 0 ? Studio.gain : Studio.loss
    return .init(lead: change.amount, tint: tint, rest: change.period)
  }
}
