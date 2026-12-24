import SwiftUI

/// Something the command palette can open or do.
struct PaletteItem: Identifiable {
  typealias Action = @MainActor (StatusModel, PortfolioWindowDraft) -> Void

  /// What's at the end of the row.
  enum Trailing {
    /// An amount or a count.
    case figure(String)
    case shortcut(String)
    /// Something to look at, such as a triggered alert.
    case flag(String)

    var text: String {
      switch self {
      case .figure(let text), .shortcut(let text), .flag(let text): text
      }
    }
  }

  /// Kept under Recent, so it names what it opens and never has an amount.
  let id: String
  let icon: String
  let title: String
  /// Muted, after the title.
  let detail: String
  let trailing: Trailing?
  let names: PaletteNames
  let action: Action

  /// `name` is searched along with the title. So are `also`, words the row doesn't show: they're in English
  /// and French, whichever language the app is in.
  init(
    _ id: String, _ icon: String, _ title: String, name: String = "", detail: String = "", also: [String] = [],
    trailing: Trailing? = nil, action: @escaping Action
  ) {
    self.id = id
    self.icon = icon
    self.title = title
    self.detail = detail
    self.trailing = trailing
    names = PaletteNames(title, name, also: also)
    self.action = action
  }

  /// What VoiceOver reads.
  var spoken: String { [title, detail, trailing?.text ?? ""].filter { !$0.isEmpty }.joined(separator: ", ") }
}

struct PaletteSection: Identifiable {
  enum Group { case recent, go, act, transactions }
  let id: Group
  let items: [PaletteItem]

  var title: String {
    switch id {
    case .recent: String(localized: "Recent")
    case .go: String(localized: "Go to")
    case .act: String(localized: "Do")
    case .transactions: String(localized: "Transactions")
    }
  }
}

/// Everything the palette can find, listed once when it opens and again when the portfolio changes under
/// it. A letter typed only searches the list.
struct PaletteCatalog {
  private static let placeLimit = 8
  private static let actionLimit = 6
  private static let entryLimit = 4
  private static let transactionLimit = 5
  private static let recentLimit = 5

  private let workspaces: [PaletteItem]
  /// Holdings, accounts, what was held before, the watchlist and the alerts.
  private let places: [PaletteItem]
  private let actions: [PaletteItem]
  private let payload: DesktopPayload?
  private let index: ActivityIndex?
  /// Every symbol the user has or watches, with what can be recorded for it.
  private let symbols: [Symbol]
  private let canEdit: Bool
  /// Not in the demo: its symbols and accounts aren't the user's.
  let remembers: Bool

  private struct Symbol {
    let code: String
    let held: Bool
    /// The market prices it, so it can have an alert.
    let priced: Bool
  }

  /// `details` says whether the selected row's details are showing, nil when nothing is selected.
  @MainActor
  init(_ model: StatusModel, details: Bool?, toggleDetails: @escaping () -> Void) {
    let payload = model.desktop
    let canEdit = model.canEdit
    self.payload = payload
    self.canEdit = canEdit
    index = model.activityIndex
    remembers = !model.demo
    workspaces = Workspace.allCases.map { workspace in
      PaletteItem(
        "workspace \(workspace.rawValue)", workspace.icon, workspace.title,
        also: [workspace.rawValue] + Self.words(for: workspace),
        trailing: workspace.shortcut.map { .shortcut("⌘\($0.key.character)") }
      ) { _, window in window.show(.workspace(workspace)) }
    }
    var symbols: [Symbol] = []
    places = payload.map { Self.places(in: $0, symbols: &symbols) } ?? []
    self.symbols = symbols
    actions =
      (canEdit ? Self.entries + Self.ledger : [])
      + Self.app(model, canEdit: canEdit, details: details, toggleDetails: toggleDetails)
  }

  /// Whether an item can be listed again later. One made for what was typed, such as an entry, can't.
  func lists(_ id: String) -> Bool {
    [workspaces, places, actions].contains { $0.contains { $0.id == id } }
  }

