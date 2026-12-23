import SwiftUI

/// Target percentages per asset class (`marketpulse allocation --target`). Saving replaces them all.
struct TargetsSheet: View {
  private enum Column { case name, now, target }
  @StateObject private var draft = TargetsSheetDraft()
  @ObservedObject var model: StatusModel
  @Environment(\.dismiss) private var dismiss
  private var entry: TargetsEntry { TargetsEntry(weights: draft.weights) }

  var body: some View {
    let entry = entry
    let total = entry.total()
    SheetLayout(
      title: String(localized: "Allocation targets"),
      subtitle: String(
        localized: "The share of your portfolio you want in each asset class. Leave a class blank for none."),
      model: model
    ) {
      VStack(alignment: .leading, spacing: 0) {
        ClassBar(parts: AssetClassOption.all.map { .init(id: $0.key, share: entry.percent($0.key) ?? 0) })
          .padding(.bottom, 14)
        rows(total: total)
        message(total: total, valid: entry.isValid())
      }.disabled(model.saving)
        .onAppear {
          guard !draft.loaded else { return }
          draft.loaded = true
          for target in model.desktop?.targets ?? [] {
            draft.weights[target.bucket] = NumberInput.editable(target.weight)
          }
        }
      HStack {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.saving)
        Button("Clear all") { draft.weights = [:] }.disabled(model.saving || draft.weights.values.allSatisfy(\.isEmpty))
        Spacer()
        if model.saving { ProgressView().controlSize(.small) }
        Button("Save targets") {
          let success = String(localized: "Allocation targets saved")
          Task { if await model.perform(entry.arguments(), success: success) { dismiss() } }
        }.prominentButton().keyboardShortcut(.defaultAction)
          .disabled(!model.canEdit || !entry.isValid())
      }
    }
  }

  @ViewBuilder private func rows(total: Double) -> some View {
    let now = Dictionary((model.desktop?.allocation ?? []).map { ($0.key, $0.weight) }) { first, _ in first }
    let columns = LedgerColumns<Column>(
      [.text(.name, String(localized: "Asset class"))]
        + (model.status?.privacy == true ? [] : [.figure(.now, String(localized: "Now"), width: 64)])
        + [.figure(.target, String(localized: "Target"), width: 100)])
    LedgerHeader(columns)
    ForEach(AssetClassOption.all) { option in
      LedgerRow(columns, combined: false, padding: 3) { column in
        switch column {
        case .name: ClassCell(key: option.key, name: option.localizedLabel)
        case .now: LedgerCell(shownPercent(now[option.key] ?? 0), tint: Studio.muted)
        case .target:
          HStack(spacing: 5) {
            TextField("Target for \(option.localizedLabel) (%)", text: binding(option.key), prompt: Text("None"))
              .labelsHidden().accessibilityLabel("Target for \(option.localizedLabel) (%)")
              .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit()
            Text(verbatim: "%").foregroundStyle(Studio.muted).accessibilityHidden(true)
          }.font(Studio.body)
        }
      }
    }
    LedgerTotalRow(columns) { column in
      switch column {
      case .name: LedgerCell(String(localized: "Total"))
      case .now: LedgerCell(now.isEmpty ? "" : shownPercent(now.values.reduce(0, +)))
      case .target: LedgerCell(percent(total), tint: total > 100.0001 ? Studio.caution : Studio.text)
      }
    }
  }

  /// What's wrong with the targets, or what they leave out. Its room is kept, so the sheet stays the same size.
  private func message(total: Double, valid: Bool) -> some View {
    ZStack(alignment: .topLeading) {
      Color.clear
      if !valid {
        Text("Each target is a percentage from 0 to 100, and together they can't pass 100%.")
          .foregroundStyle(Studio.caution)
      } else if total > 0 && total < 99.995 {
        Text("The other \(percent(100 - total)) of your portfolio has no target.").foregroundStyle(Studio.muted)
      }
    }
    .font(Studio.note).frame(height: 28).padding(.top, 10)
  }

  private func percent(_ value: Double) -> String {
    (value / 100).formatted(.percent.precision(.fractionLength(0...2)))
  }

  private func binding(_ key: String) -> Binding<String> {
    Binding(get: { draft.weights[key] ?? "" }, set: { draft.weights[key] = $0 })
  }
}

private final class TargetsSheetDraft: ObservableObject {
  var loaded = false
  @Published var weights: [String: String] = [:]
}
