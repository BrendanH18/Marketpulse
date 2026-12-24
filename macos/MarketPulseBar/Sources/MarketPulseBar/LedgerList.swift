import SwiftUI

/// A table short enough to draw whole, on a page that scrolls, whose rows can be selected or lead somewhere.
/// It has what `LedgerTable` gets from the system: a click selects and a double-click opens, the arrow keys
/// move, Return opens, Delete removes, Escape lets go, and the selection wears the system's colours. Space
/// opens too, or opens and closes the details with `peek`.
///
///   LedgerList(accounts, columns: columns, selection: $draft.selection, open: { _ in openDetails() }) { account, column in
///     switch column { … }  // a LedgerCell, or any view
///   } menu: { account in
///     Button("Edit…") { … }
///   }
struct LedgerList<Row: Identifiable, ID: Hashable, Cell: View, Menu: View>: View {
  let rows: [Row]
  let columns: LedgerColumns<ID>
  @HeldBinding var selection: Row.ID?
  /// Rows that lead somewhere: one click opens them.
  let opensOnClick: Bool
  let open: (Row) -> Void
  let peek: (() -> Void)?
  let delete: ((Row) -> Void)?
  /// Rows can be dragged into another order, or moved with ⌥↑ and ⌥↓.
  let order: LedgerOrder?
  let cell: (Row, ID) -> Cell
  let menu: (Row) -> Menu
  @FocusState private var focused: Bool

  init(
    _ rows: [Row], columns: LedgerColumns<ID>, selection: Binding<Row.ID?>, opensOnClick: Bool = false,
    order: LedgerOrder? = nil, open: @escaping (Row) -> Void, peek: (() -> Void)? = nil,
    delete: ((Row) -> Void)? = nil,
    @ViewBuilder cell: @escaping (Row, ID) -> Cell, @ViewBuilder menu: @escaping (Row) -> Menu
  ) {
    self.rows = rows
    self.columns = columns
    _selection = HeldBinding(selection)
    self.opensOnClick = opensOnClick
    self.order = order
    self.open = open
    self.peek = peek
    self.delete = delete
    self.cell = cell
    self.menu = menu
  }

  private var selected: Row? { rows.first { $0.id == selection } }

  var body: some View {
    ScrollViewReader { scroller in
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          let isSelected = row.id == selection
          // The selection has no hairline along its edges.
          let ruled = !isSelected && (index == 0 || rows[index - 1].id != selection)
          LedgerListRow(selected: isSelected, focused: focused, order: order, id: row.id as? String) {
            LedgerRow(columns, ruled: ruled) { cell(row, $0) }
          }
          .gesture(
            TapGesture(count: 2).onEnded {
              if !opensOnClick { open(row) }
            }
          )
          .simultaneousGesture(
            TapGesture().onEnded {
              selection = row.id
              focused = true
              if opensOnClick { open(row) }
            }
          )
          .contextMenu { menu(row) }
          .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
          .accessibilityAction {
            selection = row.id
            focused = true
            open(row)
          }
          .id(row.id)
        }
      }
      // The ring that shows where the keyboard is while nothing is selected goes around the text, not over it.
      .padding(.horizontal, ledgerListBleed)
      .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 6))
      .focusable().focused($focused).focusEffectDisabled(selection != nil)
      .padding(.horizontal, -ledgerListBleed)
      .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
        let down = press.key == .downArrow
        if press.modifiers.contains(.option) { return reorder(down: down) }
        move(down: down)
        if let selection { scroller.scrollTo(selection) }
        return .handled
      }
      .onKeyPress(keys: [.space, .return]) { press in
        guard let selected else { return .ignored }
        if let peek, press.key == .space { peek() } else { open(selected) }
        return .handled
      }
      .onKeyPress(.escape) {
        guard selection != nil else { return .ignored }
        selection = nil
        return .handled
      }
      .onDeleteCommand {
        if let selected { delete?(selected) }
      }
    }
  }

  private func move(down: Bool) {
    guard let index = rows.firstIndex(where: { $0.id == selection }) else {
      selection = (down ? rows.first : rows.last)?.id
      return
    }
    let next = index + (down ? 1 : -1)
    if rows.indices.contains(next) { selection = rows[next].id }
  }

  private func reorder(down: Bool) -> KeyPress.Result {
    guard let order, let id = selection as? String else { return .ignored }
    order.move(id, down)
    return .handled
  }
}

/// How the rows of a `LedgerList` change places. Its rows' IDs are text, which is what a drag carries.
struct LedgerOrder {
  /// Puts a row right before another, or last for nil.
  let place: (_ row: String, _ before: String?) -> Void
  /// Moves a row by one.
  let move: (_ row: String, _ down: Bool) -> Void
}

/// How far a row's background reaches past its text, out into the margin, so the text lines up with the page's.
private let ledgerListBleed: CGFloat = 8

private struct LedgerListRow<Content: View>: View {
  @Environment(\.controlActiveState) private var window
  @StateObject private var pointer = LedgerPointer()
  let selected: Bool
  let focused: Bool
  let order: LedgerOrder?
  let id: String?
  @ViewBuilder let content: Content

