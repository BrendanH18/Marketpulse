import AppKit
import ApplicationServices

// Drives a running MarketPulse app through the macOS Accessibility API, the way VoiceOver or a
// person would: it finds controls by their visible or accessibility label and presses them.
// scripts/smoke_restore_app.py, scripts/smoke_window_app.py and scripts/screenshot_app.py compile it with
// swiftc and run one command per step:
//
//   drive_app <pid> workspace <name> [<menu>] choose a workspace from the Workspace menu, named <menu> in the
//                                             app's language, and wait until the window shows it
//   drive_app <pid> menu <menu> <item>        choose an enabled item from one of the app's menus
//   drive_app <pid> press <label>             press the first enabled control with this label
//   drive_app <pid> press-prefix <label>      ... whose label starts with this text
//   drive_app <pid> select <text>             select the first table row that shows or reads this text, and
//                                             put the keyboard's focus on its table
//   drive_app <pid> deselect <text>           take the selection off that row
//   drive_app <pid> select-briefly <text>     select it for a tenth of a second, less than its details take to open
//   drive_app <pid> choose <control> <item>   open this control's menu and choose an item from it
//   drive_app <pid> choose-file <path>        choose this file in the open panel that's showing
//   drive_app <pid> key <name>                type a key into the app: down, up, left, space, return, escape,
//                                             find (⌘F) or extend (⇧↓)
//   drive_app <pid> focus <label>             put the keyboard's focus on the control that starts with <label>
//   drive_app <pid> type <text>               type text into what has the keyboard's focus
//   drive_app <pid> adjust <label> up|down    do what VoiceOver's up or down does to a control
//   drive_app <pid> hover <x> <y> [popover]   move the pointer over the portfolio window (or the popover), to a
//                                             place given in percent of its width and height
//   drive_app <pid> click <x> <y>             ... and click there
//   drive_app <pid> drag <label> <label>      drag one control onto another
//   drive_app <pid> menu-bar-item             click the app's item in the menu bar, which opens or closes its popover
//   drive_app <pid> wait-enabled <label>      wait until a control with this label is enabled
//   drive_app <pid> wait-text <text>          wait until some text in the app contains <text>
//   drive_app <pid> wait-gone <label>         wait until no control has this label
//   drive_app <pid> wait-no-text <text>       wait until no text in the app contains <text>
//   drive_app <pid> wait-selected <label>     wait until the control that starts with <label> is selected
//   drive_app <pid> wait-unselected <label>   ... until it's there and isn't
//   drive_app <pid> settle                    wait until the windows stop changing and nothing is loading
//   drive_app <pid> resize <width> <height>   move the window to the screen's top left and resize it
//   drive_app <pid> window-id [sheet|popover] print the window's (or its open sheet's, or the popover's) number
//   drive_app <pid> window-id <title>         print the number of the app's window with this title
//   drive_app <pid> screen                    print the screens' sizes and whether screen capture is allowed
//   drive_app <pid> display <width> <height>  switch the main display to this mode until logout
//
// `resize` takes points and prints the size the window ended up with: the app may hold it to its
// minimum, or the screen to its own size. `window-id` prints the number `screencapture -l` takes.
// `display` prints the mode it replaced, to switch back to; `screen` and `display` ignore <pid>.
// Each command waits up to 60 seconds. On failure it prints the app's accessibility tree and
// exits 1, except `settle`, which exits 3 when the windows don't settle in 10 seconds and prints
// what kept changing. The calling process needs the Accessibility permission (CI runners have it).

let timeout: TimeInterval = 60

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
    return nil
  }
  return value
}

func text(_ element: AXUIElement, _ name: String) -> String? {
  attribute(element, name) as? String
}

