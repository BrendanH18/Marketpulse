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
      if p.accounts.isEmpty { return String(localized: "No accounts yet") }
      return p.accounts.count == 1
        ? String(localized: "1 account, in \(base)") : String(localized: "\(p.accounts.count) accounts, in \(base)")
    case .performance: return String(localized: "Your whole history, in \(base)")
    case .holdings:
      let held = Set(p.positions.map(\.symbol)).count
      if held == 0 { return "" }
      return held == 1
        ? String(localized: "1 holding, in \(base)") : String(localized: "\(held) holdings, in \(base)")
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
      // The title bar's line. The system draws one where this is too, but on macOS 26 only while a scroll view's
      // hard edge meets the bar, so it came and went with the workspace and the window's width.
      .overlay(alignment: .top) { Hairline(color: Studio.line).offset(y: -1) }
      // On the content alone: over the whole window it also coloured the sidebar's selected row.
      .foregroundStyle(Studio.text)
      .background(Studio.background)
      .inspector(isPresented: detailsShown) {
        detailsPanel.foregroundStyle(Studio.text).background(Studio.background)
          // No narrower than its buttons, and than it opens: SwiftUI opens it again at its narrowest. At this
          // width its edge falls between the search and the buttons after it, which don't move for the panel.
          .inspectorColumnWidth(min: 294, ideal: 294, max: 380)
      }
      .modifier(WindowTitle(model: model, section: section))
      .toolbar { toolbar }
    }
    // Every workspace lays out in a 560-point detail column: 800 less the widest sidebar.
    .frame(minWidth: 800, minHeight: 680)
    .overlay { CommandPalette(model: model, window: draft, palette: draft.palette, catalog: paletteCatalog) }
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
        // Once the sheet has given the keyboard back to the window, for the palette to do the same.
        if draft.opensPalette { DispatchQueue.main.async { openPalette() } }
      }
    ) { item in
      let account = section == .holdings || section == .activity ? draft.accountFilter : 0
      switch item {
      case .transaction: TransactionSheet(model: model, prefill: draft.prefill, accountFilter: account)
      case .editTransaction: TransactionSheet(model: model, editing: draft.editing)
      case .account: AccountSheet(model: model)
      case .editAccount: AccountSheet(model: model, editing: draft.editingAccount)
      case .room: RoomSheet(model: model, type: draft.roomType)
      case .alert: AlertSheet(model: model, symbol: draft.alertSymbol, editing: draft.editingAlert)
      case .fixedAsset: AssetSheet(model: model, kind: "FIXED", accountFilter: account)
      case .manualAsset: AssetSheet(model: model, kind: "MANUAL", accountFilter: account)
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
    .modifier(
      WindowRequests(
        model: model, draft: draft, presentWelcome: presentWelcome, openPalette: openPalette,
        toggleDetails: toggleDetails)
    )
    .onChange(of: detailsShowing, initial: true) { _, showing in model.menu.show(details: showing) }
    .onChange(of: detailsShown.wrappedValue) { _, shown in if !shown { draft.detailsClosing = true } }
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

  // MARK: Command palette

  /// Nothing opens over a form, and ⌘K again closes it. Details in a sheet of their own close first: the palette
  /// is part of the window under them.
  private func openPalette() {
    draft.opensPalette = draft.sheet == .details
    draft.closeDetails()
    if draft.palette.isOpen {
      draft.palette.close()
    } else if draft.sheet == nil && !model.showImport && !draft.opensPalette {
      draft.palette.open(paletteCatalog())
    }
  }

  private func paletteCatalog() -> PaletteCatalog {
    PaletteCatalog(model, details: detailsShowing, toggleDetails: toggleDetails)
  }

  // MARK: Toolbar

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItem { SearchButton(wide: draft.wide, action: openPalette) }
    groupGap
    ToolbarItemGroup {
      PrivacyButton(model: model, menu: model.menu)
      RefreshButton(model: model)
      // Menu bar installs have no File menu, so the window offers the same commands.
      Menu {
        Button("Import CSV…") { model.chooseImport() }.needsEditing(model.menu)
        Button("Export Ledger…") { model.exportLedger() }.needsEditing(model.menu)
        Button("Back Up Now") { model.backUp() }.needsEditing(model.menu)
        Divider()
        TerminalButton(model: model, menu: model.menu)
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
        .disabled(!selected)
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
      // Where the panel ended up, once it has stopped moving. False is for one that was dragged shut, but also
      // for one that closed with its selection, and by then something else can be selected: that one opens again.
      // SwiftUI ignores a change while the panel moves, so one that ended up in the wrong place is asked again.
      set: { shown in
        let closing = draft.detailsClosing
        draft.detailsClosing = false
        if draft.wide && draft.hasDetails == true && !(closing && !shown) { showsDetails = shown }
        if self.detailsShown.wrappedValue != shown { draft.objectWillChange.send() }
      })
  }

  /// For the View menu and the palette: nil while there's nothing to show the details of.
  private var detailsShowing: Bool? {
    draft.hasDetails == true ? (draft.wide ? showsDetails : draft.sheet == .details) : nil
  }

  private func toggleDetails() {
    if draft.wide { showsDetails.toggle() } else { draft.sheet = draft.sheet == .details ? nil : .details }
  }

  /// Space, Return or a double-click on a row.
  private func openDetails() {
    if draft.wide { showsDetails = true } else { draft.sheet = .details }
  }

  /// Always a view, never `EmptyView`: on macOS 15 a window with a toolbar whose inspector has none crashes as it
  /// opens ("Cannot register more than one NSTrackingSeparatorToolbarItem that tracks the same divider").
  private var detailsPanel: some View {
    PortfolioPart(model: model, section: section, content: details) { Color.clear }
  }

  /// What the open workspace says about its selection.
  @ViewBuilder private func details(_ p: DesktopPayload) -> some View {
    switch section {
    case .holdings:
      HoldingDetails(book: book(p), menu: model.menu, draft: draft.holdings, actions: holdingsActions)
    case .activity: ActivityDetails(payload: p, model: model, draft: draft.activity, actions: activityActions)
    case .accounts:
      AccountDetails(
        payload: p, draft: draft.accounts, edit: edit,
        record: { draft.record(TransactionEntry(account: String($0.id))) }, open: draft.show,
        show: draft.show(_:account:))
    default: Color.clear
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

  /// The same one for the table and the details.
  private func book(_ p: DesktopPayload) -> HoldingsBook {
    draft.holdings.book(p, index: model.activityIndex, ledger: model.ledgerVersion, values: model.valuesVersion)
  }

  private var holdingsActions: HoldingsActions {
    HoldingsActions(
      openDetails: openDetails, toggleDetails: toggleDetails, show: { draft.show($0) }, record: { draft.record($0) },
      importCSV: { model.chooseImport() }, addAccount: { draft.sheet = .account },
      addAlert: { symbol in
        draft.alertSymbol = symbol
        draft.sheet = .alert
      },
      editAsset: { sheet, symbol in
        draft.assetSymbol = symbol
        draft.sheet = sheet
      },
      editEntry: { entry in
        draft.editing = entry
        draft.sheet = .editTransaction
      })
  }

  private var section: Workspace { draft.section ?? .overview }

  @ViewBuilder private func workspace(_ p: DesktopPayload) -> some View {
    switch section {
    case .overview:
      OverviewWorkspace(
        payload: p, ledger: model.ledgerVersion, offline: model.showsStaleQuotes, draft: draft.overview,
        newAccount: { draft.sheet = .account }, newTransaction: { draft.record() },
        welcome: { draft.sheet = .welcome }, show: draft.show,
        showArchived: { model.showSettingsWindow(tab: SettingsWindowController.dataTab) })
    case .performance:
      PerformanceWorkspace(
        payload: p, report: model.performanceReport, ledger: model.ledgerVersion, values: model.valuesVersion,
        model: model, draft: draft.performance, newAccount: { draft.sheet = .account },
        newTransaction: { draft.record() })
    case .holdings:
      HoldingsWorkspace(
        book: book(p), menu: model.menu, draft: draft.holdings, accountFilter: $draft.accountFilter,
        actions: holdingsActions)
    case .allocation:
      AllocationWorkspace(
        payload: p, ledger: model.ledgerVersion, values: model.valuesVersion, model: model, draft: draft.allocation,
        setTargets: { draft.sheet = .targets }, show: draft.show, record: { draft.record($0) })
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
        show: draft.show(_:account:), showTransfers: draft.showTransfers, openDetails: openDetails,
        toggleDetails: toggleDetails)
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
    case .overview: [model.ledgerVersion, model.valuesVersion, model.showsStaleQuotes ? 1 : 0]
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
  let openPalette: () -> Void
  let toggleDetails: () -> Void

  func body(content: Content) -> some View {
    content
      .onChange(of: model.welcomeRequest, initial: true) { _, _ in presentWelcome() }
      .onChange(of: model.desktop?.accounts.map(\.id)) { _, ids in
        // An archived account no longer filters Holdings and Activity.
        if draft.accountFilter != 0 && ids?.contains(draft.accountFilter) != true { draft.accountFilter = 0 }
      }
      .onChange(of: model.demo) { draft.clear() }
      .onChange(of: model.ledgerVersion) { if let payload = model.desktop { draft.keep(selectedIn: payload) } }
      .onChange(of: model.workspaceRequest, initial: true) { _, request in
        guard let request else { return }
        draft.palette.close()
        draft.show(.workspace(request))
        model.workspaceRequest = nil
      }
      .onChange(of: model.windowRequest, initial: true) { _, request in
        guard let request else { return }
        model.windowRequest = nil
        // Never over a form the user is filling in. Details in a sheet have nothing to lose.
        let free = (draft.sheet == nil || draft.sheet == .details) && !model.showImport
        switch request {
        case .transaction: if free { draft.record() }
        case .palette: openPalette()
        case .details: if free && draft.hasDetails == true { toggleDetails() }
        }
      }
      .onChange(of: draft.sheet != nil || model.showImport, initial: true) { _, covered in
        if covered { draft.palette.close() }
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

/// Looks like a field where there's room, as it opens one.
private struct SearchButton: View {
  let wide: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      if wide {
        HStack(spacing: 6) {
          Image(systemName: "magnifyingglass")
          Text("Search")
          Spacer(minLength: 0)
          Text(verbatim: "⌘K").foregroundStyle(Studio.muted)
        }
        .frame(width: 164).padding(.horizontal, 4)
      } else {
        Image(systemName: "magnifyingglass")
      }
    }
    .help("Find anything (⌘K)").accessibilityLabel("Find anything")
  }
}

/// The arrow gives its place to a spinner while a refresh runs, so nothing beside it moves. Never disabled:
/// it would flicker with every timed refresh.
private struct RefreshButton: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    Button {
      model.refresh()
    } label: {
      Image(systemName: "arrow.clockwise").opacity(model.loading ? 0 : 1)
        .overlay { Spinner(spins: model.loading).fixedSize() }
    }
    .help(model.loading ? String(localized: "Refreshing…") : String(localized: "Refresh portfolio (⌘R)"))
    .accessibilityLabel("Refresh portfolio")
    .accessibilityValue(model.loading ? String(localized: "Refreshing…") : "")
  }
}

/// The system's small spinner, always there and hidden while it's still. A `ProgressView` that came and went had
/// the whole toolbar laid out again, twice in each refresh.
private struct Spinner: NSViewRepresentable {
  let spins: Bool

  func makeNSView(context: Context) -> NSProgressIndicator {
    let spinner = NSProgressIndicator()
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    return spinner
  }

  func updateNSView(_ spinner: NSProgressIndicator, context: Context) {
    if spins { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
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
    .help(privacy ? String(localized: "Show amounts (⇧⌘H)") : String(localized: "Hide amounts (⇧⌘H)"))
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
