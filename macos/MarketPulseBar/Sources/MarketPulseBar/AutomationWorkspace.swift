import AppKit
import SwiftUI

final class AutomationDraft: ObservableObject {
  @Published var showsAllRuns = false
  @Published var showsAllBackups = false
  @Published var backupFolderExists = false
}

struct AutomationWorkspace: View {
  let payload: DesktopPayload
  let refreshSeconds: Int
  /// Not observed: for actions only.
  let model: StatusModel
  @ObservedObject var draft: AutomationDraft
  let previewRestore: (BackupInfo, String) -> Void
  @StateObject private var opened = AutomationOpened()

  var body: some View {
    LedgerPage {
      problems
      LedgerSection(String(localized: "Your portfolio, kept current")) {
        row(
          "arrow.clockwise", String(localized: "Quote refresh"),
          String(localized: "Every \(refreshSeconds) seconds. Cached quotes remain available offline.")
        ) {
          RefreshNowButton(model: model)
        }
        row(
          "chart.xyaxis.line", String(localized: "Daily snapshots"),
          String(localized: "Fresh, complete valuations are saved automatically. Latest: \(latestSnapshot).")
        ) { EmptyView() }
        row(
          "bell", String(localized: "Price alerts"),
          String(
            localized:
              "Checked each refresh, including symbols outside your watchlist. Alerts re-arm when the condition clears."
          )
        ) { EmptyView() }
        row(
          "externaldrive.badge.checkmark", String(localized: "Daily safety backup"),
          payload.automation.backup
            ?? String(localized: "A backup is created once your ledger contains transactions.")
        ) {
          Button("Back up now") {
            Task {
              await model.perform(["backup", "now"], success: String(localized: "Safety backup created"))
            }
          }.needsEditing()
        }
        LedgerNote(
          String(
            localized:
              "Closing the portfolio window keeps the menu bar and automation running. Quitting the app stops them. For unattended runs, use marketpulse automation run --once with launchd or cron."
          ))
      } trailing: {
        Text("While MarketPulse is running")
      }
      LedgerSection(String(localized: "Recent runs")) {
        AutomationHistoryList(history: payload.automationHistory, draft: draft)
      } trailing: {
        Text("Newest first")
      }
      QuoteProvidersPanel(
        demo: payload.demo, providers: payload.providers ?? [], automation: payload.automation,
        offersFallback: payload.settings?.quoteProvidersAvailable?.isEmpty == false, model: model)
      BackupsPanel(demo: payload.demo, storage: payload.storage, draft: draft, previewRestore: previewRestore)
      LedgerSection(String(localized: "Backup check")) {
        BackupVerificationPanel(demo: payload.demo, verifier: model.backupVerifier)
      } trailing: {
        Text("Read-only")
      }
      LedgerSection(String(localized: "Preferences")) {
        row(
          "gearshape", String(localized: "Refresh interval, launch at login, and more"),
          String(
            localized:
              "Change how often quotes refresh, whether MarketPulse opens when you log in, its appearance, and your portfolio's defaults in Settings."
          )
        ) {
          Button("Open Settings…") { model.showSettingsWindow() }
        }
      }
      LedgerSection(String(localized: "About MarketPulse")) {
        LedgerFact(name: String(localized: "App"), value: appVersion)
        LedgerFact(
          name: String(localized: "Backend"),
          value: payload.backend.map { "MarketPulse \($0.version) · Python \($0.python)" }
            ?? String(localized: "Version unavailable until the first refresh"))
        LedgerFact(name: String(localized: "Runs"), value: opened.engine.source.label)
        Text(opened.engine.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Studio.muted)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// What went wrong, first: it's why the sidebar sends the reader here.
  @ViewBuilder private var problems: some View {
    let errors = payload.automation.errors
    if !errors.isEmpty {
      problem(String(localized: "Needs attention"), errors, tint: Studio.loss)
    }
    let unquoted = payload.automation.quoteErrors
    if !unquoted.isEmpty {
      problem(String(localized: "Quotes unavailable"), unquoted, tint: Studio.caution)
    }
    let warnings = payload.localizedWarnings
    if !warnings.isEmpty {
      problem(String(localized: "Ledger checks"), warnings, tint: Studio.caution)
    }
  }

  private func problem(_ title: String, _ lines: [String], tint: Color) -> some View {
    LedgerSection(title) {
      ForEach(lines, id: \.self) { line in
        LedgerLine {
          Image(systemName: "exclamationmark.triangle").foregroundStyle(tint).accessibilityHidden(true)
          Text(line).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? String(localized: "Development build")
  }
  private var latestSnapshot: String {
    payload.automation.snapshotDate.map(shownDay) ?? String(localized: "No snapshot yet")
  }
  private func row(
    _ icon: String, _ title: String, _ detail: String, @ViewBuilder action: () -> some View
  ) -> some View {
    LedgerLine {
      Image(systemName: icon).foregroundStyle(Studio.muted).frame(width: 20).accessibilityHidden(true)
      LedgerLabel(title, detail: detail)
      Spacer(minLength: 0)
      action()
    }
  }
}

/// What's looked up once for each time the workspace opens.
private final class AutomationOpened: ObservableObject {
  /// The engine the app runs, which it looks for on disk.
  let engine = CLI.resolved
}

/// Follows the model by itself: a refresh changes this button twice, and nothing else here until it ends.
private struct RefreshNowButton: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    Button("Refresh now") { model.refresh() }.disabled(model.loading || model.saving)
  }
}

/// Where quotes come from and how the last refresh went, plus how old any cached prices are.
private struct QuoteProvidersPanel: View {
  let demo: Bool
  let providers: [QuoteProvider]
  let automation: AutomationReport
  /// The engine has a second provider that could be set up.
  let offersFallback: Bool
  /// Not observed: for actions only.
  let model: StatusModel

  var body: some View {
    LedgerSection(String(localized: "Quote providers")) {
      if providers.isEmpty {
        EmptyLine(
          demo
            ? String(localized: "The demo uses fictional prices, so no quote provider is contacted.")
            : String(localized: "Provider status appears here after the next refresh."))
      }
      ForEach(providers) { row($0) }
      if let count = automation.staleCount, count > 0 {
        cached(staleText(count, since: automation.staleSinceDate))
      } else if automation.stale {  // only an exchange rate or watchlist price is cached
        cached(String(localized: "Some prices or exchange rates are from the offline cache."))
      }
      if offersFallback && !providers.contains(where: { !$0.primary }) {
        LedgerLine {
          LedgerLabel(
            String(localized: "No fallback provider is set up."),
            detail: String(
              localized: "Add one in Settings to keep prices current when the primary can't be reached."))
          Spacer(minLength: 0)
          Button("Set Up…") { model.showSettingsWindow(tab: 0) }.disabled(demo)
        }
      }
    } trailing: {
      Text("Prices and exchange rates")
    }
  }

  private func cached(_ text: String) -> some View {
    LedgerLine {
      Image(systemName: "wifi.exclamationmark").frame(width: 20).accessibilityHidden(true)
      Text(text).fixedSize(horizontal: false, vertical: true)
    }.foregroundStyle(Studio.caution)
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
    LedgerLine {
      Image(systemName: symbol(p.health)).foregroundStyle(color(p.health)).frame(width: 20)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        LedgerLabel(
          p.primary
            ? String(localized: "\(p.label), primary") : String(localized: "\(p.label), fallback"),
          detail: detail(p))
        if let error = p.lastError, !error.isEmpty, p.health != .ok {
          Text(error).font(Studio.detail).foregroundStyle(Studio.loss).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
      // The word, not just the colour, carries the status.
      Text(p.health.label).font(Studio.detail).foregroundStyle(color(p.health))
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
    case .ok, .notTried, .notConfigured: return Studio.muted
    case .failing: return Studio.loss
    }
  }
}

/// The backups folder, with a restore preview for each backup.
private struct BackupsPanel: View {
  let demo: Bool
  let storage: StorageInfo?
  @ObservedObject var draft: AutomationDraft
  let previewRestore: (BackupInfo, String) -> Void
  private static let collapsedCount = 6

  var body: some View {
    let backups = storage?.backups ?? []
    let folder = storage?.backupDir
    LedgerSection(String(localized: "Backups")) {
      if demo {
        EmptyLine(String(localized: "The demo has no backups. Your own portfolio's backups appear here."))
      } else if backups.isEmpty {
        EmptyLine(
          folder == nil
            ? String(localized: "Backups appear here after the next refresh.")
            : String(
              localized:
                "No backups yet. One is made each day once your portfolio has transactions, and before every import."
            ))
      }
      ForEach(draft.showsAllBackups ? backups : Array(backups.prefix(Self.collapsedCount))) { backup in
        let when = backup.when
        LedgerLine {
          LedgerLabel(
            when,
            detail:
              "\(backup.reasonLabel) · \(ByteCountFormatter.string(fromByteCount: Int64(backup.size), countStyle: .file))"
          )
          Spacer(minLength: 0)
          Button {
            if let folder { reveal(URL(fileURLWithPath: folder).appendingPathComponent(backup.name)) }
          } label: {
            Image(systemName: "magnifyingglass").foregroundStyle(Studio.muted)
          }.buttonStyle(.plain).help("Show \(backup.name) in Finder")
            .accessibilityLabel("Show the backup from \(when) in Finder")
          Button("Restore…") {
            guard let folder else { return }
            previewRestore(backup, URL(fileURLWithPath: folder).appendingPathComponent(backup.name).path)
          }.disabled(folder == nil).needsEditing()
            .accessibilityLabel("Restore the backup from \(when)")
        }
      }
      HStack(spacing: 12) {
        if backups.count > Self.collapsedCount {
          Button(
            draft.showsAllBackups ? String(localized: "Show fewer") : String(localized: "Show all \(backups.count)")
          ) {
            draft.showsAllBackups.toggle()
          }
        }
        Button("Show in Finder") {
          if let folder { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
        }.disabled(!draft.backupFolderExists)
      }.padding(.top, 8)
      LedgerNote(
        String(
          localized:
            "Restoring replaces your portfolio with the backup. Your current portfolio is backed up first, so a restore can be undone by restoring that backup. Settings aren't part of a backup and don't change."
        ))
    } trailing: {
      Text("Kept on this Mac")
    }
    // Read from disk, so only when the list may have changed.
    .onChange(of: [folder ?? ""] + backups.map(\.name), initial: true) { _, _ in
      draft.backupFolderExists = folder.map { FileManager.default.fileExists(atPath: $0) } ?? false
    }
  }

  private func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}