func children(_ element: AXUIElement) -> [AXUIElement] {
  attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func labels(_ element: AXUIElement) -> [String] {
  [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { text(element, $0) }
}

func isEnabled(_ element: AXUIElement) -> Bool {
  (attribute(element, kAXEnabledAttribute) as? Bool) ?? true
}

/// Every element under `root`, breadth first. SwiftUI trees are shallow enough to walk whole.
/// `intoTables: false` stops at tables and outlines, whose rows macOS builds as they're asked for.
func everything(under root: AXUIElement, intoTables: Bool = true) -> [AXUIElement] {
  var found: [AXUIElement] = []
  var queue = [root]
  while !queue.isEmpty && found.count < 20_000 {
    let element = queue.removeFirst()
    found.append(element)
    if intoTables || ![kAXTableRole, kAXOutlineRole].contains(text(element, kAXRoleAttribute) ?? "") {
      queue.append(contentsOf: children(element))
    }
  }
  return found
}

/// What `settle` compares between looks: each element's role and labels, and a table's row count.
func summary(_ element: AXUIElement) -> String {
  let rows = (attribute(element, kAXRowsAttribute) as? [AXUIElement]).map { " \($0.count) rows" } ?? ""
  return (text(element, kAXRoleAttribute) ?? "?") + ":" + labels(element).joined(separator: "|") + rows
}

func windows(_ app: AXUIElement) -> [AXUIElement] {
  attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
}

func sheet(of window: AXUIElement) -> AXUIElement? {
  children(window).first(where: { text($0, kAXRoleAttribute) == kAXSheetRole })
}

/// The open sheet's elements when a sheet is showing, so a press can't reach the window behind it.
func scope(_ app: AXUIElement) -> [AXUIElement] {
  for window in windows(app) {
    if let sheet = sheet(of: window) {
      return everything(under: sheet)
    }
  }
  return windows(app).flatMap { everything(under: $0) }
}

func controls(_ app: AXUIElement, matching match: (String) -> Bool) -> [AXUIElement] {
  scope(app).filter { element in
    let role = text(element, kAXRoleAttribute)
    return role != kAXStaticTextRole && labels(element).contains(where: match)
  }
}

/// The portfolio window: the app's standard window, the main one if there are several.
func portfolioWindow(_ app: AXUIElement) -> AXUIElement? {
  let standard = windows(app).filter { text($0, kAXSubroleAttribute) == kAXStandardWindowSubrole }
  return standard.first(where: { (attribute($0, kAXMainAttribute) as? Bool) == true }) ?? standard.first
}

/// An element's frame in global coordinates, whose origin is the top left of the main screen.
func frame(_ element: AXUIElement) -> CGRect? {
  guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
    CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
  else { return nil }
  var origin = CGPoint.zero
  var extent = CGSize.zero
  AXValueGetValue(position as! AXValue, .cgPoint, &origin)
  AXValueGetValue(size as! AXValue, .cgSize, &extent)
  return CGRect(origin: origin, size: extent)
}

/// The number of the on-screen window of `pid` whose frame is `bounds`.
func windowNumber(_ pid: pid_t, matching bounds: CGRect) -> CGWindowID? {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
  for info in list as? [[String: Any]] ?? [] {
    guard (info[kCGWindowOwnerPID as String] as? Int) == Int(pid), (info[kCGWindowLayer as String] as? Int) == 0,
      let number = info[kCGWindowNumber as String] as? Int,
      let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
      let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
    else { continue }
    let apart = [rect.minX - bounds.minX, rect.minY - bounds.minY, rect.maxX - bounds.maxX, rect.maxY - bounds.maxY]
    if apart.allSatisfy({ abs($0) <= 2 }) { return CGWindowID(number) }
  }
  return nil
}

/// The popover of the app's menu bar item: its number and its frame. It's above the windows, and so is the item
/// itself, which is only as high as the menu bar.
func popover(_ pid: pid_t) -> (number: CGWindowID, frame: CGRect)? {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
  for info in list as? [[String: Any]] ?? [] {
    guard (info[kCGWindowOwnerPID as String] as? Int) == Int(pid), (info[kCGWindowLayer as String] as? Int) != 0,
      let number = info[kCGWindowNumber as String] as? Int,
      let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
      let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary), rect.height > 100
    else { continue }
    return (CGWindowID(number), rect)
  }
  return nil
}

/// Whether one of the app's menus is open. An open menu isn't in the accessibility tree, but it's a window.
func menuIsOpen(_ pid: pid_t) -> Bool {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
  return (list as? [[String: Any]] ?? []).contains { info in
    (info[kCGWindowOwnerPID as String] as? Int) == Int(pid)
      && (info[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow))
  }
}

/// Every table with its rows. SwiftUI's lists are outlines or tables, the sidebar's included.
func tables(_ app: AXUIElement) -> [(table: AXUIElement, rows: [AXUIElement])] {
  scope(app).filter { [kAXTableRole, kAXOutlineRole].contains(text($0, kAXRoleAttribute) ?? "") }
    .map { ($0, attribute($0, kAXRowsAttribute) as? [AXUIElement] ?? []) }
}

/// Everything a row reads, for finding one by any of its cells.
func spoken(_ row: AXUIElement) -> String {
  everything(under: row).flatMap(labels).filter { !$0.isEmpty }.joined(separator: ", ")
}

func menuItem(_ app: AXUIElement, menu name: String, item title: String) -> AXUIElement? {
  guard let menuBar = attribute(app, kAXMenuBarAttribute).map({ $0 as! AXUIElement }) else {
    return nil
  }
  let menu = children(menuBar).first { text($0, kAXTitleAttribute) == name }
  return menu.flatMap { everything(under: $0).first { text($0, kAXTitleAttribute) == title && isEnabled($0) } }
}

func dump(_ element: AXUIElement, depth: Int = 0) {
  guard depth < 40 else { return }
  let role = text(element, kAXRoleAttribute) ?? "?"
  let shown = labels(element).filter { !$0.isEmpty }.map { "\"\($0)\"" }.joined(separator: " ")
  print(
    String(repeating: "  ", count: depth) + role + (isEnabled(element) ? "" : " (disabled)") + " "
      + shown)
  for child in children(element) { dump(child, depth: depth + 1) }
}

func fail(_ app: AXUIElement, _ message: String) -> Never {
  print("FAIL: \(message)\nAccessibility tree:")
  for window in windows(app) { dump(window) }
  exit(1)
}

/// Polls `condition` until it returns a value or the timeout passes.
func waitFor<T>(_ app: AXUIElement, _ what: String, _ condition: () -> T?) -> T {
  if let value = soon(within: timeout, condition) { return value }
  fail(app, "Timed out after \(Int(timeout)) s waiting for \(what).")
}

/// What `condition` comes to within so many seconds, or nil.
func soon<T>(within seconds: TimeInterval, _ condition: () -> T?) -> T? {
  let deadline = Date().addingTimeInterval(seconds)
  while Date() < deadline {
    if let value = condition() { return value }
    Thread.sleep(forTimeInterval: 0.1)
  }
  return nil
}

/// Sets a window's position or size, given as an AXValue of a CGPoint or CGSize.
func setWindow(_ app: AXUIElement, _ window: AXUIElement, _ name: String, _ value: AXValue?) {
  guard let value else { fail(app, "Couldn't describe the window's \(name).") }
  let result = AXUIElementSetAttributeValue(window, name as CFString, value)
  if result != .success { fail(app, "Setting the window's \(name) failed (AXError \(result.rawValue)).") }
}

func press(_ app: AXUIElement, _ element: AXUIElement, _ what: String) {
  let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
  if result != .success { fail(app, "Pressing \(what) failed (AXError \(result.rawValue)).") }
  print("Pressed \(what)")
}

/// Types a key into the app, once it's in front. `change` sees the event before it goes.
func strike(_ app: AXUIElement, _ pid: pid_t, _ code: CGKeyCode, _ change: (CGEvent) -> Void = { _ in }) {
  _ = waitFor(app, "the app to come to the front") { () -> Bool? in
    (attribute(app, kAXFrontmostAttribute) as? Bool) == true ? true : nil
  }
  for down in [true, false] {
    if let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) {
      change(event)
      event.postToPid(pid)
    }
    Thread.sleep(forTimeInterval: 0.02)
  }
}

