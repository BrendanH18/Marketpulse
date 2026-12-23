import SwiftUI

/// Imports a broker's CSV in three steps: the file and how to read it, what it would add, and the import. The
/// preview runs the real import on a copy of the ledger, so what it says is what happens.
struct ImportSheet: View {
  @ObservedObject var model: StatusModel
  @StateObject private var draft = ImportSheetDraft()

  var body: some View {
    SheetLayout(title: String(localized: "Import a CSV"), model: model) {
      FormGroup { file }.disabled(model.saving)
      if let preview = model.importPreview {
        result(preview)
      } else if model.saving || !draft.read {
        ProgressView("Reading the file…").controlSize(.small)
      } else {
        Button("Preview again") { Task { await model.previewImport() } }.keyboardShortcut(.defaultAction)
      }
    } buttons: {
      let added = model.importPreview?.added ?? 0
      FormButtons(
        added == 0
          ? String(localized: "Import")
          : added == 1
            ? String(localized: "Import 1 transaction") : String(localized: "Import \(added) transactions"),
        model: model, returns: model.importPreview != nil, enabled: added > 0
      ) {
        Task { await model.commitImport() }
      }
    }
    // It's read again when what it's read with changes.
    .task(id: [model.importURL?.path ?? "", model.importProfile, model.importAccount]) {
      await model.previewImport()
      draft.read = true
    }
  }

  private var privacy: Bool { model.status?.privacy ?? false }

  // MARK: The file

  @ViewBuilder private var file: some View {
    FormRow(String(localized: "File")) {
      Text(verbatim: model.importName).lineLimit(1).truncationMode(.middle).help(model.importName)
      Button("Choose another…") { model.chooseImport() }.linkButton().disabled(!model.canEdit)
    }
    FormRow(String(localized: "Broker format"), note: detected.map(FormNote.help)) {
      Picker("Broker format", selection: $model.importProfile) {
        ForEach(ImportProfile.all) { Text(verbatim: $0.label).tag($0.id) }
      }.labelsHidden()
    }
    FormRow(
      String(localized: "Default account"), about: String(localized: "Where lines that don't name an account go")
    ) {
      Picker("Default account", selection: $model.importAccount) {
        Text("Use accounts named in the CSV").tag("")
        ForEach(model.desktop?.accounts ?? []) { Text(verbatim: $0.name).tag(String($0.id)) }
      }.labelsHidden()
    }
  }

  private var detected: String? {
    guard let label = model.importPreview?.localizedProfileLabel, model.importProfile == "auto" else { return nil }
    return String(localized: "Detected format: \(label)")
  }

  // MARK: What it adds

  @ViewBuilder private func result(_ preview: ImportPreview) -> some View {
    LedgerFigure(title: String(localized: "New transactions"), value: preview.added.formatted()) {
      Text(verbatim: leftOut(preview)).foregroundStyle(Studio.muted)
      if !preview.accountsCreated.isEmpty {
        Text("New accounts: \(preview.accountsCreated.formatted(.list(type: .and)))").foregroundStyle(Studio.muted)
      }
    }
    if !preview.skipped.isEmpty { skipped(preview) }
    if let duplicates = preview.duplicateRows, !duplicates.isEmpty { repeated(duplicates) }
    if preview.added > 0 {
      FormMessage(String(localized: "A backup is taken first. What's already in your ledger doesn't change."))
    }
  }

  /// "2 lines were skipped, and 3 are already in your ledger."
  private func leftOut(_ preview: ImportPreview) -> String {
    let (skipped, duplicates) = (preview.skipped.count, preview.duplicates)
    if skipped == 0 && duplicates == 0 { return String(localized: "Every line can be imported.") }
    let left =
      skipped == 0
      ? nil
      : skipped == 1 ? String(localized: "1 line can't be read.") : String(localized: "\(skipped) lines can't be read.")
    let known =
      duplicates == 0
      ? nil
      : duplicates == 1
        ? String(localized: "1 is already in your ledger.")
        : String(localized: "\(duplicates) are already in your ledger.")
    return [known, left].compactMap { $0 }.joined(separator: " ")
  }

  private enum Column { case line, reason, value }

  /// Each skipped line with why, and what the file has there, so that it can be put right.
  private func skipped(_ preview: ImportPreview) -> some View {
    let columns = LedgerColumns<Column>([
      .text(.line, String(localized: "Line"), width: 44), .text(.reason, String(localized: "Reason")),
      .text(.value, String(localized: "In the file"), width: 130),
    ])
    // An older engine sends the reason alone, in one sentence.
    let issues = preview.issues ?? []
    return LedgerSection(String(localized: "Skipped lines")) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          LedgerHeader(columns).padding(.top, 8)
          if issues.isEmpty {
            ForEach(preview.skipped) { issue in row(columns, issue.line, issue.reason, nil) }
          } else {
            ForEach(issues) { issue in row(columns, issue.line, reason(issue), inFile(issue)) }
          }
        }
      }.frame(maxHeight: 200).scrollBounceBehavior(.basedOnSize)
    } trailing: {
      Text("They stay out of your ledger")
    }
  }

  private func row(_ columns: LedgerColumns<Column>, _ line: Int, _ reason: String, _ value: String?) -> some View {
    LedgerRow(columns) { column in
      switch column {
      case .line: LedgerCell(line.formatted(.number.grouping(.never)), spoken: String(localized: "Line \(line)"))
      case .reason:
        // The engine ends some of its reasons with a period and not others.
        Text(verbatim: reason.startingALine + (reason.hasSuffix(".") ? "" : ".")).fixedSize(
          horizontal: false, vertical: true
        ).textSelection(.enabled)
      case .value: LedgerCell(value ?? "—", tint: Studio.muted).help(value ?? "")
      }
    }
  }

  /// Privacy mode hides how many a sale of more than is held was for.
  private func reason(_ issue: ImportRowIssue) -> String {
    privacy && issue.args?["held"] != nil
      ? String(localized: "More than the account held then.") : issue.localizedReason
  }

  /// "Quantity: -5". The value comes from the file and may be an amount, so privacy mode hides it.
  private func inFile(_ issue: ImportRowIssue) -> String? {
    guard !issue.field.isEmpty else { return nil }
    let value = issue.value.isEmpty ? "—" : privacy ? Format.mask : issue.value
    return String(localized: "\(issue.localizedField): \(value)")
  }

  private func repeated(_ duplicates: [ImportDuplicate]) -> some View {
    DisclosureGroup(isExpanded: $draft.showsDuplicates) {
      VStack(alignment: .leading, spacing: 5) {
        ForEach(duplicates.prefix(20)) { row in
          Text(
            verbatim: privacy
              ? String(localized: "Line \(row.line)") : String(localized: "Line \(row.line): \(row.summary)"))
        }
        if duplicates.count > 20 { Text("…and \(duplicates.count - 20) more") }
      }
      .font(Studio.detail).foregroundStyle(Studio.muted).textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
    } label: {
      Text("Already in your ledger (\(duplicates.count))").font(Studio.body)
    }
  }
}

private final class ImportSheetDraft: ObservableObject {
  @Published var showsDuplicates = false
  /// It has been read once, whether that worked or not.
  @Published var read = false
}
