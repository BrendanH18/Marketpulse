import Foundation

/// The text a search looks through in each entry: everything its row shows, dates as shown included. Also
/// where each symbol's entries are. Writing it out takes longer than a frame for a few thousand entries, so
/// it's made once per ledger, off the main thread. Searching it takes well under a millisecond.
struct ActivityIndex: Sendable {
  /// Every entry's text, folded, one after another, each ended by a zero byte.
  private let text: [UInt8]
  /// Where each entry's text ends, in the entries' order.
  private let ends: [Int]
  /// Where each symbol's entries are, in the entries' order.
  private let symbols: [String: [Int]]

  init(_ payload: DesktopPayload, day: (String) -> String) {
    let accounts = Dictionary(payload.accounts.map { ($0.id, $0.name) }) { first, _ in first }
    var days: [String: String] = [:]
    var labels: [String: String] = [:]
    var text: [UInt8] = []
    var ends: [Int] = []
    var symbols: [String: [Int]] = [:]
    text.reserveCapacity(payload.activity.count * 80)
    ends.reserveCapacity(payload.activity.count)
    for (row, t) in payload.activity.enumerated() {
      if !t.symbol.isEmpty { symbols[t.symbol, default: []].append(row) }
      let shown = days[t.date] ?? day(t.date)
      days[t.date] = shown
      let label = labels[t.type] ?? "\(TransactionEntry.label(t.type)) \(TransactionEntry.words(t.type))"
      labels[t.type] = label
      let account = accounts[t.accountId] ?? String(localized: "Account #\(t.accountId)")
      // On separate lines, so a search never matches the end of one and the start of the next.
      text += Self.folded(
        "\(t.date) \(t.symbol) \(t.type) \(label) \(t.note)\n\(account)\n\(t.targetAccount)\n\(shown)")
      text.append(0)
      ends.append(text.count)
    }
    self.text = text
    self.ends = ends
    self.symbols = symbols
  }

  /// Where the entries of one symbol are.
  func positions(symbol: String) -> [Int] { symbols[symbol] ?? [] }

  /// The entries that contain `query`, in order: `entries` are the ones this was made from.
  func matches(_ query: String, in entries: [DesktopTransaction]) -> [DesktopTransaction] {
    // Checked, in case a view still holds the entries of the ledger before.
    positions(of: query).filter(entries.indices.contains).map { entries[$0] }
  }

  /// Where the entries that contain `query` are. Upper and lower case are the same, and so are letters
  /// with and without accents. An empty query matches every entry.
  func positions(of query: String) -> [Int] {
    let query = Self.folded(query)
    guard !query.isEmpty else { return Array(ends.indices) }
    var found: [Int] = []
    text.withUnsafeBytes { text in
      query.withUnsafeBytes { query in
        guard let base = text.baseAddress, let needle = query.baseAddress else { return }
        var (start, row) = (0, 0)
        while start < text.count, let hit = memmem(base + start, text.count - start, needle, query.count) {
          let position = UnsafeRawPointer(hit) - base
          while ends[row] <= position { row += 1 }
          found.append(row)
          start = ends[row]
        }
      }
    }
    return found
  }

  /// Letters without case or accents, so that what's typed finds what's shown.
  static func folded(_ text: String) -> [UInt8] {
    // Most entries are plain ASCII, where folding is only a matter of letter case.
    if text.utf8.allSatisfy({ $0 < 0x80 }) {
      return text.utf8.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 | 0x20 : $0 }
    }
    // Accents typed and stored in different forms end up the same.
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    return Array(folded.precomposedStringWithCanonicalMapping.utf8)
  }
}