/// An event can be lost when the process that posted it ends right away.
func delivered() { Thread.sleep(forTimeInterval: 0.1) }

func type(_ app: AXUIElement, _ pid: pid_t, _ character: Character) {
  let units = Array(String(character).utf16)
  strike(app, pid, 0) { $0.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
}

/// Types a key as the keyboard does, for whatever has its focus: a panel that opens files isn't the app's own.
func strikeKeyboard(_ code: CGKeyCode, _ flags: CGEventFlags = [], _ character: Character? = nil) {
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
    event?.flags = flags
    if let units = character.map({ Array(String($0).utf16) }) {
      event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    event?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.02)
  }
}

/// The panel that opens a file, while it's showing: nothing else in the app answers until it closes.
func openPanel(_ app: AXUIElement) -> AXUIElement? {
  windows(app).first { (attribute($0, kAXModalAttribute) as? Bool) == true }
}

/// Posts mouse events the app gets as if from the mouse, a moment apart: a click or a drag made
/// all at once is taken for something else.
func mouse(_ events: [(CGEventType, CGPoint)]) {
  for (type, point) in events {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
      .post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.1)
  }
}

/// A spinner, or a progress bar that doesn't know how far it is. A bar with a value is a chart.
func isLoading(_ element: AXUIElement) -> Bool {
  switch text(element, kAXRoleAttribute) ?? "" {
  case kAXBusyIndicatorRole: return true
  case kAXProgressIndicatorRole: return attribute(element, kAXValueAttribute) == nil
  default: return false
  }
}

