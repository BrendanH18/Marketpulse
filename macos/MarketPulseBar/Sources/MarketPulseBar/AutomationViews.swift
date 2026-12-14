import Foundation
import SwiftUI

// The Automation workspace's run history and backup check (issue #266). `AutomationWorkspace`
// in AutomationWorkspace.swift puts each in a `Surface`.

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
  @ObservedObject var model: StatusModel
  @StateObject private var draft = AutomationHistoryDraft()
  private static let collapsedCount = 5

  var body: some View {
    let history = model.desktop?.automationHistory
    let runs = history?.runs ?? []
    VStack(alignment: .leading, spacing: 14) {
      if let summary = history?.summary, summary.runs > 0 {
        Text(totals(summary)).font(.system(size: 11))
          .foregroundStyle(summary.failed > 0 ? Studio.warn : Studio.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      if history == nil {
        Text("Run history appears here after the next refresh.").foregroundStyle(Studio.muted)
      } else if runs.isEmpty {
        Text("No automation runs yet. Each refresh, and each marketpulse automation run, is listed here.")
          .foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
      }
      ForEach(draft.showAll ? runs : Array(runs.prefix(Self.collapsedCount))) { row($0) }
      if runs.count > Self.collapsedCount {
        Button(draft.showAll ? String(localized: "Show fewer") : String(localized: "Show all \(runs.count)")) {
          draft.showAll.toggle()
        }
      }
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
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: run.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .foregroundStyle(run.failed ? Studio.red : Studio.mint).frame(width: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(run.when).font(.system(size: 13, weight: .medium))
        Text(run.detail).font(.system(size: 11)).foregroundStyle(Studio.muted)
          .fixedSize(horizontal: false, vertical: true)
        ForEach(run.errors, id: \.self) {
          Text($0).font(.system(size: 11)).foregroundStyle(Studio.red).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer()
      // The word, not just the colour, carries the outcome.
      Text(run.outcomeLabel).font(.system(size: 11, weight: .medium))
        .foregroundStyle(run.failed ? Studio.red : Studio.mint)
    }
    .accessibilityElement(children: .combine)
  }
}

private final class AutomationHistoryDraft: ObservableObject {
  @Published var showAll = false
}

/// Verify Backups: checks every backup in the folder and lists the result for each.
struct BackupVerificationPanel: View {
  @ObservedObject var model: StatusModel
  @ObservedObject var verifier: BackupVerifier

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(
        "Checks that each backup in the folder could be restored, the way a restore checks it, on a temporary copy. Your portfolio and the backups aren't changed."
      ).font(.system(size: 11)).foregroundStyle(Studio.muted).fixedSize(horizontal: false, vertical: true)
      if model.demo {
        Text("The demo has no backups to verify.").foregroundStyle(Studio.muted)
      }
      HStack(spacing: 10) {
        Button("Verify backups") { verifier.verify() }.disabled(model.demo || verifier.running)
        if verifier.running {
          ProgressView().controlSize(.small)
          Text("Verifying backups…").font(.system(size: 11)).foregroundStyle(Studio.muted)
        }
      }
      if let error = verifier.error {
        Text(error).font(.system(size: 11)).foregroundStyle(Studio.red).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let result = verifier.result, !model.demo {
        overall(result)
        ForEach(result.backups) { row($0) }
      }
    }
  }

  private func checked(_ result: BackupVerification) -> String {
    BridgeDate.parse(result.checkedAt).map { BridgeDate.relative($0) } ?? result.checkedAt
  }

  private func overall(_ result: BackupVerification) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: result.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
        .foregroundStyle(result.ok ? Studio.mint : Studio.red).frame(width: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(result.summary).font(.system(size: 13, weight: .medium))
        Text("Checked \(checked(result))").font(.system(size: 11)).foregroundStyle(Studio.muted)
      }
      Spacer()
    }
    .accessibilityElement(children: .combine)
  }

  private func row(_ item: BackupVerification.Item) -> some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: item.ok ? "checkmark.circle" : "xmark.octagon")
        .foregroundStyle(item.ok ? Studio.mint : Studio.red).frame(width: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(item.backup.when).font(.system(size: 13, weight: .medium))
        Text(item.backup.reasonLabel).font(.system(size: 11)).foregroundStyle(Studio.muted)
        // Copies taken in the same minute share a time and reason; the file name tells them apart.
        Text(item.name).font(.system(size: 11)).foregroundStyle(Studio.muted).textSelection(.enabled)
        if let error = item.error {
          Text(error).font(.system(size: 11)).foregroundStyle(Studio.red).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer()
      // The word, not just the colour, carries the result.
      Text(item.ok ? String(localized: "Can be restored") : String(localized: "Can't be restored"))
        .font(.system(size: 11, weight: .medium)).foregroundStyle(item.ok ? Studio.mint : Studio.red)
    }
    .accessibilityElement(children: .combine)
  }
}
