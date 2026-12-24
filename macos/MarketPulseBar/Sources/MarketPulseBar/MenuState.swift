import Combine

/// What the app's menus and the window's toolbar show.
struct MenuValues: Equatable {
  var canEdit = false
  var privacy = false
  var demo = false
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
  let refreshed = RefreshedState()

  func show(_ new: MenuValues) {
    if new != values { values = new }
  }

  func show(details new: Bool?) {
    if new != details { details = new }
  }
}

/// What the menus show that changes as a refresh starts and ends. Apart from the rest: the toolbar would be laid
/// out again each time.
struct RefreshedValues: Equatable {
  /// The menu bar item's.
  var title = "MarketPulse"
  var canEnterDemo = false
}

@MainActor
final class RefreshedState: ObservableObject {
  @Published private(set) var values = RefreshedValues()

  func show(_ new: RefreshedValues) {
    if new != values { values = new }
  }
}
