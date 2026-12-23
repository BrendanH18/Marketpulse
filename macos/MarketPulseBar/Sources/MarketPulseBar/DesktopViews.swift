import SwiftUI

/// In the sidebar's order, which ⌘1 to ⌘9 follow.
enum Workspace: String, CaseIterable, Identifiable {
  case overview = "Overview"
  case performance = "Performance"
  case holdings = "Holdings"
  case allocation = "Allocation"
  case watchlist = "Watchlist"
  case activity = "Activity"
  case accounts = "Accounts"
  case income = "Income"
  case tax = "Tax"
  case automation = "Automation"
  var id: String { rawValue }
  /// The name shown in the sidebar, the window's title and the menus. `rawValue` stays English: it's an
  /// identifier.
  var title: String {
    switch self {
    case .overview: return String(localized: "Overview")
    case .performance: return String(localized: "Performance")
    case .holdings: return String(localized: "Holdings")
    case .allocation: return String(localized: "Allocation")
    case .watchlist: return String(localized: "Watchlist")
    case .activity: return String(localized: "Activity")
    case .accounts: return String(localized: "Accounts")
    case .income: return String(localized: "Income")
    case .tax: return String(localized: "Tax")
    case .automation: return String(localized: "Automation")
    }
  }
  var icon: String {
    switch self {
    case .overview: return "chart.xyaxis.line"
    case .performance: return "chart.line.uptrend.xyaxis"
    case .holdings: return "list.bullet"
    case .allocation: return "chart.pie"
    case .watchlist: return "star"
    case .activity: return "arrow.left.arrow.right"
    case .accounts: return "building.columns"
    case .income: return "banknote"
    case .tax: return "percent"
    case .automation: return "bolt"
    }
  }
  /// There are nine digits: the tenth workspace, Automation, has none.
  var shortcut: KeyboardShortcut? {
    guard let index = Self.allCases.firstIndex(of: self), index < 9 else { return nil }
    return KeyboardShortcut(KeyEquivalent(Character(String(index + 1))))
  }
  /// The sidebar's groups. Automation follows them on its own.
  static let portfolio: [Workspace] = [.overview, .performance, .holdings, .allocation, .watchlist]
  static let records: [Workspace] = [.activity, .accounts, .income, .tax]

  /// One line under the window's title. Counts and what the page covers, never an amount: it stays in
  /// privacy mode.
  func subtitle(_ p: DesktopPayload) -> String {
    let base = p.status.base
    switch self {
    case .overview:
      return p.accounts.count == 1
        ? String(localized: "1 account, in \(base)") : String(localized: "\(p.accounts.count) accounts, in \(base)")
    case .performance:
      return p.status.history.first.flatMap { Format.noon($0.date) }
        .map { String(localized: "Since \(ChartDay.short($0))") } ?? ""
    case .holdings:
      return p.positions.count == 1
        ? String(localized: "1 holding, in \(base)") : String(localized: "\(p.positions.count) holdings, in \(base)")
    case .allocation: return String(localized: "By asset class")
    case .watchlist:
      let count = p.watchlistSymbols?.count ?? p.status.watchlist.count
      if count == 0 { return "" }
      return count == 1 ? String(localized: "1 symbol") : String(localized: "\(count) symbols")
    case .activity:
      if p.activity.isEmpty { return "" }
      return p.activity.count == 1
        ? String(localized: "1 transaction") : String(localized: "\(p.activity.count) transactions")
    case .accounts:
      if p.accounts.isEmpty { return "" }
      return p.accounts.count == 1
        ? String(localized: "1 account, in \(base)") : String(localized: "\(p.accounts.count) accounts, in \(base)")
    case .income: return String(localized: "Dividends and interest, in \(base)")
    case .tax: return String(localized: "Taxable accounts, in CAD")
    case .automation: return String(localized: "Prices, snapshots, alerts and backups")
    }
  }
}

enum DesktopSheet: String, Identifiable {
  case transaction, editTransaction, account, editAccount, room, alert, welcome
  case fixedAsset, manualAsset, valuation, assetClass, foreignProperty, targets, restoreBackup
  /// What a wide window shows beside the workspace.
  case details
  var id: String { rawValue }
}

struct PortfolioWindow: View {
  @StateObject private var draft = PortfolioWindowDraft()
  /// The details panel opens with the selection until it's closed, and then stays closed.
  @AppStorage("showsDetails") private var showsDetails = true
  /// Not observed: it publishes several times per refresh, and this body lays out the whole window. The
  /// parts that follow it are views of their own, under this one.
  let model: StatusModel
  /// The narrowest window with room for the details beside a workspace.
  static let wide: CGFloat = 960

