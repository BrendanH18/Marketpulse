import SwiftUI

struct OverviewWorkspace: View {
  let payload: DesktopPayload
  let newAccount: () -> Void
  let newTransaction: () -> Void
  let welcome: () -> Void
  let canEdit: Bool
  private var s: StatusPayload { payload.status }
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if payload.accounts.isEmpty {
          ContentUnavailableView {
            Label("Make room for your first investment", systemImage: "leaf")
          } description: {
            Text("Create an account, then record a transaction or import your broker's CSV.")
          } actions: {
            Button("Create an account", action: newAccount).buttonStyle(.borderedProminent).tint(Studio.fill)
              .disabled(!canEdit)
            Button("Other ways to start…", action: welcome)
          }
        }
        // Three across when they fit, else net worth above the other two, else one per row.
        OverviewColumns(minWidth: 220, spacing: 14) {
          Metric(
            title: String(localized: "Net worth"), value: Format.money(s.netWorth, s.base, privacy: s.privacy),
            detail: payload.accounts.count == 1
              ? String(localized: "Across 1 account") : String(localized: "Across \(payload.accounts.count) accounts"))
          Metric(
            title: String(localized: "Today's change"),
            value: Format.money(s.dayChange, s.base, privacy: s.privacy, sign: true),
            detail: String(localized: "\(Format.pct(s.dayChangePct)) today"), color: Studio.trend(s.dayChange))
          Metric(
            title: String(localized: "Unrealized gain"),
            value: Format.money(s.unrealized, s.base, privacy: s.privacy, sign: true),
            detail: String(localized: "\(Format.pct(s.unrealizedPct)) on cost"), color: Studio.trend(s.unrealized))
        }.accessibilityElement(children: .contain)
        PortfolioValue(history: s.history, base: s.base, privacy: s.privacy)
        OverviewColumns(minWidth: 350) {
          Surface(String(localized: "Allocation"), trailing: String(localized: "BY ASSET CLASS")) {
            if s.privacy || payload.allocation.isEmpty {
              Text(
                s.privacy
                  ? String(localized: "Allocation values hidden")
                  : String(localized: "Your allocation will appear after your first transaction.")
              ).foregroundStyle(Studio.muted).frame(height: 180)
            } else {
              OverviewAllocation(allocation: payload.allocation, positions: payload.positions.count)
            }
          }
          Surface(String(localized: "Your accounts"), trailing: String(localized: "\(payload.accounts.count) TOTAL")) {
            if payload.accounts.isEmpty {
              Button("Add your first account", action: newAccount).disabled(!canEdit)
            }
            ForEach(payload.accounts) { account in
              let value = s.accounts.first(where: { $0.name == account.name })?.value ?? 0
              HStack(spacing: 12) {
                Image(systemName: "building.columns").foregroundStyle(Studio.mint).frame(
                  width: 32, height: 32
                ).background(Studio.mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                  .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                  Text(account.name).font(.system(size: 12, weight: .medium))
                  Text(
                    account.institution.isEmpty
                      ? DesktopAccount.typeLabel(account.type)
                      : "\(DesktopAccount.typeLabel(account.type)) · \(account.institution)"
                  ).font(.system(size: 10)).foregroundStyle(Studio.muted)
                }
                Spacer(minLength: 8)
                // The amount keeps its full width; a long name wraps instead.
                Text(Format.money(value, s.base, privacy: s.privacy, decimals: 0)).font(
                  .system(size: 12)
                ).monospacedDigit().lineLimit(1).layoutPriority(1)
              }.accessibilityElement(children: .combine)
            }
          }
        }
        Surface(String(localized: "Recent activity"), trailing: String(localized: "YOUR RECORDED TRANSACTIONS")) {
          if payload.activity.isEmpty {
            Button("Record a transaction", action: newTransaction).disabled(
              !canEdit || payload.accounts.isEmpty)
          }
          ForEach(payload.activity.prefix(4)) { t in
            // In a narrow window the account name gives way first, then the symbol; the type, date
            // and amount keep their width.
            HStack {
              Text(TransactionEntry.label(t.type)).font(.system(size: 10, weight: .medium)).foregroundStyle(
                Studio.mint
              ).frame(width: 75, alignment: .leading)
              Text(t.symbol.isEmpty ? accountName(t.accountId, payload) : t.symbol).font(
                .system(size: 12, weight: .medium)
              ).lineLimit(1).layoutPriority(1)
              Text(accountName(t.accountId, payload)).font(.system(size: 11)).foregroundStyle(
                Studio.muted
              ).lineLimit(1)
              Spacer(minLength: 8)
              Text(shownDay(t.date)).font(.system(size: 10)).foregroundStyle(Studio.muted).fixedSize()
              Text(activityAmount(t, privacy: s.privacy)).font(.system(size: 12))
                .monospacedDigit().foregroundStyle(activityColor(t)).lineLimit(1)
                .frame(width: 120, alignment: .trailing)
            }.accessibilityElement(children: .combine)
          }
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}
