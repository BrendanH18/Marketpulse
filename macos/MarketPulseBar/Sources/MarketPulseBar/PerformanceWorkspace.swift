import SwiftUI

final class PerformanceDraft: ObservableObject {}

struct PerformanceWorkspace: View {
  let payload: DesktopPayload
  @ObservedObject var draft: PerformanceDraft

  var body: some View {
    let s = payload.status
    LedgerPage {
      LedgerFigure(
        title: String(localized: "Unrealized gain"),
        value: Format.money(s.unrealized, s.base, privacy: s.privacy, sign: true)
      ) {
        HStack(spacing: 4) {
          ChangeText(s.unrealizedPct, Format.pct(s.unrealizedPct))
          Text("on cost").foregroundStyle(Studio.muted)
        }
      }
      EmptyLine(String(localized: "Your returns over time will appear here."))
    }
  }
}
