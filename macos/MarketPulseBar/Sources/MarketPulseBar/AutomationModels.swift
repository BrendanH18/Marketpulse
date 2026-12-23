import Foundation

/// Recent automation cycles (`automation_history` in the snapshot): the app's refreshes and
/// `marketpulse automation run`, newest first, with totals over every run the ledger keeps.
struct AutomationHistory: Decodable {
  let runs: [AutomationRunRow]
  let summary: AutomationSummary
}

/// One recorded cycle (`desktop.automation_run_row`).
struct AutomationRunRow: Decodable, Identifiable {
  let id: Int
  /// Local time, e.g. "2026-03-01T04:00:00".
  let ranAt: String
  /// The cycle itself failed (e.g. no backup); `errors` says why.
  let failed: Bool
  /// "app" or "runner"; nil for runs recorded before the engine reported it.
  let trigger: String?
  /// The daily backup this cycle took, if any.
  let backupTaken: String?
  /// Alerts it sent, as the engine describes them.
  let fired: [String]
  let errors: [String]
  /// Symbols or exchange rates it couldn't quote; not a failure.
  let quoteErrorCount: Int
  let staleCount: Int?

  var date: Date? { BridgeDate.parse(ranAt) }
  var when: String { date?.formatted(date: .abbreviated, time: .shortened) ?? ranAt }

  /// What started the run, in the user's language; nil when the engine didn't say.
  var triggerLabel: String? {
    switch trigger {
    case "app": return String(localized: "App refresh")
    case "runner": return String(localized: "Automation runner")
    default: return nil
    }
  }

  var outcomeLabel: String { failed ? String(localized: "Failed") : String(localized: "Succeeded") }

  /// "App refresh · Backup taken · 2 alerts triggered": what started the run, and what it did.
  var detail: String {
    // Of a plain refresh, what started it says enough.
    [triggerLabel, triggerLabel != nil && results.isEmpty ? nil : did].compactMap { $0 }.joined(separator: " · ")
  }

  /// "Backup taken · 2 alerts triggered": what the run did, or that it only refreshed.
  var did: String {
    if !results.isEmpty { return results.joined(separator: " · ") }
    // An older run records none of these; a failed one may have stopped before refreshing.
    return failed ? String(localized: "No details") : String(localized: "Prices refreshed")
  }

  private var results: [String] {
    var parts: [String] = []
    if backupTaken != nil { parts.append(String(localized: "Backup taken")) }
    switch fired.count {
    case 0: break
    case 1: parts.append(String(localized: "1 alert triggered"))
    default: parts.append(String(localized: "\(fired.count) alerts triggered"))
    }
    switch quoteErrorCount {
    case 0: break
    case 1: parts.append(String(localized: "1 quote unavailable"))
    default: parts.append(String(localized: "\(quoteErrorCount) quotes unavailable"))
    }
    return parts
  }
}

/// Totals over the kept runs, as `marketpulse automation history --summary --json` prints them.
struct AutomationSummary: Decodable {
  let runs: Int
  let failed: Int
  let succeeded: Int
  let quoteErrors: Int
  let alertsFired: Int
  let firstRun: String?
  let lastRun: String?
  let lastFailure: String?

  var lastFailureDate: Date? { lastFailure.flatMap(BridgeDate.parse) }
}

/// `marketpulse desktop verify-backups`: every backup in the folder, newest first, checked the
/// way a restore checks it, on a temporary copy. Neither the ledger nor a backup changes.
struct BackupVerification: Decodable {
  struct Item: Decodable, Identifiable {
    var id: String { name }
    let name: String
    /// daily, import, manual, pre-restore, or pre-vN, as in `BackupInfo`.
    let reason: String
    let takenAt: String?
    /// nil if the file couldn't be read.
    let size: Int?
    /// It can be restored.
    let ok: Bool
    /// Why it can't, in the engine's English.
    let error: String?

    var backup: BackupInfo { BackupInfo(name: name, reason: reason, takenAt: takenAt, size: size ?? 0) }
  }

  let version: Int
  /// Local time the check ran.
  let checkedAt: String
  let backupDir: String
  /// Every backup passed (true when there are none).
  let ok: Bool
  let backups: [Item]

  var failures: Int { backups.filter { !$0.ok }.count }

  /// The overall result, in the user's language.
  var summary: String {
    let count = backups.count
    if count == 0 { return String(localized: "There are no backups to verify yet.") }
    if count == 1 {
      if failures == 0 { return String(localized: "The backup can be restored.") }
      return String(localized: "The backup can't be restored.")
    }
    if failures == 0 { return String(localized: "All \(count) backups can be restored.") }
    // A separate key for one failure, so French can say "1 sauvegarde … ne peut pas".
    if failures == 1 { return String(localized: "1 of \(count) backups can't be restored.") }
    return String(localized: "\(failures) of \(count) backups can't be restored.")
  }
}
