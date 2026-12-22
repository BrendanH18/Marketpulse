import SwiftUI

private enum OverviewColumn { case name, share, value, date, type, symbol, account, amount }

struct OverviewWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  let draft: OverviewDraft
  let newAccount: () -> Void
  let newTransaction: () -> Void
  let welcome: () -> Void
  let show: (Workspace) -> Void
  let canEdit: Bool
  private var s: StatusPayload { payload.status }
  private var wide: Bool { width >= Studio.twoColumns }
  /// How wide one section is: half the page beside another one, or all of it.
  private var sectionWidth: CGFloat {
    let page = width - 2 * Studio.margin
    return wide ? (page - Studio.gap) / 2 : page
  }

  var body: some View {
    LedgerPage {
      if payload.accounts.isEmpty {
        EmptyLine(
          String(localized: "Create an account, then record a transaction or import your broker's CSV.")
        ) {
          HStack(spacing: 12) {
            Button("Create an account", action: newAccount).prominentButton().disabled(!canEdit)
            Button("Other ways to start…", action: welcome)
          }
        }
      }
      VStack(alignment: .leading, spacing: 20) {
        headline
        PortfolioValue(history: s.history, base: s.base, privacy: s.privacy, draft: draft)
      }
      if wide {
        HStack(alignment: .top, spacing: Studio.gap) {
          accounts
          mix
        }
      } else {
        accounts
        mix
      }
      activity
    }
  }

  private var headline: some View {
    LedgerFigure(
      title: String(localized: "Net worth"), value: Format.money(s.netWorth, s.base, privacy: s.privacy),
      font: wide ? Studio.figure : Studio.figureNarrow
    ) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 20) { changes }
        VStack(alignment: .leading, spacing: 4) { changes }
      }
    }
  }

  @ViewBuilder private var changes: some View {
    change(s.dayChange, s.dayChangePct, String(localized: "today"))
    change(s.unrealized, s.unrealizedPct, String(localized: "on cost"))
  }

  /// "+$1,234.56 (+1.20%) today", the amount green when it's up.
  private func change(_ value: Double?, _ pct: Double, _ period: String) -> some View {
    let shown = "\(Format.money(value, s.base, privacy: s.privacy, sign: true)) (\(Format.pct(pct)))"
    let up = (value ?? 0) > 0 && !s.privacy
    return HStack(spacing: 4) {
      Text(verbatim: shown).fontWeight(.medium).monospacedDigit()
        .foregroundStyle(up ? Studio.gain : Studio.change(value, privacy: s.privacy))
      Text(verbatim: period).foregroundStyle(Studio.muted)
    }.accessibilityElement(children: .combine)
  }

  private var accounts: some View {
    let columns = LedgerColumns<OverviewColumn>(
      [
        .text(.name, String(localized: "Account")),
        .figure(.share, String(localized: "Share"), width: 56, from: 360),
        .figure(.value, String(localized: "Value"), width: 110),
      ], in: sectionWidth)
    return LedgerSection(String(localized: "Accounts"), columns: columns) {
      ForEach(payload.accounts) { account in
        let row = s.accounts.first { $0.name == account.name }
        LedgerRow(columns) { column in
          switch column {
          case .name:
            LedgerCell(
              account.name,
              detail: [DesktopAccount.typeLabel(account.type), account.institution].filter { !$0.isEmpty }
                .joined(separator: " · "))
          case .share: LedgerCell(s.privacy ? Format.mask : row.map { shownPercent($0.weight) } ?? "—")
          case .value: LedgerCell(Format.money(row?.value ?? 0, s.base, privacy: s.privacy))
          default: EmptyView()
          }
        }
      }
      if !payload.accounts.isEmpty {
        LedgerTotalRow(columns) { column in
          switch column {
          case .name: LedgerCell(String(localized: "Net worth"))
          case .value: LedgerCell(Format.money(s.netWorth, s.base, privacy: s.privacy))
          default: EmptyView()
          }
        }
      }
    }
  }

  private var mix: some View {
    LedgerSection(String(localized: "Mix")) {
      if s.privacy || payload.allocation.isEmpty {
        EmptyLine(
          s.privacy
            ? String(localized: "Allocation values hidden")
            : String(localized: "Your allocation will appear after your first transaction."))
      } else {
        ClassBar(parts: payload.allocation.map { .init(id: $0.key, share: $0.weight) }).padding(.vertical, 12)
        ForEach(payload.allocation) { bucket in
          LedgerLine {
            ClassSwatch(bucket.key)
            Text(verbatim: bucket.localizedLabel)
            Spacer(minLength: 0)
            Text(verbatim: shownPercent(bucket.weight)).monospacedDigit()
          }.accessibilityElement(children: .combine)
        }
      }
    }
  }

  private var activity: some View {
    let columns = LedgerColumns<OverviewColumn>(
      [
        .text(.date, String(localized: "Date"), width: 84),
        .text(.type, String(localized: "Type"), width: 120),
        .text(.symbol, String(localized: "Symbol")),
        .text(.account, String(localized: "Account"), from: 620),
        .figure(.amount, String(localized: "Amount"), width: 120),
      ], in: width - 2 * Studio.margin)
    return LedgerSection(String(localized: "Latest activity")) {
      if payload.activity.isEmpty {
        EmptyLine(String(localized: "Nothing recorded yet.")) {
          Button("Record a transaction", action: newTransaction).disabled(!canEdit || payload.accounts.isEmpty)
        }
      }
      ForEach(payload.activity.prefix(4)) { t in
        LedgerRow(columns) { column in
          switch column {
          case .date: LedgerCell(shownDay(t.date), tint: Studio.muted)
          case .type: LedgerCell(TransactionEntry.label(t.type))
          case .symbol:
            LedgerCell(t.symbol.isEmpty && !columns.contains(.account) ? accountName(t.accountId, payload) : t.symbol)
          case .account: LedgerCell(accountName(t.accountId, payload), tint: Studio.muted)
          case .amount: LedgerCell(activityAmount(t, privacy: s.privacy))
          default: EmptyView()
          }
        }
      }
    } trailing: {
      if payload.activity.count > 4 {
        Button("Show all \(payload.activity.count)") { show(.activity) }.buttonStyle(.link)
      }
    }
  }
}
