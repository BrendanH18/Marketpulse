import SwiftUI

/// The small box a chart shows for the point under the pointer: which day or month it is, its
/// amount, and an optional note such as "Month to date". It repeats what VoiceOver already reads
/// from the chart's marks, so VoiceOver skips it.
struct ChartCallout: View {
  let title: String
  let value: String
  var note: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).font(.system(size: 10)).foregroundStyle(Studio.muted)
      Text(value).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Studio.text)
      if let note {
        Text(note).font(.system(size: 10)).foregroundStyle(Studio.muted)
      }
    }
    .fixedSize()
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(Studio.panel, in: RoundedRectangle(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Studio.line))
    .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
    .accessibilityHidden(true)
  }
}

/// Dates in chart text, such as "Mar 4, 2026". Chart days are noon UTC (`Format.noon`), so they're
/// read in UTC, as `Spoken.day` does: noon UTC is already the next day in UTC+12 and later.
enum ChartDay {
  private static let style = Date.FormatStyle(
    date: .abbreviated, time: .omitted, timeZone: TimeZone(secondsFromGMT: 0) ?? .current)

  static func short(_ date: Date) -> String { date.formatted(style) }
}

/// Places a callout centred on `x` at the top of `area`, moved sideways as far as it takes to stay
/// inside `area`, so it never runs off either end of the chart. When that would cover the point
/// it describes (at `y`), it goes to the bottom of `area` instead. All are in the coordinates of
/// the space this layout fills (a chart overlay's `GeometryReader`).
struct ChartCalloutPlacement: Layout {
  let x: CGFloat
  let y: CGFloat
  let area: CGRect

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      let left = max(area.minX, min(x - size.width / 2, area.maxX - size.width))
      let top = area.minY + 4
      let pointClear = y > top + size.height + 8
      let origin = CGPoint(x: left, y: pointClear ? top : max(top, area.maxY - size.height - 4))
      subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
    }
  }
}
