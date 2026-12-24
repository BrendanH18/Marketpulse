import SwiftUI

final class PerformanceDraft: ObservableObject {
  /// The lines' range in days, or 0 for all of the history: the page is about the whole of it.
  @Published var days = 0
  /// Not published: only what shows the day pointed at observes it.
  let pointer = ValueLinePointer()
  /// The versions of the ledger and the prices the report was last asked for.
  var asked: [Int] = []

  private var figures: (version: Int, value: PerformanceFigures)?
  private var moved: (key: [Int], days: [LedgerDay])?

  /// What the page shows, worked out once per report.
  func figures(_ report: OnDemandReport<PerformanceReport>) -> PerformanceFigures? {
    if let figures, figures.version == report.version { return figures.value }
    figures = report.value.map { (report.version, PerformanceFigures($0)) }
    return figures?.value
  }

  /// The days money was put in or taken out, for the ticks under the lines: each is a step of the lower one.
  func moneyMoved(_ activity: [DesktopTransaction], _ flows: [LedgerFlow]?, ledger: Int) -> [LedgerDay] {
    let key = [ledger, flows?.count ?? -1]
    if let moved, moved.key == key { return moved.days }
    let dates = Set((flows ?? []).map(\.date))
    let days = activity.filter { dates.contains($0.date) }.byDay(from: "", through: "9999")
    moved = (key, days)
    return days
  }
}

