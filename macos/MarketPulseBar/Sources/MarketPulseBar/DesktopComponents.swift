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

private struct NeedsEditingFromMenu: ViewModifier {
  @ObservedObject var menu: MenuState
  func body(content: Content) -> some View { content.disabled(!menu.values.canEdit) }
}

extension View {
  /// Disables a control while the app can't write to the ledger. A workspace that read `canEdit` itself
  /// would redraw whole.
  func needsEditing() -> some View { modifier(NeedsEditing()) }
  /// The same where the window's environment may not reach: the toolbar, and a menu on a table's selection.
  func needsEditing(_ menu: MenuState) -> some View { modifier(NeedsEditingFromMenu(menu: menu)) }
}

/// A workspace that scrolls: sections one under the other, inside the page's margins.
struct LedgerPage<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 36) { content }
        .font(Studio.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Studio.margin).padding(.top, 20).padding(.bottom, Studio.margin)
    }
  }
}

/// A signed amount or percentage, already formatted: ink when it's up, red when it's down, muted when it
/// isn't known. In a table, use `LedgerCell.change`.
struct ChangeText: View {
  let value: Double?
  let shown: String
  var privacy = false

  init(_ value: Double?, _ shown: String, privacy: Bool = false) {
    self.value = value
    self.shown = shown
    self.privacy = privacy
  }

  var body: some View {
    Text(verbatim: shown).monospacedDigit().ink(Studio.change(value, privacy: privacy))
  }
}

/// An empty state: one sentence, and the one thing to do about it, where the first row would be.
struct EmptyLine<Action: View>: View {
  let text: String
  @ViewBuilder let action: Action

  init(_ text: String, @ViewBuilder action: () -> Action) {
    self.text = text
    self.action = action()
  }

  init(_ text: String) where Action == EmptyView {
    self.init(text) { EmptyView() }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: text).font(Studio.body).foregroundStyle(Studio.muted)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560, alignment: .leading)
      action
    }.padding(.vertical, 12)
  }
}

/// How wide the open workspace is, without the sidebar or an open inspector. In steps of 20 points, so
/// resizing the window redraws a workspace a few times rather than on every point.
private struct DetailWidthKey: EnvironmentKey {
  static let defaultValue: CGFloat = 1000
}

extension EnvironmentValues {
  var detailWidth: CGFloat {
    get { self[DetailWidthKey.self] }
    set { self[DetailWidthKey.self] = newValue }
  }
}

private struct CloseDetailsKey: EnvironmentKey {
  static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
  /// Closes the details when they're a sheet over the workspace; nil when they're beside it.
  var closeDetails: (() -> Void)? {
    get { self[CloseDetailsKey.self] }
    set { self[CloseDetailsKey.self] = newValue }
  }
}

/// The bottom of a details panel, in sight while the rest scrolls: what can be done with the selection, and
/// "Done" when the panel is a sheet.
struct DetailsFooter<Actions: View>: View {
  @Environment(\.closeDetails) private var close
  @ViewBuilder let actions: Actions

  var body: some View {
    HStack(spacing: 8) {
      actions
      Spacer(minLength: 0)
      if let close {
        Button("Done", action: close).keyboardShortcut(.defaultAction).tint(Studio.fill)
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 12)
    .overlay(alignment: .top) { Hairline(color: Studio.line) }
  }
}

extension View {
  /// The one prominent button of a page or a form.
  func prominentButton() -> some View { buttonStyle(.borderedProminent).tint(Studio.fill) }

  /// A button that reads as a link, in a line of muted text or on its own.
  func linkButton() -> some View { buttonStyle(.link).foregroundStyle(Color(nsColor: .linkColor)) }

  /// A sheet's fields, on the sheet's own background: a grouped form's is a slab of another white.
  func ledgerForm() -> some View { formStyle(.grouped).scrollContentBackground(.hidden) }