  var body: some View {
    // The rule misreads SwiftUI's labeled trailing closures (`detail:`) on this view as mixed arguments.
    // swift-format-ignore: OnlyOneTrailingClosureArgument
    NavigationSplitView {
      ShellSidebar(model: model, section: $draft.section)
        .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 240)
    } detail: {
      VStack(spacing: 0) {
        ShellBanners(model: model)
        DetailColumn(metrics: draft.detail) {
          PortfolioPart(model: model, section: section, account: draft.accountFilter, content: workspace) {
            NoPortfolio(model: model)
          }
        }
      }
      // On the content alone: over the whole window it also coloured the sidebar's selected row.
      .foregroundStyle(Studio.text)
      .background(Studio.background)
      .inspector(isPresented: detailsShown) {
        detailsPanel.foregroundStyle(Studio.text).background(Studio.background)
          .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
      }
      .modifier(WindowTitle(model: model, section: section))
      .toolbar { toolbar }
    }
    // Every workspace lays out in a 560-point detail column: 800 less the widest sidebar.
    .frame(minWidth: 800, minHeight: 680)
    .onGeometryChange(for: Bool.self) {
      $0.size.width >= Self.wide
    } action: { wide in
      draft.wide = wide
      if wide && draft.sheet == .details { draft.sheet = nil }
    }
    .sheet(
      item: $draft.sheet,
      onDismiss: {
        draft.pendingRestore = nil
        draft.editingAlert = nil
        presentWelcome()
      }
    ) { item in
      switch item {
      case .transaction: TransactionSheet(model: model, prefill: draft.prefill)
      case .editTransaction: TransactionSheet(model: model, editing: draft.editing)
      case .account: AccountSheet(model: model)
      case .editAccount: AccountSheet(model: model, editing: draft.editingAccount)
      case .room: RoomSheet(model: model, type: draft.roomType)
      case .alert: AlertSheet(model: model, symbol: draft.alertSymbol, editing: draft.editingAlert)
      case .fixedAsset: AssetSheet(model: model, kind: "FIXED")
      case .manualAsset: AssetSheet(model: model, kind: "MANUAL")
      case .valuation: AssetSheet(model: model, kind: "VALUE", symbol: draft.assetSymbol)
      case .assetClass: AssetClassSheet(model: model, symbol: draft.assetSymbol)
      case .foreignProperty: ForeignPropertySheet(model: model, symbol: draft.assetSymbol)
      case .targets: TargetsSheet(model: model)
      case .details: DetailsSheet { detailsPanel }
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
    .modifier(WindowRequests(model: model, draft: draft, presentWelcome: presentWelcome))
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

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItemGroup {
      PrivacyButton(model: model, menu: model.menu)
      Button {
        model.refresh()
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      // Not disabled while one runs: the button would flicker on every timed refresh.
      .help("Refresh portfolio (⌘R)").accessibilityLabel("Refresh portfolio")
      // Menu bar installs have no File menu, so the window offers the same commands.
      Menu {
        Button("Import CSV…") { model.chooseImport() }.needsEditing(model.menu)
        Button("Export Ledger…") { model.exportLedger() }.needsEditing(model.menu)
        TerminalButton(model: model, menu: model.menu)
        Divider()
        Button("Settings…") { model.showSettingsWindow() }
      } label: {
        Label("More", systemImage: "ellipsis")
      }
      .menuIndicator(.hidden).help("More")
    }
    groupGap
    ToolbarItem {
      Button {
        draft.record()
      } label: {
        Label("Record", systemImage: "plus").labelStyle(.titleAndIcon)
      }
      .help("Record transaction (⌘N)").accessibilityLabel("Record transaction").needsEditing(model.menu)
    }
    if let selected = draft.hasDetails {
      groupGap
      ToolbarItem {
        Button(action: toggleDetails) {
          Label("Details", systemImage: "sidebar.trailing")
        }
        .help(
          detailsShown.wrappedValue
            ? String(localized: "Hide details (⌥⌘I)") : String(localized: "Show details (⌥⌘I)")
        )
        .keyboardShortcut("i", modifiers: [.command, .option]).disabled(!selected)
      }
    }
  }

  /// Splits the toolbar's glass into groups. An SDK older than macOS 26 doesn't have it, and `menubar
  /// install` builds with whichever one the Mac has.
  @ToolbarContentBuilder private var groupGap: some ToolbarContent {
    #if compiler(>=6.2)
      if #available(macOS 26, *) { ToolbarSpacer(.fixed) }
    #else
      ToolbarItemGroup {}
    #endif
  }

  // MARK: Details

  private var detailsShown: Binding<Bool> {
    Binding(
      get: { draft.wide && draft.hasDetails == true && showsDetails },
      // False when the panel is dragged shut, but also when it closes because nothing is selected.
      set: { if draft.wide && draft.hasDetails == true { showsDetails = $0 } })
  }

  private func toggleDetails() {
    if draft.wide { showsDetails.toggle() } else { draft.sheet = draft.sheet == .details ? nil : .details }
  }

  /// Space, Return or a double-click on a row.
  private func openDetails() {
    if draft.wide { showsDetails = true } else { draft.sheet = .details }
  }

  private var detailsPanel: some View {
    PortfolioPart(model: model, section: section, content: details) { EmptyView() }
  }

  /// What the open workspace says about its selection.
  @ViewBuilder private func details(_ p: DesktopPayload) -> some View {
    switch section {
    case .holdings:
      VStack(spacing: 0) {
        HoldingDetails(
          payload: p, menu: model.menu, draft: draft.holdings,
          showSheet: { sheet, symbol in
            draft.assetSymbol = symbol
            draft.sheet = sheet
          })
        DetailsFooter {}
      }
    case .activity: ActivityDetails(payload: p, model: model, draft: draft.activity, actions: activityActions)
    case .accounts:
      AccountDetails(
        payload: p, draft: draft.accounts, edit: edit,
        record: { draft.record(TransactionEntry(account: String($0.id))) }, open: draft.show,
        show: draft.show(_:account:))
    default: EmptyView()
    }
  }

  private var activityActions: ActivityActions {
    ActivityActions(
      edit: { t in
        draft.editing = t
        draft.sheet = .editTransaction
      }, duplicate: { draft.record(TransactionEntry(again: $0)) }, show: draft.show, openDetails: openDetails,
      toggleDetails: toggleDetails, closeDetails: draft.closeDetails)
  }

  private func edit(_ account: DesktopAccount) {
    draft.editingAccount = account
    draft.sheet = .editAccount
  }

  private var section: Workspace { draft.section ?? .overview }

  @ViewBuilder private func workspace(_ p: DesktopPayload) -> some View {
    switch section {
    case .overview:
      OverviewWorkspace(
        payload: p, draft: draft.overview, newAccount: { draft.sheet = .account },
        newTransaction: { draft.record() }, welcome: { draft.sheet = .welcome },
        show: { draft.show(.workspace($0)) })
    case .performance: PerformanceWorkspace(payload: p, draft: draft.performance)
    case .holdings:
      HoldingsWorkspace(
        payload: p, menu: model.menu, draft: draft.holdings, accountFilter: $draft.accountFilter,
        showSheet: { sheet, symbol in
          draft.assetSymbol = symbol
          draft.sheet = sheet
        }, openDetails: openDetails)
    case .allocation:
      AllocationWorkspace(
        payload: p, draft: draft.allocation, setTargets: { draft.sheet = .targets },
        showHoldings: { draft.section = .holdings })
    case .watchlist:
      WatchlistWorkspace(
        payload: p, quotes: model.status?.watchlist ?? [], awaitsPrices: model.awaitsWatchlistPrices, model: model,
        draft: draft.watchlist,
        addAlert: { symbol in
          draft.editingAlert = nil
          draft.alertSymbol = symbol
          draft.sheet = .alert
        },
        editAlert: { alert in
          draft.editingAlert = alert
          draft.sheet = .alert
        }, show: draft.show)
    case .activity:
      ActivityWorkspace(
        payload: p, model: model, draft: draft.activity, accountFilter: $draft.accountFilter,
        actions: activityActions)
    case .accounts:
      AccountsWorkspace(
        payload: p, menu: model.menu, draft: draft.accounts, add: { draft.sheet = .account }, edit: edit,
        setRoom: { type in
          draft.roomType = type
          draft.sheet = .room
        },
        showArchived: { model.showSettingsWindow(tab: SettingsWindowController.dataTab) },
        show: draft.show(_:account:), openDetails: openDetails, toggleDetails: toggleDetails)
    case .income:
      IncomeWorkspace(
        payload: p, draft: draft.income, show: draft.show, showEntries: draft.show(income:),
        record: { draft.record(TransactionEntry(type: "DIVIDEND")) })
    case .tax:
      TaxWorkspace(
        payload: p, report: model.taxReport, model: model, draft: draft.tax,
        edit: { t in
          draft.editing = t
          draft.sheet = .editTransaction
        })
    case .automation:
      AutomationWorkspace(
        payload: p, refreshSeconds: model.refreshSeconds, model: model, draft: draft.automation
      ) { backup, path in
        draft.pendingRestore = (backup, path)
        draft.sheet = .restoreBackup
      }
    }
  }
}

/// A workspace's details over it, in a window too narrow to have them beside it. Their `DetailsFooter` has
/// the button that closes them. So do Escape, and Space, which opened them.
private struct DetailsSheet<Content: View>: View {
  @Environment(\.dismiss) private var dismiss
  @ViewBuilder let content: Content

  var body: some View {
    content
      .environment(\.closeDetails, dismiss.callAsFunction)
      .background {
        Group {
          Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
          // With the keyboard's focus on a button, Space presses that button.
          if !NSApp.isFullKeyboardAccessEnabled {
            Button("Done") { dismiss() }.keyboardShortcut(.space, modifiers: [])
          }
        }.opacity(0).accessibilityHidden(true)
      }
      .foregroundStyle(Studio.text).background(Studio.background)
      .frame(width: 400, height: 580)
  }
}

// MARK: - What follows the model

/// A part of the window made from the portfolio: the open workspace, or its details. It runs each time the
/// model publishes and only compares keys; `content` is drawn again when what it shows has changed.
private struct PortfolioPart<Content: View, Missing: View>: View {
  @ObservedObject var model: StatusModel
  let section: Workspace
  /// The account Holdings and Activity are filtered by, or 0.
  var account = 0
  @ViewBuilder let content: (DesktopPayload) -> Content
  /// While there's no portfolio to show.
  @ViewBuilder let missing: Missing

  /// Everything a workspace shows that isn't its own state. `canEdit` is in the environment instead.
  private struct Key: Equatable, Sendable {
    let section: Workspace
    let versions: [Int]
    /// Switched before the engine has saved it, so no version covers it.
    let privacy: Bool
    let account: Int
  }

  /// The model's versions of what each workspace shows, so none redraws for what only another does.
  private var versions: [Int] {
    switch section {
    case .performance: [model.ledgerVersion, model.valuesVersion, model.performanceReport.version]
    case .activity: [model.ledgerVersion]
    case .tax: [model.ledgerVersion, model.taxReport.version]
    case .watchlist: [model.ledgerVersion, model.valuesVersion, model.awaitsWatchlistPrices ? 1 : 0]
    // Its run list, provider attempts and backups are new with every refresh.
    case .automation: [model.revision, model.refreshSeconds]
    default: [model.ledgerVersion, model.valuesVersion]
    }
  }

  var body: some View {
    if let payload = model.desktop {
      let key = Key(section: section, versions: versions, privacy: payload.status.privacy, account: account)
      Gate(key: key) { content(payload) }.equatable().environment(\.canEdit, model.canEdit)
    } else {
      missing
    }
  }
}

private struct NoPortfolio: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    if model.loading {
      ProgressView("Opening your portfolio…")
    } else {
      ContentUnavailableView {
        Label("Couldn’t load your portfolio", systemImage: "chart.xyaxis.line")
      } description: {
        Text("Check the error above, then try refreshing your portfolio.")
      } actions: {
        Button("Try again") { model.refresh() }
      }
    }
  }
}

