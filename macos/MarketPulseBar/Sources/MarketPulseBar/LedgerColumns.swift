import SwiftUI

// The pieces every table is made of (docs/design.md). A column is defined once and read by the header,
// the rows and the total, so none of them can disagree on a width or an alignment:
//
//   enum Column { case name, today, value }
//   let columns = LedgerColumns<Column>([
//     .text(.name, String(localized: "Account")),
//     .figure(.today, String(localized: "Today"), width: 100, from: 420),  // only in a table this wide
//     .figure(.value, String(localized: "Value"), width: 110),
//   ], in: width - 2 * Studio.margin)
//
//   LedgerSection(String(localized: "Accounts"), columns: columns) {
//     ForEach(accounts) { account in
//       LedgerRow(columns) { column in
//         switch column {
//         case .name: LedgerCell(account.name, detail: account.type)
//         case .today: LedgerCell.change(account.dayChange, money(account.dayChange), privacy: privacy)
//         case .value: LedgerCell(money(account.value))
//         }
//       }
//     }
//     LedgerTotalRow(columns) { column in … }
//   }
//
// That's for a table short enough to draw whole. `LedgerTable` (LedgerTable.swift) is the same thing for
// a long one with a selection.

/// One column: what it's called, how wide it is and which way it reads.
struct LedgerColumn<ID: Hashable>: Identifiable {
  let id: ID
  /// Already in the user's language.
  let title: String
  /// nil shares the room the other columns leave. At least one column has to.
  var width: CGFloat?
  var alignment = HorizontalAlignment.leading
  /// The narrowest table that has this column.
  var from: CGFloat = 0
  /// Which way a first click on the header sorts, or nil for a column that doesn't sort.
  var sorts: SortOrder?
  /// A sentence for the header's tooltip, about figures whose title can't say it all.
  var about: String?

  /// Words, on the left.
  static func text(
    _ id: ID, _ title: String, width: CGFloat? = nil, from: CGFloat = 0, sorts: SortOrder? = nil
  ) -> LedgerColumn {
    LedgerColumn(id: id, title: title, width: width, from: from, sorts: sorts)
  }

  /// Figures, on the right under a header on the right.
  static func figure(
    _ id: ID, _ title: String, width: CGFloat, from: CGFloat = 0, sorts: SortOrder? = nil, about: String? = nil
  ) -> LedgerColumn {
    LedgerColumn(id: id, title: title, width: width, alignment: .trailing, from: from, sorts: sorts, about: about)
  }

  /// Figures in a column as wide as the longest of `texts`, for a table short enough to go through whole.
  static func figure(_ id: ID, _ title: String, fitting texts: [String]) -> LedgerColumn {
    let widths = texts.map { Studio.width(of: $0, size: 13, weight: .semibold) }
    return figure(id, title, width: max(Studio.width(of: title, size: 11, weight: .medium), widths.max() ?? 0) + 2)
  }
}

/// The columns a table of a given width has room for.
struct LedgerColumns<ID: Hashable> {
  static var gap: CGFloat { 20 }
  let shown: [LedgerColumn<ID>]

  init(_ columns: [LedgerColumn<ID>], in width: CGFloat = .infinity) {
    shown = columns.filter { $0.from <= width }
  }

  /// All of `columns`, or as many as leave `text` to each one without a width of its own: those in `dropping`
  /// go one after the other until they fit.
  init(_ columns: [LedgerColumn<ID>], in width: CGFloat, text: CGFloat, dropping: [ID]) {
    var shown = columns
    for id in dropping {
      let gaps = Self.gap * CGFloat(max(0, shown.count - 1))
      guard shown.reduce(gaps, { $0 + ($1.width ?? text) }) > width else { break }
      shown.removeAll { $0.id == id }
    }
    self.shown = shown
  }

  func contains(_ id: ID) -> Bool { shown.contains { $0.id == id } }

  /// Each column's left edge and width in a row this wide.
  fileprivate func places(in width: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
    let flexible = shown.filter { $0.width == nil }.count
    let fixed = shown.compactMap(\.width).reduce(0, +) + Self.gap * CGFloat(max(0, shown.count - 1))
    let share = max(0, width - fixed) / CGFloat(max(1, flexible))
    var x: CGFloat = 0
    return shown.map { column in
      let place = (x: x, width: column.width ?? share)
      x += place.width + Self.gap
      return place
    }
  }
}

