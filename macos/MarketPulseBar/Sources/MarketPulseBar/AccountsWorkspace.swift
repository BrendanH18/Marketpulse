import SwiftUI

final class AccountsDraft: ObservableObject {
  @Published var selection: Int?
  /// An account to select once the workspace has its rows.
  @Published var requested: Int?
}

private enum AccountsColumn { case account, holdings, cash, today, gain, share, value }

struct AccountsWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  let menu: MenuState
  @ObservedObject var draft: AccountsDraft
  let add: () -> Void
  let edit: (DesktopAccount) -> Void
  let setRoom: (String) -> Void
  let showArchived: () -> Void
  /// Holdings or Activity, for one account.
  let show: (Workspace, Int) -> Void
  let openDetails: () -> Void
  let toggleDetails: () -> Void

  /// Room types worth showing: ones with room entered, or an account that uses them. With
  /// neither, all of them, so room can be entered before the account is opened.
  private var roomTypes: [String] {
    let used = ContributionRoom.types.filter { type in
      payload.room.contains { $0.accountType == type } || payload.accounts.contains { $0.type == type }
    }
    return used.isEmpty ? ContributionRoom.types : used
  }

  private var columns: LedgerColumns<AccountsColumn> {
    let share: [LedgerColumn<AccountsColumn>] =
      payload.sharesNetWorth ? [.figure(.share, String(localized: "Share"), width: 56)] : []
    return LedgerColumns(
      [
        .text(.account, String(localized: "Account")),
        .figure(.holdings, String(localized: "Holdings"), width: 104, from: 800),
        .figure(.cash, String(localized: "Cash"), width: 96, from: 800),
        .figure(.today, String(localized: "Today"), width: 88),
        .figure(.gain, String(localized: "Gain on cost"), width: 100, from: 600),
      ] + share + [.figure(.value, String(localized: "Value"), width: 108)], in: width - 2 * Studio.margin)
  }

  var body: some View {
    LedgerPage {
      if payload.accounts.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          EmptyLine(
            String(localized: "Add an account for each place you invest: a TFSA, an RRSP, a brokerage account.")
          ) {
            Button("Add account…", action: add).prominentButton().needsEditing()
          }
          archived
        }
      } else {
        VStack(alignment: .leading, spacing: 0) {
          accounts
          HStack(spacing: 20) {
            Button("Add account…", systemImage: "plus", action: add).needsEditing()
            archived
          }.padding(.top, 14)
        }
      }
      room
    }
    .onChange(of: draft.requested, initial: true) { _, id in
      guard let id else { return }
      draft.requested = nil
      guard payload.accounts.contains(where: { $0.id == id }) else { return }
      draft.selection = id
      openDetails()
    }
  }

  @ViewBuilder private var archived: some View {
    if let count = payload.archivedAccounts?.count, count > 0 {
      Button(
        count == 1 ? String(localized: "1 archived account") : String(localized: "\(count) archived accounts"),
        action: showArchived
      )
      .linkButton().help("Archived accounts are listed in Settings › Data, to unarchive them")
    }
  }

  private var accounts: some View {
    let columns = self.columns
    // Largest first, as on Overview.
    let sorted = payload.accounts.sorted {
      (payload.value(of: $0) ?? -.infinity) > (payload.value(of: $1) ?? -.infinity)
    }
    return VStack(alignment: .leading, spacing: 0) {
      LedgerHeader(columns)
      LedgerList(
        sorted, columns: columns, selection: $draft.selection, open: { _ in openDetails() }, peek: toggleDetails
      ) {
        cell($1, $0)
      } menu: { a in
        Button("Edit…") { edit(a) }.needsEditing(menu)
        Divider()
        Button("Show in Holdings") { show(.holdings, a.id) }
        Button("Show in Activity") { show(.activity, a.id) }
      }
      LedgerTotalRow(columns) { total($0) }
      // An account's value leaves out the same, so it can have one while its holdings don't.
      if payload.accounts.contains(where: { payload.value(of: $0) == nil || ($0.value != nil && $0.holdings == nil) }) {
        LedgerNote(
          String(localized: "Net worth leaves out what has no price or no exchange rate."), tint: Studio.caution)
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Accounts")
  }

  @ViewBuilder private func cell(_ column: AccountsColumn, _ a: DesktopAccount) -> some View {
    let (base, privacy) = (payload.status.base, payload.status.privacy)
    switch column {
    case .account:
      LedgerCell(a.name, detail: a.place)
    case .holdings: figure(a.holdings, base, privacy: privacy)
    case .cash:
      if a.trackCash {
        figure(a.cash, base, privacy: privacy)
      } else {
        LedgerCell(String(localized: "Not tracked"), tint: Studio.muted)
      }
    case .today:
      LedgerCell.change(
        a.dayChange, Format.money(a.dayChange, base, privacy: privacy, sign: true),
        detail: a.dayChange == nil ? nil : payload.dayPct(of: a).map(Format.pct), privacy: privacy)
    case .gain:
      LedgerCell.change(
        a.gain, Format.money(a.gain, base, privacy: privacy, sign: true), detail: a.gainPct.map(Format.pct),
        privacy: privacy)
    case .share: LedgerCell(payload.share(of: a) ?? "—")
    case .value: figure(payload.value(of: a), base, privacy: privacy)
    }
  }

  /// Red below zero, as overdrawn cash is.
  private func figure(_ value: Double?, _ base: String, privacy: Bool) -> some View {
    let tint = value.map { $0 < 0 && !privacy ? Studio.loss : Studio.text } ?? Studio.muted
    return LedgerCell(Format.money(value, base, privacy: privacy), tint: tint)
      .help(value == nil ? String(localized: "A price or an exchange rate is missing.") : "")
  }

  @ViewBuilder private func total(_ column: AccountsColumn) -> some View {
    let s = payload.status
    switch column {
    case .account: LedgerCell(String(localized: "Net worth"))
    case .holdings: sum(payload.accounts.map(\.holdings))
    case .cash:
      let tracked = payload.accounts.filter(\.trackCash)
      if !tracked.isEmpty { sum(tracked.map(\.cash)) }
    case .today:
      LedgerCell.change(
        s.dayChange, Format.money(s.dayChange, s.base, privacy: s.privacy, sign: true),
        detail: s.dayChange == nil ? nil : Format.pct(s.dayChangePct), privacy: s.privacy)
    case .gain:
      LedgerCell.change(
        s.unrealized, Format.money(s.unrealized, s.base, privacy: s.privacy, sign: true),
        detail: s.unrealized == nil ? nil : Format.pct(s.unrealizedPct), privacy: s.privacy)
    case .share:
      if payload.accounts.allSatisfy({ payload.share(of: $0) != nil }) { LedgerCell(100.formatted(.percent)) }
    case .value: figure(s.netWorth, s.base, privacy: s.privacy)
    }
  }

  /// What a column adds up to; "—" when one of its rows isn't known.
  private func sum(_ values: [Double?]) -> some View {
    let known = values.compactMap { $0 }
    return figure(
      known.count == values.count ? known.reduce(0, +) : nil, payload.status.base, privacy: payload.status.privacy)
  }

  // MARK: Contribution room

  private enum RoomColumn { case plan, room, action }

  private var room: some View {
    let columns = LedgerColumns<RoomColumn>(
      [
        .text(.plan, ""), .text(.room, "", width: width - 2 * Studio.margin < 600 ? 220 : 280),
        .figure(.action, "", width: 108),
      ])
    let privacy = payload.status.privacy
    return LedgerSection(String(localized: "Contribution room")) {
      ForEach(roomTypes, id: \.self) { type in
        let room = payload.room.first { $0.accountType == type }
        LedgerRow(columns, combined: false, padding: 10) { column in
          switch column {
          case .plan: LedgerLabel(DesktopAccount.typeLabel(type), detail: from(room, privacy: privacy))
          case .room:
            if let room { AccountsRoom(room: room, privacy: privacy) }
          case .action:
            Button(room == nil ? String(localized: "Set…") : String(localized: "Update…")) { setRoom(type) }
              .needsEditing()
              .accessibilityLabel(
                room == nil
                  ? String(localized: "Set \(DesktopAccount.typeLabel(type)) room")
                  : String(localized: "Update \(DesktopAccount.typeLabel(type)) room"))
          }
        }
      }
      // Room entered in the terminal for other types (e.g. RESP) is shown, not edited here.
      ForEach(payload.room.filter { !ContributionRoom.types.contains($0.accountType) }) { room in
        LedgerRow(columns, combined: false, padding: 10) { column in
          switch column {
          case .plan: LedgerLabel(DesktopAccount.typeLabel(room.accountType), detail: from(room, privacy: privacy))
          case .room: AccountsRoom(room: room, privacy: privacy)
          case .action: EmptyView()
          }
        }
      }
      LedgerNote(
        String(
          localized:
            "In Canadian dollars. Deposits to your accounts of each type are subtracted from the room you entered. Check CRA My Account before you contribute."
        ))
    }
  }

  /// "$14,000.00 on Jan 1, 2025 + $7,000.00 of new limits": the room there was before any of it was used.
  private func from(_ room: ContributionRoom?, privacy: Bool) -> String {
    guard let room else { return String(localized: "Not set yet") }
    func money(_ value: Double) -> String { Format.money(value, "CAD", privacy: privacy) }
    var parts = [
      String(localized: "\(money(room.startingRoom)) on \(LedgerDate.shown("\(room.asOfYear)-01-01"))")
    ]
    if let limits = room.newLimits, limits > 0 { parts.append(String(localized: "\(money(limits)) of new limits")) }
    if let back = room.withdrawalsAddedBack, back > 0 { parts.append(String(localized: "\(money(back)) withdrawn")) }
    let sum = parts.joined(separator: " + ")
    guard let lost = room.forfeited, lost > 0 else { return sum }
    return sum + " − " + String(localized: "\(money(lost)) over the plan's limits")
  }
}

/// What's left of a plan's room, a bar of what was used, and how much that is.
private struct AccountsRoom: View {
  let room: ContributionRoom
  let privacy: Bool

  var body: some View {
    let usage = AccountsRoomUsage(room)
    VStack(alignment: .leading, spacing: 6) {
      left
      // Proportions reveal what amounts hide, so privacy mode hides the bar too.
      if let usage, !privacy {
        GeometryReader { bar in
          ZStack(alignment: .leading) {
            Capsule().fill(Studio.raised)
            Capsule().fill(usage.over ? Studio.loss : Studio.muted).frame(width: bar.size.width * usage.fraction)
          }
        }.frame(height: 4).accessibilityHidden(true)
      }
      if let usage {
        Text(verbatim: used(usage)).font(Studio.detail).foregroundStyle(Studio.muted)
      }
    }
    .monospacedDigit()
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var left: some View {
    if let remaining = room.remaining {
      let amount = Format.money(abs(remaining), "CAD", privacy: privacy)
      Text(remaining < 0 ? String(localized: "\(amount) over-contributed") : String(localized: "\(amount) left"))
        .fontWeight(.semibold).foregroundStyle(remaining < 0 ? Studio.loss : Studio.text)
    } else {
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: "—").foregroundStyle(Studio.muted)
        Text(verbatim: missing).font(Studio.detail).foregroundStyle(Studio.caution)
          .fixedSize(horizontal: false, vertical: true).help(rates)
      }
    }
  }

  private var missing: String {
    let prices = (room.missingTransferValues ?? 0) > 0
    let reasons = [
      prices ? String(localized: "Enter the market price of its in-kind transfers.") : nil,
      !prices || room.missingFx?.isEmpty == false
        ? String(localized: "Exchange rates for some of its dates aren't available.") : nil,
    ]
    return reasons.compactMap { $0 }.joined(separator: " ")
  }

  private var rates: String {
    privacy ? "" : (room.missingFx ?? []).map { "\($0.currency) · \($0.date)" }.joined(separator: "\n")
  }

  private func used(_ usage: AccountsRoomUsage) -> String {
    func money(_ value: Double) -> String { Format.money(value, "CAD", privacy: privacy) }
    return String(localized: "\(money(usage.used)) used of \(money(max(0, usage.available)))")
  }
}

