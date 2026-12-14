import AppKit
import Charts
import SwiftUI

enum Workspace: String, CaseIterable, Identifiable {
  case overview = "Overview"
  case holdings = "Holdings"
  case allocation = "Allocation"
  case activity = "Activity"
  case accounts = "Accounts"
  case watchlist = "Watchlist"
  case income = "Income"
  case tax = "Tax"
  case automation = "Automation"
  var id: String { rawValue }
  /// The name shown in the sidebar, header and menus. `rawValue` stays English: it's an identifier.
  var title: String {
    switch self {
    case .overview: return String(localized: "Overview")
    case .holdings: return String(localized: "Holdings")
    case .allocation: return String(localized: "Allocation")
    case .activity: return String(localized: "Activity")
    case .accounts: return String(localized: "Accounts")
    case .watchlist: return String(localized: "Watchlist")
    case .income: return String(localized: "Income")
    case .tax: return String(localized: "Tax")
    case .automation: return String(localized: "Automation")
    }
  }
  var icon: String {
    switch self {
    case .overview: return "square.grid.2x2"
    case .holdings: return "chart.pie"
    case .allocation: return "scope"
    case .activity: return "arrow.left.arrow.right"
    case .accounts: return "building.columns"
    case .watchlist: return "star"
    case .income: return "arrow.down.to.line"
    case .tax: return "percent"
    case .automation: return "bolt"
    }
  }
  var subtitle: String {
    switch self {
    case .overview: return String(localized: "A little perspective on your portfolio.")
    case .holdings: return String(localized: "Every position, in one place.")
    case .allocation: return String(localized: "Your mix, against the one you're aiming for.")
    case .activity: return String(localized: "The ledger behind your portfolio.")
    case .accounts: return String(localized: "Your accounts. Your bigger picture.")
    case .watchlist: return String(localized: "Keep an eye on what comes next.")
    case .income: return String(localized: "Distributions and interest you've recorded.")
    case .tax: return String(localized: "Capital gains, superficial losses, and contribution room.")
    case .automation: return String(localized: "The small routines that keep things up to date.")
    }
  }
}

enum DesktopSheet: String, Identifiable {
  case transaction, editTransaction, account, editAccount, room, alert, welcome
  case fixedAsset, manualAsset, valuation, assetClass, foreignProperty, targets, restoreBackup
  var id: String { rawValue }
}

struct PortfolioWindow: View {
  @StateObject private var draft = PortfolioWindowDraft()
  @FocusState private var searchFocused: Bool
  @ObservedObject var model: StatusModel

  var body: some View {
    // The rule misreads SwiftUI's labeled trailing closures (`detail:`) on this view as mixed arguments.
    // swift-format-ignore: OnlyOneTrailingClosureArgument
    NavigationSplitView {
      sidebar
        .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 245)
    } detail: {
      VStack(spacing: 0) {
        header
        if let error = model.errorMessage {
          notice(
            error, icon: "exclamationmark.triangle", color: Studio.red,
            dismiss: model.operationError == nil ? nil : { model.operationError = nil })
        }
        if let message = model.message {
          HStack {
            Text(message).font(.callout)
            Spacer()
            Button {
              model.message = nil
            } label: {
              Image(systemName: "xmark")
            }.buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss message")
          }.padding(12).background(Studio.mint.opacity(0.1))
        }
        if model.showUpdateBanner, let update = model.availableUpdate {
          HStack(spacing: 10) {
            Label("MarketPulse \(update.version) is available.", systemImage: "arrow.down.circle")
              .font(.system(size: 11)).foregroundStyle(Studio.mint)
            Spacer()
            Button("Release Notes") { model.openReleaseNotes() }.controlSize(.small)
            Button("Copy Install Command") { model.copyInstallCommand() }.controlSize(.small)
              .help("Paste it into Terminal to install the update. Your portfolio isn't changed.")
            Button {
              model.dismissUpdate()
            } label: {
              Image(systemName: "xmark")
            }.buttonStyle(.plain).help("Hide until the next version").accessibilityLabel("Hide update notice")
          }.padding(.horizontal, 30).padding(.vertical, 8).background(Studio.mint.opacity(0.08))
        }
        if let payload = model.desktop {
          if payload.demo {
            notice(
              String(localized: "Demo portfolio · Fictional data · Read-only"), icon: "sparkles", color: Studio.mint
            ).overlay(alignment: .trailing) {
              if !model.demoOnly {
                Button("Leave demo") { model.leaveDemo() }.controlSize(.small).disabled(model.saving)
                  .padding(.trailing, 30)
              }
            }
          }
          if payload.status.stale {
            notice(
              String(localized: "Cached quotes are in use. Values may be out of date."), icon: "wifi.exclamationmark",
              color: Studio.warn)
          }
          if !payload.warnings.isEmpty {
            notice(
              payload.localizedWarnings.joined(separator: " · "), icon: "exclamationmark.circle",
              color: Studio.warn)
          }
          workspace(payload)
        } else if model.loading {
          Spacer()
          ProgressView("Opening your portfolio…")
          Spacer()
        } else {
          ContentUnavailableView {
            Label("Couldn’t load your portfolio", systemImage: "chart.xyaxis.line")
          } description: {
            Text("Check the error above, then try refreshing your portfolio.")
          } actions: {
            Button("Try again") { model.refresh() }
          }
        }
        footer
      }
      .background(Studio.background)
    }
    .tint(Studio.mint)
    .foregroundStyle(Studio.text)
    .frame(minWidth: 980, minHeight: 680)
    .toolbar {
      ToolbarItemGroup {
        Button {
          model.togglePrivacy()
        } label: {
          Image(systemName: (model.status?.privacy ?? false) ? "eye.slash" : "eye")
        }
        .help("Toggle privacy mode")
        .accessibilityLabel(
          (model.status?.privacy ?? false) ? String(localized: "Show amounts") : String(localized: "Hide amounts")
        )
        .disabled(!model.canEdit)
        Button {
          model.refresh()
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .help("Refresh portfolio (⌘R)").accessibilityLabel("Refresh portfolio").keyboardShortcut("r")
        .disabled(model.loading || model.saving)
        Button {
          draft.sheet = .transaction
        } label: {
          Label("Record transaction", systemImage: "plus")
        }
        .disabled(!model.canEdit).keyboardShortcut("n")
      }
    }
    .sheet(
      item: $draft.sheet,
      onDismiss: {
        draft.pendingRestore = nil
        presentWelcome()
      }
    ) { item in
      switch item {
      case .transaction: TransactionSheet(model: model)
      case .editTransaction: TransactionSheet(model: model, editing: draft.editing)
      case .account: AccountSheet(model: model)
      case .editAccount: AccountSheet(model: model, editing: draft.editingAccount)
      case .room: RoomSheet(model: model, type: draft.roomType)
      case .alert: AlertSheet(model: model)
      case .fixedAsset: AssetSheet(model: model, kind: "FIXED")
      case .manualAsset: AssetSheet(model: model, kind: "MANUAL")
      case .valuation: AssetSheet(model: model, kind: "VALUE", symbol: draft.assetSymbol)
      case .assetClass: AssetClassSheet(model: model, symbol: draft.assetSymbol)
      case .foreignProperty: ForeignPropertySheet(model: model, symbol: draft.assetSymbol)
      case .targets: TargetsSheet(model: model)
      case .restoreBackup:
        if let selection = draft.pendingRestore {
          RestoreBackupSheet(model: model, backup: selection.backup, path: selection.path)
        }
      case .welcome:
        WelcomeSheet(
          model: model,
          createAccount: {
            model.leaveDemo()
            draft.sheet = .account
          },
          importCSV: {
            draft.sheet = nil
            // After the sheet closes (the file panel is modal, and the import sheet replaces this
            // one) and, from the demo, once the real portfolio is back so editing is allowed.
            Task {
              await model.leaveDemoAndReload()
              model.chooseImport()
            }
          },
          exploreDemo: {
            draft.sheet = nil
            model.enterDemo()
          })
      }
    }
    .onChange(of: model.welcomeRequest, initial: true) { _, _ in presentWelcome() }
    .onChange(of: model.desktop?.accounts.map(\.id)) { _, ids in
      // An archived account no longer filters Holdings and Activity.
      if draft.accountFilter != 0 && ids?.contains(draft.accountFilter) != true { draft.accountFilter = 0 }
    }
    .onChange(of: model.workspaceRequest, initial: true) { _, request in
      guard let request else { return }
      draft.section = request
      model.workspaceRequest = nil
    }
    .sheet(
      isPresented: $model.showImport,
      onDismiss: {
        model.closeImport()
        presentWelcome()
      }
    ) {
      ImportSheet(model: model)
    }
  }

