import Combine

/// What the menu bar item, the app's menus and the window's toolbar show.
struct MenuValues: Equatable {
  var title = "MarketPulse"
  var canEdit = false
  var privacy = false
  var demo = false
  var canEnterDemo = false
  var canLeaveDemo = false
  var canCheckForUpdates = false
  /// The newer version to offer, if any.
  var update: String?
}

/// Publishes only when one of those values changes. The model publishes several times per refresh, and
/// rebuilding those each time, day and night, would be for nothing.
@MainActor
final class MenuState: ObservableObject {
  @Published private(set) var values = MenuValues()
  /// Whether the selected row's details are showing, or nil when the window has none to show.
  @Published private(set) var details: Bool?

  func show(_ new: MenuValues) {
    if new != values { values = new }
  }

  func show(details new: Bool?) {
    if new != details { details = new }
  }
}