/// Room used against the room there was to use, both since January 1 of the year the room was
/// entered for, from the engine's own figures. The engine works out
/// `remaining = startingRoom + newLimits + withdrawalsAddedBack − contributions − forfeited`, so the
/// room available is `remaining + contributions`. nil when a figure is missing (no exchange rate
/// or transfer price, or an older engine), or when there was nothing to use and nothing used.
private struct AccountsRoomUsage {
  let used: Double
  let available: Double
  let remaining: Double

  init?(_ room: ContributionRoom) {
    guard let remaining = room.remaining, let used = room.contributions else { return nil }
    self.used = used
    self.remaining = remaining
    available = remaining + used
    guard over || available > 0 else { return nil }
  }

  /// More contributed than the room allows: CRA charges 1% a month on the excess.
  var over: Bool { remaining < 0 }
  var fraction: Double { over ? 1 : min(max(used / available, 0), 1) }
}

/// The selected account, beside the table or over it.
struct AccountDetails: View {
  let payload: DesktopPayload
  @ObservedObject var draft: AccountsDraft
  let edit: (DesktopAccount) -> Void
  let record: (DesktopAccount) -> Void
  let open: (Place) -> Void
  /// Holdings or Activity, for one account.
  let show: (Workspace, Int) -> Void

  var body: some View {
    if let a = payload.accounts.first(where: { $0.id == draft.selection }) {
      let s = payload.status
      DetailsPage {
        DetailsHeading(
          title: a.name, subtitle: a.place, figure: Format.money(payload.value(of: a), s.base, privacy: s.privacy)
        ) {
          if let change = a.dayChange {
            DayChangeLine(change: change, percent: payload.dayPct(of: a), base: s.base, privacy: s.privacy)
          }
        }
        VStack(spacing: 0) { facts(a) }
        holdings(a)
        activity(a)
      } actions: {
        Group {
          Button("Record transaction…") { record(a) }
          Button("Edit…") { edit(a) }.accessibilityLabel("Edit \(a.name)")
        }.needsEditing()
      }
    } else {
      DetailsPage {
        EmptyLine(String(localized: "Select an account to see its details."))
      } actions: {
        EmptyView()
      }
    }
  }