/// Where to press the mouse on the control that starts with `label`.
func center(_ app: AXUIElement, _ label: String) -> CGPoint {
  waitFor(app, "a control that starts with \"\(label)\"") {
    controls(app, matching: { $0.hasPrefix(label) }).lazy.filter(isEnabled)
      .compactMap(frame).first.map { CGPoint(x: $0.midX, y: $0.midY) }
  }
}

func usage() -> Never {
  print("usage: drive_app <pid> <command> [<argument>...]; see the comment at the top of drive_app.swift")
  exit(2)
}

let arguments = CommandLine.arguments
guard arguments.count >= 3, let pid = pid_t(arguments[1]) else { usage() }
guard AXIsProcessTrusted() else {
  print("FAIL: this process doesn't have the Accessibility permission.")
  exit(1)
}
let app = AXUIElementCreateApplication(pid)
let command = arguments[2]
let rest = Array(arguments.dropFirst(3))
let argument = rest.first ?? ""
let keys: [String: CGKeyCode] = [
  "down": 125, "up": 126, "left": 123, "space": 49, "return": 36, "escape": 53, "find": 3, "extend": 125,
]
let counts = [
  "menu": 2..<3, "choose": 2..<3, "resize": 2..<3, "settle": 0..<1, "window-id": 0..<2,
  "screen": 0..<1, "display": 2..<3, "hover": 2..<4, "click": 2..<3, "adjust": 2..<3, "drag": 2..<3,
  "menu-bar-item": 0..<1, "workspace": 1..<3,
]
guard (counts[command] ?? 1..<2).contains(rest.count) else { usage() }
NSRunningApplication(processIdentifier: pid)?.activate()

switch command {
case "workspace", "menu":
  let (menu, title) = command == "workspace" ? (rest.count > 1 ? rest[1] : "Workspace", argument) : (rest[0], rest[1])
  let item = waitFor(app, "the \(menu) menu's \(title) item") { menuItem(app, menu: menu, item: title) }
  // An item that opens a file panel doesn't answer until the panel has closed.
  let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
  if result != .success && !(result == .cannotComplete && openPanel(app) != nil) {
    fail(app, "Pressing \(menu) › \(title) failed (AXError \(result.rawValue)).")
  }
  if command == "workspace" {
    // The window's title is the workspace's and then its subtitle: "Watchlist – 7 symbols".
    _ = waitFor(app, "the window to show \(title)") { () -> Bool? in
      let shown = portfolioWindow(app).flatMap { text($0, kAXTitleAttribute) } ?? ""
      return shown == title || shown.hasPrefix("\(title) ") ? true : nil
    }
  }
  print("Pressed \(menu) › \(title)")
case "press", "press-prefix":
  let match: (String) -> Bool = command == "press" ? { $0 == argument } : { $0.hasPrefix(argument) }
  let control = waitFor(app, "an enabled \"\(argument)\" control") {
    controls(app, matching: match).first(where: isEnabled)
  }
  press(app, control, "\"\(labels(control).first ?? argument)\"")
case "select", "deselect", "select-briefly":
  let (table, row) = waitFor(app, "a row with \"\(argument)\"") { () -> (AXUIElement, AXUIElement)? in
    for (table, rows) in tables(app) {
      if let row = rows.first(where: { spoken($0).contains(argument) }) { return (table, row) }
    }
    return nil
  }
  let selecting = command != "deselect"
  if selecting {
    // A key typed next goes to the focus, which can take a moment to move here.
    _ = waitFor(app, "the table to take the keyboard's focus") { () -> Bool? in
      AXUIElementSetAttributeValue(table, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      return (attribute(table, kAXFocusedAttribute) as? Bool) == true ? true : nil
    }
  }
  let value: CFBoolean = selecting ? kCFBooleanTrue : kCFBooleanFalse
  let result = AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, value)
  if result != .success { fail(app, "Selecting \"\(argument)\" failed (AXError \(result.rawValue)).") }
  print("\(selecting ? "Selected" : "Deselected") \(spoken(row))")
  if command == "select-briefly" {
    Thread.sleep(forTimeInterval: 0.1)
    AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanFalse)
  }
