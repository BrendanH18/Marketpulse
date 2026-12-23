import Foundation

// How the command palette (⌘K) finds and orders its rows, without a view, so that
// scripts/check_native_models.swift can check it. CommandPalette.swift has the rows themselves.

/// How well a search fits a row, best first.
enum PaletteMatch: Int, Comparable {
  /// The row's whole title or symbol.
  case whole
  /// The start of a word in its title.
  case word
  /// The start of a word in the rest of what it shows, such as a company's name.
  case name
  /// The start of another word for it, one the row doesn't show: "buy" for "Record a purchase…".
  case alias
  /// Letters inside a word.
  case inside
  /// Its letters in order, skipping some of a word or going on to a later one: "hldg" and "bun" find
  /// Holdings and Back up now.
  case letters

  static func < (a: PaletteMatch, b: PaletteMatch) -> Bool { a.rawValue < b.rawValue }
}

/// What a row answers to, folded once, so that each letter typed only compares bytes.
struct PaletteNames: Sendable {
  /// The row's title or symbol.
  fileprivate let title: [UInt8]
  /// What it shows after that.
  private let name: [UInt8]
  /// Other words for it, which count only from the start of a word: the row doesn't show why it's there.
  private let also: [UInt8]

  init(_ title: String, _ name: String = "", also: [String] = []) {
    self.title = ActivityIndex.folded(title)
    self.name = ActivityIndex.folded(name)
    self.also = ActivityIndex.folded(also.joined(separator: "\n"))
  }

  fileprivate func match(_ word: [UInt8]) -> PaletteMatch? {
    let (inTitle, inName) = (Self.find(word, in: title), Self.find(word, in: name))
    if inTitle == .word { return .word }
    if inName == .word { return .name }
    if Self.find(word, in: also) == .word { return .alias }
    if inTitle ?? inName != nil { return .inside }
    return Self.spells(word, in: title) || Self.spells(word, in: name) ? .letters : nil
  }

  /// `.word` where a word starts with it, else `.inside` where one has it. A single letter is inside
  /// nearly everything, so it only counts at the start.
  private static func find(_ word: [UInt8], in text: [UInt8]) -> PaletteMatch? {
    text.withUnsafeBytes { bytes in
      word.withUnsafeBytes { needle in
        guard let base = bytes.baseAddress, let first = needle.baseAddress else { return nil }
        var (start, inside) = (0, false)
        while start < bytes.count, let hit = memmem(base + start, bytes.count - start, first, needle.count) {
          let position = UnsafeRawPointer(hit) - base
          if startsWord(at: position, in: bytes) { return .word }
          inside = true
          start = position + 1
        }
        return inside && needle.count > 1 ? .inside : nil
      }
    }
  }

  /// Whether `text` has the letters of `word` in order, each further on in the same word as the one
  /// before it or at the start of a later one. Any order of letters would find most rows.
  private static func spells(_ word: [UInt8], in text: [UInt8]) -> Bool {
    guard word.count > 1 else { return false }
    return text.withUnsafeBytes { bytes in
      // Where the letters so far can end, one letter at a time.
      var reached = bytes.indices.map { bytes[$0] == word[0] && startsWord(at: $0, in: bytes) }
      for letter in word.dropFirst() {
        var (started, inWord, any) = (false, false, false)
        for index in bytes.indices {
          let byte = bytes[index]
          let before = reached[index]
          if !isWord(at: index, in: bytes) { inWord = false }
          reached[index] = byte == letter && (inWord || (started && startsWord(at: index, in: bytes)))
          any = any || reached[index]
          if before { (started, inWord) = (true, true) }
        }
        if !any { return false }
      }
      return true
    }
  }

  private static func startsWord(at index: Int, in text: UnsafeRawBufferPointer) -> Bool {
    isWord(at: index, in: text) && (index == 0 || !isWord(at: index - 1, in: text))
  }

  /// A letter or a digit, or the dot inside a symbol: "to" isn't the start of a word in XEQT.TO.
  private static func isWord(at index: Int, in text: UnsafeRawBufferPointer) -> Bool {
    switch text[index] {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), 0x80...: return true
    case UInt8(ascii: "."): return index > 0 && index + 1 < text.count && text[index + 1] > UInt8(ascii: " ")
    default: return false
    }
  }
}

