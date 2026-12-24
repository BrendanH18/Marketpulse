import AppKit
import SwiftUI

/// The Mac app's design tokens; docs/design.md says when to use each. Every colour has a light and a
/// dark value and follows the window's appearance, so Settings › Appearance needs no restart.
/// `tests/test_palette_contrast.py` reads them from here: keep the `Color(light:dark:)` form.
enum Studio {
  // MARK: Colours

  static let background = Color(light: "#ffffff", dark: "#1e1e1f")
  /// A hovered row, a field, the track of a segmented control or a bar.
  static let raised = Color(light: "#f4f4f6", dark: "#29292b")
  /// What lies over the window: the command palette.
  static let panel = Color(light: "#ffffff", dark: "#2e2e31")
  static let text = Color(light: "#1d1d1f", dark: "#f1f1f3")
  static let muted = Color(light: "#5f5f66", dark: "#b4b4bb")
  /// MarketPulse's own green: your line on a chart, the headline when it's up, the gained part of a bar.
  static let gain = Color(light: "#127a56", dark: "#5fcba4")
  static let loss = Color(light: "#b82622", dark: "#ff9a92")
  static let caution = Color(light: "#885500", dark: "#f0b14a")
  /// The prominent button. Its white label needs a dark fill in both appearances.
  static let fill = Color(light: "#157356", dark: "#157356")
  /// Hairlines between rows, and gridlines.
  static let line = Color(light: "#e6e6e9", dark: "#353538")
  /// The same on a panel, and around it.
  static let panelLine = Color(light: "#dcdce0", dark: "#4a4a4e")
  /// The rules around a total, and reference ticks.
  static let rule = Color(light: "#8b8b91", dark: "#77777e")

  private static let etf = Color(light: "#2f6db5", dark: "#5c98de")
  private static let equity = Color(light: "#b68126", dark: "#c6923c")
  private static let fixedIncome = Color(light: "#8a4f9e", dark: "#b57bc4")
  private static let fund = Color(light: "#004f6a", dark: "#8ce3f8")
  private static let crypto = Color(light: "#8f1340", dark: "#eda6c1")
  private static let realEstate = Color(light: "#666820", dark: "#b5d160")
  private static let otherClass = Color(light: "#85858c", dark: "#8f8f96")

  /// An asset class's colour, by its key ("etf"), so a class keeps it whatever its rank. Always beside
  /// the class's name: cash and the rare classes share the grey.
  static func assetClass(_ key: String) -> Color {
    switch key {
    case "etf": etf
    case "equity": equity
    case "fixed_income": fixedIncome
    case "fund": fund
    case "crypto": crypto
    case "real_estate": realEstate
    default: otherClass
    }
  }

  /// A change's colour in a table: ink when it's up or none, red when it's down, muted when it isn't
  /// known. Masked amounts are ink: red would have no minus sign beside it to say the same.
  static func change(_ value: Double?, privacy: Bool = false) -> Color {
    guard let value else { return muted }
    return value < 0 && !privacy ? loss : text
  }

  // MARK: Type

  /// The figure on the line, or on a page narrower than `twoColumns`.
  static let figure = Font.system(size: 52, weight: .semibold)
  static let figureNarrow = Font.system(size: 44, weight: .semibold)
  /// The figure at the top of a panel.
  static let panelFigure = Font.system(size: 28, weight: .semibold)
  static let sectionTitle = Font.system(size: 15, weight: .semibold)
  static let body = Font.system(size: 13)
  /// The second line of a row.
  static let detail = Font.system(size: 12)
  /// Column headers and axes. Nothing is smaller.
  static let caption = Font.system(size: 11, weight: .medium)
  /// Sentences of small print: help under a field, a note under a table.
  static let note = Font.system(size: 11)

  /// How wide a line of text gets, with tabular digits: for what needs its size before it's drawn, such as
  /// a column as wide as its longest figure.
  static func width(of text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
    let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    return NSAttributedString(string: text, attributes: [.font: font]).size().width.rounded(.up)
  }

  // MARK: Space

  /// The page's left and right margin.
  static let margin: CGFloat = 28
  /// Between two columns of sections, and between sections one above the other.
  static let gap: CGFloat = 48
  /// The page width from which it has two columns: about a 960-point window, less the sidebar.
  static let twoColumns: CGFloat = 740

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