  /// Shows a requested welcome, or leaves the request pending until the open sheet closes:
  /// never cover a form the user is filling in.
  private func presentWelcome() {
    guard model.welcomeRequest != nil else { return }
    if draft.sheet == .welcome {
      model.welcomeRequest = nil
      return
    }
    guard draft.sheet == nil && !model.showImport else { return }
    model.welcomeRequest = nil
    model.markWelcomeShown()
    draft.sheet = .welcome
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "waveform.path.ecg").font(.system(size: 24)).foregroundStyle(Studio.mint)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: "MarketPulse").font(.system(size: 17, weight: .semibold))
          Text("YOUR PERSONAL LEDGER").font(.system(size: 8, weight: .medium)).tracking(1.4)
            .foregroundStyle(Studio.muted)
        }
      }.padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 30)
        .accessibilityElement(children: .ignore).accessibilityLabel("MarketPulse, your personal ledger")
      Text("WORKSPACE").font(.system(size: 10, weight: .medium)).tracking(1.5).foregroundStyle(
        Studio.muted
      ).padding(.leading, 22)
      List(Workspace.allCases, selection: $draft.section) { item in
        Label(item.title, systemImage: item.icon).padding(.vertical, 7).tag(item)
      }.listStyle(.sidebar).scrollContentBackground(.hidden)
      Spacer()
      VStack(alignment: .leading, spacing: 14) {
        Button {
          model.chooseImport()
        } label: {
          Label("Import a CSV", systemImage: "square.and.arrow.down")
        }.disabled(!model.canEdit)
        Button {
          model.exportLedger()
        } label: {
          Label("Export ledger", systemImage: "square.and.arrow.up")
        }.disabled(!model.canEdit)
        Button {
          model.openTUI()
        } label: {
          Label("Open terminal", systemImage: "terminal")
        }.disabled(model.demo)
        Divider().overlay(Studio.line)
        Label("Stored on your Mac", systemImage: "lock.shield").font(.system(size: 11))
          .foregroundStyle(Studio.muted)
      }.buttonStyle(.plain).font(.system(size: 12)).padding(22)
    }.background(Studio.panel)
  }

  private var header: some View {
    HStack(alignment: .center) {
      VStack(alignment: .leading, spacing: 7) {
        Text((draft.section ?? .overview).title).font(.system(size: 28, weight: .semibold))
        Text((draft.section ?? .overview).subtitle).font(.system(size: 12)).foregroundStyle(
          Studio.muted)
      }
      Spacer()
      if draft.section == .holdings || draft.section == .activity {
        HStack {
          let search = draft.section == .activity ? $draft.activitySearch : $draft.holdingsSearch
          Button {
            searchFocused = true
          } label: {
            Image(systemName: "magnifyingglass").foregroundStyle(Studio.muted)
          }.buttonStyle(.plain).keyboardShortcut("f").help("Find (⌘F)").accessibilityLabel("Find")
          TextField(
            draft.section == .activity ? String(localized: "Search activity") : String(localized: "Search holdings"),
            text: search
          ).textFieldStyle(.plain).focused($searchFocused)
            .onExitCommand {
              if search.wrappedValue.isEmpty { searchFocused = false } else { search.wrappedValue = "" }
            }
          if !search.wrappedValue.isEmpty {
            Button {
              search.wrappedValue = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }.buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
          }
        }.padding(10).frame(width: 210).background(
          Studio.panel, in: RoundedRectangle(cornerRadius: 8))
      } else {
        Text(Date.now, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
          .font(.system(size: 12)).foregroundStyle(Studio.muted)
      }
    }.padding(.horizontal, 30).padding(.top, 26).padding(.bottom, 24)
  }

  @ViewBuilder private func workspace(_ p: DesktopPayload) -> some View {
    switch draft.section ?? .overview {
    case .overview:
      OverviewWorkspace(
        payload: p, newAccount: { draft.sheet = .account },
        newTransaction: { draft.sheet = .transaction }, welcome: { draft.sheet = .welcome },
        canEdit: model.canEdit)
    case .holdings:
      HoldingsWorkspace(
        payload: p, search: $draft.holdingsSearch, accountFilter: $draft.accountFilter, canEdit: model.canEdit,
        showSheet: { sheet, symbol in
          draft.assetSymbol = symbol
          draft.sheet = sheet
        })
    case .allocation:
      AllocationWorkspace(
        payload: p, canEdit: model.canEdit, setTargets: { draft.sheet = .targets },
        showHoldings: { draft.section = .holdings })
    case .activity:
      ActivityWorkspace(
        payload: p, model: model, search: $draft.activitySearch, accountFilter: $draft.accountFilter,
        edit: { t in
          draft.editing = t
          draft.sheet = .editTransaction
        })
    case .accounts:
      AccountsWorkspace(
        payload: p, canEdit: model.canEdit, add: { draft.sheet = .account },
        edit: { account in
          draft.editingAccount = account
          draft.sheet = .editAccount
        },
        setRoom: { type in
          draft.roomType = type
          draft.sheet = .room
        },
        showArchived: { model.showSettingsWindow(tab: SettingsWindowController.dataTab) })
    case .watchlist: WatchlistWorkspace(model: model, addAlert: { draft.sheet = .alert })
    case .income: IncomeWorkspace(payload: p)
    case .tax:
      TaxWorkspace(
        model: model, payload: p,
        edit: { t in
          draft.editing = t
          draft.sheet = .editTransaction
        })
    case .automation:
      AutomationWorkspace(model: model) { backup, path in
        draft.pendingRestore = (backup, path)
        draft.sheet = .restoreBackup
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      Circle().fill(model.errorMessage != nil ? Studio.red : Studio.mint).frame(width: 5, height: 5)
        .accessibilityHidden(true)
      Text(
        model.loading
          ? String(localized: "Refreshing portfolio…")
          : model.saving
            ? String(localized: "Saving…")
            : model.demo ? String(localized: "Demo portfolio") : String(localized: "Local ledger"))
      if let date = model.lastUpdated {
        Text("· Updated \(date.formatted(date: .omitted, time: .shortened))")
      }
      Spacer()
      Text("\(model.status?.base ?? "CAD") · Quotes may be delayed")
    }.font(.system(size: 10)).foregroundStyle(Studio.muted).padding(.horizontal, 30).padding(
      .vertical, 12
    )
    .overlay(alignment: .top) { Rectangle().fill(Studio.line).frame(height: 1) }
  }

  private func notice(_ text: String, icon: String, color: Color, dismiss: (() -> Void)? = nil) -> some View {
    HStack {
      Label(text, systemImage: icon).font(.system(size: 11)).foregroundStyle(color)
      Spacer(minLength: 0)
      if let dismiss {
        Button(action: dismiss) { Image(systemName: "xmark") }
          .buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss message")
      }
    }.padding(.horizontal, 30).padding(.vertical, 10).background(color.opacity(0.08))
  }
}

private struct Surface<Content: View>: View {
  let title: String
  let trailing: String
  @ViewBuilder var content: Content
  init(_ title: String, trailing: String = "", @ViewBuilder content: () -> Content) {
    self.title = title
    self.trailing = trailing
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        Text(title).font(.system(size: 14, weight: .semibold))
        Spacer()
        Text(trailing).font(.system(size: 10)).foregroundStyle(Studio.muted)
      }
      content
    }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
      .background(Studio.panel, in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(Studio.line))
      // A named group: without it, VoiceOver merges the combined rows inside into one element.
      .accessibilityElement(children: .contain).accessibilityLabel(title)
  }
}

private struct Metric: View {
  let title: String
  let value: String
  let detail: String
  var color: Color = Studio.text
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title.localizedUppercase).font(.system(size: 9, weight: .medium)).tracking(1.3)
        .foregroundStyle(Studio.muted)
      Text(value).font(.system(size: 25, weight: .medium)).monospacedDigit().foregroundStyle(color)
      Text(detail).font(.system(size: 10)).foregroundStyle(Studio.muted)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(20).background(
      Studio.panel, in: RoundedRectangle(cornerRadius: 10)
    )
    .accessibilityElement(children: .combine)
  }
}

private struct OverviewWorkspace: View {
  @StateObject private var draft = OverviewWorkspaceDraft()
  let payload: DesktopPayload
  let newAccount: () -> Void
  let newTransaction: () -> Void
  let welcome: () -> Void
  let canEdit: Bool
  private var s: StatusPayload { payload.status }
  private var points: [HistoryPoint] {
    if draft.period == 0 { return s.history }
    let since = Calendar.current.date(byAdding: .day, value: -draft.period, to: .now) ?? .now
    // Snapshot dates are local calendar days; compare in local time, not UTC.
    let iso = Format.isoDay(since)
    return s.history.filter { $0.date >= iso }
  }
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
        Surface(String(localized: "Portfolio value"), trailing: String(localized: "\(s.base) · DAILY SNAPSHOTS")) {
          HStack {
            Text(s.privacy ? String(localized: "Values hidden") : String(localized: "The bigger picture")).font(
              .system(size: 12)
            )
            .foregroundStyle(Studio.muted)
            Spacer()
            Picker("History range", selection: $draft.period) {
              Text("1M").tag(30)
              Text("3M").tag(90)
              Text("6M").tag(180)
              Text("1Y").tag(365)
              Text("ALL").tag(0)
            }.pickerStyle(.segmented).frame(width: 270)
          }
          if s.privacy {
            ContentUnavailableView("Chart hidden in privacy mode", systemImage: "eye.slash").frame(
              height: 215)
          } else if points.count < 2 {
            ContentUnavailableView(
              "Your history starts here", systemImage: "chart.xyaxis.line",
              description: Text(
                "MarketPulse saves a snapshot of your portfolio each day it runs with fresh prices. Your chart fills in from there."
              )
            ).frame(height: 215)
          } else {
            Chart(points) { point in
              AreaMark(
                x: .value("Date", chartDate(point.date)), yStart: .value("Baseline", lowerBound),
                yEnd: .value("Value", point.value)
              )
              .foregroundStyle(
                LinearGradient(
                  colors: [Studio.mint.opacity(0.22), Studio.mint.opacity(0.01)], startPoint: .top,
                  endPoint: .bottom)
              )
              .accessibilityHidden(true)
              LineMark(x: .value("Date", chartDate(point.date)), y: .value("Value", point.value))
                .foregroundStyle(Studio.mint).lineStyle(StrokeStyle(lineWidth: 2.5))
                .accessibilityLabel(Spoken.day(point.date))
                .accessibilityValue(Format.money(point.value, s.base, privacy: false, decimals: 0))
            }
            .accessibilityLabel("Portfolio value chart")
            .accessibilityValue(Spoken.history(points, base: s.base))
            .chartYScale(domain: lowerBound...upperBound)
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
            .chartXSelection(value: .constant(nil as Date?))
            .frame(height: 215)
          }
        }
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
  private var lowerBound: Double { (points.map(\.value).min() ?? 0) * 0.97 }
  private var upperBound: Double { max(lowerBound + 1, (points.map(\.value).max() ?? 1) * 1.02) }
}

private func chartDate(_ raw: String) -> Date {
  ISO8601DateFormatter().date(from: raw + "T12:00:00Z") ?? .now
}
private let ledgerDayParser = Date.ParseStrategy(
  format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .autoupdatingCurrent)

/// A ledger day ("2026-11-05") in the user's date format, or as sent when it doesn't parse.
private func shownDay(_ raw: String) -> String {
  guard let date = try? Date(raw, strategy: ledgerDayParser) else { return raw }
  return date.formatted(date: .numeric, time: .omitted)
}
/// A percentage given out of 100 ("12.5"), in the user's format: "12.5%", "12,5 %".
private func shownPercent(_ value: Double) -> String {
  (value / 100).formatted(.percent.precision(.fractionLength(1)))
}
private func monthLabel(_ raw: String) -> String {
  guard let date = ISO8601DateFormatter().date(from: raw + "-15T12:00:00Z") else { return raw }
  return date.formatted(.dateTime.month(.abbreviated).year(.twoDigits))
}
private func accountName(_ id: Int, _ payload: DesktopPayload) -> String {
  payload.accounts.first { $0.id == id }?.name ?? String(localized: "Account #\(id)")
}
/// "1 unit" or "20 units", with `shown` the formatted count; a masked count reads as plural.
private func unitCount(_ value: Double, _ shown: String, privacy: Bool) -> String {
  if privacy { return String(localized: "\(Format.mask) units") }
  return value == 1 ? String(localized: "1 unit") : String(localized: "\(shown) units")
}
/// Signed from the account's point of view: + money in, − money out. Splits show their ratio,
/// and share-only entries (DRIP, transfers) carry no sign.
private func activityAmount(_ t: DesktopTransaction, privacy: Bool) -> String {
  if t.type == "SPLIT" { return t.ratio > 0 ? "×\(t.ratio.formatted())" : "—" }
  // Without a market price a transfer has no value to show, only what moved.
  if t.type == "TRANSFER" && t.price == 0 {
    return unitCount(t.quantity, t.quantity.formatted(.number.precision(.fractionLength(0...4))), privacy: privacy)
  }
  return Format.money(t.signedValue, t.currency, privacy: privacy, sign: t.direction != 0)
}
private func activityColor(_ t: DesktopTransaction) -> Color {
  t.direction == 0 ? Studio.muted : Studio.trend(t.signedValue)
}

