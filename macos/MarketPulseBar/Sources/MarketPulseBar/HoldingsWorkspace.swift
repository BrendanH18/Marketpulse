import SwiftUI

final class HoldingsDraft: ObservableObject {
  @Published var selection: HoldingsRow.ID? {
    didSet { if selection != nil && closed != nil { closed = nil } }
  }
  /// A symbol that's no longer held, opened from somewhere else: it has details, but no row to select.
  @Published var closed: String?
  @Published var search = ""
  /// An `AssetClassOption` key, or "" for every class.
  @Published var assetClass = ""
  /// A symbol to select once the workspace has its rows.
  @Published var requested: String?

  func show(symbol: String) {
    search = ""
    assetClass = ""
    requested = symbol
  }

  func show(assetClass key: String) {
    search = ""
    assetClass = key
  }

  func clear() { (selection, closed, search, assetClass) = (nil, nil, "", "") }

  private var kept: HoldingsBook?

  /// What the table and the details are made from, kept until the portfolio changes.
  func book(_ payload: DesktopPayload, index: ActivityIndex?, ledger: Int, values: Int) -> HoldingsBook {
    let key = HoldingsBook.Key(ledger: ledger, values: values, privacy: payload.status.privacy)
    if let kept, kept.key == key { return kept }
    let book = HoldingsBook(payload, index: index, key: key, day: { shownDay($0) })
    kept = book
    return book
  }
}

/// What the table, its menus and the details can do. The window makes it, since the forms are its own.
struct HoldingsActions {
  let openDetails: () -> Void
  let toggleDetails: () -> Void
  let show: (Place) -> Void
  let record: (TransactionEntry?) -> Void
  let importCSV: () -> Void
  let addAccount: () -> Void
  let addAlert: (String) -> Void
  /// Opens an asset sheet, for the given symbol where it needs one.
  let editAsset: (DesktopSheet, String) -> Void
  let editEntry: (DesktopTransaction) -> Void
}

struct HoldingsWorkspace: View {
  @Environment(\.detailWidth) private var width
  let book: HoldingsBook
  let menu: MenuState
  @ObservedObject var draft: HoldingsDraft
  @Binding var accountFilter: Int
  let actions: HoldingsActions
  /// The column headers' sort, kept across launches. Value, largest first, until one is clicked.
  @AppStorage("holdingsSort") private var sort = LedgerSort<HoldingsColumn>.standard
  @AppStorage("holdingsGrouped") private var grouped = true

  private var status: StatusPayload { book.payload.status }
  private var filter: HoldingsFilter {
    HoldingsFilter(
      search: draft.search, account: accountFilter, assetClass: draft.assetClass, grouped: grouped, sort: sort)
  }
  /// Short of room, the controls use shorter words so that they stay on one line.
  private var narrow: Bool { width < 700 }

  private func columns(for table: HoldingsTable) -> LedgerColumns<HoldingsColumn> {
    LedgerColumns(
      [
        .text(.symbol, String(localized: "Holding"), sorts: .forward),
        .figure(
          .quantity, String(localized: "Quantity"), width: table.stale ? 136 : 112,
          about: String(localized: "How many you hold, and the price of one.")),
        .figure(
          .value, String(localized: "Value"), width: table.unrated ? 108 : 96, sorts: .reverse,
          about: String(localized: "What it's worth now, and its share of your net worth.")),
        .figure(
          .gain, String(localized: "Gain on cost"), width: 96, from: 600, sorts: .reverse,
          about: String(localized: "What it's worth over what you paid, at today's exchange rate.")),
        .figure(.today, String(localized: "Today"), width: 84, sorts: .reverse),
      ], in: width - 2 * Studio.margin)
  }