  // MARK: Finding

  /// What to list for what's typed. Best answers first, group by group; entries are always last.
  func sections(for typed: String, recent: [String]) -> [PaletteSection] {
    let query = PaletteQuery(typed)
    guard !query.isEmpty else { return start(recent: recent) }
    let (goTo, toDo) = (workspaces + places, actions)
    let (found, doable) = (ranked(goTo, query, recent), ranked(toDo, query, recent))
    let placeMatch = found.first?.match
    var doingMatch = doable.first?.match
    let loosest = query.loosest(best: min(placeMatch ?? .letters, doingMatch ?? .letters))
    let places = found.prefix(Self.placeLimit).filter { $0.match <= loosest }.map { goTo[$0.row] }
    var doing = doable.prefix(Self.actionLimit).filter { $0.match <= loosest }.map { toDo[$0.row] }
    let named = symbol(query)
    if canEdit, let named { doing = Self.about(named) + doing }
    let entries = typedEntries(query)
    if !entries.isEmpty {
      doing = entries + doing
      doingMatch = .whole
    }
    let go = PaletteSection(id: .go, items: places)
    let act = PaletteSection(id: .act, items: doing)
    let actFirst = doingMatch.map { match in placeMatch.map { match < $0 } ?? true } ?? false
    let transactions = PaletteSection(id: .transactions, items: transactions(query, named))
    return ((actFirst ? [act, go] : [go, act]) + [transactions]).filter { !$0.items.isEmpty }
  }

  /// Before anything is typed: what was opened last, and the workspaces.
  private func start(recent: [String]) -> [PaletteSection] {
    // Every workspace is listed anyway.
    let known = Dictionary((places + actions).map { ($0.id, $0) }) { first, _ in first }
    let last = recent.compactMap { known[$0] }.prefix(Self.recentLimit)
    return [PaletteSection(id: .recent, items: Array(last)), PaletteSection(id: .go, items: workspaces)]
      .filter { !$0.items.isEmpty }
  }

  private func ranked(
    _ items: [PaletteItem], _ query: PaletteQuery, _ recent: [String]
  ) -> [(row: Int, match: PaletteMatch)] {
    let rows = Dictionary(items.enumerated().map { ($1.id, $0) }) { first, _ in first }
    return query.ranked(items.map(\.names), recent: recent.compactMap { rows[$0] })
  }

  /// "buy 10 xeqt 35.10": opens the form with that in it. It never saves. One for each account or number it
  /// can mean.
  private func typedEntries(_ query: PaletteQuery) -> [PaletteItem] {
    guard canEdit, let payload else { return [] }
    let entries = TypedEntry.parse(query.text, accounts: payload.accounts, symbols: symbols.map(\.code))
    return entries.prefix(Self.entryLimit).enumerated().compactMap { index, entry in
      guard let sentence = entry.sentence(accounts: payload.accounts) else { return nil }
      return PaletteItem(
        "typed entry \(index)", "plus", "\(sentence)…", detail: String(localized: "Check it, then save")
      ) { $1.record(entry) }
    }
  }

  /// The one symbol that starts with what's typed.
  private func symbol(_ query: PaletteQuery) -> Symbol? {
    let code = query.text.uppercased()
    guard code.count > 1 else { return nil }
    let named = symbols.filter { $0.code.hasPrefix(code) }
    return named.first { $0.code == code } ?? (named.count == 1 ? named[0] : nil)
  }

  /// What can be done with a symbol.
  private static func about(_ symbol: Symbol) -> [PaletteItem] {
    let name = symbol.code
    func record(_ type: String, _ title: String) -> PaletteItem {
      PaletteItem("record \(type) \(name)", "plus", title) { $1.record(TransactionEntry(type: type, symbol: name)) }
    }
    var items = [record("BUY", String(localized: "Record a purchase of \(name)…"))]
    if symbol.held { items.append(record("SELL", String(localized: "Record a sale of \(name)…"))) }
    if symbol.priced {
      items.append(
        PaletteItem("alert \(name)", "bell", String(localized: "New alert for \(name)…")) { _, window in
          window.alertSymbol = name
          window.sheet = .alert
        })
    }
    return items
  }

