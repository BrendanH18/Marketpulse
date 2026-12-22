import Foundation
import SwiftUI

// The Automation workspace's run history and backup check (issue #266). `AutomationWorkspace`
// in AutomationWorkspace.swift puts each in a section.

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

/// The newest automation runs, each with what started it and what it did.
struct AutomationHistoryList: View {
  let history: AutomationHistory?
  @ObservedObject var draft: AutomationDraft
  private static let collapsedCount = 5

  var body: some View {
    let runs = history?.runs ?? []
    if history == nil {
      EmptyLine(String(localized: "Run history appears here after the next refresh."))
    } else if runs.isEmpty {
      EmptyLine(
        String(
          localized: "No automation runs yet. Each refresh, and each marketpulse automation run, is listed here."))
    }
    ForEach(draft.showsAllRuns ? runs : Array(runs.prefix(Self.collapsedCount))) { row($0) }
    if runs.count > Self.collapsedCount {
      Button(draft.showsAllRuns ? String(localized: "Show fewer") : String(localized: "Show all \(runs.count)")) {
        draft.showsAllRuns.toggle()
      }.padding(.top, 8)
    }
    if let summary = history?.summary, summary.runs > 0 {
      LedgerNote(totals(summary), tint: summary.failed > 0 ? Studio.caution : Studio.muted)
    }
  }

  private func totals(_ summary: AutomationSummary) -> String {
    var parts = [String(localized: "\(summary.succeeded) succeeded, \(summary.failed) failed")]
    if summary.runs == 1 {
      parts.insert(String(localized: "1 run kept"), at: 0)
    } else {
      parts.insert(String(localized: "\(summary.runs) runs kept"), at: 0)
    }
    if let failure = summary.lastFailureDate {
      parts.append(String(localized: "Last failure \(BridgeDate.relative(failure))"))
    }
    return parts.joined(separator: " · ")
  }

  private func row(_ run: AutomationRunRow) -> some View {
    LedgerLine {
      Image(systemName: run.failed ? "exclamationmark.triangle.fill" : "checkmark.circle")
        .foregroundStyle(run.failed ? Studio.loss : Studio.muted).frame(width: 20).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        LedgerLabel(run.when, detail: run.detail)
        ForEach(run.errors, id: \.self) {
          Text($0).font(Studio.detail).foregroundStyle(Studio.loss).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
      // The word, not just the colour, carries the outcome.
      Text(run.outcomeLabel).font(Studio.detail).foregroundStyle(run.failed ? Studio.loss : Studio.muted)
    }
    .accessibilityElement(children: .combine)
  }
}

/// Verify Backups: checks every backup in the folder and lists the result for each.
struct BackupVerificationPanel: View {
  @ObservedObject var model: StatusModel
  @ObservedObject var verifier: BackupVerifier

  var body: some View {
    LedgerLine {
      LedgerLabel(
        model.demo ? String(localized: "The demo has no backups to verify.") : String(localized: "Verify every backup"),
        detail: String(
          localized:
            "Checks that each backup in the folder could be restored, the way a restore checks it, on a temporary copy. Your portfolio and the backups aren't changed."
        ))
      Spacer(minLength: 0)
      if verifier.running {
        ProgressView().controlSize(.small)
        Text("Verifying backups…").font(Studio.detail).foregroundStyle(Studio.muted)
      }
      Button("Verify backups") { verifier.verify() }.disabled(model.demo || verifier.running)
    }
    if let error = verifier.error { LedgerNote(error, tint: Studio.loss) }
    if let result = verifier.result, !model.demo {
      overall(result)
      ForEach(result.backups) { row($0) }
    }
  }

  private func checked(_ result: BackupVerification) -> String {
    BridgeDate.parse(result.checkedAt).map { BridgeDate.relative($0) } ?? result.checkedAt
  }

  private func overall(_ result: BackupVerification) -> some View {
    LedgerLine {
      Image(systemName: result.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
        .foregroundStyle(result.ok ? Studio.muted : Studio.loss).frame(width: 20).accessibilityHidden(true)
      LedgerLabel(result.summary, detail: String(localized: "Checked \(checked(result))"))
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
  }

  private func row(_ item: BackupVerification.Item) -> some View {
    LedgerLine {
      Image(systemName: item.ok ? "checkmark.circle" : "xmark.octagon")
        .foregroundStyle(item.ok ? Studio.muted : Studio.loss).frame(width: 20).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        // Copies taken in the same minute share a time and reason; the file name tells them apart.
        LedgerLabel(item.backup.when, detail: "\(item.backup.reasonLabel) · \(item.name)")
        if let error = item.error {
          Text(error).font(Studio.detail).foregroundStyle(Studio.loss).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
      // The word, not just the colour, carries the result.
      Text(item.ok ? String(localized: "Can be restored") : String(localized: "Can't be restored"))
        .font(Studio.detail).foregroundStyle(item.ok ? Studio.muted : Studio.loss)
    }
    .accessibilityElement(children: .combine)
  }
}
