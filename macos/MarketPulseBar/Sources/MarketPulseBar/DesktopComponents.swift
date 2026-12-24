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

/// A `Binding` a view keeps to itself. SwiftUI takes one it finds among a view's properties for changed the next
/// time it draws anything, and so draws a view that has just opened, or is about to close, all over again. Only
/// for a view that the owner of the value draws: that's what shows a new value.
@propertyWrapper
struct HeldBinding<Value> {
  let projectedValue: Binding<Value>

  init(_ binding: Binding<Value>) { projectedValue = binding }

  var wrappedValue: Value {
    get { projectedValue.wrappedValue }
    nonmutating set { projectedValue.wrappedValue = newValue }
  }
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

/// A workspace that scrolls: sections one under the other, inside the page's margins. `line` goes above them
/// from edge to edge: a `ValueLineChart`.
struct LedgerPage<Line: View, Content: View>: View {
  private let line: Line
  private let content: Content

  init(@ViewBuilder line: () -> Line, @ViewBuilder content: () -> Content) {
    (self.line, self.content) = (line(), content())
  }

  init(@ViewBuilder content: () -> Content) where Line == EmptyView {
    self.init(line: { EmptyView() }, content: content)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        line
        VStack(alignment: .leading, spacing: 36) { content }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, Studio.margin).padding(.top, 20).padding(.bottom, Studio.margin)
      }.font(Studio.body)
    }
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
      if let close {
        Spacer(minLength: 0)
        Button("Done", action: close).keyboardShortcut(.defaultAction).tint(Studio.fill)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 20).padding(.vertical, 12)
    .overlay(alignment: .top) { Hairline(color: Studio.line) }
  }
}

extension View {
  /// The one prominent button of a page or a form.
  func prominentButton() -> some View { buttonStyle(.borderedProminent).tint(Studio.fill) }

  /// A button that reads as a link, in a line of muted text or on its own.
  func linkButton() -> some View { modifier(LinkButton()) }

  /// A text's colour in a row that can be selected: the selection's own colour while it is, since red
  /// or ink can't be read on the accent colour.
  func ink(_ color: Color) -> some View { foregroundStyle(LedgerInk(color: color)) }
}

private struct LinkButton: ViewModifier {
  @Environment(\.isEnabled) private var isEnabled
  func body(content: Content) -> some View {
    content.buttonStyle(.link)
      .foregroundStyle(Color(nsColor: isEnabled ? .linkColor : .disabledControlTextColor))
  }
}

/// A style rather than a modifier that reads the environment: a table has several of these in every row, and each
/// would be a view of its own.
private struct LedgerInk: ShapeStyle {
  let color: Color
  func resolve(in environment: EnvironmentValues) -> Color {
    environment.backgroundProminence == .increased ? Color(nsColor: .alternateSelectedControlTextColor) : color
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

func accountName(_ id: Int, _ payload: DesktopPayload) -> String {
  payload.accounts.first { $0.id == id }?.name ?? String(localized: "Account #\(id)")
}
/// "1 unit" or "20 units", with `shown` the formatted count; a masked count reads as plural. French, the
/// app's other language, keeps the singular below two: "0,5 unité".
func unitCount(_ value: Double, _ shown: String, privacy: Bool) -> String {
  if privacy { return String(localized: "\(Format.mask) units") }
  let one = Loc.english ? value == 1 : value < 2
  return one ? String(localized: "\(shown) unit") : String(localized: "\(shown) units")
}
/// Signed from the account's point of view: + money in, - money out. Splits show their ratio,
/// and share-only entries (DRIP, transfers) carry no sign.
func activityAmount(_ t: DesktopTransaction, privacy: Bool) -> String {
  if t.type == "SPLIT" { return t.ratio > 0 ? "×\(t.ratio.formatted())" : "—" }
  // What one unit is worth, which is all a valuation records.
  if t.type == "VALUATION" { return Format.unitMoney(t.price, t.currency, privacy: privacy) }
  // Without a market price a transfer has no value to show, only what moved.
  if t.type == "TRANSFER" && t.price == 0 {
    return unitCount(t.quantity, Format.units(t.quantity), privacy: privacy)
  }
  return Format.money(t.signedValue, t.currency, privacy: privacy, sign: t.direction != 0)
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
  /// Any choice but the first one leaves rows out, and stands out for it.
  let narrows: Bool
  @Binding var selection: Value

  init(_ name: String, selection: Binding<Value>, options: [Option], narrows: Bool = true) {
    self.name = name
    self.options = options
    self.narrows = narrows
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
          .fontWeight(narrows && selection != options.first?.id ? .semibold : .regular)
        Image(systemName: "chevron.up.chevron.down").font(Studio.caption).imageScale(.small)
          .foregroundStyle(Studio.muted)
      }.padding(.vertical, 4).contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .help(name).accessibilityLabel(name).accessibilityValue(shown)
  }
}

/// A menu behind an icon, as high as the buttons beside it and of their grey. The system makes one only as high as
/// its icon.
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
        .background(Studio.text.opacity(0.2), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .help(about ?? name).accessibilityLabel(name)
  }
}

