import SwiftUI

final class IncomeDraft: ObservableObject {
  /// The month under the pointer or the arrow keys, as the engine writes it (2026-05).
  @Published var month: String?
  /// The row of the table the arrow keys are on.
  let table = IncomeTableDraft()
}

final class IncomeTableDraft: ObservableObject {
  @Published var selection: String?
}

struct IncomeWorkspace: View {
  let payload: DesktopPayload
  let draft: IncomeDraft
  let show: (Place) -> Void
  /// The income recorded in Activity that matches a search.
  let showEntries: (String) -> Void
  let record: () -> Void

  var body: some View {
    let s = payload.status
    let sources = IncomeSources(payload.securities ?? [], other: payload.incomeOther ?? [])
    LedgerPage {
      if sources.rows.isEmpty && payload.incomeMonths.allSatisfy({ $0.value == 0 }) {
        EmptyLine(String(localized: "Dividends and interest you record are added up here, month by month.")) {
          Button("Record a dividend…", action: record).prominentButton().needsEditing()
        }
      } else {
        VStack(alignment: .leading, spacing: 20) {
          VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text(verbatim: Format.money(s.incomeYtd, s.base, privacy: s.privacy))
                .font(Studio.panelFigure).monospacedDigit()
              Text("this year").foregroundStyle(Studio.muted)
            }
            .textSelection(.enabled).accessibilityElement(children: .combine)
            IncomeSentence(usual: usual(sources), months: payload.incomeMonths, base: s.base, draft: draft)
          }
          if s.privacy {
            EmptyLine(String(localized: "The monthly chart is hidden in privacy mode."))
          } else if !payload.incomeMonths.isEmpty {
            IncomeChart(months: payload.incomeMonths, base: s.base, draft: draft, open: showEntries)
          }
        }
        if !sources.rows.isEmpty {
          IncomeTable(
            sources: sources, base: s.base, privacy: s.privacy, draft: draft.table, show: show, showEntries: showEntries
          )
        }
      }
    }
    // Privacy mode hides the chart, so when it shows again the pointer has long left it.
    .onChange(of: s.privacy) { _, _ in draft.month = nil }
  }

  /// The last 12 months, as the table adds them up, and a twelfth of that. An older engine sends only the
  /// months.
  private func usual(_ sources: IncomeSources) -> String {
    let s = payload.status
    let year =
      payload.securities == nil ? payload.incomeMonths.reduce(0) { $0 + $1.value } : sources.trailing
    guard let year else {
      return String(localized: "There's no exchange rate for any of it, so there's no yearly total.")
    }
    let total = Format.money(year, s.base, privacy: s.privacy)
    let month = Format.money(year / 12, s.base, privacy: s.privacy)
    // In December, and for a first year, the figure above is already the 12 months' total.
    if let shown = s.incomeYtd, abs(year - shown) < 0.005 {
      return String(localized: "\(month) a month on average over the last 12 months")
    }
    return String(localized: "\(total) over the last 12 months, \(month) a month on average")
  }
}

/// The line under the figure: the last 12 months or, while one of them is pointed at, that one.
private struct IncomeSentence: View {
  let usual: String
  let months: [HistoryPoint]
  let base: String
  @ObservedObject var draft: IncomeDraft

