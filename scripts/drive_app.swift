import AppKit
import ApplicationServices

// Drives a running MarketPulse app through the macOS Accessibility API, the way VoiceOver or a
// person would: it finds controls by their visible or accessibility label and presses them.
// scripts/smoke_restore_app.py and scripts/screenshot_app.py compile it with swiftc and run one
// command per step:
//
//   drive_app <pid> workspace <name>          choose a workspace from the Workspace menu
//   drive_app <pid> menu <menu> <item>        choose an enabled item from one of the app's menus
//   drive_app <pid> press <label>             press the first enabled control with this label
//   drive_app <pid> press-prefix <label>      ... whose label starts with this text
//   drive_app <pid> wait-enabled <label>      wait until a control with this label is enabled
//   drive_app <pid> wait-text <text>          wait until some text in the app contains <text>
//   drive_app <pid> wait-gone <label>         wait until no control has this label
//   drive_app <pid> settle                    wait until the windows stop changing and nothing is loading
//   drive_app <pid> resize <width> <height>   move the window to the screen's top left and resize it
//   drive_app <pid> window-id [sheet]         print the window's (or its open sheet's) number
//   drive_app <pid> screen                    print the screens' sizes and whether screen capture is allowed
//
// `resize` takes points and prints the size the window ended up with: the app may hold it to its
// minimum, or the screen to its own size. `window-id` prints the number `screencapture -l` takes.
// Each command waits up to 60 seconds. On failure it prints the app's accessibility tree and
// exits 1, except `settle`, which exits 3 without the tree when the windows don't settle in 30
// seconds. The calling process needs the Accessibility permission (CI runners have it).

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
func everything(under root: AXUIElement) -> [AXUIElement] {
  var found: [AXUIElement] = []
  var queue = [root]
  while !queue.isEmpty && found.count < 20_000 {
    let element = queue.removeFirst()
    found.append(element)
    queue.append(contentsOf: children(element))
  }
  return found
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
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let value = condition() { return value }
    Thread.sleep(forTimeInterval: 0.25)
  }
  fail(app, "Timed out after \(Int(timeout)) s waiting for \(what).")
}

/// Sets a window's position or size: `value` is the CGPoint or CGSize that `type` names.
func setWindow<T>(_ app: AXUIElement, _ window: AXUIElement, _ name: String, _ type: AXValueType, _ value: T) {
  var value = value
  guard let wrapped = AXValueCreate(type, &value) else { fail(app, "Couldn't describe the window's \(name).") }
  let result = AXUIElementSetAttributeValue(window, name as CFString, wrapped)
  if result != .success { fail(app, "Setting the window's \(name) failed (AXError \(result.rawValue)).") }
}

func press(_ app: AXUIElement, _ element: AXUIElement, _ what: String) {
  let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
  if result != .success { fail(app, "Pressing \(what) failed (AXError \(result.rawValue)).") }
  print("Pressed \(what)")
}

/// A spinner, or a progress bar that doesn't know how far it is. A bar with a value is a chart.
func isLoading(_ element: AXUIElement) -> Bool {
  switch text(element, kAXRoleAttribute) ?? "" {
  case kAXBusyIndicatorRole: return true
  case kAXProgressIndicatorRole: return attribute(element, kAXValueAttribute) == nil
  default: return false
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
let counts = ["menu": 2..<3, "resize": 2..<3, "settle": 0..<1, "window-id": 0..<2, "screen": 0..<1]
guard (counts[command] ?? 1..<2).contains(rest.count) else { usage() }
NSRunningApplication(processIdentifier: pid)?.activate()

switch command {
case "workspace", "menu":
  let (menu, title) = command == "workspace" ? ("Workspace", argument) : (rest[0], rest[1])
  let item = waitFor(app, "the \(menu) menu's \(title) item") { menuItem(app, menu: menu, item: title) }
  press(app, item, "\(menu) › \(title)")
case "press", "press-prefix":
  let match: (String) -> Bool = command == "press" ? { $0 == argument } : { $0.hasPrefix(argument) }
  let control = waitFor(app, "an enabled \"\(argument)\" control") {
    controls(app, matching: match).first(where: isEnabled)
  }
  press(app, control, "\"\(labels(control).first ?? argument)\"")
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
case "settle":
  // Settled: three looks 0.3 s apart find the same elements with the same labels, none loading.
  let deadline = Date().addingTimeInterval(30)
  var last: [String] = []
  var calm = 0
  while Date() < deadline {
    let elements = windows(app).flatMap { everything(under: $0) }
    let seen = elements.map { (text($0, kAXRoleAttribute) ?? "?") + ":" + labels($0).joined(separator: "|") }
    calm = !elements.isEmpty && seen == last && !elements.contains(where: isLoading) ? calm + 1 : 0
    if calm >= 2 {
      print("Settled")
      exit(0)
    }
    last = seen
    Thread.sleep(forTimeInterval: 0.3)
  }
  print("WARNING: the app's windows were still changing, or loading, after 30 s.")
  exit(3)
case "resize":
  guard let width = Double(rest[0]), let height = Double(rest[1]) else { usage() }
  let window = waitFor(app, "the portfolio window") { portfolioWindow(app) }
  // The main screen (global coordinates start at its top left), below the menu bar at its left edge, so
  // as much of the window as fits is on screen.
  guard let screen = NSScreen.screens.first else { fail(app, "There's no screen.") }
  let origin = CGPoint(x: screen.visibleFrame.minX, y: screen.frame.maxY - screen.visibleFrame.maxY)
  setWindow(app, window, kAXPositionAttribute, .cgPoint, origin)
  setWindow(app, window, kAXSizeAttribute, .cgSize, CGSize(width: width, height: height))
  setWindow(app, window, kAXPositionAttribute, .cgPoint, origin)  // macOS moves a window that grew past the screen
  // The window resizes in steps as SwiftUI lays it out again: wait until two looks agree.
  var last = CGRect.null
  let shown = waitFor(app, "the window to stop resizing") { () -> CGRect? in
    let now = frame(window)
    defer { last = now ?? .null }
    return now == last ? now : nil
  }
  print("Window frame: \(Int(shown.width))x\(Int(shown.height)) at \(Int(shown.minX)),\(Int(shown.minY))")
case "window-id":
  if !["", "sheet"].contains(argument) { usage() }
  let window = waitFor(app, "the portfolio window") { portfolioWindow(app) }
  var target = window
  if argument == "sheet" {
    target = waitFor(app, "a sheet on the window") { sheet(of: window) }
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
default:
  print("unknown command \(command)")
  exit(2)
}
