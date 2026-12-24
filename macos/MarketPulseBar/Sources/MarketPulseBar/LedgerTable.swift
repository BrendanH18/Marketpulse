import Combine
import SwiftUI

/// A long table with a selection: the columns of LedgerColumns.swift in a `Table`, which draws only the
/// rows on screen and brings the arrow keys, the selection's own colours and VoiceOver's row navigation.
/// The `Table` has a single column, a whole `LedgerRow`, under a header of ours: its own headers stay on
/// the left before macOS 15, whatever the figures under them do. Not a `List`: that one measures every
/// row it holds, and took seconds to open 5,000 of them where this takes a quarter of one.
///
///   LedgerTable(rows, columns: columns, selection: $draft.selection, sort: sort, isGroup: \.isAccount) { row, column in
///     switch column { … }  // a LedgerCell, or any view
///   } total: { column in … }
///   .contextMenu(forSelectionType: Row.ID.self) { ids in … } primaryAction: { ids in … }
///
/// The selection is one row's ID, or a set of them where several can be selected, which a table with groups
/// can't. `rows` are drawn in the order given: sort them by the order `sort` holds. A group row names the rows
/// under it, in bold, and can't be selected; leave `isGroup` out for a table of thousands of rows. The
/// total stays at the bottom while the rows scroll, and they fade into it while there are more.
struct LedgerTable<Row: Identifiable, ID: Hashable, Cell: View, Total: View>: View {
  @StateObject private var edges = LedgerTableEdges()
  let rows: [Row]
  let columns: LedgerColumns<ID>
  let selection: Selection
  var sort: Binding<LedgerSort<ID>>?
  let isGroup: ((Row) -> Bool)?
  let cell: (Row, ID) -> Cell
  let total: ((ID) -> Total)?
  /// A row to scroll to, for one that was asked for by name rather than clicked.
  var revealed: Row.ID?

  enum Selection {
    case one(Binding<Row.ID?>)
    case several(Binding<Set<Row.ID>>)
  }

  init(
    _ rows: [Row], columns: LedgerColumns<ID>, selection: Binding<Row.ID?>, sort: Binding<LedgerSort<ID>>? = nil,
    isGroup: ((Row) -> Bool)? = nil, @ViewBuilder cell: @escaping (Row, ID) -> Cell,
    @ViewBuilder total: @escaping (ID) -> Total
  ) {
    self.rows = rows
    self.columns = columns
    self.selection = .one(selection)
    self.sort = sort
    self.isGroup = isGroup
    self.cell = cell
    self.total = total
  }

  init(
    _ rows: [Row], columns: LedgerColumns<ID>, selection: Binding<Row.ID?>, sort: Binding<LedgerSort<ID>>? = nil,
    isGroup: ((Row) -> Bool)? = nil, @ViewBuilder cell: @escaping (Row, ID) -> Cell
  ) where Total == EmptyView {
    self.rows = rows
    self.columns = columns
    self.selection = .one(selection)
    self.sort = sort
    self.isGroup = isGroup
    self.cell = cell
    total = nil
  }

  init(
    _ rows: [Row], columns: LedgerColumns<ID>, selection: Binding<Set<Row.ID>>,
    sort: Binding<LedgerSort<ID>>? = nil, revealed: Row.ID? = nil, @ViewBuilder cell: @escaping (Row, ID) -> Cell
  ) where Total == EmptyView {
    self.rows = rows
    self.columns = columns
    self.selection = .several(selection)
    self.sort = sort
    self.revealed = revealed
    self.cell = cell
    isGroup = nil
    total = nil
  }