  @ViewBuilder private func facts(_ a: DesktopAccount) -> some View {
    let (base, privacy) = (payload.status.base, payload.status.privacy)
    if a.trackCash {
      LedgerFact(name: String(localized: "Holdings"), value: Format.money(a.holdings, base, privacy: privacy))
      let balances = (payload.cash ?? []).filter { $0.accountId == a.id && $0.amount != 0 }
      if balances.isEmpty {
        LedgerFact(name: String(localized: "Cash"), value: Format.money(a.cash, base, privacy: privacy))
      }
      ForEach(balances) { balance in
        LedgerFact(
          name: balances.count == 1 ? String(localized: "Cash") : String(localized: "Cash in \(balance.currency)"),
          value: Format.money(balance.amount, balance.currency, privacy: privacy),
          tint: balance.amount < 0 && !privacy ? Studio.loss : Studio.text,
          detail: balance.currency == base
            ? nil
            : balance.value.map { String(localized: "\(Format.money($0, base, privacy: privacy)) at today's rate") })
      }
    } else {
      LedgerFact(
        name: String(localized: "Cash"), value: String(localized: "Not tracked"),
        detail: String(localized: "Its value is its holdings alone"))
    }
    LedgerFact(
      name: String(localized: "Gain on cost"),
      value: [Format.money(a.gain, base, privacy: privacy, sign: true), a.gainPct.map { "(\(Format.pct($0)))" }]
        .compactMap { $0 }.joined(separator: " "), tint: Studio.change(a.gain, privacy: privacy))
    if let share = payload.share(of: a) { LedgerFact(name: String(localized: "Share of net worth"), value: share) }
    LedgerFact(name: String(localized: "Currency"), value: a.currency)
    if let room = payload.room.first(where: { $0.accountType == a.type }), let remaining = room.remaining {
      let amount = Format.money(abs(remaining), "CAD", privacy: privacy)
      LedgerFact(
        name: String(localized: "\(DesktopAccount.typeLabel(a.type)) room"),
        value: remaining < 0 ? String(localized: "\(amount) over-contributed") : String(localized: "\(amount) left"),
        tint: remaining < 0 ? Studio.loss : Studio.text)
    }
  }

