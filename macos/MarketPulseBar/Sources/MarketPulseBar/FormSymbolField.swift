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

/// The transaction and alert forms' symbol field, with the known symbols that match what's typed
/// listed under it. Click one, or press ↓ and ↑ to choose one and Return to use it.
struct FormSymbolField: View {
  @Binding var text: String
  /// The suggestion chosen with the arrow keys. While there is one, the form takes Return away
  /// from its Save button, and the chosen suggestion takes it instead.
  @Binding var highlight: Int?
  var focus: FocusState<Bool>.Binding
  let desktop: DesktopPayload?
  /// An account id: what it holds is suggested first.
  var account = ""
  /// Suggest only what the market prices, for a price alert.
  var priced = false
  @Environment(\.isEnabled) private var isEnabled

  private var suggestions: [SymbolSuggestion] {
    guard isEnabled, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
    return SymbolSuggestions.matching(text, in: SymbolSuggestions.known(in: desktop, account: account, priced: priced))
  }

  var body: some View {
    let shown = suggestions
    TextField("Symbol", text: $text, prompt: Text(verbatim: "XEQT.TO"))
      .focused(focus)
      .onKeyPress(.downArrow) { move(1, in: shown) }
      .onKeyPress(.upArrow) { move(-1, in: shown) }
      .onKeyPress(.return) {
        guard let index = highlight, shown.indices.contains(index) else { return .ignored }
        use(shown[index])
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
        if let index = highlight, !symbols.indices.contains(index) { highlight = nil }
      }
    if !shown.isEmpty {
      list(shown)
    }
  }

  private func list(_ shown: [SymbolSuggestion]) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(Array(shown.enumerated()), id: \.element.id) { index, suggestion in
        let chosen = highlight == index
        Button {
          use(suggestion)
        } label: {
          HStack(spacing: 8) {
            Text(verbatim: suggestion.symbol).fontWeight(.medium)
            if !suggestion.name.isEmpty {
              Text(verbatim: suggestion.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 6).padding(.vertical, 3)
          .background(chosen ? Studio.mint.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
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
    .font(.callout)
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
  }

  /// ↓ from the field chooses the first suggestion; ↑ from the first goes back to the field.
  private func move(_ step: Int, in shown: [SymbolSuggestion]) -> KeyPress.Result {
    guard !shown.isEmpty else { return .ignored }
    if let index = highlight {
      let next = index + step
      highlight = next < 0 ? nil : min(next, shown.count - 1)
    } else {
      guard step > 0 else { return .ignored }
      highlight = 0
    }
    return .handled
  }
}