  var body: some View {
    let picked = months.first { $0.date == draft.month }
    Text(verbatim: picked.map { incomeSentence($0, base: base) } ?? usual).monospacedDigit()
      .foregroundStyle(picked == nil ? Studio.muted : Studio.text)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// "$129.14 received in May 2026", and for the month still under way "$41.04 so far in December 2026".
private func incomeSentence(_ month: HistoryPoint, base: String) -> String {
  let (amount, name) = (Format.money(month.value, base, privacy: false), Spoken.month(month.date))
  return month.date == currentMonth()
    ? String(localized: "\(amount) so far in \(name)") : String(localized: "\(amount) received in \(name)")
}

private func currentMonth() -> String { String(Format.isoDay(.now).prefix(7)) }

/// A bar for each month. The one under way isn't filled in: it can still grow. Pointing at a bar, or moving
/// to it with the arrow keys, puts it in the sentence above; clicking it, or Return, lists its entries.
private struct IncomeChart: View {
  let months: [HistoryPoint]
  let base: String
  @ObservedObject var draft: IncomeDraft
  let open: (String) -> Void
  @FocusState private var focused: Bool

  private static let height: CGFloat = 176
  /// The amounts, right of the bars.
  private static let axis: CGFloat = 40

  var body: some View {
    let current = currentMonth()
    let scale = AxisScale(upTo: months.map(\.value).max() ?? 0)
    let picked = draft.month
    let faded = picked == nil ? 1 : 0.4
    VStack(alignment: .leading, spacing: 6) {
      ZStack(alignment: .top) {
        ForEach(scale.ticks, id: \.self) { tick in
          HStack(spacing: 8) {
            Hairline(color: tick == 0 ? Studio.rule : Studio.line)
            Text(tick, format: .number.notation(.compactName)).font(Studio.caption).monospacedDigit()
              .foregroundStyle(Studio.muted).frame(width: Self.axis - 8, alignment: .trailing)
          }
          .frame(height: 14).offset(y: Self.height * (1 - tick / scale.top) - 7)
        }
        ZStack {
          // Nothing shows through the lighter ones.
          bars(scale.top) { _ in true }.fill(Studio.background)
          bars(scale.top) { $0 != current && $0 != picked }.fill(Studio.gain.opacity(faded))
          bars(scale.top) { $0 == picked && $0 != current }.fill(Studio.gain)
          bars(scale.top) { $0 == current }.fill(Studio.gain.opacity(picked == current ? 0.4 : 0.2 * faded))
          bars(scale.top) { $0 == current }.stroke(Studio.gain.opacity(picked == current ? 1 : faded), lineWidth: 1)
        }.padding(.trailing, Self.axis)
      }
      .frame(height: Self.height, alignment: .top)
      .padding(.top, 7)
      HStack(alignment: .top, spacing: 0) {
        ForEach(months) { month in
          MonthLabel(month: month.date, first: month.id == months.first?.id, current: month.date == current)
            .frame(maxWidth: .infinity)
        }
      }.padding(.trailing, Self.axis)
    }
    .overlay { pointer }
    // Clear of the amounts and the months.
    .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 8).inset(by: -8))
    .focusable().focused($focused)
    .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
      step(press.key == .rightArrow ? 1 : -1)
      return .handled
    }
    .onKeyPress(keys: [.home, .end]) { press in
      draft.month = press.key == .home ? months.first?.date : months.last?.date
      return .handled
    }
    .onKeyPress(keys: [.space, .return]) { _ in
      guard let month = draft.month else { return .ignored }
      open(month)
      return .handled
    }
    .onKeyPress(.escape) {
      guard draft.month != nil else { return .ignored }
      draft.month = nil
      return .handled
    }
    .onChange(of: focused) { _, focused in
      if !focused { draft.month = nil }
    }
    .onDisappear { draft.month = nil }
    .help("Click a month to see what was recorded")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Monthly income chart")
    .accessibilityValue(
      months.first { $0.date == draft.month }.map { incomeSentence($0, base: base) }
        ?? Spoken.income(months, base: base)
    )
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: step(1)
      case .decrement: step(-1)
      @unknown default: break
      }
    }
    .accessibilityAction { if let month = draft.month { open(month) } }
  }

  private func bars(_ top: Double, _ included: (String) -> Bool) -> IncomeBars {
    IncomeBars(heights: months.map { included($0.date) ? max(0, $0.value) / top : 0 })
  }

  private var pointer: some View {
    GeometryReader { geometry in
      let slot = (geometry.size.width - Self.axis) / CGFloat(max(1, months.count))
      Color.clear.contentShape(Rectangle())
        .onContinuousHover { phase in
          let month: String? =
            switch phase {
            case .active(let point): self.month(at: point, slot: slot)
            case .ended: nil
            }
          if month != draft.month { draft.month = month }
        }
        .onTapGesture { point in
          if let month = month(at: point, slot: slot) { open(month) }
        }
    }
  }

  private func month(at point: CGPoint, slot: CGFloat) -> String? {
    let index = Int((point.x / slot).rounded(.down))
    return months.indices.contains(index) ? months[index].date : nil
  }

  private func step(_ by: Int) {
    guard let index = months.firstIndex(where: { $0.date == draft.month }) else {
      draft.month = months.last?.date
      return
    }
    draft.month = months[min(max(index + by, 0), months.count - 1)].date
  }
}

/// Bars standing on the bottom of the space given, each a share of its height.
private struct IncomeBars: Shape {
  let heights: [Double]

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let slot = rect.width / CGFloat(max(1, heights.count))
    let width = min(24, slot * 0.64)
    for (index, height) in heights.enumerated() where height > 0 {
      let size = CGSize(width: width, height: max(1, rect.height * height))
      let origin = CGPoint(x: rect.minX + slot * (CGFloat(index) + 0.5) - width / 2, y: rect.maxY - size.height)
      let radius = min(3, size.height)
      path.addRoundedRect(
        in: CGRect(origin: origin, size: size),
        cornerRadii: RectangleCornerRadii(topLeading: radius, topTrailing: radius))
    }
    return path
  }
}

