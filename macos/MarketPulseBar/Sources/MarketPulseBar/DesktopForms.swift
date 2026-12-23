import SwiftUI

/// Target percentages per asset class (`marketpulse allocation --target`). Saving replaces them all.
struct TargetsSheet: View {
  @StateObject private var draft = TargetsSheetDraft()
  @ObservedObject var model: StatusModel
  @Environment(\.dismiss) private var dismiss
  private var entry: TargetsEntry { TargetsEntry(weights: draft.weights) }
  private func now(_ key: String) -> String {
    let weight = model.desktop?.allocation.first(where: { $0.key == key })?.weight ?? 0
    return String(localized: "Now \((weight / 100).formatted(.percent.precision(.fractionLength(1))))")
  }
  private func binding(_ key: String) -> Binding<String> {
    Binding(get: { draft.weights[key] ?? "" }, set: { draft.weights[key] = $0 })
  }
  var body: some View {
    SheetLayout(
      title: String(localized: "Allocation targets"),
      subtitle: String(
        localized: "The share of your portfolio you want in each asset class. Leave a class blank for none."),
      model: model
    ) {
      Form {
        ForEach(AssetClassOption.all) { option in
          LabeledContent {
            TextField("Target for \(option.localizedLabel) (%)", text: binding(option.key), prompt: Text("None"))
              .labelsHidden().multilineTextAlignment(.trailing).frame(width: 90)
          } label: {
            Text(option.localizedLabel)
            Text(model.status?.privacy == true ? "" : now(option.key))
          }
        }
        LabeledContent("Total", value: (entry.total() / 100).formatted(.percent.precision(.fractionLength(0...2))))
        if !entry.isValid() {
          Text("Each target is a percentage from 0 to 100, and together they can't pass 100%.")
            .font(Studio.caption).foregroundStyle(Studio.caution).fixedSize(horizontal: false, vertical: true)
        }
      }.ledgerForm().disabled(model.saving).frame(maxHeight: 460)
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
}

private final class TargetsSheetDraft: ObservableObject {
  var loaded = false
  @Published var weights: [String: String] = [:]
}