  /// Its five largest.
  @ViewBuilder private func holdings(_ a: DesktopAccount) -> some View {
    let s = payload.status
    let held = payload.positions.filter { $0.accountId == a.id }.sorted { ($0.value ?? -1) > ($1.value ?? -1) }
    if !held.isEmpty {
      LedgerSection(held.count > 5 ? String(localized: "Largest holdings") : String(localized: "Holdings")) {
        ForEach(held.prefix(5)) { p in
          DetailsLink(name: p.symbol, detail: p.name, value: Format.money(p.value, s.base, privacy: s.privacy)) {
            open(.holding(p.symbol))
          }
        }
      } trailing: {
        more(held.count, String(localized: "Show in Holdings"), .holdings, a)
      }
    }
  }

  /// Its latest five.
  @ViewBuilder private func activity(_ a: DesktopAccount) -> some View {
    let entries = payload.activity.filter { $0.accountId == a.id || $0.targetAccountId == a.id }
    if !entries.isEmpty {
      LedgerSection(String(localized: "Latest activity")) {
        ForEach(entries.prefix(5)) { t in
          DetailsLink(
            name: t.title, detail: shownDay(t.date), value: activityAmount(t, privacy: payload.status.privacy)
          ) {
            open(.transaction(t.id))
          }
        }
      } trailing: {
        more(entries.count, String(localized: "Show in Activity"), .activity, a)
      }
    }
  }

