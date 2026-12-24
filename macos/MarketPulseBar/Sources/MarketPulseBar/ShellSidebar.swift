import SwiftUI

/// The workspaces, then how fresh the prices and the backup are. The text and the selection are the
/// system's: colours of our own here made the selected name black on blue.
struct ShellSidebar: View {
  @ObservedObject var model: StatusModel
  @Binding var section: Workspace?

  var body: some View {
    let status = ShellStatus(model: model)
    ShellWorkspaces(
      section: $section, alerts: model.desktop?.alerts.filter { $0.active && !$0.triggeredAt.isEmpty }.count ?? 0,
      problem: status.problem
    )
    .safeAreaInset(edge: .bottom, spacing: 0) {
      ShellStatusLines(status: status) { section = .automation }
    }
  }
}

/// The workspaces alone. A refresh changes only the lines under them, so SwiftUI leaves the list and its toolbar
/// button as they are.
private struct ShellWorkspaces: View {
  @Binding var section: Workspace?
  /// How many have been triggered.
  let alerts: Int
  let problem: ShellStatus.Problem?
  @FocusState private var focused: Bool

  var body: some View {
    List(selection: $section) {
      ForEach(Workspace.portfolio) { row($0).tag($0) }
      Section {
        ForEach(Workspace.records) { row($0).tag($0) }
      } header: {
        // The system's own grey for it is too faint to read.
        Text("Records").foregroundStyle(Studio.muted)
      }
      Section {
        row(.automation).tag(Workspace.automation)
      }
    }
    .listStyle(.sidebar)
    // The keyboard starts here, where the arrow keys change workspace. Left to itself, a window that opens
    // on a ledger already loaded gives it to the page, as with the menu bar's Portfolio button.
    .focused($focused).onAppear { focused = true }
    .toolbar {
      // SwiftUI adds this button to a window of its own, but not to one that AppKit made.
      ToolbarItem {
        Button {
          NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
        } label: {
          Label("Toggle sidebar", systemImage: "sidebar.leading")
        }.help("Toggle sidebar (⌃⌘S)")
      }
    }
  }

  /// A workspace's name, then the number of triggered alerts or a caution sign.
  @ViewBuilder private func row(_ workspace: Workspace) -> some View {
    let label = Label(workspace.title, systemImage: workspace.icon)
    if workspace == .watchlist && alerts > 0 {
      label.badge(alerts).accessibilityValue(
        alerts == 1 ? String(localized: "1 alert triggered") : String(localized: "\(alerts) alerts triggered"))
    } else if workspace == .automation, let problem {
      HStack(spacing: 6) {
        label.layoutPriority(1)
        Spacer(minLength: 4)
        Image(systemName: "exclamationmark.triangle.fill").ink(Studio.caution).accessibilityHidden(true)
      }
      .help(problem.detail)
      .accessibilityElement(children: .combine).accessibilityValue(problem.detail)
    } else {
      label
    }
  }
}

/// What the lines at the bottom of the sidebar say, worked out from the payload already on screen.
struct ShellStatus {
  struct Problem: Equatable {
    /// A few words, to fit the sidebar.
    let title: String
    let detail: String
  }

  /// Why Automation needs a look: the last refresh or run failed, or some quotes or exchange rates come
  /// from the offline cache.
  private(set) var problem: Problem?
  /// "Updated at 7:56 PM", or what the app is doing.
  private(set) var update: String?
  /// The exact time, in the tooltip.
  private(set) var updateDetail: String?
  /// "Backed up today", or that this is the demo.
  private(set) var backup: String?

  @MainActor init(model: StatusModel) {
    if model.loading {
      update = String(localized: "Refreshing…")
    } else if model.saving {
      update = String(localized: "Saving…")
    } else if let date = model.lastUpdated {
      update =
        Calendar.current.isDateInToday(date)
        ? String(localized: "Updated at \(date.formatted(date: .omitted, time: .shortened))")
        : String(localized: "Updated on \(shownDay(Format.isoDay(date)))")
    }
    updateDetail = model.lastUpdated.map {
      String(localized: "Updated on \(BridgeDate.shown($0))")
    }
    problem = Self.problem(model)
    guard let payload = model.desktop else { return }
    if payload.demo {
      backup = String(localized: "Demo portfolio")
    } else if let backups = payload.storage?.backups {
      backup = backups.isEmpty ? String(localized: "No backup yet") : backups.first?.date.map(Self.backedUp)
    }
  }

  @MainActor private static func problem(_ model: StatusModel) -> Problem? {
    if let error = model.refreshError {
      return Problem(title: String(localized: "Couldn't refresh"), detail: error)
    }
    guard let payload = model.desktop else { return nil }
    if !payload.automation.errors.isEmpty || payload.automationHistory?.runs.first?.failed == true {
      return Problem(
        title: String(localized: "Last run failed"), detail: String(localized: "The last automation run failed."))
    }
    if model.showsStaleQuotes {
      return Problem(
        title: String(localized: "Cached prices in use"),
        detail: String(localized: "Cached prices are in use. Values may be out of date."))
    }
    // The last run counts every quote it fetched (watchlist and alert-only symbols, exchange rates),
    // not only the portfolio's. A snapshot read from saved prices carries the previous run's report,
    // so while the refresh that follows it runs, it says nothing, as `showsStaleQuotes` does.
    if payload.automation.stale && !(model.loading && payload.cached == true) {
      return Problem(
        title: String(localized: "Some prices are cached"),
        detail: String(localized: "Some prices or exchange rates are from the offline cache."))
    }
    return nil
  }

  /// "Backed up today". Automation says it too.
  static func backedUp(_ date: Date) -> String {
    if Calendar.current.isDateInToday(date) { return String(localized: "Backed up today") }
    if Calendar.current.isDateInYesterday(date) { return String(localized: "Backed up yesterday") }
    return String(localized: "Backed up on \(shownDay(Format.isoDay(date)))")
  }
}

private struct ShellStatusLines: View {
  let status: ShellStatus
  let openAutomation: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      if let problem = status.problem {
        Button(action: openAutomation) {
          Label(problem.title, systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon)
        }
        .buttonStyle(.plain).foregroundStyle(Studio.caution).help(problem.detail)
        .accessibilityHint(problem.detail)
      }
      if let update = status.update {
        Text(verbatim: update).monospacedDigit().help(status.updateDetail ?? "")
      }
      if let backup = status.backup { Text(verbatim: backup) }
    }
    .font(.system(size: 11)).foregroundStyle(Studio.muted).lineLimit(1)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 14)
  }
}
