import SwiftUI

/// Compares a backup with the portfolio before it takes its place. `scripts/smoke_restore_app.py` drives it by
/// its buttons' names.
struct RestoreBackupSheet: View {
  private enum Column { case what, current, backup }
  @ObservedObject var model: StatusModel
  let backup: BackupInfo
  let path: String
  @Environment(\.dismiss) private var dismiss
  @StateObject private var draft = RestoreBackupSheetDraft()

  var body: some View {
    SheetLayout(
      title: String(localized: "Restore the backup from \(backup.when)?"),
      subtitle: String(
        localized:
          "Your portfolio will be replaced with this backup (\(backup.reasonLabel.localizedLowercase)). Anything recorded after \(backup.when) will no longer appear. Your current portfolio is saved as a new backup first, so you can undo this."
      ),
      model: model
    ) {
      switch draft.state {
      case .checking:
        ProgressView("Checking the backup…").controlSize(.small).task {
          do {
            let preview = try await model.previewRestore(from: path)
            try Task.checkCancellation()
            draft.state = .ready(preview)
          } catch {
            guard !Task.isCancelled else { return }
            draft.state = .failed(error.localizedDescription)
            announce(error.localizedDescription)
          }
        }
      case .ready(let preview):
        comparison(preview)
      case .failed(let error):
        FormMessage(error, tint: Studio.loss)
        Button("Preview again") { draft.state = .checking }
      }
    } buttons: {
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        if model.saving { ProgressView().controlSize(.small) }
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.saving)
        // Return doesn't press it: it replaces everything.
        let enabled = draft.canRestore && model.canEdit
        Button(role: .destructive, action: restore) {
          // The system leaves a destructive button as plain as Cancel.
          Text("Restore").foregroundStyle(enabled ? AnyShapeStyle(Studio.loss) : AnyShapeStyle(.primary))
        }.disabled(!enabled)
      }
    }
  }

  private func restore() {
    guard case .ready(let preview) = draft.state else { return }
    Task {
      if await model.restoreBackup(backup, from: path, fingerprint: preview.fingerprint) {
        dismiss()
      } else {
        draft.state = .failed(model.operationError ?? String(localized: "Couldn't read the restore preview."))
        model.operationError = nil
      }
    }
  }

  private func comparison(_ preview: RestorePreview) -> some View {
    let columns = LedgerColumns<Column>([
      .text(.what, ""), .figure(.current, String(localized: "Current portfolio"), width: 120),
      .figure(.backup, String(localized: "Backup"), width: 120),
    ])
    let (now, then) = (preview.current, preview.backup)
    let rows = [
      (String(localized: "Accounts"), now.accounts.formatted(), then.accounts.formatted()),
      (String(localized: "Transactions"), now.transactions.formatted(), then.transactions.formatted()),
      (String(localized: "Latest transaction date"), shownDate(now.latestDate), shownDate(then.latestDate)),
    ]
    return VStack(alignment: .leading, spacing: 0) {
      LedgerHeader(columns)
      ForEach(rows, id: \.0) { name, current, backup in
        LedgerRow(columns) { column in
          switch column {
          case .what: LedgerCell(name)
          case .current: LedgerCell(current)
          case .backup: LedgerCell(backup)
          }
        }
      }
    }
  }

  private func shownDate(_ raw: String?) -> String {
    raw.map { shownDay($0) } ?? String(localized: "None")
  }
}

private final class RestoreBackupSheetDraft: ObservableObject {
  enum State {
    case checking
    case ready(RestorePreview)
    case failed(String)
  }

  @Published var state = State.checking

  var canRestore: Bool {
    if case .ready = state { return true }
    return false
  }
}
