import SwiftUI

/// Redraws its content only when `key` changes. The model publishes far more often than the
/// portfolio does (a refresh starting and ending, a message), and redrawing every chart and table
/// for those is what makes a window feel heavy. Use it with `.equatable()`. A view inside that
/// observes the model itself still updates on its own.
struct Gate<Key: Equatable & Sendable, Content: View>: View, Equatable {
  let key: Key
  @ViewBuilder let content: () -> Content

  var body: some View { content() }

  nonisolated static func == (a: Self, b: Self) -> Bool { a.key == b.key }
}

/// A workspace that scrolls: sections one under the other, inside the page's margins.
struct LedgerPage<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 36) { content }
        .font(Studio.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Studio.margin).padding(.top, 20).padding(.bottom, Studio.margin)
    }
  }
}

/// A signed amount or percentage, already formatted: ink when it's up, red when it's down, muted when it
/// isn't known. In a table, use `LedgerCell.change`.
struct ChangeText: View {
  let value: Double?
  let shown: String
  var privacy = false

  init(_ value: Double?, _ shown: String, privacy: Bool = false) {
    self.value = value
    self.shown = shown
    self.privacy = privacy
  }

  var body: some View {
    Text(verbatim: shown).monospacedDigit().ink(Studio.change(value, privacy: privacy))
  }
}

/// An empty state: one sentence, and the one thing to do about it, where the first row would be.
struct EmptyLine<Action: View>: View {
  let text: String
  @ViewBuilder let action: Action

  init(_ text: String, @ViewBuilder action: () -> Action) {
    self.text = text
    self.action = action()
  }

  init(_ text: String) where Action == EmptyView {
    self.init(text) { EmptyView() }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: text).font(Studio.body).foregroundStyle(Studio.muted)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560, alignment: .leading)
      action
    }.padding(.vertical, 12)
  }
}

/// How wide the open workspace is, without the sidebar or an open inspector. In steps of 20 points, so
/// resizing the window redraws a workspace a few times rather than on every point.
private struct DetailWidthKey: EnvironmentKey {
  static let defaultValue: CGFloat = 1000
}

extension EnvironmentValues {
  var detailWidth: CGFloat {
    get { self[DetailWidthKey.self] }
    set { self[DetailWidthKey.self] = newValue }
  }
}

extension View {
  /// The one prominent button of a page or a form.
  func prominentButton() -> some View { buttonStyle(.borderedProminent).tint(Studio.fill) }

  /// A button that reads as a link, in a line of muted text or on its own.
  func linkButton() -> some View { buttonStyle(.link).foregroundStyle(Color(nsColor: .linkColor)) }

  /// A sheet's fields, on the sheet's own background: a grouped form's is a slab of another white.
  func ledgerForm() -> some View { formStyle(.grouped).scrollContentBackground(.hidden) }

  /// A text's colour in a row that can be selected: the selection's own colour while it is, since red
  /// or ink can't be read on the accent colour.
  func ink(_ color: Color) -> some View { modifier(LedgerInk(color: color)) }
}

private struct LedgerInk: ViewModifier {
  @Environment(\.backgroundProminence) private var prominence
  let color: Color
  func body(content: Content) -> some View {
    content.foregroundStyle(prominence == .increased ? Color(nsColor: .alternateSelectedControlTextColor) : color)
  }
}

/// Shares of a whole as one bar, a colour to each asset class. What the shares leave of the 100% stays
/// empty. The names and percentages beside it say the same, so VoiceOver skips it.
struct ClassBar: View {
  struct Part: Identifiable {
    /// The class's key, which decides its colour.
    let id: String
    /// Percent of the whole.
    let share: Double
  }
  let parts: [Part]
  var height: CGFloat = 12

