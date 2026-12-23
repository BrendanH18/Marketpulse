import SwiftUI

@main
struct MarketPulseBarApp: App {
  // The delegate owns the model so it can reopen the portfolio window from the Dock.
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra {
      PopoverView(model: delegate.model)
    } label: {
      MenuBarLabel(menu: delegate.model.menu)
    }
    .menuBarExtraStyle(.window)
    .commands {
      CommandGroup(after: .appInfo) {
        UpdateCommands(model: delegate.model, menu: delegate.model.menu)
      }
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { delegate.model.showSettingsWindow() }.keyboardShortcut(",")
      }
      CommandGroup(after: .newItem) {
        LedgerFileCommands(model: delegate.model, menu: delegate.model.menu)
      }
      CommandMenu("Workspace") {
        WorkspaceCommands(model: delegate.model, menu: delegate.model.menu)
      }
      CommandGroup(replacing: .help) {
        HelpCommands(model: delegate.model, menu: delegate.model.menu)
      }
    }
  }
}

struct MenuBarLabel: View {
  @ObservedObject var menu: MenuState

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "waveform.path.ecg")
      Text(menu.values.title).monospacedDigit()
    }
  }
}

/// Menu items that track whether editing is currently possible. Like the ones below, they follow only
/// what the menus show.
struct LedgerFileCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    Button("Open Portfolio") { model.showPortfolio() }.keyboardShortcut("0")
    Button("Record Transaction…") { model.newTransaction() }.keyboardShortcut("n").disabled(!menu.values.canEdit)
    Divider()
    Button("Import CSV…") { model.chooseImport() }.keyboardShortcut("i").disabled(!menu.values.canEdit)
    Button("Export Ledger…") { model.exportLedger() }.keyboardShortcut("e").disabled(!menu.values.canEdit)
    Divider()
    Button("Open in Terminal") { model.openTUI() }.disabled(menu.values.demo)
  }
}

/// ⌘1 to ⌘9 open each workspace, in sidebar order, from anywhere in the app.
struct WorkspaceCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    ForEach(Array(Workspace.allCases.enumerated()), id: \.element) { index, workspace in
      Button(workspace.title) { model.showWorkspace(workspace) }
        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
    }
    Divider()
    Button("Refresh") { model.refresh() }.keyboardShortcut("r")
    Button(menu.values.privacy ? String(localized: "Show Amounts") : String(localized: "Hide Amounts")) {
      model.togglePrivacy()
    }
    .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(!menu.values.canEdit)
  }
}

/// "Update Available" when the last check found a newer release, and a way to check now.
struct UpdateCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    if StatusModel.updatesSupported {
      if let version = menu.values.update {
        Button("Update Available: MarketPulse \(version)…") { model.openReleaseNotes() }
        Button("Copy Install Command") { model.copyInstallCommand() }
      }
      Button("Check for Updates…") {
        model.showSettingsWindow(tab: 0)
        model.checkForUpdatesNow()
      }.disabled(!menu.values.canCheckForUpdates)
    }
  }
}

/// The way back to the welcome and the demo after the first run.
struct HelpCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    Button("Welcome to MarketPulse") { model.showWelcome() }
    if menu.values.demo {
      Button("Leave the Demo") { model.leaveDemo() }.disabled(!menu.values.canLeaveDemo)
    } else {
      Button("Explore a Demo Portfolio") {
        model.showPortfolio()
        model.enterDemo()
      }.disabled(!menu.values.canEnterDemo)
    }
  }
}

// MARK: - Popover

/// What the menu bar item opens: a glance at the portfolio, in the terminal theme's colours.
struct PopoverView: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    let p = model.palette
    VStack(alignment: .leading, spacing: 0) {
      BoundedPanel(reservedHeight: 130) {
        VStack(alignment: .leading, spacing: 0) {
          if let status = model.status {
            let alerts = model.desktop?.alerts ?? []
            let shown = [
              model.ledgerVersion, model.valuesVersion, model.showsStaleQuotes ? 1 : 0, status.privacy ? 1 : 0,
            ]
            Gate(key: shown) {
              Dashboard(
                status: status, palette: p, demo: model.demo, offline: model.showsStaleQuotes, alerts: alerts)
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
            }.foregroundStyle(p.down).padding(16)
          }
          if let error = model.refreshError {
            VStack(alignment: .leading, spacing: 6) {
              Text(error).foregroundStyle(p.down).fixedSize(horizontal: false, vertical: true)
              Button("Try again") { model.refresh() }.disabled(model.loading)
            }.padding(16)
          }
        }
      }
      if model.showUpdateBanner, let update = model.availableUpdate {
        // Menu bar builds have no app menu, so the popover is where they hear of updates.
        Hairline(color: p.border)
        HStack(spacing: 8) {
          Button("MarketPulse \(update.version) is available") { model.openReleaseNotes() }.foregroundStyle(p.accent)
          Spacer()
          Button("Copy Install Command") { model.copyInstallCommand() }.foregroundStyle(p.muted)
        }.buttonStyle(.plain).font(.system(size: 11)).padding(.horizontal, 16).padding(.vertical, 8)
      }
      Hairline(color: p.border)
      ActionBar(model: model, palette: p)
    }
    .frame(width: 320)
    .background(p.background)
    .foregroundStyle(p.foreground)
    .font(.system(size: 12))
    .environment(\.colorScheme, p.dark ? .dark : .light)
    .onAppear { model.refreshIfStale() }
  }
}

