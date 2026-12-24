import SwiftUI

struct OverviewWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  /// The model's version of the ledger, which what's worked out from every entry is kept by.
  let ledger: Int
  /// The prices are old because the network couldn't be reached.
  let offline: Bool
  let draft: OverviewDraft
  let newAccount: () -> Void
  let newTransaction: () -> Void
  let welcome: () -> Void
  let show: (Place) -> Void
  /// Where archived accounts are listed.
  let showArchived: () -> Void
  private var s: StatusPayload { payload.status }

  var body: some View {
    LedgerPage {
      NetWorthLine(
        status: s, empty: payload.accounts.isEmpty, money: payload.moneyMoved,
        recorded: draft.recordedDays(payload.activity, ledger: ledger), notes: payload.figureNotes, draft: draft)
    } content: {
      if !payload.accounts.isEmpty && s.history.count == 1 && !s.privacy {
        Text("The line starts tomorrow. MarketPulse saves a value each day it runs.").foregroundStyle(Studio.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      let notices = Notice.all(payload, show: show, showArchived: showArchived)
      if !notices.isEmpty { WorthALook(notices: notices, draft: draft) }
      if payload.accounts.isEmpty {
        EmptyLine(
          String(localized: "Add an account, then record a transaction or import your broker's CSV.")
        ) {
          HStack(spacing: 12) {
            Button("Add account…", action: newAccount).prominentButton().needsEditing()
            Button("Other ways to start…", action: welcome)
          }
        }
      } else {
        sections
      }
    }
  }

  /// Two columns, or one in the order they're read in. Side by side the sections line up when their rows
  /// come to about the same height; else each column closes up on its own.
  @ViewBuilder private var sections: some View {
    let page = width - 2 * Studio.margin
    if width < Studio.twoColumns {
      accounts(in: page)
      movers(in: page)
      activity(in: page)
      mix
    } else {
      let right = max(280, ((page - Studio.gap) * 0.37).rounded())
      let left = page - Studio.gap - right
      let taller = CGFloat(movedToday.rows.count + 1) * 28 - CGFloat(s.accounts.count) * 46
      if abs(taller) < 60 {
        columns(right: right) {
          // Three accounts are 2 points short of five one-line rows: the totals share a line all the same.
          accounts(in: left, gap: (0...8).contains(taller) ? taller : 0)
        } second: {
          movers(in: right)
        }
        columns(right: right) {
          activity(in: left)
        } second: {
          mix
        }
      } else {
        columns(right: right) {
          VStack(spacing: 36) {
            accounts(in: left)
            activity(in: left)
          }
        } second: {
          VStack(spacing: 36) {
            movers(in: right)
            mix
          }
        }
      }
    }
  }

  private func columns<First: View, Second: View>(
    right: CGFloat, @ViewBuilder first: () -> First, @ViewBuilder second: () -> Second
  ) -> some View {
    PageColumns(second: right) {
      first()
      second()
    }
  }

  private func money(_ value: Double?, sign: Bool = false) -> String {
    Format.money(value, s.base, privacy: s.privacy, sign: sign)
  }

  // MARK: Accounts

  private enum AccountColumn { case name, today, gain, share, value }

  /// An account, with its figures in both forms: as numbers and as they read.
  private struct AccountLine: Identifiable {
    var id: Int { account.id }
    let account: DesktopAccount
    let value: Double?
    let today: String
    let gain: String
    let share: String
    let worth: String
  }

  /// Without the accounts that have nothing in them yet.
  private var accountLines: [AccountLine] {
    let used = Set(s.accounts.map(\.name))
    return payload.accountsByValue.filter { used.contains($0.name) || $0.value == nil }.map { account in
      let value = payload.value(of: account)
      return AccountLine(
        account: account, value: value, today: money(account.dayChange, sign: true),
        gain: money(account.gain, sign: true), share: payload.share(of: account) ?? "—", worth: money(value))
    }
  }

  /// `gap` goes over the total.
  private func accounts(in width: CGFloat, gap: CGFloat = 0) -> some View {
    let lines = accountLines
    let total = AccountColumnTotals(
      today: money(s.dayChange, sign: true), gain: money(s.unrealized, sign: true),
      share: payload.sharesTotal ?? "", value: money(s.netWorth))
    var all: [LedgerColumn<AccountColumn>] = [
      .text(.name, String(localized: "Account")),
      .figure(.today, String(localized: "Today"), fitting: lines.map(\.today) + [total.today]),
      .figure(.gain, String(localized: "Gain on cost"), fitting: lines.map(\.gain) + [total.gain]),
      .figure(.share, String(localized: "Share"), fitting: lines.map(\.share) + [total.share]),
      .figure(.value, String(localized: "Value"), fitting: lines.map(\.worth) + [total.value]),
    ]
    if !payload.sharesNetWorth { all.removeAll { $0.id == .share } }
    let columns = LedgerColumns(all, in: width, text: 190, dropping: [.share, .gain, .today])
    return LedgerSection(String(localized: "Accounts"), columns: columns) {
      ForEach(lines) { line in
        LedgerLink(String(localized: "Show this account in Accounts")) {
          show(.account(line.account.id))
        } row: {
          LedgerRow(columns) { column in
            let account = line.account
            switch column {
            case .name: LedgerCell(account.name, detail: detail(account))
            case .today: LedgerCell.change(account.dayChange, line.today, privacy: s.privacy).unknown(account.dayChange)
            case .gain: LedgerCell.change(account.gain, line.gain, privacy: s.privacy).unknown(account.gain)
            case .share: LedgerCell(line.share)
            case .value:
              LedgerCell(line.worth).help(payload.countsAll(account) ? "" : DesktopPayload.incompleteNote)
            }
          }
        }
      }
      // One account is already the total, which is the figure at the top.
      if lines.count > 1 {
        LedgerTotalRow(columns) { column in
          switch column {
          case .name: LedgerCell(String(localized: "Net worth"))
          case .today: LedgerCell.change(s.dayChange, total.today, privacy: s.privacy).unknown(s.dayChange)
          case .gain: LedgerCell.change(s.unrealized, total.gain, privacy: s.privacy).unknown(s.unrealized)
          case .share: LedgerCell(total.share)
          case .value: LedgerCell(total.value).help(payload.complete ? "" : DesktopPayload.incompleteNote)
          }
        }.padding(.top, gap)
      }
    }
  }

  private struct AccountColumnTotals {
    let today: String
    let gain: String
    let share: String
    let value: String
  }

  private func detail(_ account: DesktopAccount) -> String {
    [DesktopAccount.typeLabel(account.type), account.institution].filter { !$0.isEmpty }.joined(separator: ", ")
  }

  // MARK: What moved today

  private enum MoverColumn { case symbol, price, holding }

  private var movedToday: Movers { Movers(payload.securities ?? [], total: s.dayChange, limit: 4) }

  @ViewBuilder private func movers(in width: CGFloat) -> some View {
    // Absent from older engines.
    if let securities = payload.securities {
      let held = securities.filter(\.held)
      let moved = movedToday
      let others = held.count - moved.rows.count
      let columns = LedgerColumns<MoverColumn>(
        [
          .text(.symbol, String(localized: "Holding")),
          .figure(.price, Format.quotedPrice, fitting: moved.rows.map { Format.pct($0.dayChangePct ?? 0) }),
          .figure(
            .holding, String(localized: "Your holding"),
            fitting: moved.rows.map { money($0.dayChange, sign: true) }
              + [money(moved.others, sign: true), money(s.dayChange, sign: true)]),
        ], in: width)
      LedgerSection(String(localized: "What moved today"), columns: columns) {
        if moved.rows.isEmpty && (moved.others ?? 0) == 0 {
          EmptyLine(
            moved.others == nil
              ? LedgerCell.whyUnknown : String(localized: "The prices of what you hold haven't moved today."))
        } else {
          ForEach(moved.rows) { security in
            LedgerLink(security.name.isEmpty ? security.symbol : security.name) {
              show(.holding(security.symbol))
            } row: {
              LedgerRow(columns) { column in
                switch column {
                case .symbol: LedgerCell(security.symbol)
                case .price: LedgerCell(security.dayChangePct.map(Format.pct) ?? "—", tint: Studio.muted)
                case .holding:
                  LedgerCell.change(
                    security.dayChange, money(security.dayChange, sign: true), privacy: s.privacy)
                }
              }
            }
          }
          if others > 0 || moved.others != 0 {
            LedgerRow(columns) { column in
              switch column {
              case .symbol: LedgerCell(otherMoves(others))
              case .price: LedgerCell("")
              case .holding:
                LedgerCell.change(moved.others, money(moved.others, sign: true), privacy: s.privacy)
                  .unknown(moved.others)
              }
            }.help(String(localized: "Smaller moves, and the interest on GICs and bonds."))
          }
          LedgerTotalRow(columns) { column in
            switch column {
            case .symbol: LedgerCell(String(localized: "Total today"))
            case .price: LedgerCell("")
            case .holding:
              LedgerCell.change(s.dayChange, money(s.dayChange, sign: true), privacy: s.privacy).unknown(s.dayChange)
            }
          }
          .help(
            String(
              localized:
                "Since the markets' last close, without what exchange rates did. On a weekend or a holiday, it's the last trading day's change."
            ))
          if !payload.justBought().isEmpty { LedgerNote(DesktopPayload.justBoughtNote) }
        }
        if offline {
          LedgerNote(
            String(localized: "Cached prices are in use, so these may not be today's moves."), tint: Studio.caution)
        }
      }
    }
  }

  /// What the rest of the day's change comes from.
  private func otherMoves(_ holdings: Int) -> String {
    switch holdings {
    case 0: String(localized: "Rounding")
    case 1: String(localized: "1 other")
    default: String(localized: "\(holdings) others")
    }
  }

  // MARK: Latest activity

  private enum ActivityColumn { case date, type, symbol, account, amount }

  private func activity(in width: CGFloat) -> some View {
    let latest = payload.activity.prefix(5)
    let columns = LedgerColumns<ActivityColumn>(
      [
        .text(.date, String(localized: "Date"), width: fitting(latest.map { shownDay($0.date) })),
        .text(.type, String(localized: "Type"), width: fitting(latest.map { TransactionEntry.label($0.type) })),
        .text(.symbol, String(localized: "Symbol"), width: fitting(latest.map(\.symbol))),
        .text(.account, String(localized: "Account")),
        .figure(
          .amount, String(localized: "Amount"), fitting: latest.map { activityAmount($0, privacy: s.privacy) }),
      ], in: width)
    return LedgerSection(String(localized: "Latest activity")) {
      if latest.isEmpty {
        EmptyLine(String(localized: "Nothing recorded yet.")) {
          Button("Record transaction…", action: newTransaction).needsEditing()
        }
      }
      ForEach(latest) { t in
        LedgerLink(String(localized: "Show this transaction in Activity")) {
          show(.transaction(t.id))
        } row: {
          LedgerRow(columns) { column in
            switch column {
            case .date: LedgerCell(shownDay(t.date), tint: Studio.muted)
            case .type: LedgerCell(TransactionEntry.label(t.type))
            case .symbol: LedgerCell(t.symbol)
            case .account: LedgerCell(accountName(t.accountId, payload), tint: Studio.muted)
            case .amount: LedgerCell(activityAmount(t, privacy: s.privacy))
            }
          }
        }
      }
    } trailing: {
      if payload.activity.count > latest.count {
        Button("Show all \(payload.activity.count)") { show(.workspace(.activity)) }.linkButton()
      }
    }
  }

  /// A column of words as wide as the longest of them.
  private func fitting(_ texts: [String]) -> CGFloat {
    (texts.map { Studio.width(of: $0, size: 13) }.max() ?? 0) + 2
  }

  // MARK: Allocation

  private var mix: some View {
    LedgerSection(String(localized: "Allocation")) {
      if s.privacy || payload.allocation.isEmpty {
        EmptyLine(
          s.privacy
            ? String(localized: "Allocation hidden in privacy mode")
            : String(localized: "Your allocation will appear after your first transaction."))
      } else {
        let targets = Dictionary((payload.targets ?? []).map { ($0.bucket, $0.weight) }) { first, _ in first }
        ClassBar(parts: payload.allocation.map { .init(id: $0.key, share: $0.weight) }).padding(.vertical, 12)
        ForEach(payload.allocation) { bucket in
          mixRow(bucket.key, bucket.localizedLabel, share: bucket.weight, target: targets[bucket.key])
        }
        // A class with a target and nothing in it yet.
        ForEach((payload.rebalance ?? []).filter { row in !payload.allocation.contains { $0.key == row.bucket } }) {
          mixRow($0.bucket, $0.localizedLabel, share: $0.weight, target: $0.target)
        }
      }
    }
  }

  private func mixRow(_ key: String, _ name: String, share: Double, target: Double?) -> some View {
    LedgerLine {
      ClassSwatch(key)
      Text(verbatim: name).lineLimit(1)
      Spacer(minLength: 0)
      if let target {
        let shown = (target / 100).formatted(.percent.precision(.fractionLength(0...1)))
        Text("target \(shown)").foregroundStyle(Studio.muted).lineLimit(1)
      }
      Text(verbatim: shownPercent(share)).frame(minWidth: 48, alignment: .trailing)
    }.monospacedDigit().accessibilityElement(children: .combine)
  }
}

// MARK: - Worth a look

/// Something to look at, and where to do something about it.
private struct Notice: Identifiable {
  let id: Int
  let text: String
  /// It needs doing, rather than knowing.
  let urgent: Bool
  /// The name of the place it leads to.
  let place: String
  let open: () -> Void

  /// What the engine says needs a look, worst first, then what it found wrong in the ledger.
  static func all(_ payload: DesktopPayload, show: @escaping (Place) -> Void, showArchived: @escaping () -> Void)
    -> [Notice]
  {
    var notices: [Notice] = []
    typealias Target = (name: String, open: () -> Void)
    func add(_ text: String, urgent: Bool, _ target: Target) {
      notices.append(Notice(id: notices.count, text: text, urgent: urgent, place: target.name, open: target.open))
    }
    func to(_ workspace: Workspace, _ place: Place? = nil) -> Target {
      (workspace.title, { show(place ?? .workspace(workspace)) })
    }
    func account(_ args: [String: MessageArg]) -> Place? {
      let id = args["account_id"]?.number.map { Int($0) }
      return payload.accounts.first { $0.id == id || $0.name == args["account"]?.text }.map { .account($0.id) }
    }
    for item in payload.attention ?? [] {
      let symbol = item.args["symbol"]?.text
      let target: Target
      switch item.code {
      case "alert_triggered": target = to(.watchlist)
      case "off_target": target = to(.allocation)
      case "matured", "maturing_soon", "valuation_old": target = to(.holdings, symbol.map { .holding($0) })
      default: target = to(.accounts, account(item.args))
      }
      add(item.localized(privacy: payload.status.privacy), urgent: item.level != .info, target)
    }
    let warnings = payload.localizedWarnings
    // In privacy mode one sentence stands for all of them, and older engines send no codes.
    guard let items = payload.warningItems, items.count == warnings.count, !payload.status.privacy else {
      for text in warnings { add(text, urgent: true, to(.automation)) }
      return notices
    }
    for (warning, text) in zip(items, warnings) {
      let symbol = warning.args["symbol"]?.text
      let target: Target
      switch warning.code {
      case "excluded_unpriced": target = to(.holdings, symbol.map { .holding($0) })
      case "excluded_unconverted_cash": target = to(.accounts, account(warning.args))
      case "excluded_archived_holding", "excluded_archived_cash", "archived_account_value":
        target = (String(localized: "Settings"), showArchived)
      default:
        // Something wrong with an entry: the ones for that symbol, or that day.
        target = to(.activity, (symbol ?? warning.args["date"]?.text).map { .activity($0) })
      }
      add(text, urgent: true, target)
    }
    return notices
  }
}

/// What needs attention, at the top of the page: three at most until the rest is asked for.
private struct WorthALook: View {
  let notices: [Notice]
  @ObservedObject var draft: OverviewDraft

  var body: some View {
    let shown = draft.showsAllNotices ? notices[...] : notices.prefix(3)
    LedgerSection(String(localized: "Worth a look")) {
      ForEach(shown) { notice in
        LedgerLink(String(localized: "Open \(notice.place)"), action: notice.open) {
          LedgerLine {
            Text(verbatim: notice.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
              .overlay(alignment: .leadingFirstTextBaseline) {
                // In the margin, so the sentences line up with everything under them.
                if notice.urgent {
                  Image(systemName: "exclamationmark.triangle.fill").font(Studio.note)
                    .foregroundStyle(Studio.caution).offset(x: -20)
                    .accessibilityLabel("Warning")
                }
              }
            Spacer(minLength: 12)
            Text(verbatim: notice.place).font(Studio.detail).foregroundStyle(Color(nsColor: .linkColor))
          }
        }
      }
    } trailing: {
      if notices.count > shown.count {
        Button("Show \(notices.count - shown.count) more") { draft.showsAllNotices = true }.linkButton()
      } else if shown.count > 3 {
        Button("Show fewer") { draft.showsAllNotices = false }.linkButton()
      }
    }
  }
}
