import SwiftUI

/// A button in a `ShellBanner`. `title` and `help` are already in the user's language.
struct ShellBannerAction: Identifiable {
  let title: String
  var help: String?
  var disabled = false
  let action: () -> Void
  var id: String { title }

  init(_ title: String, help: String? = nil, disabled: Bool = false, action: @escaping () -> Void) {
    self.title = title
    self.help = help
    self.disabled = disabled
    self.action = action
  }
}

/// One notice above the workspace: an error, a confirmation, an available update, the demo, cached
/// quotes or ledger checks. A ruled strip in ink, with only its symbol in colour. It wraps long text
/// rather than cut it off. Its buttons follow the text when everything fits on one line, else go under it.
struct ShellBanner: View {
  /// Already in the user's language.
  let text: String
  let icon: String
  /// The symbol's colour: loss or caution when something is wrong.
  var tint = Studio.muted
  var actions: [ShellBannerAction] = []
  /// The close button's tooltip and what VoiceOver calls it.
  var dismissHelp = String(localized: "Dismiss")
  var dismissLabel = String(localized: "Dismiss message")
  /// Shows a close button when set.
  var dismiss: (() -> Void)?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        symbol
        message.layoutPriority(1)
        Spacer(minLength: 12)
        buttons
        close
      }
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        symbol
        VStack(alignment: .leading, spacing: 8) {
          // Wraps without `fixedSize`: measured at no width for the window's smallest size, a
          // fixed-size text stands a word to a line and pushes the window's content past its edges.
          message
          if !actions.isEmpty {
            HStack(spacing: 8) { buttons }
          }
        }.layoutPriority(1)
        Spacer(minLength: 0)
        close
      }
    }
    .padding(.horizontal, Studio.margin).padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .bottom) { Hairline(color: Studio.line) }
    .accessibilityElement(children: .contain)
  }

  private var symbol: some View {
    Image(systemName: icon).font(Studio.detail).foregroundStyle(tint).frame(width: 16)
      .accessibilityHidden(true)
  }

  private var message: some View {
    Text(text).font(Studio.detail).foregroundStyle(Studio.text)
  }

  private var buttons: some View {
    ForEach(actions) { item in
      if let help = item.help {
        Button(item.title, action: item.action).controlSize(.small).disabled(item.disabled).help(help)
      } else {
        Button(item.title, action: item.action).controlSize(.small).disabled(item.disabled)
      }
    }
  }

  @ViewBuilder private var close: some View {
    if let dismiss {
      Button(action: dismiss) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.plain).foregroundStyle(Studio.muted).help(dismissHelp).accessibilityLabel(dismissLabel)
    }
  }
}