  /// A text's colour in a row that can be selected: the selection's own colour while it is, since red
  /// or ink can't be read on the accent colour.
  func ink(_ color: Color) -> some View { modifier(LedgerInk(color: color)) }
}

private struct LedgerInk: ViewModifier {
  @Environment(\.backgroundProminence) private var prominence
  let color: Color
  func body(content: Content) -> some View {
    content.foregroundStyle(prominence == .increased ? Color(nsColor: .alternateSelectedControlTextColor) : color)
  }
}

/// Shares of a whole as one bar, a colour to each asset class. What the shares leave of the 100% stays
/// empty. The names and percentages beside it say the same, so VoiceOver skips it.
struct ClassBar: View {
  struct Part: Identifiable {
    /// The class's key, which decides its colour.
    let id: String
    /// Percent of the whole.
    let share: Double
  }
  let parts: [Part]
  var height: CGFloat = 12

  var body: some View {
    GeometryReader { geometry in
      let gap: CGFloat = 2
      HStack(spacing: gap) {
        ForEach(parts.filter { $0.share > 0 }) { part in
          Rectangle().fill(Studio.assetClass(part.id))
            .frame(width: max(1, geometry.size.width * min(part.share, 100) / 100 - gap))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(height: height).background(Studio.raised).clipShape(RoundedRectangle(cornerRadius: 4))
    .accessibilityHidden(true)
  }
}

/// An asset class's colour, beside its name.
struct ClassSwatch: View {
  let key: String

  init(_ key: String) { self.key = key }

  var body: some View {
    RoundedRectangle(cornerRadius: 2).fill(Studio.assetClass(key)).frame(width: 9, height: 9).accessibilityHidden(true)
  }
}

private let dayThisYear = Date.FormatStyle.dateTime.month(.abbreviated).day()
private let dayOfAnyYear = dayThisYear.year()

/// A ledger day ("2026-11-05") as people read it: "Nov 5" this year and "Nov 5, 2025" in another one, in the
/// user's language. As sent when it isn't a day.
func shownDay(_ raw: String) -> String {
  guard let date = LedgerDate.date(raw) else { return raw }
  let thisYear = LedgerDate.calendar.isDate(date, equalTo: Date(), toGranularity: .year)
  return date.formatted(thisYear ? dayThisYear : dayOfAnyYear)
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
  // What one unit is worth, which is all a valuation records.
  if t.type == "VALUATION" { return Format.money(t.price, t.currency, privacy: privacy) }
  // Without a market price a transfer has no value to show, only what moved.
  if t.type == "TRANSFER" && t.price == 0 {
    return unitCount(t.quantity, t.quantity.formatted(.number.precision(.fractionLength(0...4))), privacy: privacy)
  }
  return Format.money(t.signedValue, t.currency, privacy: privacy, sign: t.direction != 0)
}

struct AccountFilter: View {
  let accounts: [DesktopAccount]
  @Binding var selected: Int
  var body: some View {
    Picker("Account", selection: $selected) {
      Text("All accounts").tag(0)
      ForEach(accounts) { Text($0.name).tag($0.id) }
    }.labelsHidden().fixedSize()
  }
}

/// Something that narrows a table, reading as what it's set to: "All accounts", with a chevron. Quieter than a
/// row of pop-up buttons, and narrow enough for three of them and a search on one line.
struct FilterMenu<Value: Hashable>: View {
  struct Option: Identifiable {
    let id: Value
    /// Already in the user's language.
    let label: String
  }
  /// What it chooses, for the tooltip and VoiceOver.
  let name: String
  let options: [Option]
  @Binding var selection: Value

  init(_ name: String, selection: Binding<Value>, options: [Option]) {
    self.name = name
    self.options = options
    _selection = selection
  }

  var body: some View {
    let shown = options.first { $0.id == selection }?.label ?? ""
    Menu {
      Picker(selection: $selection) {
        ForEach(options) { Text(verbatim: $0.label).tag($0.id) }
      } label: {
        Text(verbatim: name)
      }.pickerStyle(.inline).labelsHidden()
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: shown).font(Studio.body).foregroundStyle(Studio.text)
        Image(systemName: "chevron.up.chevron.down").font(Studio.caption).imageScale(.small)
          .foregroundStyle(Studio.muted)
      }.padding(.vertical, 4).contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .help(name).accessibilityLabel(name).accessibilityValue(shown)
  }
}

/// A menu behind an icon, as high as the buttons beside it. The system makes one only as high as its icon.
struct IconMenu<Items: View>: View {
  let name: String
  let icon: String
  /// The tooltip, where the name doesn't say enough.
  var about: String?
  @ViewBuilder let items: Items

  var body: some View {
    Menu {
      items
    } label: {
      Image(systemName: icon).foregroundStyle(Studio.text).frame(width: 36, height: 24)
        .background(Studio.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .help(about ?? name).accessibilityLabel(name)
  }
}

/// Two views on one line when both fit at their natural width, else the second under the first. The second
/// may grow into the room the first leaves, as a search field does. Make the first one fill the line to push
/// the second to the end of it.
///
/// `ViewThatFits` builds every arrangement, and measures them all again whenever the window around them
/// redraws. With pickers in them that took most of a refresh.
struct SideBySide: Layout {
  var gap: CGFloat = 8
  var lineSpacing: CGFloat = 8

  /// The second one's width beside the first; nil when it goes under it.
  private func beside(_ offered: ProposedViewSize, _ subviews: Subviews) -> CGFloat? {
    let natural = subviews.map { $0.sizeThatFits(.unspecified).width }
    guard let width = offered.width else { return natural[1] }
    guard natural[0] + gap + natural[1] <= width else { return nil }
    return subviews[1].sizeThatFits(ProposedViewSize(width: width - gap - natural[0], height: offered.height)).width
  }

  /// The height offered goes to them too, as in `ShellBanner`: measured at no width for the window's smallest
  /// size, a text at its full height stands a letter to a line and pushes the window's content past its edges.
  private func sizes(_ offered: ProposedViewSize, _ subviews: Subviews) -> (CGSize, CGSize, oneLine: Bool) {
    let (width, height) = (offered.width, offered.height)
    if let second = beside(offered, subviews) {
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

/// The controls over a table: what narrows it on the left, the search and the button at the end of the line,
/// or under them in a narrow window.
struct FilterBar<Filters: View, Trailing: View>: View {
  @ViewBuilder let filters: Filters
  @ViewBuilder let trailing: Trailing

  var body: some View {
    SideBySide(gap: 36) {
      HStack(spacing: 12) { filters }.frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 12) { trailing }
    }
  }
}

/// The search field of a workspace's filter row. ⌘F goes to it, and Escape clears it, then leaves it.
struct LedgerSearchField: View {
  let prompt: String
  @Binding var text: String
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 6) {
      Button {
        focused = true
      } label: {
        Image(systemName: "magnifyingglass").foregroundStyle(Studio.muted)
      }.buttonStyle(.plain).keyboardShortcut("f").help("Find (⌘F)").accessibilityLabel("Find")
      TextField(prompt, text: $text).textFieldStyle(.plain).font(Studio.body).focused($focused)
        .onExitCommand {
          if text.isEmpty { focused = false } else { text = "" }
        }
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(Studio.muted)
        }.buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 5).frame(minWidth: 130, maxWidth: 220)
    .background(Studio.raised, in: RoundedRectangle(cornerRadius: 6))
  }
}

struct RoomRemaining: View {
  let room: ContributionRoom
  let privacy: Bool

  var body: some View {
    if let remaining = room.remaining {
      Text(Format.money(remaining, "CAD", privacy: privacy))
        .foregroundStyle(Studio.change(remaining, privacy: privacy))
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
      .foregroundStyle(Studio.caution)
    }
  }
}