private struct WindowTitle: ViewModifier {
  @ObservedObject var model: StatusModel
  let section: Workspace

  func body(content: Content) -> some View {
    content.navigationTitle(section.title).navigationSubtitle(model.desktop.map(section.subtitle) ?? "")
  }
}

/// What the rest of the app asks of the window, and the import sheet.
private struct WindowRequests: ViewModifier {
  @ObservedObject var model: StatusModel
  @ObservedObject var draft: PortfolioWindowDraft
  let presentWelcome: () -> Void

  func body(content: Content) -> some View {
    content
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
      .onChange(of: model.transactionRequest, initial: true) { _, requested in
        guard requested else { return }
        model.transactionRequest = false
        if draft.sheet == nil && !model.showImport { draft.record() }
      }
      .onChange(of: draft.sheet != nil || model.showImport, initial: true) { _, covered in
        // A confirmation shown behind a sheet starts its countdown once the sheet has closed.
        model.holdMessage(.sheet, covered)
      }
      .sheet(
        isPresented: $model.showImport,
        onDismiss: {
          model.closeImport()
          presentWelcome()
        }, content: { ImportSheet(model: model) })
  }
}

private struct PrivacyButton: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    let privacy = menu.values.privacy
    Button {
      model.togglePrivacy()
    } label: {
      Image(systemName: privacy ? "eye.slash" : "eye")
    }
    .help("Toggle privacy mode")
    .accessibilityLabel(privacy ? String(localized: "Show amounts") : String(localized: "Hide amounts"))
    .needsEditing(menu)
  }
}

private struct TerminalButton: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    Button("Open in Terminal") { model.openTUI() }.disabled(menu.values.demo)
  }
}
