import Foundation
import SwiftUI

/// Mirrors `marketpulse status --json` (decoded with convertFromSnakeCase).
struct StatusPayload: Decodable, Hashable {
  let version: Int
  var generatedAt: String
  var title: String  // masked locally by StatusModel.applyPrivacy until the next refresh
  let base: String
  var privacy: Bool  // kept in step with the desktop payload by StatusModel.applyPrivacy
  let stale: Bool
  let marketState: String
  let netWorth: Double?
  let dayChange: Double?
  let dayChangePct: Double
  let unrealized: Double?
  let unrealizedPct: Double
  let incomeYtd: Double?
  let accounts: [AccountRow]
  let movers: [Mover]
  let watchlist: [WatchRow]
  let history: [HistoryPoint]
  let alerts: [AlertRow]
  let fired: [String]
  let theme: ThemeInfo
  let errors: [String]
}

struct AccountRow: Decodable, Identifiable, Hashable {
  var id: String { name }
  let name: String
  let type: String
  let value: Double?
  let dayChange: Double?
  let dayChangePct: Double
  let weight: Double
}

struct Mover: Decodable, Identifiable, Hashable {
  var id: String { symbol }
  let symbol: String
  let name: String
  let price: Double?
  let changePct: Double
  let currency: String
}

struct WatchRow: Decodable, Identifiable, Hashable {
  var id: String { symbol }
  let symbol: String
  let name: String
  let price: Double
  let changePct: Double
  let currency: String
  let spark: [Double]
}

struct HistoryPoint: Decodable, Identifiable, Hashable {
  var id: String { date }
  let date: String
  let value: Double
}

struct AlertRow: Decodable, Identifiable, Hashable {
  var id: String { symbol + summary }
  let symbol: String
  let summary: String
  let triggered: Bool

  enum CodingKeys: String, CodingKey {
    case symbol, triggered
    case summary = "description"
  }
}

struct ThemeInfo: Decodable, Hashable {
  let name: String
  let dark: Bool
  let accent: String
  let up: String
  let down: String
  let background: String
  let foreground: String
  let muted: String
}

extension ThemeInfo {
  /// `hex`, or the nearest colour to it that can be read as small text on the theme's background (4.5:1):
  /// many terminal themes have a muted or a red too faint for that.
  func readable(_ hex: String) -> String {
    let (ink, paper) = (Self.channels(hex), Self.channels(background))
    let end = Self.contrast([1, 1, 1], paper) > Self.contrast([0, 0, 0], paper) ? 1.0 : 0
    for step in 0..<20 {
      let share = Double(step) / 20
      let mixed = ink.map { $0 + (end - $0) * share }
      if Self.contrast(mixed, paper) >= 4.5 {
        return "#" + mixed.map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
      }
    }
    return end == 1 ? "#ffffff" : "#000000"
  }

  /// WCAG 2's contrast between two colours, from 1 to 21.
  static func contrast(_ a: String, _ b: String) -> Double { contrast(channels(a), channels(b)) }

