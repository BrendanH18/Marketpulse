import Combine
import SwiftUI

/// Somewhere in the portfolio window that a row, a search result or a menu can lead to.
enum Place: Equatable {
  case workspace(Workspace)
  /// A security in Holdings, by symbol, with its details.
  case holding(String)
  /// The holdings of an asset class, by its `AssetClassOption` key.
  case assetClass(String)
  case account(Int)
  /// An entry in Activity.
  case transaction(Int)
  /// The entries in Activity that match a search.
  case activity(String)
}

/// What the portfolio window is showing, kept for as long as it's open. Each workspace has an object of
/// its own here, so coming back to one finds its selection, search and sort as they were left, and a
/// change in one redraws that workspace alone.
final class PortfolioWindowDraft: ObservableObject {
  @Published var section: Workspace? = .overview
  @Published var sheet: DesktopSheet?
  /// The account Holdings and Activity are filtered by, or 0.
  @Published var accountFilter = 0
  /// The window has room for a details panel beside a workspace. Below that, details are a sheet.
  @Published var wide = true
  /// The details panel is sliding shut because nothing is selected, or was hidden: nobody dragged it.
  var detailsClosing = false
  /// The palette opens once the sheet the details are in has closed.
  var opensPalette = false
  let detail = DetailMetrics()
  let palette = PaletteDraft()

  let overview = OverviewDraft()
  let performance = PerformanceDraft()
  let holdings = HoldingsDraft()
  let allocation = AllocationDraft()
  let watchlist = WatchlistDraft()
  let activity = ActivityDraft()
  let accounts = AccountsDraft()
  let income = IncomeDraft()
  let tax = TaxDraft()
  let automation = AutomationDraft()

  // MARK: What the open sheet is about

  /// What the `.transaction` sheet starts filled in with, or nil for a blank form.
  @Published var prefill: TransactionEntry?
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
  /// The alert the `.alert` sheet changes, or nil for a new one.
  @Published var editingAlert: DesktopAlert?

  // MARK: Going somewhere

  /// Opens `place` with what it names selected, and nothing filtered out of the way.
  func show(_ place: Place) {
    // Details in a sheet of their own stay for another entry's or account's, and make way for a list.
    switch place {
    case .workspace, .assetClass, .activity: closeDetails()
    case .holding, .account, .transaction: break
    }
    switch place {
    case .workspace(let workspace):
      section = workspace
    case .holding(let symbol):
      accountFilter = 0
      holdings.show(symbol: symbol)
      section = .holdings
    case .assetClass(let key):
      accountFilter = 0
      holdings.show(assetClass: key)
      section = .holdings
    case .account(let id):
      accounts.requested = id
      section = .accounts
    case .transaction(let id):
      accountFilter = 0
      activity.show(transaction: id)
      section = .activity
    case .activity(let search):
      accountFilter = 0
      activity.show(search: search)
      section = .activity
    }
  }

  /// Holdings or Activity, for one account.
  func show(_ workspace: Workspace, account: Int) {
    if workspace == .activity { activity.show() } else { holdings.search = "" }
    accountFilter = account
    show(.workspace(workspace))
  }

  /// The income in Activity that matches a search.
  func show(income search: String) {
    accountFilter = 0
    activity.show(search: search, kind: .income)
    show(.workspace(.activity))
  }

  /// The transfers in Activity, with the other adjustments.
  func showTransfers() {
    accountFilter = 0
    activity.show(kind: .adjustments)
    show(.workspace(.activity))
  }

  func closeDetails() {
    if sheet == .details { sheet = nil }
  }

  // MARK: Another ledger, or a changed one

  /// For another portfolio, the demo or the person's own: what's selected, searched for or filtered by says nothing
  /// about that one, whose entries and accounts can have the same numbers.
  func clear() {
    accountFilter = 0
    holdings.clear()
    activity.show()
    accounts.selection = nil
    (watchlist.selection, watchlist.alertSelection) = (nil, nil)
    allocation.clear()
    closeDetails()
  }

  /// Lets go of what the ledger no longer has, such as an entry deleted in a terminal, and closes its details.
  func keep(selectedIn payload: DesktopPayload) {
    let entries = payload.still(activity.selection)
    if entries != activity.selection { activity.selection = entries }
    if let id = holdings.selection, !payload.has(id) { holdings.selection = nil }
    if let symbol = holdings.closed, !payload.has(.security(symbol)) { holdings.closed = nil }
    if let id = accounts.selection, !payload.has(.account(id)) { accounts.selection = nil }
    if hasDetails == false { closeDetails() }
  }

  /// Opens the transaction form, filled in with `entry`. Nothing is saved until the form is.
  func record(_ entry: TransactionEntry? = nil) {
    prefill = entry
    sheet = .transaction
  }

  // MARK: Details

  @Published private var holdingSelected = false
  @Published private var entrySelected = false
  @Published private var accountSelected = false

  init() {
    // The window redraws when something becomes selected, not each time the selection moves.
    holdings.$selection.combineLatest(holdings.$closed).map { $0 != nil || $1 != nil }.removeDuplicates()
      .assign(to: &$holdingSelected)
    activity.$selection.map { !$0.isEmpty }.removeDuplicates().assign(to: &$entrySelected)
    accounts.$selection.map { $0 != nil }.removeDuplicates().assign(to: &$accountSelected)
  }

  /// Whether the open workspace has something selected to show the details of, or nil when it has no
  /// details. Another workspace with details adds its case here and in `PortfolioWindow.details`.
  var hasDetails: Bool? {
    switch section {
    case .holdings: holdingSelected
    case .activity: entrySelected
    case .accounts: accountSelected
    default: nil
    }
  }
}

/// How wide the open workspace is. Apart from the draft, so resizing redraws only what reads it.
final class DetailMetrics: ObservableObject {
  static let step: CGFloat = 20
  @Published var width: CGFloat = 1000
}

/// Measures the workspace's column and passes its width down as `detailWidth`. The panel beside it isn't
/// counted. It measures before the portfolio has loaded, so a table is built once, at the right width.
/// The workspace is an overlay, so its own smallest size never counts for the window's: a text or a
/// row of controls that doesn't fit would push the sidebar and the toolbar out of the window.
struct DetailColumn<Content: View>: View {
  @ObservedObject var metrics: DetailMetrics
  let content: Content

  init(metrics: DetailMetrics, @ViewBuilder content: () -> Content) {
    self.metrics = metrics
    self.content = content()
  }

  var body: some View {
    Color.clear
      .overlay {
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .environment(\.detailWidth, metrics.width)
      }
      .onGeometryChange(for: CGFloat.self) {
        ($0.size.width / DetailMetrics.step).rounded(.down) * DetailMetrics.step
      } action: {
        if $0 > 0 && $0 != metrics.width { metrics.width = $0 }
      }
  }
}