/// A layout that sizes and places its views from numbers alone. SwiftUI would otherwise lay all of them out again
/// each time a stack around it asks where its first line or its leading edge is.
protocol FixedLayout: Layout {}

extension FixedLayout {
  func explicitAlignment(
    of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
    cache: inout Cache
  ) -> CGFloat? { nil }

  func explicitAlignment(
    of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
  ) -> CGFloat? { nil }
}

/// Two parts of a page with their tops on one line: the second one this wide, the first in the room that leaves.
///
/// An `HStack` looks the same, but measures every row of both some ten times to find out how narrow and how wide
/// they could be, as the page opens and once more as it closes.
struct PageColumns: FixedLayout {
  let second: CGFloat

  private func widths(_ width: CGFloat, _ subviews: Subviews) -> [CGFloat] {
    subviews.count < 2 ? [width] : [max(0, width - Studio.gap - second), second]
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 1000
    let heights = zip(subviews, widths(width, subviews)).map {
      $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height
    }
    return CGSize(width: width, height: heights.max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    for (view, width) in zip(subviews, widths(bounds.width, subviews)) {
      view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: nil))
      x += width + Studio.gap
    }
  }
}

/// Two views on one line when both fit at their natural width, else the second under the first. The second
/// may grow into the room the first leaves, as a search field does. Make the first one fill the line to push
/// the second to the end of it.
///
/// `ViewThatFits` builds every arrangement, and measures them all again whenever the window around them
/// redraws. With pickers in them that took most of a refresh.
struct SideBySide: FixedLayout {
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
  /// Shows every row again. nil while the filters leave none out.
  let clear: (() -> Void)?
  @ViewBuilder let filters: Filters
  @ViewBuilder let trailing: Trailing

  var body: some View {
    SideBySide(gap: 36) {
      HStack(spacing: 12) {
        filters
        if let clear {
          Button(action: clear) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(Studio.muted)
          }.buttonStyle(.plain).help("Clear filters").accessibilityLabel("Clear filters")
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 12) { trailing }
    }
  }
}

/// Makes a plain text field again when it isn't about as high as its font needs. On macOS 26, SwiftUI gives one
/// in every hundred or so the height of another in the window, such as the palette's: its text was cut off, or
/// it pushed down what's under it. That can happen as someone starts typing, so the new field takes over the
/// keyboard's focus.
struct FieldHeight: ViewModifier {
  private final class Field: ObservableObject {
    @Published var attempts = 0
    var wrong = false
    /// The field before this one had the focus.
    var takesFocus = false
  }
  @StateObject private var field = Field()
  let height: CGFloat
  let focused: FocusState<Bool>.Binding

  init(_ height: CGFloat, focused: FocusState<Bool>.Binding) {
    self.height = height
    self.focused = focused
  }

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: Bool.self) {
        abs($0.size.height - height) > 4
      } action: { wrong in
        field.wrong = wrong
        // Never for long, should another version of macOS have heights of its own.
        if wrong && field.attempts < 5 { makeAgain() }
      }
      .id(field.attempts)
      .onChange(of: focused.wrappedValue) { _, now in
        guard field.takesFocus else { return }
        if now {
          field.takesFocus = false
          typeOn()
        } else {
          Task { await focused.take() }
        }
      }
  }

  /// Waits longer each time: made again at once, a field can get the same wrong height.
  private func makeAgain() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(field.attempts)) {
      guard field.wrong else { return }
      if focused.wrappedValue { field.takesFocus = true }
      field.attempts += 1
    }
  }

  /// A field that gets the focus selects its text, and the next letter typed would replace it.
  private func typeOn() {
    guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
    editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
  }
}

extension FocusState.Binding where Value == Bool {
  /// Asks for the focus until it's there: a request made while one field takes another's place can be lost.
  @MainActor func take() async {
    for _ in 0..<20 {
      if Task.isCancelled || wrappedValue { return }
      wrappedValue = true
      try? await Task.sleep(for: .milliseconds(50))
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
        .modifier(FieldHeight(16, focused: $focused))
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
