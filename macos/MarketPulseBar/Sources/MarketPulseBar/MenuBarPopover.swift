import SwiftUI

/// What the menu bar item opens: the portfolio at a glance, laid out like the window's pages in the terminal
/// theme's colours (`Palette`). Everything it shows is already in the model, so it opens at once, and it needs
/// only what `status --json` has.
struct PopoverView: View {
  @ObservedObject var model: StatusModel
  static let width: CGFloat = 320
  static let margin: CGFloat = 16

  var body: some View {
    let p = model.palette
    VStack(alignment: .leading, spacing: 0) {
      BoundedPanel(reservedHeight: 130) {
        VStack(alignment: .leading, spacing: 0) {
          if let status = model.status {
            let shown = [
              model.ledgerVersion, model.valuesVersion, model.showsStaleQuotes ? 1 : 0, status.privacy ? 1 : 0,
            ]
            Gate(key: shown) {
              Glance(
                status: status, palette: p, demo: model.demo, offline: model.showsStaleQuotes,
                // An older snapshot, once only `status --json` answers.
                desktop: model.statusFromSnapshot ? model.desktop : nil, alerts: model.desktop?.alerts ?? [])
            }.equatable()
          } else if model.refreshError == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(32)
          }
          // A change made from here (the eye button) can fail with the portfolio window closed.
          if let error = model.operationError {
            HStack(alignment: .top, spacing: 8) {
              Text(error).fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 0)
              Button {
                model.operationError = nil
              } label: {
                Image(systemName: "xmark")
              }.buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss message")
            }.foregroundStyle(p.down).padding(Self.margin)
          }
          if let error = model.refreshError {
            VStack(alignment: .leading, spacing: 6) {
              Text(error).foregroundStyle(p.down).fixedSize(horizontal: false, vertical: true)
              Button("Try again") { model.refresh() }.disabled(model.loading)
            }.padding(Self.margin)
          }
        }
      }
      if model.showUpdateBanner, let update = model.availableUpdate {
        // Menu bar builds have no app menu, so the popover is where they hear of updates.
        Hairline(color: p.line)
        HStack(spacing: 8) {
          Button("MarketPulse \(update.version) is available") { model.openReleaseNotes() }.foregroundStyle(p.accent)
          Spacer(minLength: 0)
          Button("Copy install command") { model.copyInstallCommand() }.foregroundStyle(p.muted)
        }.buttonStyle(.plain).font(Studio.note).padding(.horizontal, Self.margin).padding(.vertical, 9)
      }
      Hairline(color: p.line)
      PopoverActions(model: model, palette: p)
    }
    .frame(width: Self.width)
    .background(p.background)
    .foregroundStyle(p.foreground)
    .font(Studio.detail)
    .environment(\.colorScheme, p.dark ? .dark : .light)
    .onAppear { model.refreshIfStale() }
  }
}

// MARK: - The portfolio

private struct Glance: View {
  let status: StatusPayload
  let palette: Palette
  let demo: Bool
  let offline: Bool
  /// The snapshot `status` is from, which knows more: whose change today isn't known, and what money was added.
  /// nil when only `status --json` answered.
  let desktop: DesktopPayload?
  /// The window's alerts, which carry what `status --json` words in English.
  let alerts: [DesktopAlert]

  var body: some View {
    let triggered = status.alerts.filter(\.triggered)
    let notOwned = status.watchlist.filter { quote in
      desktop?.securities?.contains { $0.held && $0.symbol == quote.symbol } != true
    }
    VStack(alignment: .leading, spacing: 18) {
      GlanceValue(status: status, desktop: desktop, palette: palette, demo: demo, offline: offline)
      if !status.accounts.isEmpty { accountRows }
      movers
      if !triggered.isEmpty {
        PopoverTable(String(localized: "Triggered alerts"), palette: palette) {
          ForEach(triggered) { alert in
            Label(words(alert), systemImage: "bell.badge.fill").labelStyle(AlertLabel()).foregroundStyle(
              palette.accent
            )
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
            .overlay(alignment: .top) { Hairline(color: palette.line) }
          }
        }
      }
      if !notOwned.isEmpty { watchlist(notOwned) }
      if !status.errors.isEmpty {
        Text(verbatim: problems.joined(separator: "\n")).font(Studio.note).foregroundStyle(palette.muted)
          .lineLimit(3).padding(.horizontal, PopoverView.margin)
      }
    }.padding(.vertical, 14)
  }