  var body: some View {
    let first = rows.first?.id
    VStack(alignment: .leading, spacing: 0) {
      LedgerHeader(columns, sort: sort).padding(.top, 4)
        .overlay(alignment: .bottom) { Hairline(color: Studio.line) }
        .modifier(edges.inset)
      ScrollViewReader { scroller in
        Group {
          switch selection {
          case .one(let selection):
            if let isGroup {
              Table(of: Row.self, selection: selection) {
                column(first: first)
              } rows: {
                ForEach(rows) { TableRow($0).selectionDisabled(isGroup($0)) }
              }
            } else {
              // Rows given one by one, as above, are all gone through on every change: with 20,000 of them,
              // moving the selection took 200 ms instead of 5.
              Table(rows, selection: selection) { column(first: first) }
            }
          case .several(let selection):
            Table(rows, selection: selection) { column(first: first) }
          }
        }
        .onChange(of: revealed, initial: true) { _, row in
          guard let row else { return }
          // Once the table has its rows.
          DispatchQueue.main.async { scroller.scrollTo(row, anchor: .center) }
        }
      }
      .tableStyle(.inset(alternatesRowBackgrounds: false)).tableColumnHeaders(.hidden).scrollContentBackground(.hidden)
      .overlay(alignment: .bottom) { if total != nil { LedgerTableFade(end: edges.end) } }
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

  private func column(first: Row.ID?) -> some TableColumnContent<Row, Never> {
    TableColumn("") { row in
      let group = isGroup?(row) ?? false
      // The table draws the hairlines, and has 4 points of its own over and under each row.
      LedgerRow(columns, strong: group, ruled: false, padding: 2) { cell(row, $0) }
        .padding(.top, group && row.id != first ? 14 : 0)
        .onGeometryChange(for: LedgerTableEdges.Span.self) {
          let frame = $0.frame(in: .global)
          return LedgerTableEdges.Span(left: frame.minX, right: frame.maxX)
        } action: {
          edges.row = $0
        }
        .background { if total != nil && row.id == first { LedgerTableFinder(end: edges.end) } }
    }
  }
}

/// Over the last rows shown while there are more under them. Without it, a total under the first ones reads as
/// theirs, and cuts a row in two.
private struct LedgerTableFade: View {
  @ObservedObject var end: LedgerTableEnd

  var body: some View {
    if end.more {
      LinearGradient(colors: [Studio.background.opacity(0), Studio.background], startPoint: .top, endPoint: .bottom)
        .frame(height: 20).allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}

/// Whether a table has rows under the last one shown. SwiftUI doesn't say where a `Table` is scrolled to, so
/// this asks the scroll view it's made of.
@MainActor
private final class LedgerTableEnd: ObservableObject {
  @Published private(set) var more = false
  private weak var scroll: NSScrollView?
  private var changes: AnyCancellable?

  func follow(_ scroll: NSScrollView?) {
    guard let scroll, scroll !== self.scroll, let rows = scroll.documentView else { return }
    self.scroll = scroll
    let shown = scroll.contentView
    (shown.postsBoundsChangedNotifications, shown.postsFrameChangedNotifications) = (true, true)
    rows.postsFrameChangedNotifications = true
    let center = NotificationCenter.default
    // After the layout that sends them: a view can't change while the others are laid out.
    changes = Publishers.Merge3(
      center.publisher(for: NSView.boundsDidChangeNotification, object: shown),
      center.publisher(for: NSView.frameDidChangeNotification, object: shown),
      center.publisher(for: NSView.frameDidChangeNotification, object: rows)
    )
    .map { _ in }.prepend(()).receive(on: DispatchQueue.main)
    .sink { [weak self] in self?.update() }
  }

  private func update() {
    guard let scroll, let rows = scroll.documentView else { return }
    // Not for the few points of space under the last one.
    let more = rows.bounds.maxY - scroll.documentVisibleRect.maxY > 8
    if more != self.more { self.more = more }
  }
}

/// Behind a row, to find the scroll view around it.
private struct LedgerTableFinder: NSViewRepresentable {
  let end: LedgerTableEnd

  final class Finder: NSView {
    var end: LedgerTableEnd?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      end?.follow(enclosingScrollView)
    }
  }

  func makeNSView(context: Context) -> Finder {
    let view = Finder()
    view.end = end
    return view
  }

  func updateNSView(_ view: Finder, context: Context) {}
}

/// Where the table puts its rows. It insets them by an amount that depends on the version of macOS, and on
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
  /// Read by the fade alone: the table isn't redrawn when it changes.
  let end = LedgerTableEnd()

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
