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
