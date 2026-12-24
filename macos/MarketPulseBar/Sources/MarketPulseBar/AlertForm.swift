import SwiftUI

struct AlertSheet: View {
  private enum Field { case threshold }
  @StateObject private var draft = AlertSheetDraft()
  @ObservedObject var model: StatusModel
  /// A symbol to start with (from the Watchlist, say), filled in once when the sheet opens.
  var symbol = ""
  /// An existing alert to change with `marketpulse alerts edit`, instead of adding a new one. Its symbol stays.
  var editing: DesktopAlert? = nil
  @Environment(\.dismiss) private var dismiss
  @FocusState private var symbolFocused: Bool
  @FocusState private var focus: Field?

  private var code: String { draft.symbol.trimmingCharacters(in: .whitespaces).uppercased() }
  private var percentage: Bool { draft.condition.contains("pct") }
  private var symbolProblem: String? { code.isEmpty ? String(localized: "Enter the symbol to watch.") : nil }
  private var thresholdProblem: String? {
    guard (NumberInput.parse(draft.threshold) ?? 0) <= 0 else { return nil }
    return percentage
      ? String(localized: "Enter a percentage greater than zero.")
      : String(localized: "Enter a price greater than zero.")
  }

  var body: some View {
    let known = KnownSymbol(code, in: model.desktop)
    SheetLayout(
      title: editing == nil ? String(localized: "New price alert") : String(localized: "Edit price alert"),
      model: model
    ) {
      FormGroup {
        if let editing {
          FormFact(String(localized: "Symbol"), editing.symbol)
        } else {
          FormRow(
            String(localized: "Symbol"),
            note: draft.attempted ? symbolProblem.map(FormNote.problem) ?? named(known) : named(known)
          ) {
            VStack(alignment: .leading, spacing: 5) {
              FormSymbolField(
                text: $draft.symbol, highlight: $draft.suggestion, focus: $symbolFocused, desktop: model.desktop,
                priced: true)
            }
          }
        }
        FormRow(String(localized: "Tell me when")) {
          Picker("Tell me when", selection: $draft.condition) {
            Text("The price is at or above").tag("above")
            Text("The price is at or below").tag("below")
            Text("It's up in a day by").tag("up_pct")
            Text("It's down in a day by").tag("down_pct")
          }.labelsHidden()
        }
        FormNumber(
          percentage
            ? String(localized: "Percentage")
            : known?.listing.map { "\(Format.quotedPrice) (\($0.currency))" } ?? Format.quotedPrice,
          text: $draft.threshold, focus: $focus, field: .threshold,
          problem: draft.attempted ? thresholdProblem : nil
        ) {
          if !percentage, let price = known?.listing?.price {
            Text("Now at \(Format.unitPrice(price))").foregroundStyle(Studio.muted)
              .help(
                known?.stale == true
                  ? String(localized: "The last price MarketPulse saved. It may be out of date.") : "")
          }
        }
        FormRow(String(localized: "Note")) {
          FormText(String(localized: "Note"), text: $draft.note, prompt: String(localized: "Optional"))
        }
      }.disabled(model.saving)
    } buttons: {
      FormButtons(
        editing == nil ? String(localized: "Create alert") : String(localized: "Save changes"), model: model,
        returns: draft.suggestion == nil, save: save
      )
      .help("Checked at each refresh, while MarketPulse or its scheduled run is active.")
    }
    .onAppear(perform: start)
  }

  private func named(_ known: KnownSymbol?) -> FormNote? {
    known.flatMap { $0.name.isEmpty ? nil : .help($0.name) }
  }

  private func start() {
    guard !draft.loaded else { return }
    draft.loaded = true
    draft.symbol = editing?.symbol ?? symbol
    if let editing {
      draft.condition = editing.condition
      draft.threshold = NumberInput.editable(editing.threshold)
      draft.note = editing.note
    }
    // Start where there's something to type: the threshold when the symbol came filled in.
    DispatchQueue.main.async {
      if code.isEmpty { symbolFocused = true } else { focus = .threshold }
    }
  }

  private func save() {
    guard symbolProblem == nil && thresholdProblem == nil else {
      draft.attempted = true
      announce(symbolProblem ?? thresholdProblem)
      if symbolProblem != nil { symbolFocused = true } else { focus = .threshold }
      return
    }
    let success = editing == nil ? String(localized: "Price alert created") : String(localized: "Alert updated")
    Task { if await model.perform(arguments, success: success) { dismiss() } }
  }

  private var arguments: [String] {
    let threshold = NumberInput.cli(draft.threshold)
    if let editing {
      return [
        "alerts", "edit", "--condition", draft.condition, "--threshold", threshold, "--note", draft.note, "--",
        String(editing.id),
      ]
    }
    return ["alerts", "add", "--note", draft.note, "--", code, draft.condition, threshold]
  }
}

private final class AlertSheetDraft: ObservableObject {
  /// Whether the symbol passed in has been filled in (only once, so typing isn't reset).
  var loaded = false
  /// The symbol of the suggestion chosen with the arrow keys, if any.
  @Published var suggestion: String?
  /// Create alert was tried with something missing: say what, beside each field.
  @Published var attempted = false
  @Published var symbol = ""
  @Published var condition = "above"
  @Published var threshold = ""
  @Published var note = ""
}