/// How the portfolio got to what it's worth, and how fast (`marketpulse desktop performance`).
struct PerformanceWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  let report: OnDemandReport<PerformanceReport>
  /// The versions of the ledger and the prices, which the report is worked out again for.
  let ledger: Int
  let values: Int
  /// Not observed: for actions only.
  let model: StatusModel
  let draft: PerformanceDraft
  let newAccount: () -> Void
  let newTransaction: () -> Void
  private var s: StatusPayload { payload.status }

  var body: some View {
    Group {
      if payload.activity.isEmpty && !hasHistory {
        LedgerPage {
          if payload.accounts.isEmpty {
            EmptyLine(
              String(localized: "Add an account, then record a transaction, to see your gain and your returns.")
            ) {
              Button("Add account…", action: newAccount).prominentButton().needsEditing()
            }
          } else {
            EmptyLine(String(localized: "Your gain and your returns appear once you've recorded a transaction.")) {
              Button("Record transaction…", action: newTransaction).prominentButton().needsEditing()
            }
          }
        }
      } else if let figures = draft.figures(report), figures.report.baseCurrency == s.base {
        page(figures)
      } else {
        LedgerPage {
          if let error = report.error {
            VStack(alignment: .leading, spacing: 0) {
              Text("Couldn't work out your returns").font(Studio.sectionTitle)
              EmptyLine(error) {
                if error != EngineMessage.outdated {
                  Button("Try again") { model.loadPerformance(force: true) }
                }
              }
            }
          } else {
            ProgressView("Working out your returns…").frame(maxWidth: .infinity, minHeight: 260)
          }
        }
      }
    }
    .onAppear(perform: load)
    .onChange(of: [ledger, values]) { _, _ in load() }
  }

  /// Activity hides archived accounts. Their past contributions and the portfolio's saved values still count.
  private var hasHistory: Bool {
    guard let value = report.value, value.baseCurrency == s.base else {
      return !s.history.isEmpty || payload.archivedAccounts?.isEmpty == false
    }
    return value.moneyWeighted != nil || !value.points.isEmpty
  }

  /// Keep the previous report during a refresh only while its currency still matches.
  private func load() {
    let now = [ledger, values]
    model.loadPerformance(force: draft.asked != now)
    draft.asked = now
  }

  private func page(_ figures: PerformanceFigures) -> some View {
    LedgerPage {
      GainLine(
        figures: figures, netWorth: s.netWorth, moneyMoved: payload.moneyMoved,
        recorded: draft.moneyMoved(payload.activity, payload.flows, ledger: ledger),
        base: s.base, privacy: s.privacy, draft: draft)
    } content: {
      about(figures)
      sections(figures)
      if !figures.calendar.years.isEmpty {
        MonthByMonth(calendar: figures.calendar, width: width - 2 * Studio.margin)
      }
    }
  }

  /// What there is to know about the lines, when there's something.
  @ViewBuilder private func about(_ figures: PerformanceFigures) -> some View {
    let starts = figures.lines.worth.count == 1 && !s.privacy
    let gaps = figures.report.gaps
    if starts || !gaps.isEmpty || report.error != nil {
      VStack(alignment: .leading, spacing: 6) {
        if starts { Text("The line starts tomorrow. MarketPulse saves a value each day it runs.") }
        ForEach(gaps, id: \.self) { Text(verbatim: $0) }
        if let error = report.error {
          HStack(spacing: 8) {
            Label("Not updated", systemImage: "exclamationmark.triangle").foregroundStyle(Studio.caution).help(error)
            Button("Try again") { model.loadPerformance(force: true) }.linkButton()
          }
        }
      }.foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private func sections(_ figures: PerformanceFigures) -> some View {
    let page = width - 2 * Studio.margin
    let returns = Returns(measures: figures.measures, startsLater: figures.report.startsLater)
    if let statement = figures.report.statement {
      let table = Statement(
        statement: statement, paused: figures.report.notes.contains { $0.code == "snapshots_paused" }, base: s.base,
        privacy: s.privacy)
      if width < Studio.twoColumns {
        table
        returns
      } else {
        PageColumns(second: ((page - Studio.gap) * 0.46).rounded()) {
          table
          returns
        }
      }
    } else {
      returns.frame(maxWidth: 640)
    }
  }
}

// MARK: - The gain on its lines

/// Net worth over the money put in, with the gain resting on them: the space between the two. Pointing at a
/// day gives what it was worth and what had been put in by then.
private struct GainLine: View {
  let figures: PerformanceFigures
  let netWorth: Double?
  let moneyMoved: MoneyMoved
  let recorded: [LedgerDay]
  let base: String
  let privacy: Bool
  @ObservedObject var draft: PerformanceDraft

  var body: some View {
    // Privacy mode has no line at all: its shape says a lot.
    let (worth, putIn) = privacy ? ([], []) : (figures.lines.worth, figures.lines.putIn)
    let span = ValueSpan(worth, days: draft.days, today: DayNumber.today)
    ValueLineChart(
      [ValueLineSeries(name: String(localized: "Net worth"), color: Studio.gain, points: worth)]
        + (putIn.isEmpty
          ? [] : [ValueLineSeries(name: String(localized: "Money you put in"), color: Studio.muted, points: putIn)]),
      span: span, range: $draft.days, pointer: draft.pointer, recorded: recorded,
      summary: Spoken.history(
        worth[span.shown], change: span.change(worth, money: moneyMoved, currency: base), base: base),
      help: gain == nil
        ? "" : String(localized: "Your net worth less the money you put in, at today's prices and exchange rates")
    ) { index in
      index.map { pointed(worth[$0], putIn: putIn.isEmpty ? nil : putIn[$0].value) } ?? now(span)
    }
  }

  private var gain: Double? { figures.report.moneyWeighted?.gain }

  private func money(_ value: Double?, sign: Bool = false) -> String {
    Format.money(value, base, privacy: privacy, sign: sign)
  }

  private func now(_ span: ValueSpan) -> ValueLineText {
    var notes: [ValueLineText.Note] = []
    if privacy {
      notes.append(.init(rest: String(localized: "Chart hidden in privacy mode")))
    } else if gain == nil {
      notes.append(.init(rest: figures.report.gainUnknown))
    } else if let putIn = figures.report.moneyWeighted?.netContributions {
      notes.append(
        .init(
          rest: putIn < 0
            ? String(localized: "after taking out \(money(-putIn)) more than you put in")
            : String(localized: "on \(money(putIn)) you put in")))
    }
    // Over all of the history it's one of the measures under the line.
    if span.isLine, draft.days > 0, let growth = figures.lines.growth(over: span) {
      let tint = growth.percent < 0 ? Studio.loss : Studio.gain
      notes.append(
        .init(
          lead: Format.pct(growth.percent), tint: tint, rest: String(localized: "\(growth.period), time-weighted")))
    }
    guard let gain, let since = figures.report.moneyWeighted?.since else {
      return ValueLineText(caption: String(localized: "Net worth"), figure: money(netWorth), notes: notes)
    }
    let day = shownDay(since)
    return ValueLineText(
      caption: gain < 0 ? String(localized: "Loss since \(day)") : String(localized: "Gain since \(day)"),
      figure: money(gain, sign: true), notes: notes)
  }

  /// No gain here: the value has that day's exchange rates and the money put in today's.
  private func pointed(_ point: ValuePoint, putIn: Double?) -> ValueLineText {
    ValueLineText(
      caption: String(localized: "Net worth on \(LedgerDate.full(point.date))"), figure: money(point.value),
      notes: putIn.map { [.init(rest: String(localized: "with \(money($0)) put in by then"))] } ?? [])
  }
}

// MARK: - The statement

/// Where the value comes from, ruled off as in a book.
private struct Statement: View {
  private enum Column { case name, amount }
  let statement: PerformanceReport.Statement
  /// An archived account still holds something, which the value counts and the rest of the app leaves out.
  let paused: Bool
  let base: String
  let privacy: Bool

  var body: some View {
    let lines = statement.lines(base, privacy: privacy)
    let value = Format.money(statement.value, base, privacy: privacy)
    let amounts = lines.map { Format.money($0.amount, base, privacy: privacy, sign: $0.part != .putIn) }
    let columns = LedgerColumns<Column>([
      .text(.name, ""), .figure(.amount, String(localized: "Amount"), fitting: amounts + [value]),
    ])
    LedgerSection(String(localized: "How you got to \(value)")) {
      ForEach(Array(zip(lines, amounts)), id: \.0.id) { line, amount in
        LedgerRow(columns) { column in
          switch column {
          case .name: LedgerCell(line.name, detail: line.detail, detailLines: 2)
          case .amount: LedgerCell(amount, tint: Studio.change(line.amount, privacy: privacy))
          }
        }.help(line.help)
      }
      LedgerTotalRow(columns) { column in
        switch column {
        case .name:
          LedgerCell(
            paused ? String(localized: "Value, with archived accounts") : String(localized: "Net worth"))
        case .amount: LedgerCell(value)
        }
      }
    }
  }
}

// MARK: - The measures

private struct Returns: View {
  private enum Column { case name, value }
  let measures: [ReturnMeasure]
  let startsLater: String?

  var body: some View {
    let columns = LedgerColumns<Column>([.text(.name, ""), .figure(.value, "", fitting: measures.map(\.shown))])
    LedgerSection(String(localized: "Returns and risk")) {
      if let startsLater {
        Text(verbatim: startsLater).font(Studio.detail).foregroundStyle(Studio.muted)
          .fixedSize(horizontal: false, vertical: true).padding(.vertical, 10)
      }
      ForEach(measures) { measure in
        LedgerRow(columns) { column in
          switch column {
          case .name: LedgerCell(measure.name, detail: measure.detail, detailLines: 5)
          case .value: LedgerCell(measure.shown, tint: Studio.change(measure.value))
          }
        }.help(measure.help)
      }
    }
  }
}

// MARK: - Month by month

/// Years down and months across, or the other way round where twelve months don't fit side by side.
private struct MonthByMonth: View {
  private enum Column: Hashable {
    case name
    case month(Int)
    case year(Int)
    case total
  }
  let calendar: ReturnCalendar
  let width: CGFloat

  var body: some View {
    let cells = calendar.monthly + calendar.yearly
    let year = widest(calendar.yearly, weight: .semibold)
    let label = Studio.width(of: "2026", size: 13) + 2
    let month = (width - 13 * LedgerColumns<Column>.gap - label - year) / 12
    LedgerSection(String(localized: "Month by month")) {
      // A figure may shrink a little (`LedgerCell`), but hardly.
      if month >= 0.95 * widest(calendar.monthly, weight: .regular) {
        across(label: label, total: year)
      } else {
        down(column: max(widest(cells, weight: .semibold), 48))
      }
      if cells.contains(where: \.period.partial) {
        LedgerNote("* " + String(localized: "Covers only part of that month or year."))
      }
      if cells.contains(where: \.period.approximate) {
        LedgerNote("≈ " + String(localized: "No value was saved close to its start or its end."))
      }
    } trailing: {
      Text("Time-weighted")
    }
  }

  private func widest(_ cells: [ReturnCalendar.Cell], weight: NSFont.Weight) -> CGFloat {
    (cells.map { Studio.width(of: $0.shown, size: 13, weight: weight) }.max() ?? 0) + 2
  }

  @ViewBuilder private func across(label: CGFloat, total: CGFloat) -> some View {
    let months = (1...12).map { month in
      LedgerColumn<Column>(id: .month(month), title: Self.short[month - 1], alignment: .trailing)
    }
    let columns = LedgerColumns<Column>(
      [.text(.name, "", width: label)] + months + [.figure(.total, String(localized: "Year"), width: total)])
    LedgerHeader(columns).padding(.top, 8)
    ForEach(calendar.years, id: \.self) { year in
      LedgerRow(columns) { column in
        switch column {
        case .name: LedgerCell(String(year))
        case .month(let month): self.month(month, of: year)
        case .total, .year: self.year(year)
        }
      }
    }
  }

  @ViewBuilder private func down(column: CGFloat) -> some View {
    let step = column + LedgerColumns<Column>.gap
    let beside = max(1, Int((width - 90) / step))
    ForEach(Array(stride(from: 0, to: calendar.years.count, by: beside)), id: \.self) { start in
      let years = calendar.years[start..<min(start + beside, calendar.years.count)]
      let columns = LedgerColumns<Column>(
        [.text(.name, String(localized: "Month"))] + years.map { .figure(.year($0), String($0), width: column) })
      LedgerHeader(columns).padding(.top, start == 0 ? 8 : 24)
      ForEach(1...12, id: \.self) { month in
        if years.contains(where: { calendar.month(month, of: $0) != nil || calendar.skips(month, of: $0) }) {
          LedgerRow(columns) { column in
            if case .year(let year) = column { self.month(month, of: year) } else { LedgerCell(Self.long[month - 1]) }
          }
        }
      }
      LedgerRow(columns, strong: true) { column in
        if case .year(let year) = column { self.year(year) } else { LedgerCell(String(localized: "Year")) }
      }
    }
  }

  @ViewBuilder private func month(_ month: Int, of year: Int) -> some View {
    if let cell = calendar.month(month, of: year) {
      PeriodCell(cell: cell, name: "\(Self.long[month - 1]) \(year)")
    } else if calendar.skips(month, of: year) {
      LedgerCell("—", tint: Studio.muted).help(String(localized: "No value was saved that month."))
    } else {
      LedgerCell("")
    }
  }

  @ViewBuilder private func year(_ year: Int) -> some View {
    if let cell = calendar.total(year) { PeriodCell(cell: cell, name: String(year), strong: true) }
  }

  private static func names(_ style: Date.FormatStyle) -> [String] {
    (1...12).map { month in
      LedgerDate.date("2026-" + (month < 10 ? "0" : "") + "\(month)-15")?.formatted(style) ?? "\(month)"
    }
  }
  private static let short = names(.dateTime.month(.abbreviated))
  private static let long = names(.dateTime.month(.wide)).map { $0.prefix(1).localizedUppercase + $0.dropFirst() }
}

/// The return of a month or a year. A star beside it, out of the figures' way, says it isn't a whole one.
private struct PeriodCell: View {
  @Environment(\.ledgerPlace) private var place
  let cell: ReturnCalendar.Cell
  /// "March 2026", for the tooltip and VoiceOver.
  let name: String
  var strong = false

  var body: some View {
    let period = cell.period
    let about = [
      period.partial ? String(localized: "only part of it") : nil,
      period.approximate ? String(localized: "approximate") : nil,
    ].compactMap { $0 }
    LedgerCell(
      cell.shown, tint: Studio.change(cell.change), spoken: ([cell.shown] + about).joined(separator: ", ")
    )
    .environment(
      \.ledgerPlace, LedgerPlace(column: name, alignment: place.alignment, strong: strong || place.strong)
    )
    .overlay(alignment: .topTrailing) {
      if period.partial {
        Text(verbatim: "*").font(Studio.body).foregroundStyle(Studio.muted).offset(x: 8).accessibilityHidden(true)
      }
    }
    .help(([name] + about).joined(separator: ", "))
  }
}
