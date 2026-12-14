import Charts
import SwiftUI

private func monthLabel(_ raw: String) -> String {
  guard let date = ISO8601DateFormatter().date(from: raw + "-15T12:00:00Z") else { return raw }
  return date.formatted(.dateTime.month(.abbreviated).year(.twoDigits))
}

struct IncomeWorkspace: View {
  let payload: DesktopPayload
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        Metric(
          title: String(localized: "Income this year"),
          value: Format.money(
            payload.status.incomeYtd, payload.status.base, privacy: payload.status.privacy),
          detail: String(localized: "Recorded dividends, reinvestments, and interest"))
        Surface(
          String(localized: "Monthly income"), trailing: String(localized: "LAST 12 MONTHS · \(payload.status.base)")
        ) {
          if payload.status.privacy {
            ContentUnavailableView("Income hidden", systemImage: "eye.slash").frame(height: 230)
          } else {
            Chart(payload.incomeMonths) { p in
              BarMark(x: .value("Month", monthLabel(p.date)), y: .value("Income", p.value))
                .foregroundStyle(Studio.mint.gradient).cornerRadius(5)
                .accessibilityLabel(Spoken.month(p.date))
                .accessibilityValue(Format.money(p.value, payload.status.base, privacy: false))
            }
            .accessibilityLabel("Monthly income chart")
            .accessibilityValue(Spoken.income(payload.incomeMonths, base: payload.status.base))
            .frame(height: 230)
          }
          Text("Amounts use today's exchange rates. Only income you've entered is included.").font(
            .system(size: 11)
          ).foregroundStyle(Studio.muted)
        }
      }.padding(.horizontal, 30).padding(.bottom, 24)
    }
  }
}
