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
      Text(title).font(Studio.caption).foregroundStyle(Studio.muted)
      Text(value).font(Studio.detail.weight(.medium)).monospacedDigit().foregroundStyle(Studio.text)
      if let note {
        Text(note).font(Studio.caption).foregroundStyle(Studio.muted)
      }
    }
    .fixedSize()
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(Studio.background, in: RoundedRectangle(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Studio.rule))
    .accessibilityHidden(true)
  }
}
