import SwiftUI

/// A long table with a selection: the columns of LedgerColumns.swift over a `List`, which draws only the
/// rows on screen and brings the arrow keys, the selection's own colours and VoiceOver's row navigation. `Table` can't be used for these: its headers stay on the left before macOS 15,
/// whatever the figures under them do, and it has no rows of another kind.
///
///   LedgerTable(rows, columns: columns, selection: $draft.selection, sort: sort, isGroup: \.isAccount) { row, column in
///     switch column { … }  // a LedgerCell, or any view
///   } total: { column in … }
///   .contextMenu(forSelectionType: Row.ID.self) { ids in … } primaryAction: { ids in … }
///
/// `rows` are drawn in the order given: sort them by the order `sort` holds. A group row names the rows
/// under it, in bold, and can't be selected. The total stays at the bottom while the rows scroll.
struct LedgerTable<Row: Identifiable, ID: Hashable, Cell: View, Total: View>: View {
  @StateObject private var edges = LedgerTableEdges()
  let rows: [Row]
  let columns: LedgerColumns<ID>
  @Binding var selection: Row.ID?
  var sort: Binding<LedgerSort<ID>>?
  let isGroup: (Row) -> Bool
  let cell: (Row, ID) -> Cell
  let total: ((ID) -> Total)?

  init(
    _ rows: [Row], columns: LedgerColumns<ID>, selection: Binding<Row.ID?>, sort: Binding<LedgerSort<ID>>? = nil,
    isGroup: @escaping (Row) -> Bool = { _ in false }, @ViewBuilder cell: @escaping (Row, ID) -> Cell,
    @ViewBuilder total: @escaping (ID) -> Total
  ) {
    self.rows = rows
    self.columns = columns
    _selection = selection
    self.sort = sort
    self.isGroup = isGroup
    self.cell = cell
    self.total = total
  }

  init(
    _ rows: [Row], columns: LedgerColumns<ID>, selection: Binding<Row.ID?>, sort: Binding<LedgerSort<ID>>? = nil,
    isGroup: @escaping (Row) -> Bool = { _ in false }, @ViewBuilder cell: @escaping (Row, ID) -> Cell
  ) where Total == EmptyView {
    self.rows = rows
    self.columns = columns
    _selection = selection
    self.sort = sort
    self.isGroup = isGroup
    self.cell = cell
    total = nil
  }

  var body: some View {
    let first = rows.first?.id
    VStack(alignment: .leading, spacing: 0) {
      LedgerHeader(columns, sort: sort).padding(.top, 4)
        .overlay(alignment: .bottom) { Hairline(color: Studio.line) }
        .modifier(edges.inset)
      List(selection: $selection) {
        ForEach(rows) { row in
          let group = isGroup(row)
          LedgerRow(columns, strong: group, ruled: !group && row.id != first) { cell(row, $0) }
            .padding(.top, group && row.id != first ? 14 : 0)
            .onGeometryChange(for: LedgerTableEdges.Span.self) {
              let frame = $0.frame(in: .global)
              return LedgerTableEdges.Span(left: frame.minX, right: frame.maxX)
            } action: {
              edges.row = $0
            }
            .selectionDisabled(group)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        }
      }
      .listStyle(.inset).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 1)
      // The first row goes right under the header's hairline.
      .contentMargins(.top, 0, for: .scrollContent)
      if let total {
        LedgerTotalRow(columns, cell: total).padding(.bottom, 16).modifier(edges.inset)
      }
    }
    .onGeometryChange(for: LedgerTableEdges.Span.self) {
      let frame = $0.frame(in: .global)
      return LedgerTableEdges.Span(left: frame.minX, right: frame.maxX)
    } action: {
      edges.table = $0
    }
    .padding(.horizontal, Studio.margin - LedgerTableEdges.usual)
  }
}

/// Where the list puts its rows. It insets them by an amount that depends on the version of macOS, and on
/// the scroll bar when that's always shown, so the header and the total follow the rows.
@MainActor
private final class LedgerTableEdges: ObservableObject {
  struct Span: Equatable {
    var left: CGFloat = 0
    var right: CGFloat = 0
  }

  /// How far in macOS 26 puts a row, on each side: used until a row has been drawn.
  static let usual: CGFloat = 16
  @Published private(set) var left = usual
  @Published private(set) var right = usual
  var table = Span() { didSet { update() } }
  var row = Span() { didSet { update() } }

  var inset: some ViewModifier { LedgerTableInset(left: left, right: right) }

  private func update() {
    guard table.right > table.left, row.right > row.left else { return }
    let (left, right) = (row.left - table.left, table.right - row.right)
    // The two are measured one after the other while the window resizes: ignore a mix of old and new.
    guard (0...60).contains(left), (0...60).contains(right) else { return }
    if left != self.left { self.left = left }
    if right != self.right { self.right = right }
  }
}

private struct LedgerTableInset: ViewModifier {
  let left: CGFloat
  let right: CGFloat
  func body(content: Content) -> some View { content.padding(.leading, left).padding(.trailing, right) }
}
