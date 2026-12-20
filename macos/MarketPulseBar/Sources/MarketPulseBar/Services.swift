import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement

enum CLIError: LocalizedError {
  case failed(String)
  case launch(String)
  /// Stopped at the time limit. A command that changes the ledger may or may not have done so.
  case timedOut

  var errorDescription: String? {
    switch self {
    case .failed(let message): return message.trimmingCharacters(in: .whitespacesAndNewlines)
    case .timedOut:
      return String(localized: "MarketPulse took more than 2 minutes to answer, so it was stopped. Try again.")
    case .launch(let message):
      let reason = String(localized: "Couldn't run marketpulse: \(message)")
      switch CLI.resolved.source {
      case .installer:
        return reason + " " + String(localized: "Run the checkout installer again to refresh the saved CLI path.")
      case .override: return reason + " " + String(localized: "Check the executable path in MARKETPULSE_CLI.")
      default: return reason
      }
    }
  }
}

/// Runs the MarketPulse CLI. Resolution order: `MARKETPULSE_CLI` (development), the backend
/// bundled in release builds, the `cliPath` default `marketpulse desktop install` writes (GUI
/// apps don't inherit the shell PATH), then `marketpulse` on PATH. Defaults are this app's own:
/// the standalone app (`dev.marketpulse.app`) deliberately ignores a checkout install's
/// `dev.marketpulse.bar` settings, so they can't point it at another engine or data folder.
enum CLI {
  enum Source: String {
    case override = "MARKETPULSE_CLI override"
    case bundled = "Bundled with the app"
    case installer = "Installed CLI"
    case path = "marketpulse on PATH"

    /// What Settings › About shows. `rawValue` stays English.
    var label: String {
      switch self {
      case .override: String(localized: "MARKETPULSE_CLI override")
      case .bundled: String(localized: "Bundled with the app")
      case .installer: String(localized: "Installed CLI")
      case .path: String(localized: "marketpulse on PATH")
      }
    }
  }

  static var resolved: (path: String, source: Source) {
    if let override = ProcessInfo.processInfo.environment["MARKETPULSE_CLI"], !override.isEmpty {
      return (override, .override)
    }
    if let bundled = Bundle.main.resourceURL?.appendingPathComponent("backend/bin/marketpulse").path,
      FileManager.default.isExecutableFile(atPath: bundled)
    {
      return (bundled, .bundled)
    }
    if let installed = UserDefaults.standard.string(forKey: "cliPath"), !installed.isEmpty {
      return (installed, .installer)
    }
    return ("marketpulse", .path)
  }

  static var path: String { resolved.path }

  /// Seconds a command may run. The slowest are the ones that wait for the network.
  private static let limit: TimeInterval = 120

  /// `input`, when given, is written to the command's stdin, which is then closed. Use it for
  /// secrets such as API keys: arguments are visible to every user in `ps`, stdin isn't.
  static func run(_ args: [String], input: Data? = nil) async throws -> Data {
    let process = Process()
    let exe = path
    if exe.hasPrefix("/") {
      process.executableURL = URL(fileURLWithPath: exe)
      process.arguments = args
    } else {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = [exe] + args
    }
    var env = ProcessInfo.processInfo.environment
    let extra = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
    env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
    env["NO_COLOR"] = "1"
    if env["MARKETPULSE_DATA"] == nil, let dir = UserDefaults.standard.string(forKey: "dataDir") {
      env["MARKETPULSE_DATA"] = dir
    }
    if env["MARKETPULSE_CONFIG"] == nil, let config = UserDefaults.standard.string(forKey: "configPath") {
      env["MARKETPULSE_CONFIG"] = config
    }
    process.environment = env
    let outcome: CommandOutcome
    do {
      outcome = try await CommandRunner.run(process, input: input, limit: limit)
    } catch {
      throw CLIError.launch(error.localizedDescription)
    }
    switch outcome {
    case .timedOut:
      throw CLIError.timedOut
    case .exited(let status, let output, let errors):
      if status == 0 { return output }
      let message = String(data: errors, encoding: .utf8) ?? ""
      throw CLIError.failed(
        message.isEmpty ? String(localized: "MarketPulse exited with status \(status).") : message)
    }
  }
}

/// Opens the MarketPulse TUI in the user's terminal of choice.
enum TerminalLauncher {
  static let choices = ["auto", "ghostty", "iterm", "kitty", "wezterm", "terminal"]

  /// Throws what macOS says when the terminal can't be opened: it isn't installed, say, or
  /// MarketPulse isn't allowed to control it.
  @MainActor
  static func open(command: String) async throws {
    let choice = UserDefaults.standard.string(forKey: "terminal") ?? "auto"
    switch choice == "auto" ? detect() : choice {
    case "ghostty":
      try await launch("/usr/bin/open", ["-na", "Ghostty", "--args", "-e", command])
    case "kitty":
      try await launch("/usr/bin/open", ["-na", "kitty", "--args", command])
    case "wezterm":
      try await launch("/usr/bin/open", ["-na", "WezTerm", "--args", "start", "--", command])
    case "iterm":
      try await appleScript(
        """
        tell application "iTerm"
            activate
            create window with default profile command "\(escape(shellQuote(command)))"
        end tell
        """)
    default:
      try await appleScript(
        """
        tell application "Terminal"
            activate
            do script "\(escape(shellQuote(command)))"
        end tell
        """)
    }
  }

  static func detect() -> String {
    let candidates = [
      ("com.mitchellh.ghostty", "ghostty"),
      ("com.googlecode.iterm2", "iterm"),
      ("net.kovidgoyal.kitty", "kitty"),
      ("com.github.wez.wezterm", "wezterm"),
    ]
    for (bundleID, name) in candidates where NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    {
      return name
    }
    return "terminal"
  }

  /// `command` is an executable path; shells would split it at spaces.
  private static func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func escape(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
  }

  private static func launch(_ exe: String, _ args: [String]) async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: exe)
    process.arguments = args
    // The limit leaves time to answer when macOS asks whether MarketPulse may control the terminal.
    switch try await CommandRunner.run(process, limit: 120) {
    case .timedOut:
      throw CLIError.failed(String(localized: "it didn't answer within 2 minutes."))
    case .exited(let status, _, let errors):
      if status != 0 { throw CLIError.failed(String(decoding: errors, as: UTF8.self)) }
    }
  }

  private static func appleScript(_ source: String) async throws {
    try await launch("/usr/bin/osascript", ["-e", source])
  }
}

/// System-wide ⌥⌘M via Carbon (no Accessibility permission required).
final class HotKey {
  static let shared = HotKey()
  private var hotKeyRef: EventHotKeyRef?
  private var handlerRef: EventHandlerRef?
  private var action: (() -> Void)?

  func register(action: @escaping () -> Void) {
    unregister()
    self.action = action
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, userData in
        guard let userData else { return noErr }
        let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async { hotKey.action?() }
        return noErr
      },
      1,
      &spec,
      Unmanaged.passUnretained(self).toOpaque(),
      &handlerRef
    )
    let id = EventHotKeyID(signature: OSType(0x4D50_4B42), id: 1)  // "MPKB"
    RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(cmdKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
  }

  func unregister() {
    if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
    if let handlerRef { RemoveEventHandler(handlerRef) }
    hotKeyRef = nil
    handlerRef = nil
  }
}

enum LoginItem {
  static var enabled: Bool {
    SMAppService.mainApp.status == .enabled
  }

  static func set(_ on: Bool) throws {
    if on {
      try SMAppService.mainApp.register()
    } else {
      try SMAppService.mainApp.unregister()
    }
  }
}
