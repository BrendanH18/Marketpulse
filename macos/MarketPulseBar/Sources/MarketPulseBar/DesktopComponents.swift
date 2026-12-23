import SwiftUI

/// Redraws its content only when `key` changes. The model publishes far more often than the
/// portfolio does (a refresh starting and ending, a message), and redrawing every chart and table
/// for those is what makes a window feel heavy. Use it with `.equatable()`. A view inside that
/// observes the model itself still updates on its own.
struct Gate<Key: Equatable & Sendable, Content: View>: View, Equatable {
  let key: Key
  @ViewBuilder let content: () -> Content

  var body: some View { content() }

  nonisolated static func == (a: Self, b: Self) -> Bool { a.key == b.key }
}

private struct CanEditKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// The app can write to the ledger: not the demo, and nothing is being saved. Set outside the window's
  /// `Gate`, so a save greys out buttons without redrawing the workspace around them.
  var canEdit: Bool {
    get { self[CanEditKey.self] }
    set { self[CanEditKey.self] = newValue }
  }
}

private struct NeedsEditing: ViewModifier {
  @Environment(\.canEdit) private var canEdit
  func body(content: Content) -> some View { content.disabled(!canEdit) }
}

private struct NeedsEditingInMenu: ViewModifier {
  @ObservedObject var menu: MenuState
  func body(content: Content) -> some View { content.disabled(!menu.values.canEdit) }
}

extension View {
  /// Disables a control while the app can't write to the ledger. A workspace that read `canEdit` itself
  /// would redraw whole.
  func needsEditing() -> some View { modifier(NeedsEditing()) }
  /// The same for an item of a menu on a table's selection, which may not get the window's environment.
  func needsEditing(_ menu: MenuState) -> some View { modifier(NeedsEditingInMenu(menu: menu)) }
}

struct Surface<Content: View>: View {
  let title: String
  let trailing: String
  @ViewBuilder var content: Content
  init(_ title: String, trailing: String = "", @ViewBuilder content: () -> Content) {
    self.title = title
    self.trailing = trailing
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        // The title keeps its room in a narrow column; the caption shortens instead.
        Text(title).font(.system(size: 14, weight: .semibold)).layoutPriority(2)
        Spacer(minLength: 12)
        if !trailing.isEmpty {
          Text(trailing).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1).truncationMode(.tail)
            .layoutPriority(1).help(trailing)
        }
      }
      content
    }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
      .background(Studio.panel, in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(Studio.line))
      // A named group: without it, VoiceOver merges the combined rows inside into one element.
      .accessibilityElement(children: .contain).accessibilityLabel(title)
  }
}

struct Metric: View {
  let title: String
  let value: String
  let detail: String
  var color: Color = Studio.text
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title.localizedUppercase).font(.system(size: 9, weight: .medium)).tracking(1.3)
        .foregroundStyle(Studio.muted)
      // Scaled down rather than cut off when the column is narrow.
      Text(value).font(.system(size: 25, weight: .medium)).monospacedDigit().foregroundStyle(color)
        .lineLimit(1).minimumScaleFactor(0.5)
      Text(detail).font(.system(size: 10)).foregroundStyle(Studio.muted)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(20).background(
      Studio.panel, in: RoundedRectangle(cornerRadius: 10)
    )
    .accessibilityElement(children: .combine)
  }
}

private let ledgerDayParser = Date.ParseStrategy(
  format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .autoupdatingCurrent)

/// A ledger day ("2026-11-05") in the user's date format, or as sent when it doesn't parse.
func shownDay(_ raw: String) -> String {
  guard let date = try? Date(raw, strategy: ledgerDayParser) else { return raw }
  return date.formatted(date: .numeric, time: .omitted)
}
/// A percentage given out of 100 ("12.5"), in the user's format: "12.5%", "12,5 %".
func shownPercent(_ value: Double) -> String {
  (value / 100).formatted(.percent.precision(.fractionLength(1)))
}

func accountName(_ id: Int, _ payload: DesktopPayload) -> String {
  payload.accounts.first { $0.id == id }?.name ?? String(localized: "Account #\(id)")
}
/// "1 unit" or "20 units", with `shown` the formatted count; a masked count reads as plural.
func unitCount(_ value: Double, _ shown: String, privacy: Bool) -> String {
  if privacy { return String(localized: "\(Format.mask) units") }
  return value == 1 ? String(localized: "1 unit") : String(localized: "\(shown) units")
}
/// Signed from the account's point of view: + money in, − money out. Splits show their ratio,
/// and share-only entries (DRIP, transfers) carry no sign.
func activityAmount(_ t: DesktopTransaction, privacy: Bool) -> String {
  if t.type == "SPLIT" { return t.ratio > 0 ? "×\(t.ratio.formatted())" : "—" }
  // Without a market price a transfer has no value to show, only what moved.
  if t.type == "TRANSFER" && t.price == 0 {
    return unitCount(t.quantity, t.quantity.formatted(.number.precision(.fractionLength(0...4))), privacy: privacy)
  }
  return Format.money(t.signedValue, t.currency, privacy: privacy, sign: t.direction != 0)
}
func activityColor(_ t: DesktopTransaction) -> Color {
  t.direction == 0 ? Studio.muted : Studio.trend(t.signedValue)
}

