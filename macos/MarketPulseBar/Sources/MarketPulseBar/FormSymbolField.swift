import SwiftUI

/// A symbol the app already knows: held, watched, saved as an asset, traded before or alerted on.
struct SymbolSuggestion: Identifiable, Equatable {
  var id: String { symbol }
  let symbol: String
  /// The holding's or asset's name; "" when the app has none.
  let name: String
}

/// Symbols to suggest as one is typed, from the snapshot the app already has. Never a lookup.
enum SymbolSuggestions {
  /// Every symbol in the snapshot, most likely first: what `account` (an account id) holds, other
  /// holdings, the watchlist, saved assets, past activity (newest first), then alerts. With `priced`,
  /// only what the market prices: GICs, bonds and assets valued by hand are left out.
  static func known(in desktop: DesktopPayload?, account: String = "", priced: Bool = false) -> [SymbolSuggestion] {
    guard let desktop else { return [] }
    let unpriced = Set((desktop.assets ?? []).filter { $0.kind != "market" }.map(\.symbol))
    var order: [String] = []
    var names: [String: String] = [:]
    func add(_ raw: String, _ name: String = "") {
      let symbol = raw.trimmingCharacters(in: .whitespaces).uppercased()
      guard !symbol.isEmpty, !(priced && unpriced.contains(symbol)) else { return }
      // A name that only repeats the symbol says nothing more.
      let trimmed = name.trimmingCharacters(in: .whitespaces)
      let label = trimmed.caseInsensitiveCompare(symbol) == .orderedSame ? "" : trimmed
      if let saved = names[symbol] {
        if saved.isEmpty && !label.isEmpty { names[symbol] = label }
        return
      }
      order.append(symbol)
      names[symbol] = label
    }
    if !account.isEmpty {
      for position in desktop.positions where String(position.accountId) == account {
        add(position.symbol, position.name)
      }
    }
    for position in desktop.positions { add(position.symbol, position.name) }
    for quote in desktop.status.watchlist { add(quote.symbol, quote.name) }
    for symbol in desktop.watchlistSymbols ?? [] { add(symbol) }
    for asset in desktop.assets ?? [] { add(asset.symbol, asset.name) }
    for entry in desktop.activity { add(entry.symbol) }
    for alert in desktop.alerts { add(alert.symbol) }
    return order.map { SymbolSuggestion(symbol: $0, name: names[$0] ?? "") }
  }

  /// The known symbols that match what's typed: those starting with it, then those whose name has a
  /// word starting with it, then those containing it. None once it names a known symbol exactly.
  static func matching(_ typed: String, in known: [SymbolSuggestion], limit: Int = 4) -> [SymbolSuggestion] {
    let query = typed.trimmingCharacters(in: .whitespaces).uppercased()
    guard !query.isEmpty, !known.contains(where: { $0.symbol == query }) else { return [] }
    func rank(_ suggestion: SymbolSuggestion) -> Int? {
      if suggestion.symbol.hasPrefix(query) { return 0 }
      let words = suggestion.name.split { !$0.isLetter && !$0.isNumber }
      let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
      if words.contains(where: { $0.range(of: query, options: options) != nil }) { return 1 }
      if suggestion.symbol.contains(query) { return 2 }
      return nil
    }
    // Sorted by rank, keeping `known`'s order within one.
    let ranked = known.enumerated().compactMap { index, suggestion in
      rank(suggestion).map { (rank: $0, index: index, suggestion: suggestion) }
    }
    return ranked.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.prefix(limit).map { $0.suggestion }
  }
}

/// The known symbols, worked out once per snapshot rather than on every keystroke: a long history
/// would otherwise be read again each time the field redraws. Only filtering runs as the text changes.
final class FormSymbolCatalog: ObservableObject {
  /// What the saved list was worked out from. A new snapshot has a new time, and a write (which can
  /// land within the same second) changes a revision or a count.
  private struct Key: Equatable {
    let generatedAt: String
    let cached: Bool?
    let ledgerRevision: String?
    let restoreRevision: String?
    let counts: [Int]
    let assets: Int?
    let watched: Int?
    let account: String
    let priced: Bool

    init?(_ desktop: DesktopPayload?, account: String, priced: Bool) {
      guard let desktop else { return nil }
      generatedAt = desktop.status.generatedAt
      cached = desktop.cached
      ledgerRevision = desktop.ledgerRevision
      restoreRevision = desktop.storage?.restoreRevision
      counts = [desktop.positions.count, desktop.activity.count, desktop.alerts.count, desktop.status.watchlist.count]
      assets = desktop.assets?.count
      watched = desktop.watchlistSymbols?.count
      self.account = account
      self.priced = priced
    }
  }

  private var key: Key?
  private var saved: [SymbolSuggestion] = []