case "key":
  guard let code = keys[argument] else { usage() }
  strike(app, pid, code) {
    if argument == "find" { $0.flags = .maskCommand }
    if argument == "extend" { $0.flags = .maskShift }
  }
  delivered()
  print("Typed \(argument)")
case "type":
  for character in argument { type(app, pid, character) }
  delivered()
  print("Typed \"\(argument)\"")
case "focus":
  _ = waitFor(app, "\"\(argument)\" to take the keyboard's focus") { () -> Bool? in
    guard let control = controls(app, matching: { $0.hasPrefix(argument) }).first(where: isEnabled) else { return nil }
    AXUIElementSetAttributeValue(control, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    return (attribute(control, kAXFocusedAttribute) as? Bool) == true ? true : nil
  }
  print("Focused \"\(argument)\"")
case "adjust":
  guard ["up", "down"].contains(rest[1]) else { usage() }
  let control = waitFor(app, "\"\(argument)\"") { controls(app, matching: { $0.hasPrefix(argument) }).first }
  let action = rest[1] == "up" ? kAXIncrementAction : kAXDecrementAction
  let result = AXUIElementPerformAction(control, action as CFString)
  if result != .success { fail(app, "Adjusting \"\(argument)\" failed (AXError \(result.rawValue)).") }
  print("Adjusted \(labels(control).joined(separator: ": "))")
case "hover", "click":
  guard let across = Double(rest[0]), let down = Double(rest[1]) else { usage() }
  let bounds =
    rest.last == "popover"
    ? waitFor(app, "the popover in the window server's list") { popover(pid)?.frame }
    : waitFor(app, "the portfolio window") { portfolioWindow(app).flatMap(frame) }
  let place = CGPoint(x: bounds.minX + bounds.width * across / 100, y: bounds.minY + bounds.height * down / 100)
  // In two steps, as a pointer arrives: a view can miss a move that starts inside it.
  mouse([(.mouseMoved, CGPoint(x: place.x - 3, y: place.y)), (.mouseMoved, place)])
  if command == "click" { mouse([(.leftMouseDown, place), (.leftMouseUp, place)]) }
  print("\(command == "click" ? "Clicked" : "Pointed") at \(Int(place.x)),\(Int(place.y))")
case "drag":
  let (from, to) = (center(app, argument), center(app, rest[1]))
  let (across, down) = (to.x - from.x, to.y - from.y)
  mouse([(.mouseMoved, from), (.leftMouseDown, from)])
  for step in 1...12 {
    let part = CGFloat(step) / 12
    mouse([(.leftMouseDragged, CGPoint(x: from.x + across * part, y: from.y + down * part))])
  }
  mouse([(.leftMouseUp, to), (.mouseMoved, .zero)])
  print("Dragged \(argument) to \(rest[1])")
case "choose":
  let menus = [kAXMenuButtonRole, kAXPopUpButtonRole]
  func isMenu(_ element: AXUIElement) -> Bool { menus.contains(text(element, kAXRoleAttribute) ?? "") }
  func chosen() -> Bool? {
    controls(app, matching: { $0 == argument }).flatMap { everything(under: $0) }.flatMap(labels).contains(rest[1])
      ? true : nil
  }
  // As a person does it, since an open menu isn't in the accessibility tree: a click opens it, the first
  // word of an item selects that one (a space would choose it), and Return chooses it. Typed any earlier,
  // the word goes to the text field that has the keyboard's focus.
  func choose() {
    let control = waitFor(app, "an enabled \"\(argument)\" menu") {
      // The label can be on a group around the button.
      controls(app, matching: { $0 == argument }).filter(isEnabled).lazy
        .compactMap { everything(under: $0).first(where: isMenu) }.first
    }
    guard let bounds = frame(control) else { fail(app, "\"\(argument)\" isn't anywhere on the screen.") }
    let place = CGPoint(x: bounds.midX, y: bounds.midY)
    _ = waitFor(app, "the last menu to close") { menuIsOpen(pid) ? nil : true }
    mouse([(.mouseMoved, place), (.leftMouseDown, place), (.leftMouseUp, place)])
    _ = waitFor(app, "the \"\(argument)\" menu to open") { menuIsOpen(pid) ? true : nil }
    for character in rest[1].prefix(while: { $0 != " " }) { type(app, pid, character) }
    strike(app, pid, keys["return"]!)
    // Out of the way, or the control's tooltip shows.
    let screen = NSScreen.screens.first?.frame.size ?? .zero
    mouse([(.mouseMoved, CGPoint(x: screen.width - 2, y: screen.height - 2))])
  }
  choose()
  // This one opens something, so the control doesn't change to it.
  if rest[1].hasSuffix("…") {
    delivered()
  } else {
    // An open menu can still miss what's typed, for a moment.
    for _ in 1...2 where soon(within: 5, chosen) == nil {
      if menuIsOpen(pid) { strike(app, pid, keys["escape"]!) }
      choose()
    }
    _ = waitFor(app, "\(argument) to be \(rest[1])", chosen)
  }
  print("Chose \(argument) › \(rest[1])")
case "choose-file":
  _ = waitFor(app, "the panel that opens files") { openPanel(app) }
  Thread.sleep(forTimeInterval: 1)
  // ⇧⌘G asks for a path; Return goes to it, and once more opens it.
  strikeKeyboard(5, [.maskCommand, .maskShift])
  Thread.sleep(forTimeInterval: 1)
  for character in argument { strikeKeyboard(0, [], character) }
  for _ in 1...2 {
    Thread.sleep(forTimeInterval: 1)
    strikeKeyboard(keys["return"]!)
  }
  _ = waitFor(app, "the panel to close") { openPanel(app) == nil ? true : nil }
  print("Chose \(argument)")
case "menu-bar-item":
  let item = waitFor(app, "the app's menu bar item") {
    attribute(app, kAXExtrasMenuBarAttribute).map { $0 as! AXUIElement }.flatMap { children($0).first }
  }
  press(app, item, "the menu bar item")
case "wait-enabled":
  _ = waitFor(app, "\"\(argument)\" to be enabled") {
    controls(app, matching: { $0 == argument }).first(where: isEnabled)
  }
  print("\"\(argument)\" is enabled")
case "wait-text":
  let found = waitFor(app, "text containing \"\(argument)\"") {
    scope(app).flatMap(labels).first { $0.contains(argument) }
  }
  print("Found: \(found)")
case "wait-gone":
  _ = waitFor(app, "\"\(argument)\" to go away") {
    controls(app, matching: { $0 == argument }).isEmpty ? true : nil
  }
  print("\"\(argument)\" is gone")
case "wait-no-text":
  _ = waitFor(app, "no text containing \"\(argument)\"") {
    scope(app).flatMap(labels).contains { $0.contains(argument) } ? nil : true
  }
  print("Nothing says \"\(argument)\"")
case "wait-selected", "wait-unselected":
  let selected = command == "wait-selected"
  _ = waitFor(app, "\"\(argument)\" to be \(selected ? "selected" : "there and not selected")") { () -> Bool? in
    let control = controls(app, matching: { $0.hasPrefix(argument) }).first
    return control.map { (attribute($0, kAXSelectedAttribute) as? Bool) == true } == selected ? true : nil
  }
  print("\"\(argument)\" \(selected ? "is" : "isn't") selected")
case "settle":
  // Settled: three looks 0.3 s apart find the same elements with the same labels, none loading.
  // A table counts as one element with its row count.
  let deadline = Date().addingTimeInterval(10)
  var last: [String] = []
  var changing = ["no window"]
  var calm = 0
  while Date() < deadline {
    let elements = windows(app).flatMap { everything(under: $0, intoTables: false) }
    let seen = elements.map(summary)
    let loading = elements.filter(isLoading).map { "loading " + labels($0).joined(separator: "|") }
    changing = seen == last ? loading : Set(seen).symmetricDifference(last).sorted() + loading
    calm = !elements.isEmpty && seen == last && loading.isEmpty ? calm + 1 : 0
    if calm >= 2 {
      print("Settled")
      exit(0)
    }
    last = seen
    Thread.sleep(forTimeInterval: 0.3)
  }
  let shown = changing.isEmpty ? ["the order of elements"] : changing
  print("WARNING: still changing after 10 s: " + shown.prefix(6).joined(separator: " / "))
  exit(3)
case "resize":
  guard let width = Double(rest[0]), let height = Double(rest[1]) else { usage() }
  let window = waitFor(app, "the portfolio window") { portfolioWindow(app) }
  // The main screen (global coordinates start at its top left), below the menu bar at its left edge, so
  // as much of the window as fits is on screen.
  guard let screen = NSScreen.screens.first else { fail(app, "There's no screen.") }
  var origin = CGPoint(x: screen.visibleFrame.minX, y: screen.frame.maxY - screen.visibleFrame.maxY)
  var size = CGSize(width: width, height: height)
  setWindow(app, window, kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
  setWindow(app, window, kAXSizeAttribute, AXValueCreate(.cgSize, &size))
  // macOS moves a window that grew past the bottom of the screen.
  setWindow(app, window, kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
  // The window resizes in steps as SwiftUI lays it out again: wait until two looks agree.
  var last = CGRect.null
  let shown = waitFor(app, "the window to stop resizing") { () -> CGRect? in
    let now = frame(window)
    defer { last = now ?? .null }
    return now == last ? now : nil
  }
  print("Window frame: \(Int(shown.width))x\(Int(shown.height)) at \(Int(shown.minX)),\(Int(shown.minY))")
case "window-id":
  if argument == "popover" {
    print(waitFor(app, "the popover in the window server's list") { popover(pid)?.number })
    break
  }
  let target: AXUIElement
  switch argument {
  case "": target = waitFor(app, "the portfolio window") { portfolioWindow(app) }
  case "sheet": target = waitFor(app, "a sheet on the window") { portfolioWindow(app).flatMap(sheet) }
  default:
    target = waitFor(app, "a window named \"\(argument)\"") {
      windows(app).first { text($0, kAXTitleAttribute) == argument }
    }
  }
  let number = waitFor(app, "the window in the window server's list") {
    frame(target).flatMap { windowNumber(pid, matching: $0) }
  }
  print(number)
case "screen":
  for screen in NSScreen.screens {
    let size = screen.frame.size
    let visible = screen.visibleFrame.size
    print(
      "Screen: \(Int(size.width))x\(Int(size.height)) points, \(Int(visible.width))x\(Int(visible.height)) "
        + "below the menu bar, scale \(screen.backingScaleFactor)")
  }
  let modes = CGDisplayCopyAllDisplayModes(CGMainDisplayID(), nil) as? [CGDisplayMode] ?? []
  print("Display modes: " + modes.map { "\($0.width)x\($0.height)" }.joined(separator: ", "))
  print("Screen capture allowed: \(CGPreflightScreenCaptureAccess())")
case "display":
  // A mode set with CGDisplaySetDisplayMode lasts only as long as this process; this one lasts the session.
  guard let width = Int(rest[0]), let height = Int(rest[1]) else { usage() }
  let display = CGMainDisplayID()
  let modes = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []
  var config: CGDisplayConfigRef?
  guard let current = CGDisplayCopyDisplayMode(display),
    let mode = modes.first(where: { $0.width == width && $0.height == height }),
    CGBeginDisplayConfiguration(&config) == .success, let config
  else {
    print("FAIL: the main display can't switch to \(width)x\(height).")
    exit(1)
  }
  CGConfigureDisplayWithDisplayMode(config, display, mode, nil)
  let result = CGCompleteDisplayConfiguration(config, .forSession)
  if result != .success {
    print("FAIL: switching the main display to \(width)x\(height) failed (CGError \(result.rawValue)).")
    exit(1)
  }
  print("Display was \(current.width)x\(current.height), now \(width)x\(height)")
default:
  print("unknown command \(command)")
  exit(2)
}