  private func transactions(_ query: PaletteQuery, _ symbol: Symbol?) -> [PaletteItem] {
    guard let payload, let index else { return [] }
    // "nv" is the start of NVDA, and also inside US Investing. "int" could be INTC or interest. Two letters
    // that aren't a symbol's are inside too many entries.
    let typed = ActivityIndex.folded(query.text)
    let isType = TransactionEntry.types.contains {
      ActivityIndex.folded(TransactionEntry.label($0)).starts(with: typed)
    }
    let code = isType ? nil : symbol?.code
    guard code != nil || typed.count > 2 else { return [] }
    let text = code ?? query.text
    let found = index.positions(of: text).filter(payload.activity.indices.contains)
    var items = found.prefix(Self.transactionLimit).map { position in
      let entry = payload.activity[position]
      let title = [TransactionEntry.label(entry.type), entry.symbol].filter { !$0.isEmpty }.joined(separator: " ")
      let detail = "\(shownDay(entry.date)), \(accountName(entry.accountId, payload))"
      return PaletteItem(
        "transaction \(entry.id)", Workspace.activity.icon, title, detail: detail,
        trailing: payload.status.privacy ? nil : .figure(activityAmount(entry, privacy: false))
      ) { $1.show(.transaction(entry.id)) }
    }
    if found.count > items.count {
      items.append(
        PaletteItem(
          "all transactions", "magnifyingglass", String(localized: "Show all in Activity"),
          trailing: .figure(found.count.formatted())
        ) { $1.show(.activity(text)) })
    }
    return items
  }

  // MARK: Go to

  private static func words(for workspace: Workspace) -> [String] {
    switch workspace {
    case .overview: ["net worth", "home", "valeur nette", "accueil"]
    case .performance: ["returns", "rendement"]
    case .holdings: ["positions", "stocks", "placements"]
    case .allocation: ["targets", "mix", "cibles"]
    case .watchlist: ["alerts", "quotes", "alertes", "cours"]
    case .activity: ["transactions", "history", "opérations", "historique"]
    case .accounts: ["contribution room", "droits de cotisation"]
    case .income: ["dividends", "interest", "dividendes", "intérêts"]
    case .tax: ["capital gains", "acb", "gains en capital", "pbr", "impôt"]
    case .automation: ["backups", "restore", "sauvegardes", "restaurer"]
    }
  }

