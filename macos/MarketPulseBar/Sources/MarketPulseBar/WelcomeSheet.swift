import SwiftUI

/// First-run choices for a new ledger; also reachable from Help.
struct WelcomeSheet: View {
  @ObservedObject var model: StatusModel
  let createAccount: () -> Void
  let importCSV: () -> Void
  let exploreDemo: () -> Void
  @Environment(\.dismiss) private var dismiss
  private static let currencies = ["CAD", "USD", "EUR", "GBP"]

  var body: some View {
    SheetLayout(
      title: String(localized: "Welcome to MarketPulse"),
      subtitle: String(
        localized:
          "See what you own, what it cost you and what it earns, across your TFSA, RRSP, FHSA and other accounts."),
      model: model
    ) {
      VStack(alignment: .leading, spacing: 0) {
        WelcomeChoice(
          title: String(localized: "Create your first account"), icon: "building.columns",
          detail: String(localized: "Then record what you bought or deposited."), action: createAccount
        ).disabled(model.demoOnly)
        WelcomeChoice(
          title: String(localized: "Import a CSV"), icon: "square.and.arrow.down",
          detail: String(localized: "From your broker. You'll see what it adds before anything is saved."),
          action: importCSV
        ).disabled(model.demoOnly)
        if model.demo {
          WelcomeChoice(
            title: String(localized: "Leave the demo"), icon: "arrow.uturn.backward",
            detail: String(localized: "Go back to your own portfolio.")
          ) {
            model.leaveDemo()
            dismiss()
          }.disabled(model.demoOnly)
        } else {
          WelcomeChoice(
            title: String(localized: "Explore a demo portfolio"), icon: "sparkles",
            detail: String(localized: "Fictional investments to look around in. Leave it whenever you like."),
            action: exploreDemo
          ).disabled(!model.canEnterDemo)
        }
        Hairline(color: Studio.line)
      }.disabled(model.saving)
      if !model.demo, let base = model.status?.base {
        FormGroup {
          FormRow(
            String(localized: "Show totals in"),
            note: .help(String(localized: "Each account keeps its own currency. Totals are converted to this one."))
          ) {
            Picker("Show totals in", selection: baseCurrency(base)) {
              ForEach(Self.currencies.contains(base) ? Self.currencies : [base] + Self.currencies, id: \.self) {
                Text(verbatim: $0).tag($0)
              }
            }.labelsHidden().fixedSize()
          }.disabled(!model.canEdit)
        }
      }
      FormMessage(
        String(
          localized:
            "Your portfolio stays on this Mac, in \(folder). MarketPulse goes online only for prices, exchange rates and the update check."
        ))
    } buttons: {
      HStack {
        Spacer(minLength: 0)
        Button("Not now") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
  }

  /// The ledger's folder, written the way Finder users think of it.
  private var folder: String {
    guard let path = model.dataDir else { return String(localized: "a MarketPulse folder in your home folder") }
    let home = NSHomeDirectory()
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
  }

  private func baseCurrency(_ current: String) -> Binding<String> {
    Binding(get: { current }, set: { if $0 != current { model.setConfig("base_currency", $0) } })
  }
}

/// One way to start, as a row that opens it.
private struct WelcomeChoice: View {
  @StateObject private var pointer = LedgerPointer()
  @Environment(\.isEnabled) private var isEnabled
  let title: String
  let icon: String
  let detail: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 14) {
        Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Studio.muted).frame(width: 24)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: title).font(Studio.body.weight(.medium))
          Text(verbatim: detail).font(Studio.detail).foregroundStyle(Studio.muted)
        }.multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(Studio.caption).imageScale(.small).foregroundStyle(Studio.muted)
          .accessibilityHidden(true)
      }
      .padding(.vertical, 10).padding(.horizontal, 8)
      .background(pointer.over && isEnabled ? Studio.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
      .overlay(alignment: .top) { Hairline(color: Studio.line).padding(.horizontal, 8) }
      .padding(.horizontal, -8)
      .contentShape(Rectangle()).opacity(isEnabled ? 1 : 0.5)
    }
    .buttonStyle(.plain).onHover { pointer.over = $0 }
    .accessibilityElement(children: .combine)
  }
}