  /// Leads to the list these are part of.
  private func more(_ count: Int, _ all: String, _ workspace: Workspace, _ a: DesktopAccount) -> some View {
    Button(count > 5 ? String(localized: "Show all \(count)") : all) { show(workspace, a.id) }.linkButton()
  }
}

extension DesktopAccount {
  /// "TFSA, Wealthsimple".
  fileprivate var place: String { [Self.typeLabel(type), institution].filter { !$0.isEmpty }.joined(separator: ", ") }
}

extension DesktopPayload {
  /// An engine from before `accounts` had values lists them by name under `status`.
  fileprivate func value(of a: DesktopAccount) -> Double? { a.value ?? row(a)?.value }

  /// The day's change, in percent.
  fileprivate func dayPct(of a: DesktopAccount) -> Double? { row(a)?.dayChangePct }

  private func row(_ a: DesktopAccount) -> AccountRow? { status.accounts.first { $0.name == a.name } }

  /// There's more than one account to share a positive net worth, and every share lies between 0 and 100%. An
  /// account in debt (overdrawn cash) has a negative share and pushes the others' past the whole, which reads
  /// as nonsense, so then no row shows one. The tolerance absorbs rounding left in a cash balance.
  fileprivate var sharesNetWorth: Bool {
    accounts.count > 1 && (status.netWorth ?? 0) > 0
      && status.accounts.allSatisfy { (-0.05...100.05).contains($0.weight) }
  }

  /// The account's share of net worth ("23.4%"), masked in privacy mode.
  fileprivate func share(of a: DesktopAccount) -> String? {
    guard sharesNetWorth, let weight = a.weight ?? row(a)?.weight else { return nil }
    return status.privacy ? Format.mask : shownPercent(weight)
  }
}