/// What's typed in the palette, ready to compare with its rows.
struct PaletteQuery {
  /// Without the spaces around it.
  let text: String
  private let whole: [UInt8]
  private let words: [[UInt8]]

  init(_ typed: String) {
    text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    whole = ActivityIndex.folded(text)
    words = text.split(whereSeparator: \.isWhitespace).map { ActivityIndex.folded(String($0)) }
  }

  var isEmpty: Bool { words.isEmpty }

  /// How well a row fits: every word has to, and the worst one decides. nil when it doesn't.
  func match(_ names: PaletteNames) -> PaletteMatch? {
    if whole == names.title { return .whole }
    var worst: PaletteMatch?
    for word in words {
      guard let match = names.match(word) else { return nil }
      worst = max(worst ?? match, match)
    }
    return worst
  }

  /// The loosest match worth listing when `best` is the best there is. Two letters are in most rows, and
  /// start a word in most companies' names ("in" for Inc. and Index), so they only count for the best kind
  /// of word they start. Letters apart are for when nothing else fits.
  func loosest(best: PaletteMatch) -> PaletteMatch {
    if best == .letters { return best }
    return best < .alias && whole.count < 3 ? max(best, .word) : .inside
  }

  /// The rows that fit, by position in `rows`: the best matches first, then the ones used last, then in
  /// the order they come in. `recent` has the rows used lately, latest first.
  func ranked(_ rows: [PaletteNames], recent: [Int] = []) -> [(row: Int, match: PaletteMatch)] {
    let used = Dictionary(recent.enumerated().map { ($1, $0) }) { first, _ in first }
    return rows.enumerated()
      .compactMap { index, names in match(names).map { (row: index, match: $0) } }
      .sorted { a, b in
        (a.match, used[a.row] ?? .max, a.row) < (b.match, used[b.row] ?? .max, b.row)
      }
  }
}

/// The last things opened from the palette, latest first: what they are, never what was typed or an amount.
enum PaletteRecents {
  static let key = "paletteRecents"
  /// More than the palette lists, so that one that's gone from the ledger leaves no gap.
  static let limit = 20

  static func adding(_ id: String, to recents: [String]) -> [String] {
    Array(([id] + recents.filter { $0 != id }).prefix(limit))
  }
}

extension TransactionEntry {
  /// What a typed entry (`TypedEntry`) says, with what was left out left out: "Buy 10 XEQT.TO at 35.10 in
  /// Everyday TFSA". nil for a verb alone, which says no more than the palette's own row for it.
  func sentence(accounts: [DesktopAccount], locale: Locale = .current) -> String? {
    let account = accounts.first { String($0.id) == self.account }?.name
    guard ![symbol, quantity, price, amount, date].allSatisfy(\.isEmpty) || account != nil else { return nil }
    func money(_ number: String) -> String { currency.isEmpty ? number : "\(number) \(currency)" }
    var text = named(shares: [quantity, symbol].filter { !$0.isEmpty }.joined(separator: " "), money(amount))
    if !price.isEmpty { text = String(localized: "\(text) at \(money(price))") }
    if let account { text = String(localized: "\(text) in \(account)") }
    if !date.isEmpty { text = String(localized: "\(text) on \(LedgerDate.shown(date, locale: locale))") }
    return text
  }

  private func named(shares: String, _ money: String) -> String {
    switch type {
    case "BUY" where !shares.isEmpty: return String(localized: "Buy \(shares)")
    case "SELL" where !shares.isEmpty: return String(localized: "Sell \(shares)")
    case "DRIP" where !shares.isEmpty: return String(localized: "Reinvest \(shares)")
    case "DEPOSIT" where !amount.isEmpty: return String(localized: "Deposit \(money)")
    case "WITHDRAWAL" where !amount.isEmpty: return String(localized: "Withdraw \(money)")
    case "INTEREST" where !amount.isEmpty: return String(localized: "Interest of \(money)")
    case "FEE" where !amount.isEmpty: return String(localized: "Fee of \(money)")
    case "DIVIDEND" where !amount.isEmpty && !symbol.isEmpty:
      return String(localized: "Dividend of \(money) from \(symbol)")
    case "DIVIDEND" where !amount.isEmpty: return String(localized: "Dividend of \(money)")
    case "DIVIDEND" where !symbol.isEmpty: return String(localized: "Dividend from \(symbol)")
    default: return Self.title(type)
    }
  }
}