  var body: some View {
    let filter = self.filter
    let table = book.table(filter)
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 0) {
        if book.isEmpty {
          empty.padding(.horizontal, Studio.margin).padding(.top, 8)
        } else {
          FilterBar(clear: accountFilter != 0 || !draft.assetClass.isEmpty ? clear : nil) {
            filters
          } trailing: {
            LedgerSearchField(prompt: String(localized: "Search holdings"), text: $draft.search)
            addAsset(compact: narrow)
          }.padding(.horizontal, Studio.margin).padding(.top, 12).padding(.bottom, 8)
          if table.rows.isEmpty {
            EmptyLine(String(localized: "No matching holdings")) {
              Button("Clear filters", action: clear)
            }.padding(.horizontal, Studio.margin)
          } else {
            list(table)
          }
        }
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .onChange(of: draft.requested, initial: true) { _, symbol in
        guard let symbol else { return }
        draft.requested = nil
        open(symbol) { proxy.scrollTo($0) }
      }
    }
    // The same holding stays selected when it's in another row: its account's, or the one for all of them.
    .onChange(of: filter) { _, filter in
      if let id = draft.selection, let row = book.table(filter).counterpart(of: id), row != id { draft.selection = row }
    }
  }

  private func open(_ symbol: String, scroll: @escaping (HoldingsRow.ID) -> Void) {
    if let id = book.table(filter).row(symbol: symbol) {
      draft.selection = id
      // Once the table has its rows.
      Task { @MainActor in scroll(id) }
    } else {
      draft.selection = nil
      draft.closed = symbol
    }
    actions.openDetails()
  }

  private func clear() {
    draft.search = ""
    draft.assetClass = ""
    accountFilter = 0
  }

  // MARK: Controls

  @ViewBuilder private var filters: some View {
    if book.payload.accounts.count > 1 {
      FilterMenu(
        String(localized: "Account"), selection: $accountFilter,
        options: [.init(id: 0, label: String(localized: "All accounts"))]
          + book.payload.accounts.map { .init(id: $0.id, label: $0.name) })
      // One account's holdings are a single group.
      if accountFilter == 0 {
        FilterMenu(
          String(localized: "Grouping"), selection: $grouped,
          options: [
            .init(id: true, label: narrow ? String(localized: "By account") : String(localized: "Grouped by account")),
            .init(id: false, label: String(localized: "Not grouped")),
          ], narrows: false)
      }
    }
    let classes = book.classes
    if classes.count > 1 {
      FilterMenu(
        String(localized: "Asset class"), selection: $draft.assetClass,
        options: [.init(id: "", label: String(localized: "All classes"))]
          + classes.map { .init(id: $0.key, label: $0.localizedLabel) })
    }
  }

  private func addAsset(compact: Bool) -> some View {
    let name = String(localized: "Add asset")
    let about = String(
      localized:
        "Add something the market can't price: a GIC or bond valued by its interest, or an asset you value yourself.")
    return Group {
      if compact {
        IconMenu(name: name, icon: "plus", about: about) { assetKinds }
      } else {
        Menu {
          assetKinds
        } label: {
          Label(name, systemImage: "plus")
        }.fixedSize().help(about)
      }
    }.disabled(book.payload.accounts.isEmpty || book.payload.assets == nil).needsEditing()
  }

  @ViewBuilder private var assetKinds: some View {
    Button("GIC or bond…") { actions.editAsset(.fixedAsset, "") }
    Button("Property or other asset…") { actions.editAsset(.manualAsset, "") }
  }

  @ViewBuilder private var empty: some View {
    if book.payload.accounts.isEmpty {
      EmptyLine(
        String(localized: "Add an account, then record a transaction or import your broker's CSV.")
      ) {
        Button("Add account…", action: actions.addAccount).prominentButton().needsEditing()
      }
    } else {
      EmptyLine(String(localized: "Record a buy or import transactions to see your holdings.")) {
        HStack(spacing: 8) {
          Button("Record trade…") { actions.record(TransactionEntry(type: "BUY")) }.prominentButton().needsEditing()
          Button("Import CSV…", action: actions.importCSV).needsEditing()
          addAsset(compact: false)
        }
      }
    }
  }

  // MARK: Table

  private func list(_ table: HoldingsTable) -> some View {
    LedgerTable(
      table.rows, columns: columns(for: table), selection: $draft.selection, sort: $sort, isGroup: \.isAccount
    ) {
      row, column in
      cell(column, row)
    } total: { column in
      cell(column, table.total)
    }
    .contextMenu(forSelectionType: HoldingsRow.ID.self) { ids in
      if ids.count == 1, let id = ids.first { HoldingMenu(book: book, menu: menu, id: id, actions: actions) }
    } primaryAction: { ids in
      if !ids.isEmpty { actions.openDetails() }
    }
    .onKeyPress(.space) {
      guard draft.selection != nil else { return .ignored }
      actions.toggleDetails()
      return .handled
    }
    .onExitCommand {
      draft.selection = nil
      draft.closed = nil
    }
  }

  @ViewBuilder private func cell(_ column: HoldingsColumn, _ row: HoldingsRow) -> some View {
    switch column {
    case .symbol:
      LedgerCell(
        row.title, detail: uncounted(row.unvalued) ?? row.detail,
        detailTint: row.unvalued > 0 ? Studio.caution : Studio.muted
      ).help(
        row.unvalued > 0
          ? String(localized: "What has no price or no exchange rate isn't in these totals.") : row.explained)
    case .quantity: if let quantity = row.quantity { quantityCell(row, quantity) }
    case .value: valueCell(row)
    case .gain: changeCell(row, row.gain, row.gainPct)
    case .today: changeCell(row, row.dayChange, row.dayChangePct)
    }
  }

  private func quantityCell(_ row: HoldingsRow, _ quantity: Double) -> some View {
    let held =
      status.privacy ? Format.mask : row.isCash ? Format.grouped(quantity, decimals: 2) : Format.units(quantity)
    let price = row.shownPrice.map { String(localized: "at \($0)") } ?? (row.isCash ? row.currency : "")
    let cached = row.stale ? row.shownPrice.map { String(localized: "\($0) · cached") } : nil
    return LedgerCell(
      held, detail: cached ?? price, detailTint: row.stale ? Studio.caution : Studio.muted,
      // In words, so a cached price never depends on its colour.
      spoken: ["\(held) \(price)", row.note].compactMap { $0 }.joined(separator: ". ")
    ).help(row.note ?? "")
  }

  private func valueCell(_ row: HoldingsRow) -> some View {
    let value = Format.money(row.value, status.base, privacy: status.privacy)
    let share = row.weight.map(book.payload.shownShare)
    return LedgerCell(
      value, detail: row.missing?.label ?? share, tint: row.value == nil ? Studio.muted : Studio.text,
      spoken: status.privacy ? nil : share.map { String(localized: "\(value), \($0) of net worth") }
    ).help(row.missing?.explanation(row.id.symbol ?? row.detail) ?? "")
  }

  /// Blank where there can't be one: cash has no gain, and neither does an account that holds only cash.
  @ViewBuilder private func changeCell(_ row: HoldingsRow, _ value: Double?, _ percent: Double?) -> some View {
    if value != nil || row.unvalued > 0 || !(row.isCash || row.isAccount) {
      LedgerCell.change(
        value, Format.money(value, status.base, privacy: status.privacy, sign: true), detail: percent.map(Format.pct),
        privacy: status.privacy)
    }
  }

  private func uncounted(_ count: Int) -> String? {
    switch count {
    case 0: nil
    case 1: String(localized: "1 not counted")
    default: String(localized: "\(count) not counted")
    }
  }
}