  var body: some View {
    GeometryReader { geometry in
      let gap: CGFloat = 2
      HStack(spacing: gap) {
        ForEach(parts.filter { $0.share > 0 }) { part in
          Rectangle().fill(Studio.assetClass(part.id))
            .frame(width: max(1, geometry.size.width * min(part.share, 100) / 100 - gap))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(height: height).background(Studio.raised).clipShape(RoundedRectangle(cornerRadius: 4))
    .accessibilityHidden(true)
  }
}

/// An asset class's colour, beside its name.
struct ClassSwatch: View {
  let key: String

  init(_ key: String) { self.key = key }

  var body: some View {
    RoundedRectangle(cornerRadius: 2).fill(Studio.assetClass(key)).frame(width: 9, height: 9).accessibilityHidden(true)
  }
}

private let ledgerDayParser = Date.ParseStrategy(
  format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .autoupdatingCurrent)

/// A ledger day ("2026-11-05") in the user's date format, or as sent when it doesn't parse.
func shownDay(_ raw: String) -> String {
  guard let date = try? Date(raw, strategy: ledgerDayParser) else { return raw }
  return date.formatted(date: .numeric, time: .omitted)
}
/// A percentage given out of 100 ("12.5"), in the user's format: "12.5%", "12,5 %".
func shownPercent(_ value: Double) -> String {
  (value / 100).formatted(.percent.precision(.fractionLength(1)))
}

func accountName(_ id: Int, _ payload: DesktopPayload) -> String {
  payload.accounts.first { $0.id == id }?.name ?? String(localized: "Account #\(id)")
}
/// "1 unit" or "20 units", with `shown` the formatted count; a masked count reads as plural.
func unitCount(_ value: Double, _ shown: String, privacy: Bool) -> String {
  if privacy { return String(localized: "\(Format.mask) units") }
  return value == 1 ? String(localized: "1 unit") : String(localized: "\(shown) units")
}
/// Signed from the account's point of view: + money in, − money out. Splits show their ratio,
/// and share-only entries (DRIP, transfers) carry no sign.
func activityAmount(_ t: DesktopTransaction, privacy: Bool) -> String {
  if t.type == "SPLIT" { return t.ratio > 0 ? "×\(t.ratio.formatted())" : "—" }
  // Without a market price a transfer has no value to show, only what moved.
  if t.type == "TRANSFER" && t.price == 0 {
    return unitCount(t.quantity, t.quantity.formatted(.number.precision(.fractionLength(0...4))), privacy: privacy)
  }
  return Format.money(t.signedValue, t.currency, privacy: privacy, sign: t.direction != 0)
}

struct AccountFilter: View {
  let accounts: [DesktopAccount]
  @Binding var selected: Int
  var body: some View {
    Picker("Account", selection: $selected) {
      Text("All accounts").tag(0)
      ForEach(accounts) { Text($0.name).tag($0.id) }
    }.labelsHidden().fixedSize()
  }
}

/// The search field of a workspace's filter row. ⌘F goes to it, and Escape clears it, then leaves it.
struct LedgerSearchField: View {
  let prompt: String
  @Binding var text: String
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 6) {
      Button {
        focused = true
      } label: {
        Image(systemName: "magnifyingglass").foregroundStyle(Studio.muted)
      }.buttonStyle(.plain).keyboardShortcut("f").help("Find (⌘F)").accessibilityLabel("Find")
      TextField(prompt, text: $text).textFieldStyle(.plain).font(Studio.body).focused($focused)
        .onExitCommand {
          if text.isEmpty { focused = false } else { text = "" }
        }
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(Studio.muted)
        }.buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 5).frame(minWidth: 130, maxWidth: 220)
    .background(Studio.raised, in: RoundedRectangle(cornerRadius: 6))
  }
}

struct RoomRemaining: View {
  let room: ContributionRoom
  let privacy: Bool

  var body: some View {
    if let remaining = room.remaining {
      Text(Format.money(remaining, "CAD", privacy: privacy))
        .foregroundStyle(Studio.change(remaining, privacy: privacy))
        .monospacedDigit()
    } else {
      let details = privacy ? "" : (room.missingFx ?? []).map { "\($0.currency) · \($0.date)" }.joined(separator: "\n")
      VStack(alignment: .trailing, spacing: 2) {
        let missingTransferPrice = (room.missingTransferValues ?? 0) > 0
        if missingTransferPrice {
          Text("Enter the market price on in-kind transfers")
        }
        if !missingTransferPrice || room.missingFx?.isEmpty == false {
          Text("Historical exchange rates unavailable").help(details)
        }
      }
      .foregroundStyle(Studio.caution)
    }
  }
}