  var body: some View {
    let strong = selected && focused && window == .key
    let row =
      content
      .environment(\.backgroundProminence, strong ? .increased : .standard)
      .padding(.horizontal, ledgerListBleed)
      .background(fill(strong), in: RoundedRectangle(cornerRadius: 6))
      .padding(.horizontal, -ledgerListBleed)
      .contentShape(Rectangle())
      .onHover { pointer.over = $0 }
    if let order, let id {
      row.draggable(id).modifier(LedgerDropLine(before: id, order: order))
    } else {
      row
    }
  }

  private func fill(_ strong: Bool) -> Color {
    if strong { return Color(nsColor: .selectedContentBackgroundColor) }
    if selected { return Color(nsColor: .unemphasizedSelectedContentBackgroundColor) }
    return pointer.over ? Studio.raised : .clear
  }
}

/// Takes a row of a `LedgerList` dropped on this view and puts it before `before`, or last for nil. A line
/// over the view says where it would go.
struct LedgerDropLine: ViewModifier {
  @StateObject private var pointer = LedgerPointer()
  let before: String?
  let order: LedgerOrder

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .top) {
        if pointer.over { Rectangle().fill(Color.accentColor).frame(height: 2) }
      }
      .dropDestination(for: String.self) { dropped, _ in
        guard let row = dropped.first else { return false }
        order.place(row, before)
        return true
      } isTargeted: {
        pointer.over = $0
      }
  }
}

/// Whether the pointer, or something dragged, is over a view.
final class LedgerPointer: ObservableObject {
  @Published var over = false
}

// MARK: - Details

/// What a panel says about the selection in a list, beside the list or over it, and what can be done with it.
struct DetailsPage<Content: View, Actions: View>: View {
  @Environment(\.closeDetails) private var close
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) { content }
          .font(Studio.body)
          .frame(maxWidth: .infinity, alignment: .leading).padding(20)
      }
      // Beside a workspace, with nothing to do, there's nothing to rule off.
      if close != nil || Actions.self != EmptyView.self { DetailsFooter { actions } }
    }
  }
}

/// The top of a panel: what it's about, where that is, its figure, and a line about the figure.
struct DetailsHeading<Note: View>: View {
  let title: String
  let subtitle: String?
  let figure: String?
  @ViewBuilder let note: Note

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: title).font(Studio.sectionTitle).fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
      if let subtitle {
        Text(verbatim: subtitle).font(Studio.detail).foregroundStyle(Studio.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let figure {
        Text(verbatim: figure).font(Studio.panelFigure).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
          .padding(.top, 8)
      }
      note
    }.textSelection(.enabled)
  }
}

/// "Up $176.66 (1.89%) today", under a panel's figure. The words say which way it went, so it needs no sign.
struct DayChangeLine: View {
  let change: Double
  let percent: Double?
  let base: String
  let privacy: Bool

  var body: some View {
    if change == 0 && (percent ?? 0) == 0 {
      Text("No change today").foregroundStyle(Studio.muted)
    } else {
      let up = change == 0 ? (percent ?? 0) > 0 : change > 0
      // One text, so that it wraps as a sentence.
      (Text(verbatim: words(up)).fontWeight(.medium).foregroundStyle(up ? Studio.gain : Studio.loss)
        + Text(verbatim: " ") + Text("today").foregroundStyle(Studio.muted))
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
  }

  /// A percentage alone in privacy mode.
  private func words(_ up: Bool) -> String {
    let part = percent.map { (abs($0) / 100).formatted(.percent.precision(.fractionLength(2))) }
    let amount = privacy ? nil : Format.money(abs(change), base, privacy: false)
    if let amount, let part {
      return up ? String(localized: "Up \(amount) (\(part))") : String(localized: "Down \(amount) (\(part))")
    }
    let shown = amount ?? part ?? Format.mask
    return up ? String(localized: "Up \(shown)") : String(localized: "Down \(shown)")
  }
}

/// A row of a panel that leads somewhere: like `LedgerFact`, but its name is what it opens.
struct DetailsLink: View {
  @StateObject private var pointer = LedgerPointer()
  let name: String
  var detail: String?
  var value = ""
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: name).lineLimit(1)
          if let detail, !detail.isEmpty {
            Text(verbatim: detail).font(Studio.detail).foregroundStyle(Studio.muted).lineLimit(1)
          }
        }
        Spacer(minLength: 0)
        Text(verbatim: value).monospacedDigit().lineLimit(1).layoutPriority(1)
        Image(systemName: "chevron.right").font(Studio.caption).imageScale(.small).foregroundStyle(Studio.muted)
          .accessibilityHidden(true)
      }
      .font(Studio.body)
      .padding(.vertical, 6).padding(.horizontal, 8)
      .background(pointer.over ? Studio.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
      .overlay(alignment: .top) { Hairline(color: Studio.line).padding(.horizontal, 8) }
      .padding(.horizontal, -8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { pointer.over = $0 }
    .accessibilityElement(children: .combine)
  }
}