struct Hairline: View {
  let color: Color
  var body: some View { Rectangle().fill(color).frame(height: 1).accessibilityHidden(true) }
}

struct MarketDot: View {
  let state: String
  let palette: Palette

  var body: some View {
    let (label, color): (String, Color) =
      switch state {
      case "REGULAR": (String(localized: "Market open"), palette.up)
      case "PRE": (String(localized: "Pre-market"), palette.accent)
      case "POST": (String(localized: "After hours"), palette.accent)
      default: (String(localized: "Market closed"), palette.muted)
      }
    HStack(spacing: 5) {
      Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
      Text(label)
    }
  }
}

struct Dashboard: View {
  let status: StatusPayload
  let palette: Palette
  let demo: Bool
  let offline: Bool
  /// The portfolio window's alerts, which carry what `status --json` words in English.
  var alerts: [DesktopAlert] = []

  /// An alert as the user's language words it; in English, as the engine sent it.
  private func summary(_ alert: AlertRow) -> String {
    if Loc.english { return alert.summary }
    return alerts.first { $0.symbol == alert.symbol && $0.description == alert.summary }?.localizedDescription
      ?? alert.summary
  }

  var body: some View {
    let triggered = status.alerts.filter(\.triggered)
    VStack(alignment: .leading, spacing: 0) {
      headline.padding(16)
      if !triggered.isEmpty {
        PopoverSection(title: String(localized: "Triggered alerts"), palette: palette) {
          ForEach(triggered) { alert in
            Label(summary(alert), systemImage: "bell.badge.fill").foregroundStyle(palette.accent)
          }
        }
      }
      if !status.accounts.isEmpty {
        PopoverSection(title: String(localized: "Accounts"), palette: palette) {
          ForEach(status.accounts) { account in
            row(account.name, change: account.dayChangePct) {
              Text(Format.money(account.value, status.base, privacy: status.privacy, decimals: 0))
            }.help(DesktopAccount.typeLabel(account.type))
          }
        }
      }
      if !status.movers.isEmpty {
        PopoverSection(title: String(localized: "Top movers"), palette: palette) {
          ForEach(status.movers.prefix(3)) { mover in
            row(mover.symbol, change: mover.changePct) { EmptyView() }.help(mover.name)
          }
        }
      }
      if !status.watchlist.isEmpty {
        PopoverSection(title: String(localized: "Watchlist"), palette: palette) {
          ForEach(status.watchlist.prefix(8)) { quote in
            row(quote.symbol, change: quote.changePct) {
              Sparkline(values: quote.spark, color: palette.trend(quote.changePct)).frame(width: 56, height: 14)
              Text(Format.price(quote.price)).frame(width: 64, alignment: .trailing)
            }.help(quote.name)
          }
        }
      }
      if !status.errors.isEmpty {
        Text(status.errors.joined(separator: "\n")).font(.system(size: 11)).foregroundStyle(palette.muted)
          .lineLimit(3).padding(.horizontal, 16).padding(.bottom, 12)
      }
    }
  }

  private var headline: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(demo ? String(localized: "Demo portfolio") : String(localized: "Net worth"))
        Spacer()
        if offline {
          Label("Offline", systemImage: "wifi.slash").foregroundStyle(palette.down)
            .accessibilityLabel("Offline, cached quotes")
        } else if !status.marketState.isEmpty {
          MarketDot(state: status.marketState, palette: palette)
        }
      }.font(.system(size: 11)).foregroundStyle(palette.muted)
      VStack(alignment: .leading, spacing: 3) {
        Text(Format.money(status.netWorth, status.base, privacy: status.privacy))
          .font(.system(size: 26, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
        HStack(spacing: 6) {
          Text(
            "\(Format.arrow(status.dayChange)) \(Format.money(status.dayChange, status.base, privacy: status.privacy, decimals: 0, sign: true)) (\(Format.pct(status.dayChangePct)))"
          ).foregroundStyle(palette.trend(status.dayChange))
          Text("today").foregroundStyle(palette.muted)
        }
      }
      let recent = status.recentHistory
      if recent.count > 1 {
        HistoryLine(points: recent, palette: palette, base: status.base, privacy: status.privacy)
      }
      HStack(alignment: .top) {
        figure(
          String(localized: "Unrealized"),
          status.privacy
            ? Format.pct(status.unrealizedPct)
            : Format.money(status.unrealized, status.base, privacy: false, decimals: 0, sign: true),
          color: palette.trend(status.unrealized))
        figure(
          String(localized: "Income this year"),
          Format.money(status.incomeYtd, status.base, privacy: status.privacy, decimals: 0), color: palette.foreground)
      }
    }.monospacedDigit()
  }

  private func figure(_ label: String, _ value: String, color: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.system(size: 11)).foregroundStyle(palette.muted)
      Text(value).foregroundStyle(color)
    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
  }

  /// A name, its details, and today's change, in columns that line up from one section to the next.
  private func row(_ name: String, change: Double, @ViewBuilder details: () -> some View) -> some View {
    HStack(spacing: 8) {
      Text(name).lineLimit(1)
      Spacer(minLength: 4)
      details()
      Text(Format.pct(change)).foregroundStyle(palette.trend(change)).frame(width: 64, alignment: .trailing)
    }.monospacedDigit().accessibilityElement(children: .combine)
  }
}

