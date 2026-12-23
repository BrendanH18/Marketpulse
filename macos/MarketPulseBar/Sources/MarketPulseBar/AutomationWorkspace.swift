import AppKit
import SwiftUI

struct AutomationWorkspace: View {
  /// Not observed: the window redraws this workspace after each refresh.
  let model: StatusModel
  let previewRestore: (BackupInfo, String) -> Void
  @StateObject private var draft = AutomationWorkspaceDraft()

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
            RefreshNowButton(model: model)
            Button("Back up now") {
              Task {
                await model.perform(["backup", "now"], success: String(localized: "Safety backup created"))
              }
            }.needsEditing()
          }
        }
        Surface(String(localized: "Recent runs"), trailing: String(localized: "NEWEST FIRST")) {
          AutomationHistoryList(history: model.desktop?.automationHistory)
        }
        QuoteProvidersPanel(model: model)
        BackupsPanel(model: model, previewRestore: previewRestore)
        Surface(String(localized: "Backup check"), trailing: String(localized: "READ-ONLY")) {
          BackupVerificationPanel(demo: model.demo, verifier: model.backupVerifier)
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
          aboutRow(String(localized: "Runs"), draft.engine.source.label)
          Text(draft.engine.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Studio.muted)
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

private final class AutomationWorkspaceDraft: ObservableObject {
  /// Looked for on disk, so once for each time the workspace opens.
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
  let model: StatusModel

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
  let model: StatusModel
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
        let when = backup.when
        HStack(spacing: 14) {
          Image(systemName: "externaldrive").foregroundStyle(Studio.mint).frame(width: 24)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            Text(when).font(.system(size: 13, weight: .medium))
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
            .accessibilityLabel("Show the backup from \(when) in Finder")
          Button("Restore…") {
            guard let folder else { return }
            previewRestore(backup, URL(fileURLWithPath: folder).appendingPathComponent(backup.name).path)
          }.disabled(folder == nil).needsEditing()
            .accessibilityLabel("Restore the backup from \(when)")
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
        }.disabled(!draft.folderExists)
      }
      Text(
        "Restoring replaces your portfolio with the backup. Your current portfolio is backed up first, so a restore can be undone by restoring that backup. Settings aren't part of a backup and don't change."
      ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(
        horizontal: false, vertical: true)
    }
    // Read from disk, so only when the list may have changed.
    .onChange(of: [folder ?? ""] + backups.map(\.name), initial: true) { _, _ in
      draft.folderExists = folder.map { FileManager.default.fileExists(atPath: $0) } ?? false
    }
  }

  private func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}

private final class BackupsPanelDraft: ObservableObject {
  @Published var showAll = false
  @Published var folderExists = false
}
