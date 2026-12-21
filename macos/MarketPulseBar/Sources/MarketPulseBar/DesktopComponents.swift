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

struct Surface<Content: View>: View {
  let title: String
  let trailing: String
  @ViewBuilder var content: Content
  init(_ title: String, trailing: String = "", @ViewBuilder content: () -> Content) {
    self.title = title
    self.trailing = trailing
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        // The title keeps its room in a narrow column; the caption shortens instead.
        Text(title).font(.system(size: 14, weight: .semibold)).layoutPriority(2)
        Spacer(minLength: 12)
        if !trailing.isEmpty {
          Text(trailing).font(.system(size: 10)).foregroundStyle(Studio.muted).lineLimit(1).truncationMode(.tail)
            .layoutPriority(1).help(trailing)
        }
      }
      content
    }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
      .background(Studio.panel, in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(Studio.line))
      // A named group: without it, VoiceOver merges the combined rows inside into one element.
      .accessibilityElement(children: .contain).accessibilityLabel(title)
  }
}

struct Metric: View {
  let title: String
  let value: String
  let detail: String
  var color: Color = Studio.text
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title.localizedUppercase).font(.system(size: 9, weight: .medium)).tracking(1.3)
        .foregroundStyle(Studio.muted)
      // Scaled down rather than cut off when the column is narrow.
      Text(value).font(.system(size: 25, weight: .medium)).monospacedDigit().foregroundStyle(color)
        .lineLimit(1).minimumScaleFactor(0.5)
      Text(detail).font(.system(size: 10)).foregroundStyle(Studio.muted)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(20).background(
      Studio.panel, in: RoundedRectangle(cornerRadius: 10)
    )
    .accessibilityElement(children: .combine)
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
func activityColor(_ t: DesktopTransaction) -> Color {
  t.direction == 0 ? Studio.muted : Studio.trend(t.signedValue)
}

struct AccountFilter: View {
  let accounts: [DesktopAccount]
  @Binding var selected: Int
  var body: some View {
    Picker("Account", selection: $selected) {
      Text("All accounts").tag(0)
      ForEach(accounts) { Text($0.name).tag($0.id) }
    }
    // As wide as before when there's room; narrower beside a search field in a 560-point column.
    .frame(minWidth: 160, idealWidth: 240, maxWidth: 240).layoutPriority(1)
  }
}

struct NoFilterResults: View {
  let title: String
  @Binding var search: String
  @Binding var account: Int

  var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: "magnifyingglass")
    } description: {
      Text("Try another search or select a different account.")
    } actions: {
      Button("Clear filters") {
        search = ""
        account = 0
      }
    }
  }
}

/// A table cell's colour, dropped while its row is selected so the text takes the selection's
/// own (white on the accent colour) instead of green or red on blue.
struct RowTint: ViewModifier {
  @Environment(\.backgroundProminence) private var prominence
  let color: Color
  init(_ color: Color) { self.color = color }
  func body(content: Content) -> some View {
    if prominence == .increased { content } else { content.foregroundStyle(color) }
  }
}

struct RoomRemaining: View {
  let room: ContributionRoom
  let privacy: Bool

  var body: some View {
    if let remaining = room.remaining {
      Text(Format.money(remaining, "CAD", privacy: privacy))
        .foregroundStyle(privacy ? Studio.muted : Studio.trend(remaining))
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
      .foregroundStyle(Studio.warn)
    }
  }
}