/// Lays one row's cells out in the columns. Every row works its places out from the same numbers, so they
/// line up without measuring each other.
private struct LedgerColumnsLayout<ID: Hashable>: FixedLayout {
  let columns: LedgerColumns<ID>
  var alignment = VerticalAlignment.center

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 600
    let heights = zip(subviews, columns.places(in: width)).map { cell, place in
      cell.sizeThatFits(ProposedViewSize(width: place.width, height: nil)).height
    }
    return CGSize(width: width, height: heights.max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (index, place) in columns.places(in: bounds.width).enumerated() where index < subviews.count {
      let offered = ProposedViewSize(width: place.width, height: nil)
      let size = subviews[index].sizeThatFits(offered)
      let trailing = columns.shown[index].alignment == .trailing
      let x = trailing ? place.x + place.width - size.width : place.x
      let y = alignment == .bottom ? bounds.maxY - size.height : bounds.midY - size.height / 2
      subviews[index].place(at: CGPoint(x: bounds.minX + x, y: y), proposal: offered)
    }
  }
}

/// What a cell needs to know about where it is.
struct LedgerPlace {
  /// The column's name, for VoiceOver: a figure means nothing without it.
  var column = ""
  var alignment = HorizontalAlignment.leading
  /// In a total or an account's own row.
  var strong = false
}

private struct LedgerPlaceKey: EnvironmentKey {
  static let defaultValue = LedgerPlace()
}

extension EnvironmentValues {
  var ledgerPlace: LedgerPlace {
    get { self[LedgerPlaceKey.self] }
    set { self[LedgerPlaceKey.self] = newValue }
  }
}

/// The text of one cell, with an optional second line. Its column decides which side it's on.
struct LedgerCell: View {
  @Environment(\.ledgerPlace) private var place
  let text: String
  var detail: String?
  var tint: Color
  var detailTint: Color
  /// How many lines the second one may take, where a narrow table folds several columns into it.
  var detailLines: Int
  /// What VoiceOver says instead of the text, where it needs more words.
  var spoken: String?

  init(
    _ text: String, detail: String? = nil, tint: Color = Studio.text, detailTint: Color = Studio.muted,
    detailLines: Int = 1, spoken: String? = nil
  ) {
    self.text = text
    self.detail = detail
    self.tint = tint
    self.detailTint = detailTint
    self.detailLines = detailLines
    self.spoken = spoken
  }

  /// A change, coloured by its sign. `shown` is the amount as it reads, with its sign.
  static func change(_ value: Double?, _ shown: String, detail: String? = nil, privacy: Bool = false) -> LedgerCell {
    LedgerCell(shown, detail: detail, tint: Studio.change(value, privacy: privacy))
  }

  /// Why a figure is a dash, for a tooltip.
  static var whyUnknown: String { String(localized: "Not known: a price or an exchange rate is missing.") }

  /// This cell, which says why in its tooltip when `value` isn't known.
  @ViewBuilder func unknown(_ value: Double?) -> some View {
    if value == nil { help(Self.whyUnknown) } else { self }
  }