  /// What went wrong, in Automation's words. The last refresh says for which symbols, and `status --json` doesn't.
  private var problems: [String] {
    let unquoted = QuoteProblem.grouped(desktop?.automation.quoteErrors ?? [])
    guard unquoted.isEmpty else {
      return unquoted.map { problem in
        let symbols = problem.symbols.formatted(.list(type: .and))
        return symbols.isEmpty ? problem.words : String(localized: "\(symbols): \(problem.words)")
      }
    }
    return status.errors.map(QuoteProblem.said).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }

  private func money(_ value: Double?, sign: Bool = false) -> String {
    Format.money(value, status.base, privacy: status.privacy, sign: sign)
  }

  private var accountRows: some View {
    PopoverTable(
      String(localized: "Accounts"), [String(localized: "Today"), String(localized: "Value")], palette: palette
    ) {
      ForEach(status.accounts) { account in
        let change = desktop.map { $0.accounts.first { $0.name == account.name }?.dayChange } ?? account.dayChange
        PopoverRow(
          account.name, money(change, sign: true), money(account.value), palette: palette,
          tint: palette.change(change, privacy: status.privacy)
        ).help(DesktopAccount.typeLabel(account.type))
      }
      if status.accounts.count > 1 {
        PopoverRow(
          String(localized: "Net worth"), money(status.dayChange, sign: true), money(status.netWorth),
          palette: palette, tint: palette.change(status.dayChange, privacy: status.privacy), total: true)
      }
    }
  }

  /// In dollars, as they add up to today's change. `status --json` has only each price's move.
  @ViewBuilder private var movers: some View {
    if let securities = desktop?.securities {
      let rows = Movers(securities, total: status.dayChange, limit: 3).rows
      if !rows.isEmpty {
        PopoverTable(
          String(localized: "What moved today"), [Format.quotedPrice, String(localized: "Your holding")],
          palette: palette
        ) {
          ForEach(rows) { row in
            PopoverRow(
              row.symbol, row.dayChangePct.map(Format.pct) ?? "—", money(row.dayChange, sign: true), palette: palette,
              tint: palette.muted, valueTint: palette.change(row.dayChange, privacy: status.privacy)
            ).help(row.name)
          }
        }
      }
    } else if !status.movers.isEmpty {
      PopoverTable(String(localized: "What moved today"), ["", Format.quotedPrice], palette: palette) {
        ForEach(status.movers.prefix(3)) { mover in
          PopoverRow(
            mover.symbol, "", Format.pct(mover.changePct), palette: palette,
            valueTint: palette.change(mover.changePct, privacy: false)
          ).help(mover.name)
        }
      }
    }
  }

  /// What's watched and not owned: the rest is in the tables above.
  private func watchlist(_ quotes: [WatchRow]) -> some View {
    PopoverTable(
      String(localized: "Watchlist"), [String(localized: "Today"), Format.quotedPrice], palette: palette
    ) {
      ForEach(quotes.prefix(5)) { quote in
        PopoverRow(
          quote.symbol, Format.pct(quote.changePct), Format.unitPrice(quote.price), palette: palette,
          tint: palette.change(quote.changePct, privacy: false)
        ).help(quote.name)
      }
    }
  }

  /// The engine's English when the window's alerts aren't known.
  private func words(_ alert: AlertRow) -> String {
    alerts.first { $0.symbol == alert.symbol && $0.description == alert.summary }?.words ?? alert.summary
  }
}