extension HoldingsRow {
  /// The price of one with its currency, masked when it's the owner's own figure. nil without one.
  var shownPrice: String? {
    guard let price else { return nil }
    if masksPrice { return Format.mask }
    return "\(isCash ? Format.rate(price) : Format.unitPrice(price)) \(currency)"
  }
}

extension HoldingsRow.Missing {
  var label: String {
    switch self {
    case .price: String(localized: "No price")
    case .rate: String(localized: "No exchange rate")
    }
  }

  func explanation(_ name: String) -> String {
    switch self {
    case .price:
      String(localized: "No quote provider has a price for \(name). Check that its symbol is right.")
    case .rate:
      String(localized: "The exchange rate for \(name) couldn't be loaded. It's asked for again at each refresh.")
    }
  }
}

/// What can be done with a row, from the table's context menu.
struct HoldingMenu: View {
  let book: HoldingsBook
  let menu: MenuState
  let id: HoldingsRow.ID
  let actions: HoldingsActions

  var body: some View {
    switch id {
    case .position(let account, let symbol):
      security(symbol, account: account)
    case .security(let symbol):
      security(symbol, account: nil)
    case .cash(let account, let currency):
      Button("Record deposit…") { actions.record(.deposit(currency, account: account)) }.needsEditing(menu)
      if account != 0 {
        Button("Show account") { actions.show(.account(account)) }
      }
    case .account, .total: EmptyView()
    }
  }

  @ViewBuilder private func security(_ symbol: String, account: Int?) -> some View {
    Button("Record trade…") { actions.record(book.trade(symbol, account: account)) }.needsEditing(menu)
    if book.asset(symbol)?.valuedByOwner != true {
      Button("New alert…") { actions.addAlert(symbol) }.needsEditing(menu)
    }
    Button("Show in Activity") { actions.show(.activity(symbol)) }
    Divider()
    if book.asset(symbol)?.manual == true {
      Button("Update value…") { actions.editAsset(.valuation, symbol) }.needsEditing(menu)
    }
    AssetActions(book: book, menu: menu, symbol: symbol, actions: actions)
  }
}

/// What can be changed about any symbol: in the table's context menu and in the details.
struct AssetActions: View {
  let book: HoldingsBook
  let menu: MenuState
  let symbol: String
  let actions: HoldingsActions

  var body: some View {
    Button("Change asset class…") { actions.editAsset(.assetClass, symbol) }
      .disabled(book.payload.assets == nil).needsEditing(menu)
    Button("Foreign property (T1135)…") { actions.editAsset(.foreignProperty, symbol) }
      .disabled(book.payload.assets == nil).needsEditing(menu)
  }
}

extension DesktopAsset {
  /// Nothing quotes it, so an alert on it would never go off.
  var valuedByOwner: Bool { manual || fixedIncome }
}

extension HoldingsBook {
  /// The form to start a trade of a symbol from, which chooses the account when none is given.
  func trade(_ symbol: String, account: Int?) -> TransactionEntry {
    TransactionEntry(type: "BUY", account: account.map(String.init) ?? "", symbol: symbol)
  }
}

extension TransactionEntry {
  /// Account 0 is none in particular.
  static func deposit(_ currency: String, account: Int) -> TransactionEntry {
    TransactionEntry(type: "DEPOSIT", account: account == 0 ? "" : String(account), currency: currency)
  }
}
