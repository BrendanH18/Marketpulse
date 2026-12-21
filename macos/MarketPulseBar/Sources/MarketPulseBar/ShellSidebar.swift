import SwiftUI

/// What needs a look in each workspace, shown after its name in the sidebar. Worked out from the
/// payload already on screen, so it costs no request.
struct WorkspaceBadges {
  /// Alerts that are on and have triggered (Watchlist).
  var triggeredAlerts = 0
  /// Why Automation needs a look: its last run failed, or some quotes or exchange rates come from the
  /// offline cache.
  var automation: String?

  @MainActor init(model: StatusModel) {
    guard let payload = model.desktop else { return }
    triggeredAlerts = payload.alerts.filter { $0.active && !$0.triggeredAt.isEmpty }.count
    let lastRunFailed = !payload.automation.errors.isEmpty || payload.automationHistory?.runs.first?.failed == true
    if lastRunFailed {
      automation = String(localized: "The last automation run failed.")
    } else if model.showsStaleQuotes {
      automation = String(localized: "Cached quotes are in use. Values may be out of date.")
    } else if payload.automation.stale && !(model.loading && payload.cached == true) {
      // The last run counts every quote it fetched (watchlist and alert-only symbols, exchange rates),
      // not only the portfolio's. A snapshot read from saved prices carries the previous run's report,
      // so while the refresh that follows it runs, it says nothing, as `showsStaleQuotes` does.
      automation = String(localized: "Some prices or exchange rates are from the offline cache.")
    }
  }
}

/// A workspace in the sidebar: its name, then the number of triggered alerts or a caution sign.
struct ShellSidebarRow: View {
  let workspace: Workspace
  let badges: WorkspaceBadges

  var body: some View {
    let label = Label(workspace.title, systemImage: workspace.icon)
    switch workspace {
    case .watchlist where badges.triggeredAlerts > 0:
      let count = badges.triggeredAlerts
      label.badge(count).accessibilityValue(
        count == 1 ? String(localized: "1 alert triggered") : String(localized: "\(count) alerts triggered"))
    case .automation:
      if let caution = badges.automation {
        HStack(spacing: 6) {
          label.layoutPriority(1)
          Spacer(minLength: 4)
          // Plain while the row is selected, so it reads on the selection colour.
          Image(systemName: "exclamationmark.triangle.fill").modifier(RowTint(Studio.warn))
            .accessibilityHidden(true)
        }
        .help(caution)
        .accessibilityElement(children: .combine)
        .accessibilityValue(caution)
      } else {
        label
      }
    default:
      label
    }
  }
}
