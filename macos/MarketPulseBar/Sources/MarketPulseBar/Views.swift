import SwiftUI

@main
struct MarketPulseBarApp: App {
  // The delegate owns the model so it can reopen the portfolio window from the Dock.
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra {
      PopoverView(model: delegate.model)
    } label: {
      MenuBarLabel(menu: delegate.model.menu)
    }
    .menuBarExtraStyle(.window)
    .commands {
      CommandGroup(after: .appInfo) {
        UpdateCommands(model: delegate.model, menu: delegate.model.menu)
      }
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { delegate.model.showSettingsWindow() }.keyboardShortcut(",")
      }
      CommandGroup(after: .newItem) {
        LedgerFileCommands(model: delegate.model, menu: delegate.model.menu)
      }
      CommandGroup(after: .pasteboard) {
        Divider()
        Button("Find Anything…") { delegate.model.findAnything() }.keyboardShortcut("k")
      }
      SidebarCommands()
      CommandGroup(after: .sidebar) {
        ViewCommands(model: delegate.model, menu: delegate.model.menu)
      }
      CommandMenu("Workspace") {
        WorkspaceCommands(model: delegate.model)
      }
      CommandGroup(before: .windowList) {
        // Brings the window back once it's closed; the popover's button says the same.
        Button("Open MarketPulse") { delegate.model.showPortfolio() }.keyboardShortcut("0")
      }
      CommandGroup(replacing: .help) {
        HelpCommands(model: delegate.model, menu: delegate.model.menu)
      }
    }
  }
}

struct MenuBarLabel: View {
  @ObservedObject var menu: MenuState

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "waveform.path.ecg")
      Text(menu.values.title).monospacedDigit()
    }
  }
}

// Each group follows only what the menus show. The command palette (CommandPaletteItems.swift) lists the same
// commands, in the same words.

/// What reads or writes the ledger as a whole.
struct LedgerFileCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    Button("Record Transaction…") { model.newTransaction() }.keyboardShortcut("n").disabled(!menu.values.canEdit)
    Divider()
    Button("Import CSV…") { model.chooseImport() }.keyboardShortcut("i").disabled(!menu.values.canEdit)
    Button("Export Ledger…") { model.exportLedger() }.keyboardShortcut("e").disabled(!menu.values.canEdit)
    Button("Back Up Now") { model.backUp() }.disabled(!menu.values.canEdit)
    Divider()
    Button("Open in Terminal") { model.openTUI() }.disabled(menu.values.demo)
  }
}

/// How the window shows the portfolio.
struct ViewCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    Button(menu.details == true ? String(localized: "Hide Details") : String(localized: "Show Details")) {
      model.toggleDetails()
    }
    .keyboardShortcut("i", modifiers: [.command, .option]).disabled(menu.details == nil)
    Divider()
    Button(menu.values.privacy ? String(localized: "Show Amounts") : String(localized: "Hide Amounts")) {
      model.togglePrivacy()
    }
    .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(!menu.values.canEdit)
    Button("Refresh") { model.refresh() }.keyboardShortcut("r")
    Divider()
  }
}

/// ⌘1 to ⌘9 open the first nine workspaces, in sidebar order, from anywhere in the app.
struct WorkspaceCommands: View {
  let model: StatusModel

  var body: some View {
    ForEach(Workspace.allCases) { workspace in
      Button(workspace.title) { model.showWorkspace(workspace) }.keyboardShortcut(workspace.shortcut)
    }
  }
}

/// "Update Available" when the last check found a newer release, and a way to check now.
struct UpdateCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    if StatusModel.updatesSupported {
      if let version = menu.values.update {
        Button("Update Available: MarketPulse \(version)…") { model.openReleaseNotes() }
        Button("Copy Install Command") { model.copyInstallCommand() }
      }
      Button("Check for Updates…") { model.checkForUpdatesInSettings() }.disabled(!menu.values.canCheckForUpdates)
    }
  }
}

/// The way back to the welcome and the demo after the first run.
struct HelpCommands: View {
  let model: StatusModel
  @ObservedObject var menu: MenuState

  var body: some View {
    Button("Welcome to MarketPulse") { model.showWelcome() }
    if menu.values.demo {
      Button("Leave the Demo") { model.leaveDemo() }.disabled(!menu.values.canLeaveDemo)
    } else {
      Button("Explore a Demo Portfolio") {
        model.showPortfolio()
        model.enterDemo()
      }.disabled(!menu.values.canEnterDemo)
    }
  }
}

// MARK: - Shared shapes

struct Hairline: View {
  let color: Color
  var body: some View { Rectangle().fill(color).frame(height: 1).accessibilityHidden(true) }
}

/// Values joined by a line, evenly spaced and filling the height. One path draws far faster than a
/// chart, and these are small enough to need no axes.
struct ValueLine: Shape {
  let values: [Double]
  /// Closed along the bottom, to fill the area under the line.
  var area = false

  /// Where each value is in `rect`, or nothing when there are too few for a line.
  static func points(_ values: [Double], in rect: CGRect) -> [CGPoint] {
    guard values.count > 1, let low = values.min(), let high = values.max() else { return [] }
    let range = high - low
    let step = rect.width / CGFloat(values.count - 1)
    return values.enumerated().map { index, value in
      // A flat line runs through the middle.
      let height = range > 0 ? CGFloat((value - low) / range) : 0.5
      return CGPoint(x: rect.minX + CGFloat(index) * step, y: rect.maxY - height * rect.height)
    }
  }

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let points = Self.points(values, in: rect)
    guard !points.isEmpty else { return path }
    path.addLines(points)
    if area {
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
      path.closeSubpath()
    }
    return path
  }
}

struct Sparkline: View {
  let values: [Double]
  let color: Color

  var body: some View {
    ValueLine(values: values).stroke(color, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
      // The change next to it says the same in words.
      .accessibilityHidden(true)
  }
}