  var body: some View {
    VStack(alignment: place.alignment, spacing: 3) {
      Text(verbatim: text).font(Studio.body).fontWeight(place.strong ? .semibold : .regular).ink(tint)
      if let detail, !detail.isEmpty {
        Text(verbatim: detail).font(Studio.detail).ink(detailTint).lineLimit(detailLines)
      }
    }
    .monospacedDigit().lineLimit(1)
    // A figure too long for its column shrinks a little rather than lose its last digits.
    .minimumScaleFactor(place.alignment == .trailing ? 0.75 : 1)
    // Without the trait it's an element with no role, and so is the row its cells are combined into.
    .accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)
    .accessibilityLabel(label)
  }

  private var label: String {
    let column = place.alignment == .trailing && !text.isEmpty ? place.column : ""
    return [column, spoken ?? [text, detail ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")]
      .filter { !$0.isEmpty }.joined(separator: ", ")
  }
}

/// One row, under a hairline of its own. Two lines of text make it 46 points high, one makes it 28.
struct LedgerRow<ID: Hashable, Cell: View>: View {
  let columns: LedgerColumns<ID>
  var strong: Bool
  var ruled: Bool
  /// VoiceOver reads the row as one element. Turn it off for a row with buttons, which it would hide.
  var combined: Bool
  /// Over and under the text.
  var padding: CGFloat
  let cell: (ID) -> Cell

  init(
    _ columns: LedgerColumns<ID>, strong: Bool = false, ruled: Bool = true, combined: Bool = true,
    padding: CGFloat = 6, @ViewBuilder cell: @escaping (ID) -> Cell
  ) {
    self.columns = columns
    self.strong = strong
    self.ruled = ruled
    self.combined = combined
    self.padding = padding
    self.cell = cell
  }

  var body: some View {
    LedgerColumnsLayout(columns: columns) {
      ForEach(columns.shown) { column in
        // One view per column whatever the cell is made of, so the layout can count on it.
        ZStack { cell(column.id) }
          .environment(\.ledgerPlace, LedgerPlace(column: column.title, alignment: column.alignment, strong: strong))
      }
    }
    .padding(.vertical, padding)
    .overlay(alignment: .top) { if ruled { Hairline(color: Studio.line) } }
    .accessibilityElement(children: combined ? .combine : .contain)
  }
}

/// A row that leads somewhere: a click opens what it's about. `hint` says where, in the tooltip.
struct LedgerLink<Row: View>: View {
  @StateObject private var hover = Hover()
  let hint: String
  let action: () -> Void
  @ViewBuilder let row: Row

  private final class Hover: ObservableObject {
    @Published var on = false
  }

  init(_ hint: String, action: @escaping () -> Void, @ViewBuilder row: () -> Row) {
    self.hint = hint
    self.action = action
    self.row = row()
  }

  var body: some View {
    Button(action: action) { row.contentShape(Rectangle()) }
      .buttonStyle(.plain).help(hint)
      .background {
        // Past the text on both sides, so the text keeps its place in the column.
        if hover.on { RoundedRectangle(cornerRadius: 6).fill(Studio.raised).padding(.horizontal, -8) }
      }
      .onHover { hover.on = $0 }
  }
}

/// A row that adds up the ones over it, ruled off as in a book: one line above, two below.
struct LedgerTotalRow<ID: Hashable, Cell: View>: View {
  let columns: LedgerColumns<ID>
  let cell: (ID) -> Cell

  init(_ columns: LedgerColumns<ID>, @ViewBuilder cell: @escaping (ID) -> Cell) {
    self.columns = columns
    self.cell = cell
  }

  var body: some View {
    LedgerRow(columns, strong: true, ruled: false, cell: cell)
      .padding(.vertical, 2)
      .overlay(alignment: .top) { Hairline(color: Studio.rule) }
      .padding(.bottom, 4)
      .overlay(alignment: .bottom) {
        VStack(spacing: 3) {
          Hairline(color: Studio.rule)
          Hairline(color: Studio.rule)
        }
      }
  }
}

/// The columns' names over their rows. A section's title can stand in for the first one's.
struct LedgerHeader<ID: Hashable>: View {
  let columns: LedgerColumns<ID>
  var title: String?
  var sort: Binding<LedgerSort<ID>>?

  init(_ columns: LedgerColumns<ID>, title: String? = nil, sort: Binding<LedgerSort<ID>>? = nil) {
    self.columns = columns
    self.title = title
    self.sort = sort
  }

  var body: some View {
    LedgerColumnsLayout(columns: columns, alignment: .bottom) {
      ForEach(columns.shown) { column in
        ZStack {
          if let title, column.id == columns.shown.first?.id {
            Text(verbatim: title).font(Studio.sectionTitle).foregroundStyle(Studio.text)
              .accessibilityAddTraits(.isHeader)
          } else if let sort, let first = column.sorts {
            button(column, first: first, sort: sort)
          } else {
            // Each figure already says its column's name.
            name(column).foregroundStyle(Studio.muted).accessibilityHidden(true).help(column.about ?? "")
          }
        }
      }
    }.padding(.bottom, 8)
  }

  private func name(_ column: LedgerColumn<ID>) -> some View {
    Text(verbatim: column.title).font(Studio.caption).lineLimit(2)
      .multilineTextAlignment(column.alignment == .trailing ? .trailing : .leading)
  }

  private func button(_ column: LedgerColumn<ID>, first: SortOrder, sort: Binding<LedgerSort<ID>>) -> some View {
    let sorted = sort.wrappedValue.column == column.id
    let up = sort.wrappedValue.order == .forward
    return Button {
      let order: SortOrder = sorted ? (up ? .reverse : .forward) : first
      sort.wrappedValue = LedgerSort(column: column.id, order: order)
    } label: {
      HStack(spacing: 3) {
        // On the inside, so a header on the right stays flush with its figures.
        if sorted && column.alignment == .trailing { arrow(up) }
        name(column)
        if sorted && column.alignment != .trailing { arrow(up) }
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(sorted ? Studio.text : Studio.muted)
    .help([String(localized: "Sort by \(column.title)"), column.about].compactMap { $0 }.joined(separator: ". "))
    .accessibilityLabel(String(localized: "Sort by \(column.title)"))
    .accessibilityValue(
      !sorted ? "" : up ? String(localized: "Sorted, ascending") : String(localized: "Sorted, descending"))
  }

  private func arrow(_ up: Bool) -> some View {
    Image(systemName: up ? "chevron.up" : "chevron.down").font(Studio.caption).imageScale(.small)
      .accessibilityHidden(true)
  }
}

/// A titled part of a page: its title, something at the end of that line, a hairline, then its rows.
struct LedgerSection<Heading: View, Content: View>: View {
  let title: String
  private let heading: Heading
  private let content: Content

  /// `trailing` is a button, a link or a short caption.
  init<Trailing: View>(
    _ title: String, @ViewBuilder content: () -> Content, @ViewBuilder trailing: () -> Trailing
  ) where Heading == LedgerSectionTitle<Trailing> {
    self.title = title
    self.content = content()
    heading = LedgerSectionTitle(title: title, trailing: trailing())
  }

  init(_ title: String, @ViewBuilder content: () -> Content) where Heading == LedgerSectionTitle<EmptyView> {
    self.init(title, content: content, trailing: { EmptyView() })
  }

  /// A table's section: the columns' names share the title's line.
  init<ID: Hashable>(_ title: String, columns: LedgerColumns<ID>, @ViewBuilder content: () -> Content)
  where Heading == LedgerHeader<ID> {
    self.title = title
    self.content = content()
    heading = LedgerHeader(columns, title: title)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      heading
      Hairline(color: Studio.line)
      // Up by the hairline's height: the first row's own then falls on this one.
      VStack(alignment: .leading, spacing: 0) { content }.padding(.top, -1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    // A named group: without it, VoiceOver merges the combined rows inside into one element.
    .accessibilityElement(children: .contain).accessibilityLabel(title)
  }
}

struct LedgerSectionTitle<Trailing: View>: View {
  let title: String
  let trailing: Trailing

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      // The title keeps its room in a narrow column; what follows it shortens instead.
      Text(verbatim: title).font(Studio.sectionTitle).foregroundStyle(Studio.text).layoutPriority(1)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
      trailing.font(Studio.detail).foregroundStyle(Studio.muted)
    }.padding(.bottom, 8)
  }
}

/// A row that isn't in columns, such as a setting with its button. Under a hairline, like the others.
struct LedgerLine<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 12) { content }
      .font(Studio.body)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 6)
      .overlay(alignment: .top) { Hairline(color: Studio.line) }
  }
}

