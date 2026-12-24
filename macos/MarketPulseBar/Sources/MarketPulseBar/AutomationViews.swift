import AppKit
import SwiftUI

// The Automation workspace's tables: its run history, and the backups with their check (issue #266).

/// Runs `marketpulse desktop verify-backups` and keeps the latest result. The check runs in the
/// CLI's own process, started off the main thread (`CLI.run`); it reads each backup through a
/// temporary copy, so neither the ledger nor the backups change.
@MainActor
final class BackupVerifier: ObservableObject {
  @Published private(set) var result: BackupVerification?
  @Published private(set) var running = false
  @Published private(set) var error: String?
  private var generation = 0

  func verify() {
    guard !running else { return }
    generation += 1
    let ticket = generation
    running = true
    error = nil
    Task {
      do {
        let data = try await CLI.run(["desktop", "verify-backups"])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = try decoder.decode(BackupVerification.self, from: data)
        guard payload.version == 1 else {
          throw CLIError.failed(String(localized: "Unsupported backup check version. Reinstall the app."))
        }
        guard ticket == generation else { return }
        result = payload
      } catch is DecodingError {
        guard ticket == generation else { return }
        error = String(localized: "Couldn't read the backup check. Update MarketPulse and reinstall the app.")
      } catch let failure {
        guard ticket == generation else { return }
        error = failure.localizedDescription
      }
      if ticket == generation { running = false }
    }
  }

  /// Forgets the result: it was for the ledger being left (the demo, or another data folder).
  func reset() {
    generation += 1
    result = nil
    error = nil
    running = false
  }
}

private enum RunColumn { case when, trigger, did, result }

/// The newest automation runs, each with what started it and what it did.
struct AutomationRuns: View {
  /// nil until the first refresh.
  let history: AutomationHistory?
  /// The page's, without its margins.
  let width: CGFloat
  @ObservedObject var draft: AutomationDraft
  private static let collapsedCount = 5

  var body: some View {
    let runs = history?.runs ?? []
    let columns = LedgerColumns<RunColumn>(
      [
        .text(.when, String(localized: "When"), width: width < 600 ? nil : 200),
        .text(.trigger, String(localized: "Started by"), width: 150, from: 600),
        .text(.did, String(localized: "What it did"), from: 600),
        LedgerColumn(id: .result, title: String(localized: "Result"), width: 90, alignment: .trailing),
      ], in: width)
    LedgerSection(String(localized: "Recent runs")) {
      if runs.isEmpty {
        EmptyLine(
          history == nil
            ? String(localized: "Run history appears here after the next refresh.")
            : String(localized: "No runs yet. Each refresh is listed here, and so is each run a script starts."))
      } else {
        LedgerHeader(columns).padding(.top, 8)
      }
      ForEach(draft.showsAllRuns ? runs : Array(runs.prefix(Self.collapsedCount))) { row($0, columns) }
      if runs.count > Self.collapsedCount {
        Button(draft.showsAllRuns ? String(localized: "Show fewer") : String(localized: "Show all \(runs.count)")) {
          draft.showsAllRuns.toggle()
        }.padding(.top, 10)
      }
    } trailing: {
      if let summary = history?.summary, summary.runs > 0 {
        Text(verbatim: totals(summary)).foregroundStyle(summary.failed > 0 ? Studio.caution : Studio.muted)
      }
    }
  }

  private func totals(_ summary: AutomationSummary) -> String {
    var parts = [
      summary.runs == 1 ? String(localized: "1 run kept") : String(localized: "\(summary.runs) runs kept")
    ]
    if summary.failed > 0 { parts.append(String(localized: "\(summary.failed) failed")) }
    if let failure = summary.lastFailureDate {
      parts.append(String(localized: "Last failure \(BridgeDate.relative(failure))"))
    }
    return parts.joined(separator: " · ")
  }

  private func row(_ run: AutomationRunRow, _ columns: LedgerColumns<RunColumn>) -> some View {
    let wide = columns.contains(.did)
    let errors = run.errors.isEmpty ? nil : run.errors.joined(separator: "\n")
    return LedgerRow(columns) { column in
      switch column {
      case .when:
        LedgerCell(
          run.date.map(BridgeDate.row) ?? run.ranAt,
          detail: wide ? nil : [run.detail, errors].compactMap { $0 }.joined(separator: "\n"), detailLines: 5)
      case .trigger: LedgerCell(run.triggerLabel ?? "—", tint: Studio.muted)
      case .did: LedgerCell(run.did, detail: errors, detailTint: Studio.loss, detailLines: 4)
      // The word, not just the colour, carries the outcome.
      case .result: LedgerCell(run.outcomeLabel, tint: run.failed ? Studio.loss : Studio.muted)
      }
    }.help(errors ?? "")
  }
}

private enum BackupColumn { case when, reason, size, check, restore }

/// The backups folder: each backup with a preview of restoring it, and a check that they all can be.
struct BackupsPanel: View {
  let demo: Bool
  let storage: StorageInfo?
  /// The page's, without its margins.
  let width: CGFloat
  @ObservedObject var draft: AutomationDraft
  @ObservedObject var verifier: BackupVerifier
  let previewRestore: (BackupInfo, String) -> Void
  private static let collapsedCount = 6