  private static func places(in payload: DesktopPayload, symbols: inout [Symbol]) -> [PaletteItem] {
    let (status, base) = (payload.status, payload.status.base)
    // Left out rather than masked: there's nothing to read in a column of dots.
    func money(_ value: Double?) -> PaletteItem.Trailing? {
      status.privacy ? nil : value.map { .figure(Format.money($0, base, privacy: false)) }
    }
    func joined(_ parts: String...) -> String { parts.filter { !$0.isEmpty }.joined(separator: ", ") }
    let positions = Dictionary(grouping: payload.positions, by: \.symbol)
    let securities = payload.securities ?? []
    let holdings = securities.map { security in
      let held = positions[security.symbol] ?? []
      let place =
        held.count == 1
        ? String(localized: "in \(accountName(held[0].accountId, payload))")
        : held.isEmpty ? String(localized: "no longer held") : String(localized: "in \(security.accounts) accounts")
      let name = security.name == security.symbol ? "" : security.name
      return PaletteItem(
        "holding \(security.symbol)", Workspace.holdings.icon, security.symbol, name: name,
        detail: joined(name, place), trailing: security.held ? money(security.value) : nil
      ) { $1.show(.holding(security.symbol)) }
    }
    symbols = securities.map { Symbol(code: $0.symbol, held: $0.held, priced: $0.kind == "market") }
    let accounts = payload.accounts.map { account in
      let type = DesktopAccount.typeLabel(account.type)
      return PaletteItem(
        "account \(account.id)", Workspace.accounts.icon, account.name, name: type,
        detail: joined(type == account.name ? "" : type, account.institution),
        also: [account.type, account.institution], trailing: money(payload.value(of: account))
      ) { $1.show(.account(account.id)) }
    }
    let watchlist = String(localized: "in Watchlist")
    let owned = Set(securities.map(\.symbol))
    let quotes = Dictionary(status.watchlist.map { ($0.symbol, $0.name) }) { first, _ in first }
    let watched = (payload.watchlistSymbols ?? status.watchlist.map(\.symbol)).filter { !owned.contains($0) }
    symbols += watched.map { Symbol(code: $0, held: false, priced: true) }
    let watches = watched.map { symbol in
      let name = quotes[symbol].flatMap { $0 == symbol ? nil : $0 } ?? ""
      return PaletteItem(
        "watched \(symbol)", Workspace.watchlist.icon, symbol, name: name, detail: joined(name, watchlist)
      ) { $1.show(.workspace(.watchlist)) }
    }
    let alerts = payload.alerts.filter { $0.active || !$0.triggeredAt.isEmpty }.map { alert in
      let state = WatchlistAlertState(alert)
      return PaletteItem(
        "price alert \(alert.id)", "bell", alert.words, detail: watchlist,
        trailing: state.isTriggered ? .flag(state.label) : nil
      ) { $1.show(.workspace(.watchlist)) }
    }
    let now = holdings.enumerated().filter { securities[$0.offset].held }.map(\.element)
    let before = holdings.enumerated().filter { !securities[$0.offset].held }.map(\.element)
    return now + accounts + before + watches + alerts
  }

  // MARK: Do

  /// The transaction form on each type.
  private static var entries: [PaletteItem] {
    func record(_ type: String, _ title: String, _ also: String...) -> PaletteItem {
      PaletteItem("record \(type)", "plus", title, also: also) { $1.record(TransactionEntry(type: type)) }
    }
    return [
      PaletteItem(
        "record", "plus", String(localized: "Record transaction…"), also: ["add", "new", "ajouter", "nouvelle"],
        trailing: .shortcut("⌘N")
      ) { $1.record() },
      record("BUY", String(localized: "Record a purchase…"), "buy", "bought", "acheter"),
      record("SELL", String(localized: "Record a sale…"), "sell", "sold", "vendre"),
      record("DIVIDEND", String(localized: "Record a dividend…")),
      record("DEPOSIT", String(localized: "Record a deposit…"), "contribution", "déposer", "cotisation"),
      record("WITHDRAWAL", String(localized: "Record a withdrawal…"), "retirer"),
      record("INTEREST", String(localized: "Record interest…")),
      record("FEE", String(localized: "Record a fee…")),
      record("DRIP", String(localized: "Record a reinvested dividend…"), "drip"),
      record("TRANSFER", String(localized: "Record a transfer in kind…"), "move", "transférer"),
      record("SPLIT", String(localized: "Record a stock split…"), "consolidation"),
      record("ROC", String(localized: "Record a return of capital…"), "roc"),
    ]
  }

