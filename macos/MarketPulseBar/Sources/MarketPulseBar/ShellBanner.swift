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
/// quotes or ledger checks. Every banner has the header's 30-point inset and wraps long text rather
/// than cutting it off. Its buttons follow the text when everything fits on one line, else go under it.
struct ShellBanner: View {
  /// Already in the user's language.
  let text: String
  let icon: String
  let tint: Color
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
    .padding(.horizontal, 30).padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    // At most 10% of the tint: tests/test_palette_contrast.py checks text on it at that strength.
    .background(tint.opacity(0.08))
    .accessibilityElement(children: .contain)
  }

  private var symbol: some View {
    Image(systemName: icon).font(.system(size: 12)).foregroundStyle(tint).frame(width: 16)
      .accessibilityHidden(true)
  }

  private var message: some View {
    Text(text).font(.system(size: 12)).foregroundStyle(tint)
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
