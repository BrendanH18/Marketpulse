import AppKit
import SwiftUI

/// The portfolio window's palette. Each colour has a light and a dark value and follows the
/// window's appearance, so Settings › Appearance needs no restart. `tests/test_palette_contrast.py`
/// checks every text colour against both backgrounds; keep the `Color(light:dark:)` form.
enum Studio {
  static let background = Color(light: "#f3f6f6", dark: "#101619")
  static let panel = Color(light: "#ffffff", dark: "#171f23")
  static let line = Color(
    nsColor: dynamic(light: .black.withAlphaComponent(0.1), dark: .white.withAlphaComponent(0.08)))
  static let text = Color(light: "#162125", dark: "#edf2f2")
  static let muted = Color(light: "#56656c", dark: "#8d9ba3")
  /// Light mint also stays legible on its own 10% tint (the demo and update banners).
  static let mint = Color(light: "#157356", dark: "#9cdbc5")
  /// Filled (prominent) buttons in the window. White labels need a dark fill in both appearances;
  /// dark mode's light mint would leave them at about 3:1.
  static let fill = Color(light: "#157356", dark: "#157356")
  static let red = Color(light: "#b42d36", dark: "#f09696")
  /// Cautions (cached quotes, ledger checks). System orange is unreadable on white.
  static let warn = Color(light: "#965200", dark: "#ff9f0a")
  static let colors = [
    mint, Color(light: "#33689e", dark: "#89afd3"), Color(light: "#7158b0", dark: "#c7bae9"),
    Color(light: "#8a670c", dark: "#dec795"), Color(light: "#5d7178", dark: "#83969d"),
  ]
  static func trend(_ value: Double?) -> Color { (value ?? 0) < 0 ? red : mint }

  static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }
  }
}

extension Color {
  init(light: String, dark: String) {
    self.init(nsColor: Studio.dynamic(light: NSColor(Color(hex: light)), dark: NSColor(Color(hex: dark))))
  }
}

/// Settings › Appearance. Stored in the app's own preferences: it's a property of this Mac's app,
/// not of the ledger, so the CLI's config file doesn't carry it.
enum AppAppearance: String, CaseIterable, Identifiable {
  case system, light, dark
  static let key = "appearance"
  var id: String { rawValue }
  /// Shown in Settings; `rawValue` is what's stored.
  var label: String {
    switch self {
    case .system: String(localized: "System")
    case .light: String(localized: "Light")
    case .dark: String(localized: "Dark")
    }
  }

  static var saved: AppAppearance {
    UserDefaults.standard.string(forKey: key).flatMap(AppAppearance.init) ?? .system
  }

  /// Applies to every window, sheet and the Settings window at once.
  func apply() {
    switch self {
    case .system: NSApp.appearance = nil
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    }
  }
}

/// Keep short panels at their natural height and let tall content scroll on smaller displays. Give a
/// width to the panel, not to its content: scroll bars that always show take their room from the content.
struct BoundedPanel<Content: View>: View {
  let reservedHeight: CGFloat
  @ViewBuilder let content: Content

  var body: some View {
    let available = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
    HeightLimit(max(220, available - reservedHeight)) {
      ScrollView { content }.scrollBounceBehavior(.basedOnSize)
    }
  }
}

/// Its one subview at its natural height, up to a limit. A form redraws with every letter typed in it, so
/// the content is there once, not once per height it could have.
private struct HeightLimit: Layout {
  let limit: CGFloat
  init(_ limit: CGFloat) { self.limit = limit }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    // A scroll view given no height is as tall as its content.
    let natural = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    return CGSize(width: natural.width, height: min(natural.height, limit))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
