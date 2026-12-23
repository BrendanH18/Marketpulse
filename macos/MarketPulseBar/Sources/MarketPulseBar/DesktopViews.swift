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
  /// The sidebar's groups, in `allCases` order, which ⌘1 to ⌘9 follow.
  static let groups: [[Workspace]] = [
    [.overview, .holdings, .allocation, .activity, .accounts],
    [.watchlist, .income, .tax],
    [.automation],
  ]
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
        .navigationSplitViewColumnWidth(min: 170, ideal: 195, max: 240)
    } detail: {
      VStack(spacing: 0) {
        header
        if let error = model.errorMessage {
          ShellBanner(
            text: error, icon: "exclamationmark.triangle", tint: Studio.red,
            dismiss: model.operationError == nil ? nil : { model.operationError = nil })
        }
        if let message = model.message {
          // Goes away by itself after a few seconds (StatusModel), unless the pointer is over it.
          ShellBanner(
            text: message, icon: "checkmark.circle", tint: Studio.mint, dismiss: { model.message = nil }
          )
          .onHover { model.holdMessage(.pointer, $0) }
        }
        if model.showUpdateBanner, let update = model.availableUpdate {
          ShellBanner(
            text: String(localized: "MarketPulse \(update.version) is available."), icon: "arrow.down.circle",
            tint: Studio.mint,
            actions: [
              ShellBannerAction(String(localized: "Release Notes")) { model.openReleaseNotes() },
              ShellBannerAction(
                String(localized: "Copy Install Command"),
                help: String(localized: "Paste it into Terminal to install the update. Your portfolio isn't changed.")
              ) { model.copyInstallCommand() },
            ],
            dismissHelp: String(localized: "Hide until the next version"),
            dismissLabel: String(localized: "Hide update notice"), dismiss: { model.dismissUpdate() })
        }
        if let payload = model.desktop {
          if payload.demo {
            ShellBanner(
              text: String(localized: "Demo portfolio · Fictional data · Read-only"), icon: "sparkles",
              tint: Studio.mint,
              actions: model.demoOnly
                ? []
                : [ShellBannerAction(String(localized: "Leave demo"), disabled: model.saving) { model.leaveDemo() }])
          }
          if model.showsStaleQuotes {
            ShellBanner(
              text: String(localized: "Cached quotes are in use. Values may be out of date."),
              icon: "wifi.exclamationmark", tint: Studio.warn)
          }
          if !payload.warnings.isEmpty {
            ShellBanner(
              text: payload.localizedWarnings.joined(separator: " · "), icon: "exclamationmark.circle",
              tint: Studio.warn)
          }
          Gate(key: workspaceKey(payload)) { workspace(payload) }.equatable().environment(\.canEdit, model.canEdit)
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
    // Every workspace lays out in a 560-point detail column: 800 less the widest sidebar.
    .frame(minWidth: 800, minHeight: 680)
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
        // Not disabled while one runs: the button would flicker on every timed refresh.
        .help("Refresh portfolio (⌘R)").accessibilityLabel("Refresh portfolio")
        Button {
          draft.sheet = .transaction
        } label: {
          Label("Record transaction", systemImage: "plus")
        }
        .help("Record transaction (⌘N)").disabled(!model.canEdit)
        // Menu bar installs have no File menu, so the window offers the same commands.
        Menu {
          Button("Import CSV…") { model.chooseImport() }.disabled(!model.canEdit)
          Button("Export Ledger…") { model.exportLedger() }.disabled(!model.canEdit)
          Button("Open in Terminal") { model.openTUI() }.disabled(model.demo)
          Divider()
          Button("Settings…") { model.showSettingsWindow() }
        } label: {
          Label("More", systemImage: "ellipsis.circle")
        }
        .help("More")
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
      case .alert: AlertSheet(model: model, symbol: draft.alertSymbol)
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
    .onChange(of: model.transactionRequest, initial: true) { _, requested in
      guard requested else { return }
      model.transactionRequest = false
      if draft.sheet == nil && !model.showImport { draft.sheet = .transaction }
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
    let badges = WorkspaceBadges(model: model)
    return List(selection: $draft.section) {
      ForEach(Workspace.groups, id: \.self) { group in
        Section {
          ForEach(group) { item in
            ShellSidebarRow(workspace: item, badges: badges).tag(item)
          }
        }
      }
    }.listStyle(.sidebar)
  }

  private var header: some View {
    HStack(alignment: .center) {
      // In a narrow window the search field shrinks first, then the title shortens: they never overlap.
      Text(section.title).font(.system(size: 22, weight: .semibold)).lineLimit(1).layoutPriority(2)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 16)
      if section == .holdings || section == .activity {
        HStack {
          let search = section == .activity ? $draft.activitySearch : $draft.holdingsSearch
          Button {
            searchFocused = true
          } label: {
            Image(systemName: "magnifyingglass").foregroundStyle(Studio.muted)
          }.buttonStyle(.plain).keyboardShortcut("f").help("Find (⌘F)").accessibilityLabel("Find")
          TextField(
            section == .activity ? String(localized: "Search activity") : String(localized: "Search holdings"),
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
        }.padding(.horizontal, 10).padding(.vertical, 7).frame(minWidth: 140, maxWidth: 210).background(
          Studio.panel, in: RoundedRectangle(cornerRadius: 8)
        ).layoutPriority(1)
      }
      // The search field's height, so the title stays put from one workspace to the next.
    }.frame(height: 32).padding(.horizontal, 30).padding(.top, 14).padding(.bottom, 16)
  }

  private var section: Workspace { draft.section ?? .overview }

  /// Everything a workspace shows that isn't its own state. `canEdit` is in the environment instead.
  private struct WorkspaceKey: Equatable, Sendable {
    let section: Workspace
    let versions: [Int]
    /// Switched before the engine has saved it, so no version covers it.
    let privacy: Bool
    let search: String
    let account: Int
  }

  /// The model's versions of what each workspace shows, so none redraws for what only another does.
  private var versions: [Int] {
    switch section {
    case .activity: [model.ledgerVersion]
    case .tax: [model.ledgerVersion, model.taxVersion]
    case .watchlist: [model.ledgerVersion, model.valuesVersion, model.awaitsWatchlistPrices ? 1 : 0]
    // Its run list, provider attempts and backups are new with every refresh.
    case .automation: [model.revision, model.refreshSeconds]
    default: [model.ledgerVersion, model.valuesVersion]
    }
  }

  private func workspaceKey(_ payload: DesktopPayload) -> WorkspaceKey {
    WorkspaceKey(
      section: section, versions: versions, privacy: payload.status.privacy,
      search: section == .activity ? draft.activitySearch : section == .holdings ? draft.holdingsSearch : "",
      account: draft.accountFilter)
  }

  @ViewBuilder private func workspace(_ p: DesktopPayload) -> some View {
    switch section {
    case .overview:
      OverviewWorkspace(
        payload: p, newAccount: { draft.sheet = .account },
        newTransaction: { draft.sheet = .transaction }, welcome: { draft.sheet = .welcome })
    case .holdings:
      HoldingsWorkspace(
        payload: p, menu: model.menu, search: $draft.holdingsSearch, accountFilter: $draft.accountFilter,
        showSheet: { sheet, symbol in
          draft.assetSymbol = symbol
          draft.sheet = sheet
        })
    case .allocation:
      AllocationWorkspace(
        payload: p, setTargets: { draft.sheet = .targets },
        showHoldings: { draft.section = .holdings })
    case .activity:
      ActivityWorkspace(
        payload: p, model: model, search: $draft.activitySearch,
        accountFilter: $draft.accountFilter,
        edit: { t in
          draft.editing = t
          draft.sheet = .editTransaction
        })
    case .accounts:
      AccountsWorkspace(
        payload: p, add: { draft.sheet = .account },
        edit: { account in
          draft.editingAccount = account
          draft.sheet = .editAccount
        },
        setRoom: { type in
          draft.roomType = type
          draft.sheet = .room
        },
        showArchived: { model.showSettingsWindow(tab: SettingsWindowController.dataTab) })
    case .watchlist:
      WatchlistWorkspace(
        model: model,
        addAlert: { symbol in
          draft.alertSymbol = symbol
          draft.sheet = .alert
        })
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
      // A word space apart, as one line of text would be.
      HStack(spacing: 3) {
        Text(
          model.loading
            ? String(localized: "Refreshing portfolio…")
            : model.saving
              ? String(localized: "Saving…")
              : model.demo ? String(localized: "Demo portfolio") : String(localized: "Local ledger")
        ).layoutPriority(2)
        if let date = model.lastUpdated {
          // "Updated 3 minutes ago", kept current; the exact time in the tooltip.
          TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(verbatim: "· " + String(localized: "Updated \(BridgeDate.relative(date, now: context.date))"))
          }
          .help(String(localized: "Updated on \(date.formatted(date: .abbreviated, time: .standard))"))
          .layoutPriority(2)
        }
      }.layoutPriority(2)
      Spacer(minLength: 12)
      // The first to shorten in a narrow window.
      Text("\(model.status?.base ?? "CAD") · Quotes may be delayed").layoutPriority(1)
    }.font(.system(size: 10)).lineLimit(1).foregroundStyle(Studio.muted).padding(.horizontal, 30)
      .padding(.vertical, 8)
      .overlay(alignment: .top) { Rectangle().fill(Studio.line).frame(height: 1) }
  }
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
  /// The symbol the `.alert` sheet starts with, from a watchlist row ("" for none).
  @Published var alertSymbol = ""
  @Published var section: Workspace? = .overview
  @Published var holdingsSearch = ""
  @Published var activitySearch = ""
  @Published var accountFilter = 0
}