private struct AlertLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 7) {
      configuration.icon.font(Studio.note)
      configuration.title
    }
  }
}

/// Net worth, today's change and the last 30 days. Pointing at a day on the line turns the figure into that
/// day, as in the window.
private struct GlanceValue: View {
  let status: StatusPayload
  let palette: Palette
  let demo: Bool
  let offline: Bool
  /// Something isn't in net worth.
  private let partial: Bool
  /// A purchase counts for the whole day's change.
  private let justBought: Bool
  private let today: ValueChange
  private let days: GlanceDays
  /// The longest thing a day says, whose room is kept: pointing at one moves nothing under it.
  private let longest: String
  @StateObject private var pointed = PointedDay()

  init(status: StatusPayload, desktop: DesktopPayload?, palette: Palette, demo: Bool, offline: Bool) {
    self.status = status
    self.palette = palette
    self.demo = demo
    self.offline = offline
    partial = desktop?.complete == false
    justBought = desktop?.justBought().isEmpty == false
    today = ValueChange(todayIn: status)
    days = GlanceDays(status, money: desktop?.moneyMoved ?? MoneyMoved(flows: nil, late: nil))
    longest =
      ([today] + days.shown.compactMap(\.change)).map(\.words)
      .max { Studio.width(of: $0, size: 12) < Studio.width(of: $1, size: 12) } ?? ""
  }

  var body: some View {
    let day = pointed.index.flatMap { days.shown.indices.contains($0) ? days.shown[$0] : nil }
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(verbatim: day.map { LedgerDate.full($0.date) } ?? title)
          Spacer(minLength: 0)
          if day == nil { MarketNote(state: status.marketState, offline: offline, palette: palette) }
        }.foregroundStyle(palette.muted)
        Text(verbatim: Format.money(day?.value ?? status.netWorth, status.base, privacy: status.privacy))
          .font(Studio.panelFigure).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        ZStack(alignment: .topLeading) {
          Text(verbatim: longest).hidden().accessibilityHidden(true)
          if let change = day == nil ? today : day?.change { words(change) }
        }.monospacedDigit().fixedSize(horizontal: false, vertical: true)
        if partial {
          Text(verbatim: DesktopPayload.incompleteNote).font(Studio.note).foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
      }
      .padding(.horizontal, PopoverView.margin)
      .accessibilityElement(children: .combine)
      .help(justBought ? DesktopPayload.justBoughtNote : "")
      if days.shown.count > 1 {
        GlanceLine(days: days.shown, palette: palette, pointed: pointed).padding(.top, 10)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Net worth, last 30 days")
          .accessibilityValue(days.spoken)
      }
    }
  }

  private var title: String { demo ? String(localized: "Demo portfolio") : String(localized: "Net worth") }

  /// "Down $218.32 (0.23%) today". The words carry the direction, so it never depends on colour alone, and a change
  /// that's mostly money added isn't green.
  private func words(_ change: ValueChange) -> Text {
    let tint =
      change.moved || change.direction == 0 ? palette.foreground : change.direction > 0 ? palette.up : palette.down
    return Text(verbatim: change.amount).foregroundStyle(tint)
      + Text(verbatim: " " + change.period).foregroundStyle(palette.muted)
  }
}

/// The day under the pointer, by its place on the line.
private final class PointedDay: ObservableObject {
  @Published private(set) var index: Int?

  func point(_ index: Int?) {
    if index != self.index { self.index = index }
  }
}

private struct GlanceLine: View {
  let days: [GlanceDays.Day]
  let palette: Palette
  @ObservedObject var pointed: PointedDay

  /// From the popover's left edge to under the figures' right one.
  private static let width = PopoverView.width - PopoverView.margin
  private static let height: CGFloat = 56
  /// Room for the dot at the top and the bottom.
  private static let inset: CGFloat = 5