  var body: some View {
    let backups = storage?.backups ?? []
    let checks = Dictionary((verifier.result?.backups ?? []).map { ($0.name, $0) }) { first, _ in first }
    // A backup that can't be restored shows however old it is.
    let shown = backups.enumerated().filter {
      draft.showsAllBackups || $0.offset < Self.collapsedCount || checks[$0.element.name]?.ok == false
    }.map(\.element)
    let columns = tableColumns(checked: !checks.isEmpty)
    LedgerSection(String(localized: "Backups")) {
      if demo {
        EmptyLine(String(localized: "The demo has no backups. Your own portfolio's backups appear here."))
      } else if backups.isEmpty {
        EmptyLine(
          storage?.backupDir == nil
            ? String(localized: "Backups appear here after the next refresh.")
            : String(
              localized:
                "No backups yet. One is made each day once your portfolio has transactions, and before every import."
            ))
      } else {
        LedgerHeader(columns).padding(.top, 8)
      }
      ForEach(shown) { row($0, checks[$0.name], columns) }
      if !demo {
        controls(backups.count)
        result
        LedgerNote(
          String(
            localized:
              "Restoring replaces your portfolio with the backup. Your current portfolio is backed up first, so a restore can be undone by restoring that backup. Settings aren't part of a backup and don't change."
          ))
      }
    } trailing: {
      Text("Kept on this Mac")
    }
    // Read from disk, so only when the list may have changed.
    .onChange(of: [storage?.backupDir ?? ""] + backups.map(\.name), initial: true) { _, _ in
      let exists = storage?.backupDir.map { FileManager.default.fileExists(atPath: $0) } ?? false
      // Publishing what's already known would draw the whole page again as it opens.
      if exists != draft.backupFolderExists { draft.backupFolderExists = exists }
    }
  }

  private func tableColumns(checked: Bool) -> LedgerColumns<BackupColumn> {
    var columns: [LedgerColumn<BackupColumn>] = [
      .text(.when, String(localized: "Taken"), width: width < 600 ? nil : 200),
      .text(.reason, String(localized: "Reason"), from: 600),
      .figure(.size, String(localized: "Size"), width: 80, from: 600),
    ]
    if checked {
      columns.append(LedgerColumn(id: .check, title: String(localized: "Check"), width: 160, alignment: .trailing))
    }
    columns.append(LedgerColumn(id: .restore, title: "", width: 90, alignment: .trailing))
    return LedgerColumns(columns, in: width)
  }

  private func row(
    _ backup: BackupInfo, _ check: BackupVerification.Item?, _ columns: LedgerColumns<BackupColumn>
  ) -> some View {
    let when = backup.when
    let size = ByteCountFormatter.string(fromByteCount: Int64(backup.size), countStyle: .file)
    let url = storage?.backupDir.map { URL(fileURLWithPath: $0).appendingPathComponent(backup.name) }
    return LedgerRow(columns, combined: false) { column in
      switch column {
      case .when:
        LedgerCell(
          backup.date.map(BridgeDate.row) ?? backup.name,
          detail: columns.contains(.reason) ? nil : "\(backup.reasonLabel) · \(size)")
      case .reason: LedgerCell(backup.reasonLabel, tint: Studio.muted)
      case .size: LedgerCell(size, tint: Studio.muted)
      case .check:
        // The word, not just the colour, carries the result.
        LedgerCell(
          check.map { $0.ok ? String(localized: "Can be restored") : String(localized: "Can't be restored") } ?? "—",
          detail: check?.error, tint: check?.ok == false ? Studio.loss : Studio.muted, detailTint: Studio.loss,
          detailLines: 3)
      case .restore:
        Button("Restore…") {
          if let url { previewRestore(backup, url.path) }
        }.disabled(url == nil).needsEditing()
          .accessibilityLabel("Restore the backup from \(when)")
      }
    }
    .contentShape(Rectangle())
    // Copies taken in the same minute read the same; the file's name tells them apart.
    .help(check?.error ?? backup.name)
    .contextMenu {
      Button("Show in Finder") { reveal(url) }
    }
    .accessibilityAction(named: Text("Show in Finder")) { reveal(url) }
  }

  private func reveal(_ url: URL?) {
    if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
  }

  private func controls(_ count: Int) -> some View {
    HStack(spacing: 8) {
      if count > Self.collapsedCount {
        Button(draft.showsAllBackups ? String(localized: "Show fewer") : String(localized: "Show all \(count)")) {
          draft.showsAllBackups.toggle()
        }
      }
      Button("Show in Finder") {
        if let folder = storage?.backupDir { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
      }.disabled(!draft.backupFolderExists)
      Button("Verify backups") { verifier.verify() }.disabled(verifier.running)
        .help(
          "Checks that each backup in the folder could be restored, the way a restore checks it, on a temporary copy. Your portfolio and the backups aren't changed."
        )
      if verifier.running {
        ProgressView().controlSize(.small)
        Text("Verifying backups…").font(Studio.detail).foregroundStyle(Studio.muted)
      }
    }.padding(.top, 10)
  }

  /// What the check came to. A backup the list doesn't have yet is named with its error.
  @ViewBuilder private var result: some View {
    if let error = verifier.error { LedgerNote(error, tint: Studio.loss) }
    if let result = verifier.result {
      let when = BridgeDate.parse(result.checkedAt).map { BridgeDate.relative($0) } ?? result.checkedAt
      let listed = Set((storage?.backups ?? []).map(\.name))
      Text(verbatim: result.summary + " " + String(localized: "Checked \(when)."))
        .foregroundStyle(result.ok ? Studio.text : Studio.loss).textSelection(.enabled).padding(.top, 10)
      ForEach(result.backups.filter { !$0.ok && !listed.contains($0.name) }) { item in
        LedgerNote([item.name, item.error].compactMap { $0 }.joined(separator: ": "), tint: Studio.loss)
      }
    }
  }
}
