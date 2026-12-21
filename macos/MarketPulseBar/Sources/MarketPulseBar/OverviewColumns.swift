import SwiftUI

/// Panels in rows of equal columns, as many to a row as fit at `minWidth` each: side by side in a
/// wide window, stacked in a narrow one. When the panels don't fill the rows evenly, the first
/// row takes fewer, wider ones, so three cards in two columns are one above two. Each panel keeps
/// its own height, and a row's panels line up at the top.
struct OverviewColumns: Layout {
  var minWidth: CGFloat
  var spacing: CGFloat = 20

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = offered(proposal, count: subviews.count)
    var height: CGFloat = 0
    var index = 0
    for (row, count) in rows(subviews.count, width: width).enumerated() {
      let column = columnWidth(count, in: width)
      let heights = subviews[index..<index + count].map { $0.sizeThatFits(.init(width: column, height: nil)).height }
      height += (heights.max() ?? 0) + (row > 0 ? spacing : 0)
      index += count
    }
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    var index = 0
    for count in rows(subviews.count, width: bounds.width) {
      let column = columnWidth(count, in: bounds.width)
      let row = subviews[index..<index + count]
      var tallest: CGFloat = 0
      for (offset, subview) in row.enumerated() {
        let size = ProposedViewSize(width: column, height: nil)
        tallest = max(tallest, subview.sizeThatFits(size).height)
        let x = bounds.minX + CGFloat(offset) * (column + spacing)
        subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: size)
      }
      y += tallest + spacing
      index += count
    }
  }

  /// The width offered, or for an ideal size, every panel side by side at `minWidth`.
  private func offered(_ proposal: ProposedViewSize, count: Int) -> CGFloat {
    if let width = proposal.width, width.isFinite { return width }
    return minWidth * CGFloat(count) + spacing * CGFloat(max(0, count - 1))
  }

  /// How many panels each row holds, first row first.
  private func rows(_ count: Int, width: CGFloat) -> [Int] {
    guard count > 0 else { return [] }
    let fit = Int(max(0, (width + spacing) / (minWidth + spacing)))
    let columns = min(count, max(1, fit))
    let rowCount = (count + columns - 1) / columns
    return [count - columns * (rowCount - 1)] + Array(repeating: columns, count: rowCount - 1)
  }

  private func columnWidth(_ count: Int, in width: CGFloat) -> CGFloat {
    max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
  }
}