/// The month under its bar, with the year under the first one and each January.
private struct MonthLabel: View {
  let month: String
  let first: Bool
  let current: Bool

  var body: some View {
    VStack(spacing: 2) {
      Text(verbatim: Format.noon(month + "-15")?.formatted(.dateTime.month(.abbreviated)) ?? month)
      if first || month.hasSuffix("-01") {
        Text(verbatim: String(month.prefix(4)))
      } else if current {
        Text("so far")
      }
    }.font(Studio.caption).foregroundStyle(Studio.muted).lineLimit(1).fixedSize()
  }
}

private enum IncomeColumn { case source, trailing, yield, share, total }

/// Where the income came from. A security opens in Holdings, also once it's sold; anything else, its entries in
/// Activity.
private struct IncomeTable: View {
  @Environment(\.detailWidth) private var width
  let sources: IncomeSources
  let base: String
  let privacy: Bool
  @ObservedObject var draft: IncomeTableDraft
  let show: (Place) -> Void
  let showEntries: (String) -> Void

  private var columns: LedgerColumns<IncomeColumn> {
    LedgerColumns(
      [
        .text(.source, String(localized: "By holding")),
        .figure(.trailing, String(localized: "Last 12 months"), width: 104),
        .figure(
          .yield, String(localized: "Yield on cost"), width: 92, from: 600,
          about: String(localized: "What each unit paid over the last 12 months, as a part of its average cost.")),
        .figure(.share, String(localized: "Share"), width: 60),
        .figure(.total, String(localized: "All time"), width: 104),
      ], in: width - 2 * Studio.margin)
  }

  var body: some View {
    let columns = self.columns
    LedgerSection(String(localized: "By holding"), columns: columns) {
      LedgerList(sources.rows, columns: columns, selection: $draft.selection, opensOnClick: true, open: open) {
        cell($1, $0)
      } menu: { row in
        if row.security { Button("Show in Holdings") { show(.holding(row.id)) } }
        if let search = search(row) { Button("Show in Activity") { showEntries(search) } }
      }
      LedgerTotalRow(columns) { column in
        switch column {
        case .source: LedgerCell(String(localized: "Total"))
        case .trailing: LedgerCell(Format.money(sources.trailing, base, privacy: privacy))
        case .share: LedgerCell((sources.trailing ?? 0) > 0 ? (privacy ? Format.mask : 100.formatted(.percent)) : "—")
        case .total: LedgerCell(Format.money(sources.total, base, privacy: privacy))
        case .yield: EmptyView()
        }
      }
      if !sources.unconverted.isEmpty {
        let currencies = sources.unconverted.formatted(.list(type: .and))
        LedgerNote(
          String(localized: "There's no exchange rate for \(currencies), so income in it isn't counted above."),
          tint: Studio.caution)
      }
      LedgerNote(String(localized: "Dividends, reinvested dividends and interest, at today's exchange rates."))
    }
  }

  @ViewBuilder private func cell(_ column: IncomeColumn, _ row: IncomeSources.Row) -> some View {
    switch column {
    case .source: LedgerCell(name(row), detail: detail(row))
    case .trailing: amount(row.trailing)
    case .yield: LedgerCell(row.yieldOnCost.map(shownPercent) ?? "—", tint: tint(row.yieldOnCost))
    case .share: LedgerCell(row.share.map { privacy ? Format.mask : shownPercent($0) } ?? "—", tint: tint(row.share))
    case .total: amount(row.total)
    }
  }

  private func amount(_ value: Double?) -> some View {
    LedgerCell(Format.money(value, base, privacy: privacy), tint: tint(value))
      .help(value == nil ? String(localized: "It's in a currency without an exchange rate.") : "")
  }

  private func tint(_ value: Double?) -> Color { value == nil ? Studio.muted : Studio.text }

  private func name(_ row: IncomeSources.Row) -> String {
    if row.security { return row.id }
    return row.id == "archived" ? String(localized: "Archived accounts") : String(localized: "Interest")
  }

  private func detail(_ row: IncomeSources.Row) -> String {
    guard row.security else { return row.id == "archived" ? "" : String(localized: "On cash, not from a holding") }
    return [row.name, row.held ? "" : String(localized: "No longer held")].filter { !$0.isEmpty }
      .joined(separator: " · ")
  }

  /// What finds its entries in Activity: an archived account's are hidden there.
  private func search(_ row: IncomeSources.Row) -> String? {
    if row.security { return row.id }
    return row.id == "interest" ? TransactionEntry.label("INTEREST") : nil
  }

  private func open(_ row: IncomeSources.Row) {
    if row.security {
      show(.holding(row.id))
    } else if let search = search(row) {
      showEntries(search)
    }
  }
}