/// A name and what it is, one on each side: a line of a panel or of a statement.
struct LedgerFact: View {
  let name: String
  let value: String
  var tint = Studio.text
  var detail: String?

  var body: some View {
    HStack(spacing: 12) {
      LedgerLabel(name, detail: detail, tint: Studio.muted)
      Spacer(minLength: 0)
      Text(verbatim: value).monospacedDigit().foregroundStyle(tint)
        .multilineTextAlignment(.trailing).textSelection(.enabled)
    }
    .font(Studio.body)
    .padding(.vertical, 6)
    .overlay(alignment: .top) { Hairline(color: Studio.line) }
    .accessibilityElement(children: .combine)
  }
}

/// Two lines of text at the start of a row that isn't in columns. The second one wraps.
struct LedgerLabel: View {
  let text: String
  var detail: String?
  var tint: Color
  var detailTint: Color

  init(_ text: String, detail: String? = nil, tint: Color = Studio.text, detailTint: Color = Studio.muted) {
    self.text = text
    self.detail = detail
    self.tint = tint
    self.detailTint = detailTint
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(verbatim: text).font(Studio.body).foregroundStyle(tint)
      if let detail, !detail.isEmpty {
        Text(verbatim: detail).font(Studio.detail).foregroundStyle(detailTint)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// A page's one large number: what it is, the number, and a line about it.
struct LedgerFigure<Note: View>: View {
  let title: String
  let value: String
  var font = Studio.panelFigure
  @ViewBuilder let note: Note

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: title).foregroundStyle(Studio.muted)
      Text(verbatim: value).font(font).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
      note
    }
    .font(Studio.body).textSelection(.enabled)
    .accessibilityElement(children: .combine)
  }
}

/// Small print under a section's rows, or on its own.
struct LedgerNote: View {
  let text: String
  var tint = Studio.muted

  init(_ text: String, tint: Color = Studio.muted) {
    self.text = text
    self.tint = tint
  }

  var body: some View {
    Text(verbatim: text).font(Studio.note).foregroundStyle(tint).textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: 640, alignment: .leading)
      .padding(.top, 10)
  }
}