extension StatusPayload {
  /// The desktop bridge sends every snapshot; the popover keeps its 30-day sparkline.
  var recentHistory: [HistoryPoint] {
    let since = Format.isoDay(Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now)
    return history.filter { $0.date >= since }
  }
}

struct PopoverSection<Content: View>: View {
  let title: String
  let palette: Palette
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.muted)
        .accessibilityAddTraits(.isHeader)
      content
    }
    .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) { Hairline(color: palette.border).padding(.horizontal, 16) }
  }
}

/// Values joined by a line, evenly spaced and filling the height. One path draws far faster than a
/// chart, and these are small enough to need no axes.
struct ValueLine: Shape {
  let values: [Double]
  /// Closed along the bottom, to fill the area under the line.
  var area = false

  func path(in rect: CGRect) -> Path {
    var path = Path()
    guard values.count > 1, let low = values.min(), let high = values.max() else { return path }
    let range = high - low
    let step = rect.width / CGFloat(values.count - 1)
    let points = values.enumerated().map { index, value in
      // A flat line runs through the middle.
      let height = range > 0 ? CGFloat((value - low) / range) : 0.5
      return CGPoint(x: rect.minX + CGFloat(index) * step, y: rect.maxY - height * rect.height)
    }
    path.addLines(points)
    if area {
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
      path.closeSubpath()
    }
    return path
  }
}

struct HistoryLine: View {
  let points: [HistoryPoint]
  let palette: Palette
  let base: String
  let privacy: Bool

  var body: some View {
    let values = points.map(\.value)
    let color = palette.trend((values.last ?? 0) - (values.first ?? 0))
    ZStack {
      ValueLine(values: values, area: true).fill(
        LinearGradient(colors: [color.opacity(0.2), color.opacity(0)], startPoint: .top, endPoint: .bottom))
      ValueLine(values: values).stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
    }
    .frame(height: 48)
    // The popover keeps showing this line in privacy mode; then it speaks only the direction.
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Net worth, last 30 days")
    .accessibilityValue(Spoken.history(points, base: base, amounts: !privacy))
  }
}

struct Sparkline: View {
  let values: [Double]
  let color: Color

  var body: some View {
    ValueLine(values: values).stroke(color, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
      // The change next to it says the same in words.
      .accessibilityHidden(true)
  }
}

struct ActionBar: View {
  @ObservedObject var model: StatusModel
  let palette: Palette

  var body: some View {
    let privacy = model.status?.privacy ?? false
    HStack(spacing: 2) {
      Button {
        model.showPortfolio()
      } label: {
        Text("Open Portfolio").fontWeight(.medium).foregroundStyle(palette.accent)
      }
      Spacer()
      if model.loading { ProgressView().controlSize(.mini).padding(.trailing, 4) }
      icon(
        privacy ? "eye.slash" : "eye", privacy ? String(localized: "Show amounts") : String(localized: "Hide amounts")
      ) { model.togglePrivacy() }
      icon("arrow.clockwise", refreshName) { model.refresh() }
      Menu {
        Button("Open in Terminal") { model.openTUI() }.disabled(model.demo)
        Button("Settings…") { model.showSettingsWindow() }
        Divider()
        Button("Quit MarketPulse") { NSApplication.shared.terminate(nil) }
      } label: {
        Image(systemName: "ellipsis").frame(width: 26, height: 22).contentShape(Rectangle())
      }
      .menuStyle(.button).menuIndicator(.hidden).fixedSize()
      .help("More").accessibilityLabel("More")
    }
    .buttonStyle(.plain).foregroundStyle(palette.muted)
    .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
  }

  private var refreshName: String {
    model.lastUpdated.map { String(localized: "Refresh. Updated \($0.formatted(date: .omitted, time: .shortened))") }
      ?? String(localized: "Refresh")
  }

  /// `name` is the tooltip and what VoiceOver says.
  private func icon(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).frame(width: 26, height: 22).contentShape(Rectangle())
    }.help(name).accessibilityLabel(name)
  }
}