  /// Everything else that writes to the ledger or a file.
  private static var ledger: [PaletteItem] {
    func sheet(
      _ sheet: DesktopSheet, _ icon: String, _ title: String, _ also: String...,
      before: ((PortfolioWindowDraft) -> Void)? = nil
    ) -> PaletteItem {
      PaletteItem("sheet \(sheet.rawValue)", icon, title, also: also) { _, window in
        before?(window)
        window.sheet = sheet
      }
    }
    return [
      PaletteItem(
        "import", "square.and.arrow.down", String(localized: "Import CSV…"), also: ["broker", "courtier"],
        trailing: .shortcut("⌘I")
      ) { model, _ in model.chooseImport() },
      PaletteItem(
        "export", "square.and.arrow.up", String(localized: "Export ledger…"), also: ["save", "csv", "enregistrer"],
        trailing: .shortcut("⌘E")
      ) { model, _ in model.exportLedger() },
      PaletteItem(
        "back up", "externaldrive", String(localized: "Back up now"), also: ["backup", "save", "copie de sauvegarde"]
      ) { model, _ in model.backUp() },
      sheet(.targets, "chart.pie", String(localized: "Set targets…"), "allocation", "rebalance", "cibles"),
      sheet(
        .alert, "bell", String(localized: "New alert…"), "create", "price alert", "créer",
        before: { $0.alertSymbol = "" }),
      sheet(.account, "building.columns", String(localized: "Add account…"), "new", "create", "nouveau", "créer"),
      sheet(.room, "building.columns", String(localized: "Set contribution room…"), "tfsa", "rrsp", "celi", "reer"),
      sheet(.fixedAsset, "plus", String(localized: "Add a GIC or bond…"), "fixed income", "certificate", "revenu fixe"),
      sheet(
        .manualAsset, "plus", String(localized: "Add an asset you value yourself…"), "property", "pension", "immobilier"
      ),
    ]
  }

  /// What works on the app itself, most of it without writing to the ledger.
  @MainActor private static func app(
    _ model: StatusModel, canEdit: Bool, details: Bool?, toggleDetails: @escaping () -> Void
  ) -> [PaletteItem] {
    let demo = model.demo
    var items = [
      PaletteItem(
        "refresh", "arrow.clockwise", String(localized: "Refresh"), also: ["update prices", "mettre à jour"],
        trailing: .shortcut("⌘R")
      ) { model, _ in model.refresh() }
    ]
    if canEdit {
      let hidden = model.status?.privacy ?? false
      items.append(
        PaletteItem(
          "privacy", hidden ? "eye" : "eye.slash",
          hidden ? String(localized: "Show amounts") : String(localized: "Hide amounts"),
          also: ["privacy", "confidentialité"], trailing: .shortcut("⇧⌘H")
        ) { model, _ in model.togglePrivacy() })
    }
    if let details {
      items.append(
        PaletteItem(
          "details", "sidebar.trailing",
          details ? String(localized: "Hide details") : String(localized: "Show details"),
          also: ["panel", "panneau"], trailing: .shortcut("⌥⌘I")
        ) { _, _ in toggleDetails() })
    }
    if !demo {
      items.append(
        PaletteItem("terminal", "terminal", String(localized: "Open in Terminal"), also: ["tui"]) { model, _ in
          model.openTUI()
        })
    }
    items.append(
      PaletteItem(
        "settings", "gearshape", String(localized: "Settings…"), also: ["preferences", "préférences"],
        trailing: .shortcut("⌘,")
      ) { model, _ in model.showSettingsWindow() })
    if StatusModel.updatesSupported && model.checkForUpdates && !demo {
      items.append(
        PaletteItem("updates", "arrow.down.circle", String(localized: "Check for updates…"), also: ["version"]) {
          model, _ in model.checkForUpdatesInSettings()
        })
    }
    if demo {
      if !model.demoOnly {
        items.append(
          PaletteItem("leave demo", "xmark.circle", String(localized: "Leave the demo"), also: ["démo"]) { model, _ in
            model.leaveDemo()
          })
      }
    } else if model.canEnterDemo {
      items.append(
        PaletteItem("demo", "play.rectangle", String(localized: "Explore a demo portfolio"), also: ["démo"]) {
          model, _ in model.enterDemo()
        })
    }
    items.append(
      PaletteItem("welcome", "hand.wave", String(localized: "Welcome to MarketPulse"), also: ["help", "aide"]) {
        model, _ in model.showWelcome()
      })
    return items
  }
}
