import Foundation

/// What VoiceOver says for charts, which otherwise read as a list of unlabelled marks. Each summary
/// names the direction in words, so gains and losses never depend on colour alone.
enum Spoken {
  /// "March 4, 2026" from a snapshot's `YYYY-MM-DD`.
  static func day(_ raw: String) -> String {
    guard let date = Format.noon(raw) else { return raw }
    // In UTC: noon UTC is already tomorrow in UTC+12 and later.
    let utc = TimeZone(secondsFromGMT: 0) ?? .current
    return date.formatted(Date.FormatStyle(timeZone: utc).month(.wide).day().year())
  }

  /// "March 2026" from an income month's `YYYY-MM`.
  static func month(_ raw: String) -> String {
    guard let date = Format.noon(raw + "-15") else { return raw }
    return date.formatted(.dateTime.month(.wide).year())
  }

  /// The value history: where it started and ended, the change as the screen words it, and the range.
  static func history(_ points: ArraySlice<ValuePoint>, change: ValueChange?, base: String) -> String {
    guard let first = points.first, let last = points.last, let change else {
      return String(localized: "Not enough history yet")
    }
    let (start, end) = (day(first.date), day(last.date))
    func money(_ v: Double) -> String { Format.money(v, base, privacy: false, decimals: 0) }
    let values = points.map(\.value)
    let (from, to) = (money(first.value), money(last.value))
    let (low, high) = (money(values.min() ?? 0), money(values.max() ?? 0))
    return String(localized: "\(from) on \(start) to \(to) on \(end).") + " \(change.words). "
      + String(localized: "Low \(low), high \(high).")
  }

  /// Monthly income: the total and the best month.
  static func income(_ months: [HistoryPoint], base: String) -> String {
    let total = months.map(\.value).reduce(0, +)
    guard let best = months.max(by: { $0.value < $1.value }), best.value > 0 else {
      return String(localized: "No income recorded in these months")
    }
    let sum = Format.money(total, base, privacy: false)
    let (top, when) = (Format.money(best.value, base, privacy: false), month(best.date))
    return String(localized: "\(sum) over \(months.count) months.") + " "
      + String(localized: "Highest: \(top) in \(when).")
  }
}
