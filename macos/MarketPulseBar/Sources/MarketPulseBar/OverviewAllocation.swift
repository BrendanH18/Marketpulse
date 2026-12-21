import Charts
import SwiftUI

/// The Overview's allocation donut and its legend. Pointing at a slice or at its row in the legend
/// brings that asset class forward, dims the others, and shows its weight and name in the middle.
struct OverviewAllocation: View {
  @StateObject private var draft = OverviewAllocationDraft()
  let allocation: [AllocationBucket]
  let positions: Int

  var body: some View {
    // A class's colour follows its place in the whole list, whether or not the chart draws it.
    let slices = allocation.enumerated().map { i, bucket in
      AllocationSlice(bucket: bucket, color: Studio.colors[i % Studio.colors.count])
    }
    let drawn = slices.filter { $0.bucket.value > 0 }
    let focus = draft.focus.flatMap { key in slices.first { $0.id == key } }
    HStack(spacing: 20) {
      Chart(drawn) { slice in
        SectorMark(angle: .value("Value", slice.bucket.value), innerRadius: .ratio(0.74), angularInset: 3)
          .foregroundStyle(slice.color)
          .opacity(focus == nil || focus?.id == slice.id ? 1 : 0.3)
          .accessibilityLabel(slice.bucket.localizedLabel)
          .accessibilityValue(shownPercent(slice.bucket.weight))
      }
      .chartAngleSelection(value: draft.selection(in: drawn))
      .frame(width: 150, height: 150)
      .accessibilityLabel("Allocation chart, \(positions) positions")
      .chartBackground { _ in centre(focus) }
      VStack(spacing: 13) {
        ForEach(slices) { slice in
          HStack {
            Circle().fill(slice.color).frame(width: 6, height: 6)
            Text(slice.bucket.localizedLabel).font(.system(size: 11))
            Spacer()
            Text(shownPercent(slice.bucket.weight)).font(.system(size: 11))
              .monospacedDigit().foregroundStyle(Studio.muted)
          }
          .opacity(focus == nil || focus?.id == slice.id ? 1 : 0.45)
          .contentShape(Rectangle())
          .onHover { inside in draft.hover(slice.id, inside: inside) }
          .accessibilityElement(children: .combine)
        }
      }
    }.padding(.vertical, 10)
  }

  /// The middle of the donut: the class in focus, or how many positions there are.
  @ViewBuilder private func centre(_ focus: AllocationSlice?) -> some View {
    if let focus {
      VStack(spacing: 3) {
        Text(shownPercent(focus.bucket.weight)).font(.system(size: 20, weight: .medium)).monospacedDigit()
        Text(focus.bucket.localizedLabel).font(.system(size: 10)).foregroundStyle(Studio.muted)
          .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: 84)
      }
    } else {
      VStack(spacing: 4) {
        Text("\(positions)").font(.system(size: 24, weight: .medium))
        Text("positions").font(.system(size: 10)).foregroundStyle(Studio.muted)
      }
    }
  }
}

private struct AllocationSlice: Identifiable {
  let bucket: AllocationBucket
  let color: Color
  var id: String { bucket.id }
}

private final class OverviewAllocationDraft: ObservableObject {
  /// The asset class in focus, by key.
  @Published private(set) var focus: String?
  /// Where the pointer is on the donut, as the chart reports it: a running total of the values.
  private var angle: Double?

  func selection(in drawn: [AllocationSlice]) -> Binding<Double?> {
    Binding(
      get: { self.angle },
      set: { value in
        self.angle = value
        self.show(value.flatMap { Self.slice(at: $0, in: drawn) })
      })
  }

  /// A legend row the pointer entered or left. Leaving a row clears only its own focus, whatever
  /// order the rows report entering and leaving in.
  func hover(_ key: String, inside: Bool) {
    if inside {
      show(key)
    } else if focus == key {
      show(nil)
    }
  }

  private func show(_ key: String?) {
    if key != focus { focus = key }
  }

  /// The slice at `value` along the donut, which runs through the slices in order.
  private static func slice(at value: Double, in drawn: [AllocationSlice]) -> String? {
    var total = 0.0
    for slice in drawn {
      total += slice.bucket.value
      if value <= total { return slice.id }
    }
    return drawn.last?.id
  }
}