private struct AccountFilter: View {
  let accounts: [DesktopAccount]
  @Binding var selected: Int
  var body: some View {
    Picker("Account", selection: $selected) {
      Text("All accounts").tag(0)
      ForEach(accounts) { Text($0.name).tag($0.id) }
    }.frame(width: 240)
  }
}

private struct NoFilterResults: View {
  let title: String
  @Binding var search: String
  @Binding var account: Int

  var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: "magnifyingglass")
    } description: {
      Text("Try another search or select a different account.")
    } actions: {
      Button("Clear filters") {
        search = ""
        account = 0
      }
    }
  }
}

private struct HoldingsWorkspace: View {
  @StateObject private var draft = HoldingsWorkspaceDraft()
  let payload: DesktopPayload
  @Binding var search: String
  @Binding var accountFilter: Int
  let canEdit: Bool
  /// Opens an asset sheet, for the given symbol where it needs one.
  let showSheet: (DesktopSheet, String) -> Void
  private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var rows: [DesktopPosition] {
    return payload.positions.filter {
      (accountFilter == 0 || $0.accountId == accountFilter)
        && (query.isEmpty
          || "\($0.symbol) \($0.name) \($0.account) \($0.localizedAssetClass)".localizedCaseInsensitiveContains(query))
    }
    .sorted { draft.sortByValue ? ($0.value ?? 0) > ($1.value ?? 0) : $0.symbol < $1.symbol }
  }
  private func asset(_ symbol: String) -> DesktopAsset? { payload.assets?.first { $0.symbol == symbol } }

  /// The price's tooltip and spoken detail: how old a cached price is, and which provider
  /// served it when that isn't the primary one. nil for a fresh price from the primary.
  private func quoteNote(_ p: DesktopPosition) -> String? {
    var parts: [String] = []
    if p.stale {
      parts.append(
        p.quoteAgeSeconds.map {
          String(localized: "Cached price from \(BridgeDate.relative(Date(timeIntervalSinceNow: -$0)))")
        } ?? String(localized: "Cached price from the offline cache"))
    }
    // Without a provider list there's no telling which is primary, so say nothing.
    if let source = p.quoteSource, !source.isEmpty, let primary = payload.primaryProvider, source != primary {
      let fallback = payload.providers?.first { $0.name == source }?.role == "fallback"
      let label = payload.providerLabel(source)
      parts.append(
        fallback
          ? String(localized: "Price from \(label), the fallback provider") : String(localized: "Price from \(label)"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: ". ")
  }

  @ViewBuilder private func positionActions(_ p: DesktopPosition) -> some View {
    if asset(p.symbol)?.manual == true {
      Button("Record a valuation…") { showSheet(.valuation, p.symbol) }.disabled(!canEdit)
    }
    Button("Change asset class…") { showSheet(.assetClass, p.symbol) }
      .disabled(!canEdit || payload.assets == nil)
    Button("Foreign property (T1135)…") { showSheet(.foreignProperty, p.symbol) }
      .disabled(!canEdit || payload.assets == nil)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        AccountFilter(accounts: payload.accounts, selected: $accountFilter)
        Spacer()
        if let p = rows.first(where: { $0.id == draft.selection }) {
          Menu {
            positionActions(p)
          } label: {
            Image(systemName: "ellipsis.circle")
          }.fixedSize().accessibilityLabel("Actions for \(p.symbol)").help("Actions for \(p.symbol)")
        }
        Menu {
          Button("GIC or bond…") { showSheet(.fixedAsset, "") }
          Button("Property or other asset…") { showSheet(.manualAsset, "") }
        } label: {
          Label("Add asset", systemImage: "plus")
        }.fixedSize().disabled(!canEdit || payload.accounts.isEmpty || payload.assets == nil)
          .help(
            "Add something the market can't price: a GIC or bond valued by its interest, or an asset you value yourself."
          )
        Button(draft.sortByValue ? String(localized: "Sort: value ↓") : String(localized: "Sort: symbol A–Z")) {
          draft.sortByValue.toggle()
        }.buttonStyle(.bordered)
        Text(rows.count == 1 ? String(localized: "1 position") : String(localized: "\(rows.count) positions"))
          .foregroundStyle(Studio.muted)
      }.font(.system(size: 11)).padding(.horizontal, 30)
      Table(rows, selection: $draft.selection) {
        TableColumn("Asset") { p in
          VStack(alignment: .leading, spacing: 3) {
            Text(p.symbol).fontWeight(.medium)
            Text(p.name).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
            if let summary = asset(p.symbol)?.summary {
              Text(summary).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1)
            }
          }.padding(.vertical, 6).accessibilityElement(children: .combine)
        }.width(min: 140, ideal: 190)
        TableColumn("Account", value: \.account).width(min: 100, ideal: 140)
        TableColumn("Quantity") { p in
          Text(
            payload.status.privacy
              ? Format.mask : p.quantity.formatted(.number.precision(.fractionLength(0...4)))
          ).monospacedDigit()
        }.width(80)
        TableColumn("Price") { p in
          // A manual price or accrued GIC price can be the entire asset value.
          let shown = payload.masksPrice(of: p) ? Format.mask : "\(Format.price(p.price)) \(p.currency)"
          let note = quoteNote(p)
          Text(p.stale ? String(localized: "\(shown) · cached") : shown)
            .modifier(RowTint(Studio.muted)).monospacedDigit()
            .help(note ?? "")
            // Spoken in words, so a cached price never depends on the muted tint or the dot.
            .accessibilityLabel(note.map { "\(shown). \($0)" } ?? shown)
        }.width(125)
        TableColumn("Value (\(payload.status.base))") { p in
          Text(Format.money(p.value, payload.status.base, privacy: payload.status.privacy))
            .monospacedDigit()
        }.width(120)
        TableColumn("Gain") { p in
          Text(
            Format.money(p.gain, payload.status.base, privacy: payload.status.privacy, sign: true)
          ).modifier(RowTint(Studio.trend(p.gain))).monospacedDigit()
        }.width(110)
        TableColumn("Today") { p in
          Text(p.dayChangePct.map(Format.pct) ?? "—").modifier(RowTint(Studio.trend(p.dayChangePct)))
            .monospacedDigit()
        }.width(75)
      }.scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: DesktopPosition.ID.self) { ids in
          if ids.count == 1, let p = rows.first(where: { ids.contains($0.id) }) {
            positionActions(p)
          }
        }
        .overlay {
          if rows.isEmpty {
            if query.isEmpty && accountFilter == 0 {
              ContentUnavailableView(
                "No positions to show", systemImage: "chart.pie",
                description: Text("Record a buy or import transactions to see your holdings."))
            } else {
              NoFilterResults(
                title: String(localized: "No matching holdings"), search: $search, account: $accountFilter)
            }
          }
        }
    }
  }
}