  func symbols(in desktop: DesktopPayload?, account: String, priced: Bool) -> [SymbolSuggestion] {
    let key = Key(desktop, account: account, priced: priced)
    if key == nil || key != self.key {
      saved = SymbolSuggestions.known(in: desktop, account: account, priced: priced)
      self.key = key
    }
    return saved
  }
}

/// The transaction and alert forms' symbol field, with the known symbols that match what's typed
/// listed under it. Click one, or press ↓ and ↑ to choose one and Return to use it.
struct FormSymbolField: View {
  @Binding var text: String
  /// The symbol of the suggestion chosen with the arrow keys. While there is one, the form takes
  /// Return away from its Save button, and the chosen suggestion takes it instead. Kept by symbol,
  /// not position, so a refresh that reorders the list can't change what Return picks.
  @Binding var highlight: String?
  var focus: FocusState<Bool>.Binding
  let desktop: DesktopPayload?
  /// An account id: what it holds is suggested first.
  var account = ""
  /// Suggest only what the market prices, for a price alert.
  var priced = false
  /// Symbols not to suggest: the ones already in the list it adds to.
  var excluded: Set<String> = []
  /// What's in the empty field, already in the user's language.
  var prompt = "XEQT.TO"
  /// Takes a suggestion that was picked, instead of leaving it in the field for the form to save.
  var chosen: ((String) -> Void)?
  @Environment(\.isEnabled) private var isEnabled
  @StateObject private var catalog = FormSymbolCatalog()

  private var suggestions: [SymbolSuggestion] {
    guard isEnabled, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
    var known = catalog.symbols(in: desktop, account: account, priced: priced)
    if !excluded.isEmpty { known.removeAll { excluded.contains($0.symbol) } }
    return SymbolSuggestions.matching(text, in: known)
  }

  var body: some View {
    let shown = suggestions
    TextField("Symbol", text: $text, prompt: Text(verbatim: prompt)).fieldEdge()
      // Outside a form, nothing else says what it's for.
      .accessibilityLabel("Symbol")
      .focused(focus)
      .onKeyPress(.downArrow) { move(1, in: shown) }
      .onKeyPress(.upArrow) { move(-1, in: shown) }
      .onKeyPress(.return) {
        guard let chosen = shown.first(where: { $0.symbol == highlight }) else { return .ignored }
        use(chosen)
        return .handled
      }
      .onKeyPress(.escape) {
        guard highlight != nil else { return .ignored }
        highlight = nil
        return .handled
      }
      .onChange(of: text) { _, _ in highlight = nil }
      .onChange(of: focus.wrappedValue) { _, focused in
        if !focused { highlight = nil }
      }
      .onChange(of: shown.map(\.symbol)) { _, symbols in
        if let symbol = highlight, !symbols.contains(symbol) { highlight = nil }
      }
    if !shown.isEmpty {
      list(shown)
    }
  }

  private func list(_ shown: [SymbolSuggestion]) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(shown) { suggestion in
        let chosen = highlight == suggestion.symbol
        Button {
          use(suggestion)
        } label: {
          HStack(spacing: 8) {
            Text(verbatim: suggestion.symbol).fontWeight(.medium).ink(Studio.text)
            if !suggestion.name.isEmpty {
              Text(verbatim: suggestion.name).ink(Studio.muted).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 6).padding(.vertical, 3)
          .environment(\.backgroundProminence, chosen ? .increased : .standard)
          .background(
            chosen ? Color(nsColor: .selectedContentBackgroundColor) : Color.clear,
            in: RoundedRectangle(cornerRadius: 5)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Only while it's chosen with the arrow keys; the form's Save button gives Return up then.
        .keyboardShortcut(chosen ? .defaultAction : nil)
        .accessibilityLabel(spoken(suggestion))
        .accessibilityHint("Fills in the symbol")
        .accessibilityAddTraits(chosen ? .isSelected : [])
      }
    }
    .font(Studio.detail)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Matching symbols")
  }

  /// What VoiceOver reads for a suggestion: the symbol, then its name when there is one.
  private func spoken(_ suggestion: SymbolSuggestion) -> String {
    suggestion.name.isEmpty ? suggestion.symbol : "\(suggestion.symbol), \(suggestion.name)"
  }

  private func use(_ suggestion: SymbolSuggestion) {
    text = suggestion.symbol
    highlight = nil
    focus.wrappedValue = true
    chosen?(suggestion.symbol)
  }

  /// ↓ from the field chooses the first suggestion; ↑ from the first goes back to the field.
  private func move(_ step: Int, in shown: [SymbolSuggestion]) -> KeyPress.Result {
    let symbols = shown.map(\.symbol)
    guard !symbols.isEmpty else { return .ignored }
    if let symbol = highlight, let index = symbols.firstIndex(of: symbol) {
      let next = index + step
      highlight = next < 0 ? nil : symbols[min(next, symbols.count - 1)]
    } else {
      guard step > 0 else { return .ignored }
      highlight = symbols[0]
    }
    return .handled
  }
}