struct AccountFilter: View {
  let accounts: [DesktopAccount]
  @Binding var selected: Int
  var body: some View {
    Picker("Account", selection: $selected) {
      Text("All accounts").tag(0)
      ForEach(accounts) { Text($0.name).tag($0.id) }
    }
    // As wide as before when there's room; narrower beside a search field in a 560-point column.
    .frame(minWidth: 160, idealWidth: 240, maxWidth: 240).layoutPriority(1)
  }
}

/// Two views on one line when both fit at their natural width, else the second under the first. Make the
/// first one fill the line to push the second to the end of it.
///
/// `ViewThatFits` builds every arrangement, and measures them all again whenever the window around them
/// redraws. With pickers in them that took most of a refresh.
struct SideBySide: Layout {
  var gap: CGFloat = 8
  var lineSpacing: CGFloat = 8

  /// The second one's width beside the first; nil when it goes under it.
  private func beside(_ width: CGFloat?, _ subviews: Subviews) -> CGFloat? {
    let natural = subviews.map { $0.sizeThatFits(.unspecified).width }
    return natural[0] + gap + natural[1] <= width ?? .infinity ? natural[1] : nil
  }

  /// The height offered goes to them too, as in `ShellBanner`: measured at no width for the window's smallest
  /// size, a text at its full height stands a letter to a line and pushes the window's content past its edges.
  private func sizes(_ offered: ProposedViewSize, _ subviews: Subviews) -> (CGSize, CGSize, oneLine: Bool) {
    let (width, height) = (offered.width, offered.height)
    if let second = beside(width, subviews) {
      let first = width.map { $0 - gap - second }
      return (
        subviews[0].sizeThatFits(ProposedViewSize(width: first, height: height)),
        subviews[1].sizeThatFits(ProposedViewSize(width: second, height: height)), true
      )
    }
    let first = subviews[0].sizeThatFits(offered)
    let left = height.map { max(0, $0 - first.height - lineSpacing) }
    return (first, subviews[1].sizeThatFits(ProposedViewSize(width: width, height: left)), false)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let (first, second, oneLine) = sizes(proposal, subviews)
    return oneLine
      ? CGSize(width: first.width + gap + second.width, height: max(first.height, second.height))
      : CGSize(width: max(first.width, second.width), height: first.height + lineSpacing + second.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (first, second, oneLine) = sizes(proposal, subviews)
    let anchor: UnitPoint = oneLine ? .leading : .topLeading
    let top = oneLine ? bounds.midY : bounds.minY
    let start = oneLine ? CGPoint(x: first.width + gap, y: 0) : CGPoint(x: 0, y: first.height + lineSpacing)
    subviews[0].place(at: CGPoint(x: bounds.minX, y: top), anchor: anchor, proposal: ProposedViewSize(first))
    subviews[1].place(
      at: CGPoint(x: bounds.minX + start.x, y: top + start.y), anchor: anchor, proposal: ProposedViewSize(second))
  }
}

struct NoFilterResults: View {
  let title: String
  @Binding var search: String
  @Binding var account: Int

  var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: "magnifyingglass")
    } description: {
      Text("Try another search or select a different account.")
    } actions: {
      Button("Clear filters") {
        search = ""
        account = 0
      }
    }
  }
}

/// A table cell's colour, dropped while its row is selected so the text takes the selection's
/// own (white on the accent colour) instead of green or red on blue.
struct RowTint: ViewModifier {
  @Environment(\.backgroundProminence) private var prominence
  let color: Color
  init(_ color: Color) { self.color = color }
  func body(content: Content) -> some View {
    if prominence == .increased { content } else { content.foregroundStyle(color) }
  }
}

struct RoomRemaining: View {
  let room: ContributionRoom
  let privacy: Bool

  var body: some View {
    if let remaining = room.remaining {
      Text(Format.money(remaining, "CAD", privacy: privacy))
        .foregroundStyle(privacy ? Studio.muted : Studio.trend(remaining))
        .monospacedDigit()
    } else {
      let details = privacy ? "" : (room.missingFx ?? []).map { "\($0.currency) · \($0.date)" }.joined(separator: "\n")
      VStack(alignment: .trailing, spacing: 2) {
        let missingTransferPrice = (room.missingTransferValues ?? 0) > 0
        if missingTransferPrice {
          Text("Enter the market price on in-kind transfers")
        }
        if !missingTransferPrice || room.missingFx?.isEmpty == false {
          Text("Historical exchange rates unavailable").help(details)
        }
      }
      .foregroundStyle(Studio.warn)
    }
  }
}