  var body: some View {
    let values = days.map(\.value)
    let area = CGRect(x: 0, y: Self.inset, width: Self.width, height: Self.height - 2 * Self.inset)
    let points = ValueLine.points(values, in: area)
    let at = min(pointed.index ?? points.count - 1, points.count - 1)
    VStack(alignment: .leading, spacing: 2) {
      ZStack(alignment: .topLeading) {
        line(values, palette.muted.opacity(0.45))
        // What came after the day pointed at fades.
        line(values, palette.up).mask(alignment: .leading) { Rectangle().frame(width: points[at].x + 1) }
        if pointed.index != nil {
          Rectangle().fill(palette.rule).frame(width: 1, height: Self.height).offset(x: points[at].x - 0.5)
        }
        Circle().fill(palette.up).frame(width: 7, height: 7)
          .overlay(Circle().stroke(palette.background, lineWidth: 1.5))
          .offset(x: points[at].x - 3.5, y: points[at].y - 3.5)
      }
      .frame(width: PopoverView.width, height: Self.height, alignment: .topLeading)
      .contentShape(Rectangle())
      .onContinuousHover { phase in
        switch phase {
        case .active(let place):
          let share = min(max(place.x / Self.width, 0), 1)
          pointed.point(Int((share * CGFloat(values.count - 1)).rounded()))
        case .ended: pointed.point(nil)
        }
      }
      HStack {
        Text(verbatim: shownDay(days[0].date))
        Spacer()
        Text(verbatim: shownDay(days[days.count - 1].date))
      }.font(Studio.caption).foregroundStyle(palette.muted).padding(.horizontal, PopoverView.margin)
    }
  }

  private func line(_ values: [Double], _ color: Color) -> some View {
    ValueLine(values: values).stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
      .frame(width: Self.width, height: Self.height - 2 * Self.inset).padding(.vertical, Self.inset)
  }
}

/// Whether the market is open, or why the prices are old.
private struct MarketNote: View {
  let state: String
  let offline: Bool
  let palette: Palette

  var body: some View {
    if offline {
      Label("Offline", systemImage: "wifi.slash").foregroundStyle(palette.down)
        .accessibilityLabel("Offline, cached prices")
    } else if let (name, color) = market {
      HStack(spacing: 5) {
        Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
        Text(verbatim: name)
      }
    }
  }

  private var market: (String, Color)? {
    switch state {
    case "": nil
    case "REGULAR": (String(localized: "Market open"), palette.up)
    case "PRE": (String(localized: "Pre-market"), palette.accent)
    case "POST": (String(localized: "After hours"), palette.accent)
    default: (String(localized: "Market closed"), palette.muted)
    }
  }
}

// MARK: - Tables

/// A title over ruled rows, with the names of their two columns of figures.
private struct PopoverTable<Rows: View>: View {
  let title: String
  let columns: [String]
  let palette: Palette
  let rows: Rows

  static var figure: CGFloat { 76 }

  init(_ title: String, _ columns: [String] = [], palette: Palette, @ViewBuilder rows: () -> Rows) {
    self.title = title
    self.columns = columns
    self.palette = palette
    self.rows = rows()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(verbatim: title).font(Studio.body.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        ForEach(Array(columns.enumerated()), id: \.offset) { _, name in
          Text(verbatim: name).font(Studio.caption).foregroundStyle(palette.muted)
            .frame(width: Self.figure, alignment: .trailing)
        }
      }.lineLimit(1).minimumScaleFactor(0.8).padding(.bottom, 5)
      rows.environment(\.popoverColumns, columns)
    }.padding(.horizontal, PopoverView.margin)
  }
}

private struct PopoverColumnsKey: EnvironmentKey {
  static let defaultValue: [String] = []
}

extension EnvironmentValues {
  /// The names over a table's figures, for its rows to say.
  fileprivate var popoverColumns: [String] {
    get { self[PopoverColumnsKey.self] }
    set { self[PopoverColumnsKey.self] = newValue }
  }
}

private struct PopoverRow: View {
  @Environment(\.popoverColumns) private var columns
  let name: String
  let change: String
  let value: String
  let palette: Palette
  let tint: Color
  let valueTint: Color
  /// Adds up the rows over it: one rule above, two below.
  let total: Bool