/// The asset-class mix against the user's targets (`marketpulse allocation`). Suggestions only.
private struct AllocationWorkspace: View {
  let payload: DesktopPayload
  let canEdit: Bool
  let setTargets: () -> Void
  let showHoldings: () -> Void
  private var s: StatusPayload { payload.status }
  private var rows: [RebalanceRow] { payload.rebalance ?? [] }
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if payload.targets == nil {
          ContentUnavailableView(
            "Update MarketPulse to set targets", systemImage: "scope",
            description: Text("This version of the engine doesn't report allocation targets."))
        } else if rows.isEmpty {
          ContentUnavailableView {
            Label("Set the mix you're aiming for", systemImage: "scope")
          } description: {
            Text(
              "Give each asset class a target percentage, and MarketPulse shows how far your portfolio is from it."
            )
          } actions: {
            Button("Set targets…", action: setTargets).buttonStyle(.borderedProminent).tint(Studio.fill)
              .disabled(!canEdit)
          }
        } else {
          Surface(
            String(localized: "Against your targets"), trailing: String(localized: "BY ASSET CLASS · \(s.base)")
          ) {
            HStack {
              Text("Allocated: \(percent(payload.targets?.map(\.weight).reduce(0, +) ?? 0))")
                .font(.system(size: 12)).foregroundStyle(Studio.muted)
              Spacer()
              Button("Change targets…", action: setTargets).disabled(!canEdit)
            }
            if s.privacy {
              ContentUnavailableView("Allocation hidden in privacy mode", systemImage: "eye.slash").frame(
                height: 160)
            } else {
              targetsGrid
            }
            Text(
              "Suggestions only: MarketPulse never places trades. Amounts use today's prices and exchange rates, and leave out fees and taxes. A symbol's class comes from its listing; to change it, right-click it in Holdings."
            ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
              Spacer()
              Button("Show Holdings", action: showHoldings)
            }
          }
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
  private var targetsGrid: some View {
    Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 12) {
      GridRow {
        heading(String(localized: "Class")).gridColumnAlignment(.leading)
        heading(String(localized: "Now"))
        heading(String(localized: "Target"))
        heading(String(localized: "Drift"))
        heading(String(localized: "To reach the target"))
      }
      Divider().overlay(Studio.line).gridCellUnsizedAxes(.horizontal)
      ForEach(rows) { row in
        GridRow {
          Text(row.localizedLabel).fontWeight(.medium)
          Text(percent(row.weight)).monospacedDigit()
          Text(row.target > 0 ? percent(row.target) : "—").monospacedDigit().foregroundStyle(Studio.muted)
          Text(drift(row.drift)).monospacedDigit()
            .foregroundStyle(abs(row.drift) >= 5 ? Studio.warn : Studio.muted)
          Text(suggestion(row)).monospacedDigit()
        }
      }
    }.font(.system(size: 12))
  }
  private func heading(_ text: String) -> some View {
    Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(Studio.muted)
  }
  private func percent(_ value: Double) -> String { shownPercent(value) }
  /// Percentage points, signed: "+2.5 pts".
  private func drift(_ value: Double) -> String {
    let points = value.formatted(
      .number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    return String(localized: "\(points) pts")
  }
  /// The amount to buy or sell, or nothing once it's within a rounding error.
  private func suggestion(_ row: RebalanceRow) -> String {
    if s.privacy { return Format.mask }
    if abs(row.delta) < 1 { return String(localized: "On target") }
    let amount = Format.money(abs(row.delta), s.base, privacy: false, decimals: 0)
    return row.delta > 0 ? String(localized: "Add \(amount)") : String(localized: "Reduce by \(amount)")
  }
}

private struct ActivityWorkspace: View {
  let payload: DesktopPayload
  @ObservedObject var model: StatusModel
  @Binding var search: String
  @Binding var accountFilter: Int
  let edit: (DesktopTransaction) -> Void
  @StateObject private var draft = ActivityWorkspaceDraft()
  private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var rows: [DesktopTransaction] {
    return payload.activity.filter {
      (accountFilter == 0 || $0.accountId == accountFilter)
        && (query.isEmpty
          || "\($0.date) \($0.symbol) \($0.type) \(TransactionEntry.label($0.type)) \($0.note)"
            .localizedCaseInsensitiveContains(query)
          || accountName($0.accountId, payload).localizedCaseInsensitiveContains(query)
          || $0.targetAccount.localizedCaseInsensitiveContains(query)
          || shownDay($0.date).localizedCaseInsensitiveContains(query))
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        AccountFilter(accounts: payload.accounts, selected: $accountFilter)
        if let id = draft.selection, let t = only([id]) {
          Button("Edit…") { edit(t) }.disabled(!canEdit(t))
        }
        Spacer()
        Text(
          rows.count == 1
            ? String(localized: "1 transaction · + money in, − money out, in original currency")
            : String(localized: "\(rows.count) transactions · + money in, − money out, in original currency")
        ).font(
          .system(size: 11)
        )
        .foregroundStyle(Studio.muted)
      }.padding(.horizontal, 30)
      Table(rows, selection: $draft.selection) {
        TableColumn("Date") { t in Text(shownDay(t.date)) }.width(100)
        TableColumn("Type") { t in Text(TransactionEntry.label(t.type)).modifier(RowTint(Studio.mint)) }.width(115)
        TableColumn("Symbol", value: \.symbol).width(85)
        TableColumn("Account") { t in
          let source = accountName(t.accountId, payload)
          let account = t.targetAccount.isEmpty ? source : "\(source) → \(t.targetAccount)"
          Text(verbatim: account)
        }.width(min: 220, ideal: 235)
        TableColumn("Amount") { t in
          Text(activityAmount(t, privacy: payload.status.privacy)).monospacedDigit()
            .modifier(RowTint(activityColor(t)))
        }.width(120)
        // The rate the broker charged, on the entries that have one.
        TableColumn("FX rate") { t in Text(t.fxRateLabel ?? "") }.width(min: 90, ideal: 130)
        TableColumn("Note", value: \.note)
      }.scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: DesktopTransaction.ID.self) { ids in
          if let t = only(ids) {
            Button("Edit…") { edit(t) }.disabled(!canEdit(t))
            Button("Delete…", role: .destructive) { draft.deleting = t }.disabled(!model.canEdit)
          }
        } primaryAction: { ids in
          if let t = only(ids), canEdit(t) { edit(t) }
        }
        .onDeleteCommand {
          if model.canEdit, let id = draft.selection, let t = only([id]) { draft.deleting = t }
        }
        .overlay {
          if rows.isEmpty {
            if query.isEmpty && accountFilter == 0 {
              ContentUnavailableView(
                "No transactions yet", systemImage: "arrow.left.arrow.right",
                description: Text("Record a transaction or import a CSV to see activity here."))
            } else {
              NoFilterResults(
                title: String(localized: "No matching activity"), search: $search, account: $accountFilter)
            }
          }
        }
    }
    .confirmationDialog(
      "Delete this transaction?",
      isPresented: Binding(get: { draft.deleting != nil }, set: { if !$0 { draft.deleting = nil } }),
      presenting: draft.deleting
    ) { t in
      Button("Delete", role: .destructive) {
        Task {
          await model.perform(
            ["txn", "delete", "--yes"] + t.revisionArguments + ["--", String(t.id)],
            success: String(localized: "Transaction deleted"),
            privateFailure: String(localized: "Couldn't delete this transaction. Check the ledger and try again."))
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { t in
      Text(
        "\(describe(t)). Holdings, cost base, and gains are worked out again without it. This can't be undone."
      )
    }
  }

  private func only(_ ids: Set<Int>) -> DesktopTransaction? {
    ids.count == 1 ? rows.first { ids.contains($0.id) } : nil
  }
  /// Transfers, DRIPs, splits and returns of capital can be deleted and recorded again, not edited.
  private func canEdit(_ t: DesktopTransaction) -> Bool {
    model.canEdit && TransactionEntry.editableTypes.contains(t.type)
  }
  private func describe(_ t: DesktopTransaction) -> String {
    [
      shownDay(t.date), [TransactionEntry.label(t.type), t.symbol].filter { !$0.isEmpty }.joined(separator: " "),
      activityAmount(t, privacy: payload.status.privacy), t.fxRateLabel ?? "", accountName(t.accountId, payload),
    ].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

/// A table cell's colour, dropped while its row is selected so the text takes the selection's
/// own (white on the accent colour) instead of green or red on blue.
private struct RowTint: ViewModifier {
  @Environment(\.backgroundProminence) private var prominence
  let color: Color
  init(_ color: Color) { self.color = color }
  func body(content: Content) -> some View {
    if prominence == .increased { content } else { content.foregroundStyle(color) }
  }
}

private final class ActivityWorkspaceDraft: ObservableObject {
  @Published var selection: Int?
  @Published var deleting: DesktopTransaction?
}

private struct AccountsWorkspace: View {
  let payload: DesktopPayload
  let canEdit: Bool
  let add: () -> Void
  let edit: (DesktopAccount) -> Void
  let setRoom: (String) -> Void
  let showArchived: () -> Void
  /// Room types worth showing: ones with room entered, or an account that uses them. With
  /// neither, all of them, so room can be entered before the account is opened.
  private var roomTypes: [String] {
    let used = ContributionRoom.types.filter { type in
      payload.room.contains { $0.accountType == type } || payload.accounts.contains { $0.type == type }
    }
    return used.isEmpty ? ContributionRoom.types : used
  }
  var body: some View {
    let privacy = payload.status.privacy
    ScrollView {
      VStack(spacing: 18) {
        HStack {
          Text("\(payload.accounts.count) active accounts").foregroundStyle(Studio.muted)
          if let archived = payload.archivedAccounts?.count, archived > 0 {
            Button(
              archived == 1 ? String(localized: "1 archived") : String(localized: "\(archived) archived"),
              action: showArchived
            )
            .buttonStyle(.link).help("Archived accounts are listed in Settings › Data, to unarchive them")
          }
          Spacer()
          Button("Add account", systemImage: "plus", action: add).disabled(!canEdit)
        }
        ForEach(payload.accounts) { a in
          Surface(a.name, trailing: DesktopAccount.typeLabel(a.type)) {
            HStack {
              VStack(alignment: .leading, spacing: 8) {
                Text(a.institution.isEmpty ? String(localized: "Personal account") : a.institution).foregroundStyle(
                  Studio.muted)
                Text(
                  a.trackCash
                    ? String(localized: "Holdings and cash are tracked · \(a.currency)")
                    : String(localized: "Holdings are tracked; cash is excluded · \(a.currency)")
                ).font(.system(size: 11)).foregroundStyle(Studio.muted)
                Button("Edit account…") { edit(a) }.disabled(!canEdit).controlSize(.small)
                  .accessibilityLabel("Edit \(a.name)")
              }
              Spacer()
              Text(
                Format.money(
                  payload.status.accounts.first { $0.name == a.name }?.value ?? 0,
                  payload.status.base, privacy: privacy)
              )
              .font(.system(size: 24, weight: .medium)).monospacedDigit()
            }
          }.contextMenu {
            Button("Edit Account…") { edit(a) }.disabled(!canEdit)
          }
        }
        Surface(
          String(localized: "Contribution room"), trailing: String(localized: "IN CAD · FROM THE ROOM YOU ENTERED")
        ) {
          ForEach(roomTypes, id: \.self) { type in
            let room = payload.room.first { $0.accountType == type }
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                Text(DesktopAccount.typeLabel(type))
                Text(
                  room.map {
                    let start = Format.money($0.startingRoom, "CAD", privacy: privacy)
                    return String(localized: "From \(start) on January 1, \(String($0.asOfYear))")
                  } ?? String(localized: "Not set yet")
                ).font(.system(size: 11)).foregroundStyle(Studio.muted)
              }
              Spacer()
              if let room {
                RoomRemaining(room: room, privacy: privacy)
              }
              Button(room == nil ? String(localized: "Set…") : String(localized: "Update…")) { setRoom(type) }
                .disabled(!canEdit).controlSize(.small)
                .accessibilityLabel(
                  room == nil
                    ? String(localized: "Set \(DesktopAccount.typeLabel(type)) room")
                    : String(localized: "Update \(DesktopAccount.typeLabel(type)) room"))
            }
          }
          // Room entered in the terminal for other types (e.g. RESP) is shown, not edited here.
          ForEach(payload.room.filter { !ContributionRoom.types.contains($0.accountType) }) { r in
            HStack {
              Text(DesktopAccount.typeLabel(r.accountType))
              Spacer()
              RoomRemaining(room: r, privacy: privacy)
            }
          }
          Text(
            "Deposits to your accounts of each type are subtracted. Confirm the figures against CRA My Account before contributing."
          ).font(.system(size: 11)).foregroundStyle(Studio.muted)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}

private struct RoomRemaining: View {
  let room: ContributionRoom
  let privacy: Bool

  var body: some View {
    if let remaining = room.remaining {
      Text(Format.money(remaining, "CAD", privacy: privacy))
        .foregroundStyle(privacy ? Studio.muted : Studio.trend(remaining))
        .monospacedDigit()
    } else {
      let details = privacy ? "" : (room.missingFx ?? []).map { "\($0.currency) · \($0.date)" }.joined(separator: "\n")
      VStack(alignment: .trailing, spacing: 2) {
        let missingTransferPrice = (room.missingTransferValues ?? 0) > 0
        if missingTransferPrice {
          Text("Enter the market price on in-kind transfers")
        }
        if !missingTransferPrice || room.missingFx?.isEmpty == false {
          Text("Historical exchange rates unavailable").help(details)
        }
      }
      .foregroundStyle(Studio.warn)
    }
  }
}

private struct WatchlistWorkspace: View {
  @StateObject private var draft = WatchlistWorkspaceDraft()
  @ObservedObject var model: StatusModel
  let addAlert: () -> Void
  private func watch() {
    let symbol = draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard model.canEdit, !symbol.isEmpty else { return }
    let original = draft.symbol
    Task {
      if await model.perform(["watch", "add", "--", symbol], success: String(localized: "Added to watchlist")),
        original == draft.symbol
      {
        draft.symbol = ""
      }
    }
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        HStack {
          TextField("Symbol, e.g. XEQT.TO", text: $draft.symbol).textFieldStyle(.roundedBorder)
            .frame(width: 240)
            .onSubmit(watch)
          Button("Watch", systemImage: "plus", action: watch)
            .disabled(!model.canEdit || draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Spacer()
          Button("Create alert", systemImage: "bell", action: addAlert).disabled(!model.canEdit)
        }
        ForEach(model.status?.watchlist ?? []) { q in
          Surface(q.symbol, trailing: q.currency) {
            HStack {
              Text(q.name).foregroundStyle(Studio.muted).frame(
                maxWidth: .infinity, alignment: .leading)
              Sparkline(values: q.spark, color: Studio.trend(q.changePct)).frame(
                width: 100, height: 32)
              Text(Format.price(q.price)).monospacedDigit().frame(width: 90)
              Text(Format.pct(q.changePct)).monospacedDigit().foregroundStyle(
                Studio.trend(q.changePct)
              ).frame(width: 80)
              Button {
                Task {
                  await model.perform(
                    ["watch", "rm", "--", q.symbol], success: String(localized: "Removed from watchlist"))
                }
              } label: {
                Image(systemName: "minus.circle")
              }.buttonStyle(.plain).disabled(!model.canEdit).help("Remove \(q.symbol)")
                .accessibilityLabel("Remove \(q.symbol) from watchlist")
            }
          }
        }
        if model.status?.watchlist.isEmpty ?? true {
          ContentUnavailableView(
            "Follow your next idea", systemImage: "star",
            description: Text(
              "Add a symbol to start your watchlist. Quote failures appear in Automation."))
        }
        Surface(String(localized: "Price alerts"), trailing: String(localized: "CHECKED ON EACH REFRESH")) {
          if model.desktop?.alerts.isEmpty ?? true {
            Text(
              "Create an alert to get notified when a price or daily change meets your threshold."
            ).foregroundStyle(Studio.muted)
          }
          ForEach(model.desktop?.alerts ?? []) { a in
            HStack {
              Image(systemName: a.triggeredAt.isEmpty ? "bell" : "bell.badge").foregroundStyle(
                Studio.mint
              ).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                Text(a.localizedDescription)
                if !a.note.isEmpty {
                  Text(a.note).font(.system(size: 11)).foregroundStyle(Studio.muted)
                }
              }
              Spacer()
              Text(
                !a.active
                  ? String(localized: "Disabled")
                  : a.triggeredAt.isEmpty ? String(localized: "Watching") : String(localized: "Triggered")
              ).font(
                .system(size: 11)
              ).foregroundStyle(Studio.muted)
              Button {
                Task {
                  await model.perform(["alerts", "rm", String(a.id)], success: String(localized: "Alert removed"))
                }
              } label: {
                Image(systemName: "trash")
              }.buttonStyle(.plain).disabled(!model.canEdit).help("Delete alert")
                .accessibilityLabel("Delete alert: \(a.localizedDescription)")
            }
          }
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}

private struct IncomeWorkspace: View {
  let payload: DesktopPayload
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        Metric(
          title: String(localized: "Income this year"),
          value: Format.money(
            payload.status.incomeYtd, payload.status.base, privacy: payload.status.privacy),
          detail: String(localized: "Recorded dividends, reinvestments, and interest"))
        Surface(
          String(localized: "Monthly income"), trailing: String(localized: "LAST 12 MONTHS · \(payload.status.base)")
        ) {
          if payload.status.privacy {
            ContentUnavailableView("Income hidden", systemImage: "eye.slash").frame(height: 230)
          } else {
            Chart(payload.incomeMonths) { p in
              BarMark(x: .value("Month", monthLabel(p.date)), y: .value("Income", p.value))
                .foregroundStyle(Studio.mint.gradient).cornerRadius(5)
                .accessibilityLabel(Spoken.month(p.date))
                .accessibilityValue(Format.money(p.value, payload.status.base, privacy: false))
            }
            .accessibilityLabel("Monthly income chart")
            .accessibilityValue(Spoken.income(payload.incomeMonths, base: payload.status.base))
            .frame(height: 230)
          }
          Text("Amounts use today's exchange rates. Only income you've entered is included.").font(
            .system(size: 11)
          ).foregroundStyle(Studio.muted)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}

/// Capital gains per tax year from `marketpulse desktop tax`: the same figures as `marketpulse tax`.
private struct TaxWorkspace: View {
  @ObservedObject var model: StatusModel
  /// The snapshot, whose activity has the transactions an excluded sale can be fixed in.
  let payload: DesktopPayload
  let edit: (DesktopTransaction) -> Void
  @StateObject private var draft = TaxWorkspaceDraft()
  private var privacy: Bool { model.status?.privacy ?? false }

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if let tax = model.tax {
          report(tax)
        } else if let error = model.taxError {
          ContentUnavailableView {
            Label("Couldn't work out your capital gains", systemImage: "exclamationmark.triangle")
          } description: {
            Text(error)
          } actions: {
            Button("Try Again") { model.loadTax(force: true) }
          }
        } else {
          ProgressView("Working out your capital gains…").frame(maxWidth: .infinity, minHeight: 260)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
    .onAppear { model.loadTax() }
    .onChange(of: model.taxKey) { _, _ in model.loadTax() }
  }

  @ViewBuilder private func report(_ tax: TaxPayload) -> some View {
    let foreignProperty = tax.foreignProperty ?? []
    let years = Set(tax.years.map(\.year) + foreignProperty.map(\.year)).sorted(by: >)
    let selectedYear = years.first { $0 == draft.year } ?? tax.years.first?.year ?? years.first
    let year = tax.years.first { $0.year == selectedYear }
    HStack(spacing: 12) {
      if let selectedYear {
        Picker("Tax year", selection: Binding(get: { selectedYear }, set: { draft.year = $0 })) {
          ForEach(years, id: \.self) { Text(String($0)).tag($0) }
        }.frame(width: 170)
      }
      Spacer()
      if model.taxLoading { ProgressView().controlSize(.small) }
      if let error = model.taxError {
        Label("Not updated", systemImage: "exclamationmark.triangle").foregroundStyle(Studio.warn)
          .help(error)
      }
      Button("Recalculate", systemImage: "arrow.clockwise") { model.loadTax(force: true) }
        .disabled(model.taxLoading)
        .help("Work the figures out again, with fresh exchange rates")
      if let year {
        Button("Export CSV…", systemImage: "square.and.arrow.up") { model.exportTax(year: year.year) }
          .disabled(model.demo || model.desktop == nil)
          .help(
            model.demo
              ? String(localized: "Export is available for your own portfolio.")
              : String(localized: "Save \(String(year.year))'s sales as a spreadsheet for your accountant"))
      }
    }.font(.system(size: 11))
    if let property = foreignProperty.first(where: { $0.year == selectedYear }) {
      foreignPropertyReport(property)
    }
    if let year {
      yearReport(year, tax)
    } else {
      ContentUnavailableView {
        Label(
          selectedYear == nil
            ? String(localized: "No sales in taxable accounts yet")
            : String(localized: "No sales in taxable accounts this year"),
          systemImage: "percent")
      } description: {
        Text(
          "When you sell in a non-registered account, that year's capital gain or loss appears here, worked out with pooled cost base and each trade day's exchange rate. Gains in a TFSA, RRSP, or FHSA aren't taxed, so they aren't listed."
        )
      }.frame(minHeight: 220)
    }
    if let plan = tax.plan {
      planSurface(plan)
    } else if tax.planUnavailable == true {
      Surface(String(localized: "Before year end")) {
        Label(
          "Couldn't work out what selling today would do. It needs today's prices; Recalculate to try again.",
          systemImage: "exclamationmark.triangle"
        ).font(.system(size: 12)).foregroundStyle(Studio.warn).fixedSize(horizontal: false, vertical: true)
      }
    }
    if !tax.issues.isEmpty {
      Surface(String(localized: "Needs attention"), trailing: String(localized: "MAY CHANGE THESE FIGURES")) {
        ForEach(tax.issues) { issue in
          HStack(alignment: .top) {
            Text(shownDay(issue.date)).foregroundStyle(Studio.muted).frame(width: 90, alignment: .leading)
            Text(
              privacy ? String(localized: "Ledger warning details are hidden in privacy mode.") : issue.localizedMessage
            ).foregroundStyle(Studio.warn).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }.font(.system(size: 12))
        }
      }
    }
    roomSurface(tax)
    VStack(alignment: .leading, spacing: 6) {
      ForEach(tax.localizedNotes, id: \.self) { note in
        Label(note, systemImage: "info.circle")
      }
    }.font(.system(size: 11)).foregroundStyle(Studio.muted).frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func foreignPropertyReport(_ year: ForeignPropertyYear) -> some View {
    Surface(String(localized: "Foreign property (T1135)")) {
      VStack(alignment: .leading, spacing: 8) {
        Text(privacy ? Format.mask : foreignPropertyAssessment(year))
          .font(.system(size: 13, weight: .medium))
        Text("Peak recorded cost of \(Format.money(year.maxCost, year.currency, privacy: privacy)) in CAD")
          .font(.system(size: 12)).foregroundStyle(Studio.muted)
        if year.incomplete {
          Label(
            "The estimate is incomplete because an exchange rate is missing.",
            systemImage: "exclamationmark.triangle"
          ).font(.system(size: 12)).foregroundStyle(Studio.warn)
        }
        Text("Based on the adjusted cost base in your non-registered accounts. Estimate only.")
          .font(.system(size: 11)).foregroundStyle(Studio.muted)
      }.fixedSize(horizontal: false, vertical: true)
    }
  }

  private func foreignPropertyAssessment(_ year: ForeignPropertyYear) -> String {
    let fallback = year.incomplete && year.status == "not_required" ? "undetermined" : year.status
    switch year.assessment ?? fallback {
    case "detailed":
      return String(localized: "Filing likely required under the detailed method")
    case "simplified":
      return String(localized: "Filing likely required under the simplified method")
    case "not_required":
      return String(localized: "Filing likely not required")
    default:
      return String(localized: "Filing requirement undetermined")
    }
  }

  @ViewBuilder private func yearReport(_ year: TaxYearReport, _ tax: TaxPayload) -> some View {
    let base = tax.baseCurrency
    HStack(spacing: 14) {
      let proceeds = Format.money(year.proceeds, base, privacy: privacy, decimals: 0)
      let cost = Format.money(year.acb, base, privacy: privacy, decimals: 0)
      Metric(
        title: String(localized: "Net capital gain"),
        value: Format.money(year.netGain, base, privacy: privacy, sign: true),
        detail: String(localized: "Proceeds \(proceeds) · Cost \(cost)"),
        color: Studio.trend(year.netGain))
      Metric(
        title: String(localized: "Taxable capital gain"),
        value: Format.money(year.taxable, base, privacy: privacy),
        detail: year.netGain < 0
          ? String(localized: "A net loss isn't taxable; it can be carried to other years")
          : String(localized: "\(percent(year.inclusionRate)) of the net gain is included"))
      Metric(
        title: String(localized: "Denied losses"),
        value: Format.money(year.denied, base, privacy: privacy),
        detail: year.denied > 0
          ? String(localized: "Don't reduce this year's gains") : String(localized: "None this year"),
        color: year.denied > 0 ? Studio.warn : Studio.text)
    }.accessibilityElement(children: .contain)
    if year.missingFx > 0 {
      missingFxLabel(year.missingFx, year.missing).font(.system(size: 11)).foregroundStyle(Studio.warn)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    Surface(
      String(localized: "Realized gains by security"),
      trailing: String(localized: "\(String(year.year)) · \(base) · POOLED COST BASE")
    ) {
      securityHeader
      ForEach(year.securities) { security in
        DisclosureGroup(
          isExpanded: Binding(
            get: { draft.expanded.contains(security.symbol) },
            set: { open in
              if open { draft.expanded.insert(security.symbol) } else { draft.expanded.remove(security.symbol) }
            })
        ) {
          VStack(spacing: 8) {
            ForEach(year.rows.filter { $0.symbol == security.symbol }) { row in
              dispositionRow(row, base)
            }
          }.padding(.top, 6)
        } label: {
          securityRow(security, base)
        }
        Divider().overlay(Studio.line)
      }
    }
    let denied = year.rows.filter { ($0.denied ?? 0) > 0 }
    if !denied.isEmpty {
      Surface(String(localized: "Denied losses"), trailing: String(localized: "WHY A LOSS DOESN'T COUNT")) {
        ForEach(denied) { row in
          HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Studio.warn).accessibilityHidden(true)
            Text(explanation(row, base)).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
          }
        }
        if denied.contains(where: \.superficial) {
          Text(
            "A superficial loss is added to the cost base of the shares you bought back in taxable accounts, so it lowers your gain when you sell them. Shares bought back in a TFSA, RRSP, or FHSA don't get it, and the loss is lost."
          ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  /// Sales left out of a total because an exchange rate or a transfer price is missing: the year's, or
  /// the plan's gain so far.
  private func missingFxLabel(_ count: Int, _ missing: TaxMissingInput) -> some View {
    Label(missing.excluded(count), systemImage: "exclamationmark.triangle")
  }

  private var securityHeader: some View {
    HStack {
      Text("SECURITY").frame(maxWidth: .infinity, alignment: .leading)
      Text("SALES").frame(width: 50, alignment: .trailing)
      Text("PROCEEDS").frame(width: 115, alignment: .trailing)
      Text("COST BASE").frame(width: 115, alignment: .trailing)
      Text("DENIED").frame(width: 95, alignment: .trailing)
      Text("GAIN / LOSS").frame(width: 115, alignment: .trailing)
    }.font(.system(size: 9, weight: .medium)).tracking(1.1).foregroundStyle(Studio.muted)
      .padding(.leading, 20)
  }

  private func securityRow(_ s: TaxSecurity, _ base: String) -> some View {
    HStack {
      HStack(spacing: 6) {
        Text(s.symbol).font(.system(size: 13, weight: .medium))
        if s.missingFx > 0 {
          Image(systemName: "exclamationmark.triangle").foregroundStyle(Studio.warn)
            .help(s.missing.help)
            .accessibilityLabel(s.missing.title)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      Text("\(s.dispositions)").foregroundStyle(Studio.muted).frame(width: 50, alignment: .trailing)
      Text(Format.money(s.proceeds, base, privacy: privacy)).frame(width: 115, alignment: .trailing)
      Text(Format.money(s.acb, base, privacy: privacy)).foregroundStyle(Studio.muted)
        .frame(width: 115, alignment: .trailing)
      Text(s.denied > 0 ? Format.money(s.denied, base, privacy: privacy) : "—")
        .foregroundStyle(s.denied > 0 ? Studio.warn : Studio.muted).frame(width: 95, alignment: .trailing)
      Text(Format.money(s.netGain, base, privacy: privacy, sign: true)).foregroundStyle(Studio.trend(s.netGain))
        .frame(width: 115, alignment: .trailing)
    }.font(.system(size: 12)).monospacedDigit().padding(.vertical, 4)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        [
          s.symbol, s.dispositions == 1 ? String(localized: "1 sale") : String(localized: "\(s.dispositions) sales"),
          s.missingFx > 0 ? s.missing.spoken : nil,
          spokenProceeds(s.proceeds, base), spokenCost(s.acb, base),
          s.denied > 0 ? spokenDenied(s.denied, base) : nil,
          spokenGain(s.netGain, base),
        ].compactMap { $0 }.joined(separator: ", "))
  }

  private func dispositionRow(_ r: TaxDisposition, _ base: String) -> some View {
    let missing = r.complete ? [] : missingLines(r, base)
    return VStack(alignment: .leading, spacing: 3) {
      dispositionAmounts(r, base, missing: missing.map(\.text))
      ForEach(Array(missing.enumerated()), id: \.offset) { _, line in
        HStack(spacing: 6) {
          Text(line.text).foregroundStyle(Studio.warn).fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)  // the row's label reads it
          if let t = line.transaction {
            Button("Edit…") { edit(t) }.controlSize(.mini)
              .accessibilityLabel(String(localized: "Edit transaction #\(t.id)"))
          }
        }.font(.system(size: 10)).padding(.leading, 20)
      }
    }
  }

  /// What an excluded sale lacks: each transaction to fix, with the entry to edit when the app can
  /// edit it (none in an archived account). Privacy mode shows only what's missing.
  private func missingLines(_ r: TaxDisposition, _ base: String) -> [(text: String, transaction: DesktopTransaction?)] {
    let sources = r.missingSources ?? []
    if privacy || sources.isEmpty {
      return r.missingRate == nil && r.missingPrice == nil ? [] : [(r.missing.title, nil)]
    }
    return sources.map { source in
      let entry = source.transactionId.flatMap { id in payload.activity.first { $0.id == id } }
      let editable = entry.flatMap { model.canEdit && TransactionEntry.editableTypes.contains($0.type) ? $0 : nil }
      return (source.line(day: shownDay(source.date), base: base), editable)
    }
  }

  private func dispositionAmounts(_ r: TaxDisposition, _ base: String, missing: [String]) -> some View {
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 3) {
        Text("\(shownDay(r.date)) · \(r.accountLabel)").font(.system(size: 11, weight: .medium))
        Text(detail(r)).font(.system(size: 10)).foregroundStyle(Studio.muted)
      }.frame(maxWidth: .infinity, alignment: .leading)
      Text(Format.money(r.proceeds, base, privacy: privacy)).frame(width: 115, alignment: .trailing)
      Text(Format.money(r.acb, base, privacy: privacy)).foregroundStyle(Studio.muted)
        .frame(width: 115, alignment: .trailing)
      Text((r.denied ?? 0) > 0 ? Format.money(r.denied, base, privacy: privacy) : "—")
        .foregroundStyle((r.denied ?? 0) > 0 ? Studio.warn : Studio.muted).frame(width: 95, alignment: .trailing)
      Text(Format.money(r.allowedGain, base, privacy: privacy, sign: true))
        .foregroundStyle(r.complete ? Studio.trend(r.allowedGain) : Studio.muted)
        .frame(width: 115, alignment: .trailing)
    }.font(.system(size: 11)).monospacedDigit().padding(.leading, 20)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        [
          "\(shownDay(r.date)), \(r.accountLabel)", detail(r),
          spokenProceeds(r.proceeds, base), spokenCost(r.acb, base),
          (r.denied ?? 0) > 0 ? spokenDenied(r.denied, base) : nil,
          spokenGain(r.allowedGain, base),
        ].compactMap { $0 }.joined(separator: ", ") + missing.map { ". " + $0 }.joined())
  }

  // What VoiceOver reads for each amount in a security or sale row.
  private func spokenProceeds(_ v: Double?, _ base: String) -> String {
    String(localized: "proceeds \(Format.money(v, base, privacy: privacy))")
  }
  private func spokenCost(_ v: Double?, _ base: String) -> String {
    String(localized: "cost base \(Format.money(v, base, privacy: privacy))")
  }
  private func spokenDenied(_ v: Double?, _ base: String) -> String {
    String(localized: "denied \(Format.money(v, base, privacy: privacy))")
  }
  private func spokenGain(_ v: Double?, _ base: String) -> String {
    let amount = Format.money(v, base, privacy: privacy, sign: true)
    return (v ?? 0) < 0 ? String(localized: "loss \(amount)") : String(localized: "gain \(amount)")
  }

  /// Units, trading currency and rate, and any note: "20 units · USD at 1.3604 · superficial".
  private func detail(_ r: TaxDisposition) -> String {
    var parts: [String] = [r.kindLabel]
    if r.quantity > 0 {
      parts.append(unitCount(r.quantity, units(r.quantity), privacy: privacy))
    }
    if r.currency != model.tax?.baseCurrency {
      parts.append(
        r.fx.map {
          String(localized: "\(r.currency) at \($0.formatted(.number.grouping(.never).precision(.fractionLength(4))))")
        } ?? String(localized: "\(r.currency), no exchange rate"))
    }
    if !r.note.isEmpty && r.complete { parts.append(r.localizedNote) }
    return parts.joined(separator: " · ")
  }

  private func explanation(_ r: TaxDisposition, _ base: String) -> String {
    let denied = Format.money(r.denied, base, privacy: privacy)
    let account = r.archived ? String(localized: "an archived account") : r.accountLabel
    let date = shownDay(r.date)
    if r.deniedReason == "registered" {
      return String(
        localized:
          "\(date) · \(r.symbol): moved from \(account) into a registered account at a loss. The \(denied) loss is never allowed."
      )
    }
    let loss = Format.money(r.gain.map { -$0 }, base, privacy: privacy)
    // One sentence each, joined: the translations keep their own word order.
    var sentences = [String(localized: "\(date) · \(r.symbol): \(denied) of a \(loss) loss is superficial.")]
    if !privacy {
      let sold = units(r.quantity)
      let bought = units(r.acquiredInWindow)
      let held = units(r.heldAfterWindow)
      sentences.append(
        String(
          localized:
            "You sold \(sold), bought \(bought) within 30 days before or after, and held \(held) 30 days later."))
    }
    if r.windowOpen { sentences.append(String(localized: "The 30 days aren't over yet, so this can still change.")) }
    return sentences.joined(separator: " ")
  }

  /// What selling each taxable holding today would do, worded as `marketpulse tax plan` words it.
  private func planSurface(_ plan: TaxPlan) -> some View {
    let base = plan.base
    let year = String(plan.year)  // a year, never "2,026"
    let net = Format.money(plan.realizedNetGain, base, privacy: privacy, sign: true)
    let lastSaleDay = shownDay(plan.lastSaleDay)
    let buyBack = shownDay(plan.buyBackDate)
    let trailing = String(localized: "IF YOU SOLD EVERYTHING TODAY · \(base)")
    return Surface(String(localized: "Before year end"), trailing: trailing) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Last day to sell for \(year): \(lastSaleDay)").font(.system(size: 13, weight: .medium))
        Text("To keep a loss you take today, don't buy the same shares in any account before \(buyBack).")
          .font(.system(size: 12)).foregroundStyle(Studio.muted)
        Text("\(year) so far: net gain \(net)").font(.system(size: 12)).foregroundStyle(Studio.muted)
        if plan.realizedMissingFx > 0 {
          missingFxLabel(plan.realizedMissingFx, plan.realizedMissing)
            .font(.system(size: 11)).foregroundStyle(Studio.warn)
        }
      }.fixedSize(horizontal: false, vertical: true)
      if plan.sales.isEmpty {
        Text("No market-priced holdings in taxable accounts.").font(.system(size: 12)).foregroundStyle(Studio.muted)
      } else {
        VStack(spacing: 0) {
          planHeader
          ForEach(plan.sales) { sale in
            planRow(sale, base)
            Divider().overlay(Studio.line)
          }
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        if plan.sales.contains(where: { $0.denied > 0 }) {
          Text("Denied: the part you can't claim, because you bought the same shares in the last 30 days.")
            .foregroundStyle(Studio.muted)
        }
        if plan.sales.contains(where: \.stale) {
          Label("Some prices are cached, so these gains may be out of date.", systemImage: "clock")
            .foregroundStyle(Studio.warn)
        }
        Text("Worked out from prices when this report loaded; Recalculate for fresh ones. Nothing is sold or recorded.")
          .foregroundStyle(Studio.muted)
      }.font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var planHeader: some View {
    HStack {
      Text("SECURITY").frame(maxWidth: .infinity, alignment: .leading)
      Text("COST BASE").frame(width: 115, alignment: .trailing)
      Text("GAIN / LOSS").frame(width: 115, alignment: .trailing)
      Text("DENIED").frame(width: 95, alignment: .trailing)
      Text("FULL LOSS FROM").frame(width: 115, alignment: .trailing)
    }.font(.system(size: 9, weight: .medium)).tracking(1.1).foregroundStyle(Studio.muted)
      .padding(.bottom, 6)
  }

  private func planRow(_ s: PlannedSale, _ base: String) -> some View {
    let quantity = unitCount(s.quantity, units(s.quantity), privacy: privacy)
    return HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(s.label).font(.system(size: 13, weight: .medium))
          if s.stale {
            Image(systemName: "clock").foregroundStyle(Studio.warn)
              .help("Priced from a cached quote, so this may be out of date")
              .accessibilityHidden(true)
          }
        }
        Text(quantity).font(.system(size: 10)).foregroundStyle(Studio.muted)
      }.frame(maxWidth: .infinity, alignment: .leading)
      Text(Format.money(s.acb, base, privacy: privacy)).foregroundStyle(Studio.muted)
        .frame(width: 115, alignment: .trailing)
      Text(plannedGain(s, base)).foregroundStyle(s.gain == nil ? Studio.warn : Studio.trend(s.gain))
        .frame(width: 115, alignment: .trailing)
      Text(s.denied > 0 ? Format.money(s.denied, base, privacy: privacy) : "—")
        .foregroundStyle(s.denied > 0 ? Studio.warn : Studio.muted).frame(width: 95, alignment: .trailing)
      Text(s.clearDate.map(shownDay) ?? "—")
        .foregroundStyle(s.clearDate == nil ? Studio.muted : Studio.warn).frame(width: 115, alignment: .trailing)
    }.font(.system(size: 12)).monospacedDigit().padding(.vertical, 6)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        [
          s.label, quantity, s.stale ? String(localized: "cached price") : nil,
          spokenCost(s.acb, base), s.gain == nil ? plannedGain(s, base) : spokenGain(s.gain, base),
          s.denied > 0 ? spokenDenied(s.denied, base) : nil,
          s.clearDate.map { String(localized: "full loss from \(shownDay($0))") },
        ].compactMap { $0 }.joined(separator: ", "))
  }

  /// The gain or loss selling today would bring, or why it isn't known.
  private func plannedGain(_ s: PlannedSale, _ base: String) -> String {
    if s.gain != nil { return Format.money(s.gain, base, privacy: privacy, sign: true) }
    return s.value == nil ? String(localized: "No price") : String(localized: "No exchange rate for the cost")
  }

  @ViewBuilder private func roomSurface(_ tax: TaxPayload) -> some View {
    Surface(String(localized: "Contribution room"), trailing: String(localized: "IN CAD · FROM THE ROOM YOU ENTERED")) {
      if tax.room.isEmpty {
        Text("Enter your TFSA, RRSP, or FHSA room in Accounts to see what's left.").foregroundStyle(Studio.muted)
      }
      ForEach(tax.room) { r in
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 4) {
            Text(DesktopAccount.typeLabel(r.accountType)).font(.system(size: 13, weight: .medium))
            Text(roomWorking(r)).font(.system(size: 11)).foregroundStyle(Studio.muted)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer()
          RoomRemaining(room: r, privacy: privacy).font(.system(size: 15, weight: .medium))
        }
      }
      if !tax.room.isEmpty {
        Text("Confirm the figures against CRA My Account before contributing.").font(.system(size: 11))
          .foregroundStyle(Studio.muted)
      }
    }
  }

  /// "7,000.00 on January 1, 2025 + 7,000.00 new room − 2,000.00 contributed": one term each.
  private func roomWorking(_ r: ContributionRoom) -> String {
    func money(_ v: Double) -> String { Format.money(v, "CAD", privacy: privacy) }
    let start = money(r.startingRoom)
    var terms = [String(localized: "\(start) on January 1, \(String(r.asOfYear))")]
    if let v = r.newLimits, v > 0 { terms.append(String(localized: "+ \(money(v)) new room")) }
    if let v = r.withdrawalsAddedBack, v > 0 {
      terms.append(String(localized: "+ \(money(v)) withdrawals added back"))
    }
    if let v = r.contributions, v > 0 { terms.append(String(localized: "− \(money(v)) contributed")) }
    if let v = r.forfeited, v > 0.005 { terms.append(String(localized: "− \(money(v)) above the FHSA limits")) }
    return terms.joined(separator: " ")
  }

  private func units(_ value: Double) -> String { NumberInput.editable(value) }
  private func percent(_ rate: Double) -> String { rate.formatted(.percent.precision(.fractionLength(0...2))) }
}

private final class TaxWorkspaceDraft: ObservableObject {
  /// nil shows the newest year.
  @Published var year: Int?
  @Published var expanded: Set<String> = []
}

private struct AutomationWorkspace: View {
  @ObservedObject var model: StatusModel
  let previewRestore: (BackupInfo, String) -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        Surface(
          String(localized: "Your portfolio, kept current"), trailing: String(localized: "WHILE MARKETPULSE IS RUNNING")
        ) {
          automationRow(
            "arrow.clockwise", String(localized: "Quote refresh"),
            String(localized: "Every \(model.refreshSeconds) seconds. Cached quotes remain available offline."))
          automationRow(
            "chart.xyaxis.line", String(localized: "Daily snapshots"),
            String(localized: "Fresh, complete valuations are saved automatically. Latest: \(latestSnapshot)."))
          automationRow(
            "bell", String(localized: "Price alerts"),
            String(
              localized:
                "Checked each refresh, including symbols outside your watchlist. Alerts re-arm when the condition clears."
            )
          )
          automationRow(
            "externaldrive.badge.checkmark", String(localized: "Daily safety backup"),
            model.desktop?.automation.backup
              ?? String(localized: "A backup is created once your ledger contains transactions."))
          HStack {
            Button("Refresh now") { model.refresh() }.disabled(model.loading || model.saving)
            Button("Back up now") {
              Task {
                await model.perform(["backup", "now"], success: String(localized: "Safety backup created"))
              }
            }.disabled(!model.canEdit)
          }
        }
        Surface(String(localized: "Recent runs"), trailing: String(localized: "NEWEST FIRST")) {
          AutomationHistoryList(model: model)
        }
        QuoteProvidersPanel(model: model)
        BackupsPanel(model: model, previewRestore: previewRestore)
        Surface(String(localized: "Backup check"), trailing: String(localized: "READ-ONLY")) {
          BackupVerificationPanel(model: model, verifier: model.backupVerifier)
        }
        Surface(String(localized: "Preferences")) {
          automationRow(
            "gearshape", String(localized: "Refresh interval, launch at login, and more"),
            String(
              localized:
                "Change how often quotes refresh, whether MarketPulse opens when you log in, its appearance, and your portfolio's defaults in Settings."
            )
          )
          Button("Open Settings…") { model.showSettingsWindow() }
          Text(
            "Closing the portfolio window keeps the menu bar and automation running. Quitting the app stops them. For unattended runs, use marketpulse automation run --once with launchd or cron."
          ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(
            horizontal: false, vertical: true)
        }
        Surface(String(localized: "About MarketPulse")) {
          aboutRow(String(localized: "App"), appVersion)
          aboutRow(
            String(localized: "Backend"),
            model.desktop?.backend.map { "MarketPulse \($0.version) · Python \($0.python)" }
              ?? String(localized: "Version unavailable until the first refresh"))
          aboutRow(String(localized: "Runs"), CLI.resolved.source.label)
          Text(CLI.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Studio.muted)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if let errors = model.desktop?.automation.errors, !errors.isEmpty {
          Surface(String(localized: "Needs attention")) {
            ForEach(errors, id: \.self) {
              Text($0).foregroundStyle(Studio.red).textSelection(.enabled)
            }
          }
        }
        if let errors = model.desktop?.automation.quoteErrors, !errors.isEmpty {
          Surface(String(localized: "Quotes unavailable")) {
            ForEach(errors, id: \.self) {
              Text($0).foregroundStyle(Studio.warn).textSelection(.enabled)
            }
          }
        }
        if let warnings = model.desktop?.localizedWarnings, !warnings.isEmpty {
          Surface(String(localized: "Ledger checks")) {
            ForEach(warnings, id: \.self) {
              Text($0).foregroundStyle(Studio.warn).textSelection(.enabled)
            }
          }
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
  private var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? String(localized: "Development build")
  }
  private var latestSnapshot: String {
    model.desktop?.automation.snapshotDate.map(shownDay) ?? String(localized: "No snapshot yet")
  }
  private func aboutRow(_ title: String, _ value: String) -> some View {
    HStack {
      Text(title).font(.system(size: 13, weight: .medium))
      Spacer()
      Text(value).font(.system(size: 12)).foregroundStyle(Studio.muted).textSelection(.enabled)
    }
  }
  private func automationRow(_ icon: String, _ title: String, _ detail: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: icon).foregroundStyle(Studio.mint).frame(width: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.system(size: 13, weight: .medium))
        Text(detail).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(
          horizontal: false, vertical: true)
      }
      Spacer()
    }
  }
}

/// Where quotes come from and how the last refresh went, plus how old any cached prices are.
private struct QuoteProvidersPanel: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    let payload = model.desktop
    let providers = payload?.providers ?? []
    Surface(String(localized: "Quote providers"), trailing: String(localized: "PRICES AND EXCHANGE RATES")) {
      if providers.isEmpty {
        Text(
          payload?.demo == true
            ? String(localized: "The demo uses fictional prices, so no quote provider is contacted.")
            : String(localized: "Provider status appears here after the next refresh.")
        ).font(.system(size: 11)).foregroundStyle(Studio.muted)
      }
      ForEach(providers) { row($0) }
      if let automation = payload?.automation, let count = automation.staleCount, count > 0 {
        Label(staleText(count, since: automation.staleSinceDate), systemImage: "wifi.exclamationmark")
          .font(.system(size: 11)).foregroundStyle(Studio.warn).fixedSize(horizontal: false, vertical: true)
      } else if payload?.automation.stale == true {  // only an exchange rate or watchlist price is cached
        Label("Some prices or exchange rates are from the offline cache.", systemImage: "wifi.exclamationmark")
          .font(.system(size: 11)).foregroundStyle(Studio.warn).fixedSize(horizontal: false, vertical: true)
      }
      if payload?.settings?.quoteProvidersAvailable?.isEmpty == false
        && !providers.contains(where: { !$0.primary })
      {
        HStack {
          Text(
            "No fallback provider is set up. Add one in Settings to keep prices current when the primary can't be reached."
          )
          .font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Set Up…") { model.showSettingsWindow(tab: 0) }.disabled(model.demo)
        }
      }
    }
  }

  private func staleText(_ count: Int, since: Date?) -> String {
    guard let since else {
      return count == 1
        ? String(localized: "1 price is from the offline cache.")
        : String(localized: "\(count) prices are from the offline cache.")
    }
    let when = BridgeDate.relative(since)
    return count == 1
      ? String(localized: "1 price is from the offline cache; it's from \(when).")
      : String(localized: "\(count) prices are from the offline cache; the oldest is from \(when).")
  }

  private func row(_ p: QuoteProvider) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: symbol(p.health)).foregroundStyle(color(p.health)).frame(width: 24)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text(p.label).font(.system(size: 13, weight: .medium))
          Text(p.primary ? String(localized: "Primary") : String(localized: "Fallback")).font(
            .system(size: 10, weight: .medium)
          )
          .foregroundStyle(Studio.muted).padding(.horizontal, 6).padding(.vertical, 2)
          .overlay(RoundedRectangle(cornerRadius: 4).stroke(Studio.line))
        }
        Text(detail(p)).font(.system(size: 11)).foregroundStyle(Studio.muted)
          .fixedSize(horizontal: false, vertical: true)
        if let error = p.lastError, !error.isEmpty, p.health != .ok {
          Text(error).font(.system(size: 11)).foregroundStyle(Studio.red).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer()
      // The word, not just the colour, carries the status.
      Text(p.health.label).font(.system(size: 11, weight: .medium)).foregroundStyle(color(p.health))
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken(p))
  }

  private func detail(_ p: QuoteProvider) -> String {
    let success =
      p.lastSuccessDate.map { String(localized: "Last success \(BridgeDate.relative($0))") }
      ?? (p.health == .notTried || p.health == .notConfigured
        ? String(localized: "Not used yet") : String(localized: "No successful refresh yet"))
    let served =
      p.quotes == 1
      ? String(localized: "1 quote in the last refresh") : String(localized: "\(p.quotes) quotes in the last refresh")
    return "\(success) · \(served)"
  }

  private func spoken(_ p: QuoteProvider) -> String {
    let health = p.health.label
    var parts = [
      p.primary
        ? String(localized: "\(p.label), primary provider: \(health)")
        : String(localized: "\(p.label), fallback provider: \(health)"),
      detail(p),
    ]
    if let error = p.lastError, !error.isEmpty, p.health != .ok {
      parts.append(String(localized: "Last error: \(error)"))
    }
    return parts.joined(separator: ". ")
  }

  private func symbol(_ health: QuoteProvider.Health) -> String {
    switch health {
    case .ok: return "checkmark.circle.fill"
    case .failing: return "exclamationmark.triangle.fill"
    case .notTried, .notConfigured: return "circle.dashed"
    }
  }

  private func color(_ health: QuoteProvider.Health) -> Color {
    switch health {
    case .ok: return Studio.mint
    case .failing: return Studio.red
    case .notTried, .notConfigured: return Studio.muted
    }
  }
}

/// The backups folder, with a restore preview for each backup.
private struct BackupsPanel: View {
  @ObservedObject var model: StatusModel
  let previewRestore: (BackupInfo, String) -> Void
  @StateObject private var draft = BackupsPanelDraft()
  private static let collapsedCount = 6

