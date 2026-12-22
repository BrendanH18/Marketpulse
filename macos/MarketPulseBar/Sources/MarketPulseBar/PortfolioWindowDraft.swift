import Combine
import SwiftUI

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
  let detail = DetailMetrics()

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

  // MARK: Details

  @Published private var holdingSelected = false

  init() {
    // The window redraws when something becomes selected, not each time the selection moves.
    holdings.$selection.map { $0 != nil }.removeDuplicates().assign(to: &$holdingSelected)
  }

  /// Whether the open workspace has something selected to show the details of, or nil when it has no
  /// details. Another workspace with details adds its case here and in `PortfolioWindow.details`.
  var hasDetails: Bool? {
    switch section {
    case .holdings: holdingSelected
    default: nil
    }
  }

  var holdingsSearch: String { holdings.search }
  var activitySearch: String { activity.search }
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