  init(
    _ name: String, _ change: String, _ value: String, palette: Palette, tint: Color? = nil, valueTint: Color? = nil,
    total: Bool = false
  ) {
    self.name = name
    self.change = change
    self.value = value
    self.palette = palette
    self.tint = tint ?? palette.foreground
    self.valueTint = valueTint ?? palette.foreground
    self.total = total
  }

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: name).frame(maxWidth: .infinity, alignment: .leading)
      figure(change, tint)
      figure(value, valueTint)
    }
    .fontWeight(total ? .semibold : .regular).lineLimit(1)
    .padding(.vertical, 5)
    .overlay(alignment: .top) { Hairline(color: total ? palette.rule : palette.line) }
    .padding(.bottom, total ? 3 : 0)
    .overlay(alignment: .bottom) {
      if total {
        VStack(spacing: 2) {
          Hairline(color: palette.rule)
          Hairline(color: palette.rule)
        }
      }
    }
    .accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText).accessibilityLabel(spoken)
  }

  /// "US Investing, Today, +$405.86, Value, $42,023.29", as the window's tables say it.
  private var spoken: String {
    let figures = zip(columns, [change, value]).filter { !$1.isEmpty }.map { [$0, $1] }
    return ([name] + figures.joined()).filter { !$0.isEmpty }.joined(separator: ", ")
  }

  private func figure(_ text: String, _ color: Color) -> some View {
    Text(verbatim: text).monospacedDigit().foregroundStyle(color).minimumScaleFactor(0.75)
      .frame(width: PopoverTable<EmptyView>.figure, alignment: .trailing)
  }
}

// MARK: - The last row

private struct PopoverActions: View {
  @ObservedObject var model: StatusModel
  let palette: Palette

  var body: some View {
    let privacy = model.status?.privacy ?? false
    HStack(spacing: 4) {
      Button {
        model.showPortfolio()
      } label: {
        Text("Open MarketPulse").font(Studio.body.weight(.medium)).foregroundStyle(palette.accent)
          .padding(.vertical, 4).contentShape(Rectangle())
      }
      Spacer(minLength: 0)
      icon(
        privacy ? "eye.slash" : "eye", privacy ? String(localized: "Show amounts") : String(localized: "Hide amounts")
      ) { model.togglePrivacy() }.disabled(model.demo)
      icon("arrow.clockwise", refreshName, busy: model.loading) { model.refresh() }
      Menu {
        Button("Record Transaction…") { model.newTransaction() }.disabled(!model.canEdit)
        Button("Find Anything…") { model.findAnything() }
        Divider()
        Button("Open in Terminal") { model.openTUI() }.disabled(model.demo)
        Button("Settings…") { model.showSettingsWindow() }
        Divider()
        Button("Quit MarketPulse") { NSApplication.shared.terminate(nil) }
      } label: {
        Image(systemName: "ellipsis").frame(width: 28, height: 26).contentShape(Rectangle())
      }
      .menuStyle(.button).menuIndicator(.hidden).fixedSize()
      .help("More").accessibilityLabel("More")
    }
    .buttonStyle(.plain).font(Studio.body).foregroundStyle(palette.muted)
    .padding(.leading, PopoverView.margin).padding(.trailing, 8).padding(.vertical, 7)
  }

  private var refreshName: String {
    model.lastUpdated.map { String(localized: "Refresh. Updated \($0.formatted(date: .omitted, time: .shortened))") }
      ?? String(localized: "Refresh")
  }

  /// `name` is the tooltip and what VoiceOver says. A spinner takes the icon's place while it's `busy`.
  private func icon(_ symbol: String, _ name: String, busy: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).opacity(busy ? 0 : 1)
        .overlay { if busy { ProgressView().controlSize(.mini) } }
        .frame(width: 28, height: 26).contentShape(Rectangle())
    }.help(name).accessibilityLabel(name)
  }
}
