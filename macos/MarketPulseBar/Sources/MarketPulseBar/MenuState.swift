import Combine

/// What the menu bar item and the app's menus show.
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
/// rebuilding the menus and the menu bar item each time, day and night, would be for nothing.
@MainActor
final class MenuState: ObservableObject {
  @Published private(set) var values = MenuValues()

  func show(_ new: MenuValues) {
    if new != values { values = new }
  }
}