  private static func contrast(_ a: [Double], _ b: [Double]) -> Double {
    func luminance(_ colour: [Double]) -> Double {
      let linear = colour.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
      return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
    let (x, y) = (luminance(a), luminance(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
  }

  /// Red, green and blue from 0 to 1, of a colour such as "#7aa2f7".
  private static func channels(_ hex: String) -> [Double] {
    let value = UInt32(hex.drop { $0 == "#" }, radix: 16) ?? 0
    return [16, 8, 0].map { Double((value >> $0) & 0xff) / 255 }
  }
}

/// The colours of the menu bar's popover: the terminal theme's (Tokyo Night until the first payload
/// arrives), as Settings › Appearance and docs/desktop.md say. Everything else in the app has `Studio`'s.
struct Palette {
  let dark: Bool
  let accent: Color
  let up: Color
  let down: Color
  let background: Color
  let foreground: Color
  let muted: Color
  /// Between rows.
  let line: Color
  /// Around a total.
  let rule: Color

  init(_ info: ThemeInfo?) {
    let theme =
      info
      ?? ThemeInfo(
        name: "tokyo-night", dark: true, accent: "#7aa2f7", up: "#9ece6a", down: "#f7768e", background: "#1a1b26",
        foreground: "#a9b1d6", muted: "#565f89")
    dark = theme.dark
    background = Color(hex: theme.background)
    foreground = Color(hex: theme.readable(theme.foreground))
    accent = Color(hex: theme.readable(theme.accent))
    up = Color(hex: theme.readable(theme.up))
    down = Color(hex: theme.readable(theme.down))
    muted = Color(hex: theme.readable(theme.muted))
    line = foreground.opacity(0.14)
    rule = foreground.opacity(0.5)
  }

  /// A change's colour in a row, as `Studio.change`: ink when it's up, red when it's down.
  func change(_ value: Double?, privacy: Bool) -> Color {
    guard let value else { return muted }
    return value < 0 && !privacy ? down : foreground
  }
}

extension Color {
  init(hex: String) {
    var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix("#") { s.removeFirst() }
    let v = UInt64(s, radix: 16) ?? 0
    self.init(
      .sRGB,
      red: Double((v >> 16) & 0xff) / 255,
      green: Double((v >> 8) & 0xff) / 255,
      blue: Double(v & 0xff) / 255
    )
  }
}

enum Format {
  static let mask = "••••"
  /// Over what a market quotes. French has a word for it, "cours", and another for a trade's price, "prix".
  static var quotedPrice: String { String(localized: "Price (quoted)", defaultValue: "Price") }

  /// Making a formatter takes far longer than using one, and a table shows hundreds of amounts,
  /// so each one made is kept for its locale.
  private static let lock = NSLock()
  private static var formatters: [String: NumberFormatter] = [:]

  static func formatter(_ name: String, locale: Locale = .current, configure: (NumberFormatter) -> Void)
    -> NumberFormatter
  {
    let key = locale.identifier + "|" + name
    lock.lock()
    defer { lock.unlock() }
    if let saved = formatters[key] { return saved }
    let f = NumberFormatter()
    configure(f)
    formatters[key] = f
    return f
  }

  /// A local calendar day as "YYYY-MM-DD", the format snapshot dates use.
  static func isoDay(_ date: Date) -> String {
    let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
  }

  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
    return calendar
  }()

  /// Noon UTC on a "YYYY-MM-DD" day, or nil for anything else. No date formatter: a chart asks
  /// once for every point.
  static func noon(_ day: String) -> Date? {
    let parts = day.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
    guard parts.count == 3, parts[0] > 0, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
    return utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
  }

  static func money(_ value: Double?, _ currency: String, privacy: Bool, decimals: Int = 2, sign: Bool = false)
    -> String
  {
    guard let value else { return "—" }
    if privacy { return mask }
    let f = formatter("\(currency)|\(decimals)") { f in
      f.numberStyle = .currency
      f.currencyCode = currency
      f.maximumFractionDigits = decimals
      f.minimumFractionDigits = decimals
    }
    let body = f.string(from: NSNumber(value: abs(value))) ?? decimal("%.2f", abs(value))
    let prefix = value < 0 ? "-" : (sign && value > 0 ? "+" : "")
    return prefix + body
  }

  /// "+5.25%" in English, "+5,25 %" in French: the locale's decimal separator and percent sign.
  static func pct(_ value: Double) -> String {
    let f = formatter("percent") { $0.numberStyle = .percent }
    return f.positivePrefix + (value > 0 ? "+" : "") + decimal("%.2f", value) + f.positiveSuffix
  }

  static func price(_ value: Double?) -> String {
    guard let value else { return "—" }
    return decimal(value >= 1 ? "%.2f" : "%.4f", value)
  }

  /// What one unit costs, for the tables and the details: a price with its thousands grouped, since a GIC or
  /// a house is one unit.
  static func unitPrice(_ value: Double?) -> String {
    guard let value else { return "—" }
    return grouped(value, decimals: abs(value) >= 1 ? 2 : 4)
  }

  /// "1.3840": a rate has four decimals whatever its size.
  static func rate(_ value: Double) -> String { grouped(value, decimals: 4) }

  /// How many: "40", "12.5", at most four decimals.
  static func units(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...4)))
  }

  static func grouped(_ value: Double, decimals: Int) -> String {
    let f = formatter("decimal|\(decimals)") { f in
      f.numberStyle = .decimal
      f.maximumFractionDigits = decimals
      f.minimumFractionDigits = decimals
    }
    return f.string(from: NSNumber(value: value)) ?? decimal("%.\(decimals)f", value)
  }

  /// printf's digits with the user's decimal separator. Not `String(format:locale:)`, which
  /// also groups thousands and rounds differently: English output stays exactly as it was.
  private static func decimal(_ format: String, _ value: Double) -> String {
    let text = String(format: format, value)
    let separator = Locale.current.decimalSeparator ?? "."
    return separator == "." ? text : text.replacingOccurrences(of: ".", with: separator)
  }

  static func arrow(_ value: Double?) -> String {
    guard let value, value != 0 else { return "•" }
    return value > 0 ? "▲" : "▼"
  }
}