  var body: some View {
    let backups = model.desktop?.storage?.backups ?? []
    let folder = model.desktop?.storage?.backupDir
    Surface(String(localized: "Backups"), trailing: String(localized: "KEPT ON THIS MAC")) {
      if model.demo {
        Text("The demo has no backups. Your own portfolio's backups appear here.")
          .foregroundStyle(Studio.muted)
      } else if backups.isEmpty {
        Text(
          folder == nil
            ? String(localized: "Backups appear here after the next refresh.")
            : String(
              localized:
                "No backups yet. One is made each day once your portfolio has transactions, and before every import."
            )
        ).foregroundStyle(Studio.muted)
      }
      ForEach(draft.showAll ? backups : Array(backups.prefix(Self.collapsedCount))) { backup in
        HStack(spacing: 14) {
          Image(systemName: "externaldrive").foregroundStyle(Studio.mint).frame(width: 24)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            Text(backup.when).font(.system(size: 13, weight: .medium))
            Text(
              "\(backup.reasonLabel) · \(ByteCountFormatter.string(fromByteCount: Int64(backup.size), countStyle: .file))"
            ).font(.system(size: 11)).foregroundStyle(Studio.muted)
          }
          Spacer()
          Button {
            if let folder { reveal(URL(fileURLWithPath: folder).appendingPathComponent(backup.name)) }
          } label: {
            Image(systemName: "magnifyingglass")
          }.buttonStyle(.plain).help("Show \(backup.name) in Finder")
            .accessibilityLabel("Show the backup from \(backup.when) in Finder")
          Button("Restore…") {
            guard let folder else { return }
            previewRestore(backup, URL(fileURLWithPath: folder).appendingPathComponent(backup.name).path)
          }.disabled(!model.canEdit || folder == nil)
            .accessibilityLabel("Restore the backup from \(backup.when)")
        }
      }
      HStack {
        if backups.count > Self.collapsedCount {
          Button(draft.showAll ? String(localized: "Show fewer") : String(localized: "Show all \(backups.count)")) {
            draft.showAll.toggle()
          }
        }
        Button("Show in Finder") {
          if let folder { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
        }.disabled(folder.map { !FileManager.default.fileExists(atPath: $0) } ?? true)
      }
      Text(
        "Restoring replaces your portfolio with the backup. Your current portfolio is backed up first, so a restore can be undone by restoring that backup. Settings aren't part of a backup and don't change."
      ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(
        horizontal: false, vertical: true)
    }
  }

  private func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}

private final class BackupsPanelDraft: ObservableObject {
  @Published var showAll = false
}

private final class PortfolioWindowDraft: ObservableObject {
  @Published var sheet: DesktopSheet?
  @Published var pendingRestore: (backup: BackupInfo, path: String)?
  /// The entry the `.editTransaction` sheet changes.
  @Published var editing: DesktopTransaction?
  /// The account the `.editAccount` sheet changes.
  @Published var editingAccount: DesktopAccount?
  /// The type the `.room` sheet opens on.
  @Published var roomType = "TFSA"
  /// The symbol the `.valuation`, `.assetClass` and `.foreignProperty` sheets change.
  @Published var assetSymbol = ""
  @Published var section: Workspace? = .overview
  @Published var holdingsSearch = ""
  @Published var activitySearch = ""
  @Published var accountFilter = 0
}

private final class OverviewWorkspaceDraft: ObservableObject {
  @Published var period = 180
}

private final class HoldingsWorkspaceDraft: ObservableObject {
  @Published var sortByValue = true
  @Published var selection: String?
}

private final class WatchlistWorkspaceDraft: ObservableObject {
  @Published var symbol = ""
}
