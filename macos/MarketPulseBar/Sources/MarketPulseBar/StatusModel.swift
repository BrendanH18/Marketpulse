import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class StatusModel: ObservableObject {
  @Published var status: StatusPayload? { didSet { revision += 1 } }
  @Published var desktop: DesktopPayload? { didSet { revision += 1 } }
  /// Goes up whenever `status` or `desktop` is replaced, for views that show when the last refresh ran.
  /// The others redraw from the two versions below, so a refresh that finds nothing new costs nothing.
  private(set) var revision = 0
  /// Goes up when the ledger changes: an entry, an account, contribution room, the base currency, the day.
  private(set) var ledgerVersion = 0
  /// Goes up when anything else on screen changes: prices, values, the watchlist, history, alerts.
  private(set) var valuesVersion = 0
  /// The keys the two versions last went up for (`LedgerSnapshot`). nil when neither ledger is showing.
  private(set) var ledgerKey: Int?
  private var valuesKey: Int?
  /// The entries on screen, so a refresh doesn't read them again. Never the demo's.
  private var held: LedgerEntries?
  /// What a search in Activity looks through: `desktop.activity`, in its order.
  private(set) var activityIndex: ActivityIndex?
  /// What the menu bar item, the menus and the toolbar show; they don't follow this whole model.
  let menu = MenuState()
  private var menuUpdates: AnyCancellable?
  private var menuUpdateQueued = false
  @Published private var operationFailure: (detail: String, privateDetail: String?)? {
    didSet { announce(operationError) }
  }
  var operationError: String? {
    get {
      guard let failure = operationFailure else { return nil }
      return status?.privacy == true ? failure.privateDetail ?? failure.detail : failure.detail
    }
    set { operationFailure = newValue.map { ($0, nil) } }
  }
  @Published private(set) var refreshError: String? { didSet { if refreshAsked { announce(refreshError) } } }
  /// Someone waits for the refresh that's running. The ones that run by themselves fail every minute without a
  /// network, and VoiceOver would say so each time.
  private var refreshAsked = false
  var errorMessage: String? { operationError ?? refreshError }
  private enum Confirmation {
    case text(String)
    /// With what takes the change back.
    case undoable(String, undo: () -> Void)
    case taxExport(TaxExportResult, year: Int, file: String)
  }
  @Published private var confirmation: Confirmation? { didSet { confirmationChanged() } }
  /// A confirmation ("Transaction recorded"): it goes away by itself a few seconds after it's
  /// shown. Errors stay until dismissed.
  var message: String? {
    get {
      switch confirmation {
      case .text(let text), .undoable(let text, _): return text
      case .taxExport(let result, let year, let file):
        return result.message(year: year, file: file, privacy: status?.privacy == true)
      case nil: return nil
      }
    }
    set { confirmation = newValue.map(Confirmation.text) }
  }
  /// Takes back the change the confirmation is about, when that's one step.
  var undo: (() -> Void)? {
    if case .undoable(_, let undo) = confirmation { undo } else { nil }
  }
  /// Why the confirmation is kept on screen for now; it counts down once nothing holds it.
  enum MessageHold { case pointer, sheet }
  private var messageHolds: Set<MessageHold> = []
  /// Goes up with each confirmation, so the countdown of one that was replaced can't clear the new one.
  private var confirmationGeneration = 0
  private var confirmationTimer: Task<Void, Never>?
  /// A refresh is running: new quotes, alerts, today's snapshot. It never blocks edits.
  @Published var loading = false
  @Published var saving = false
  @Published var lastUpdated: Date?
  @Published var symbolDraft = ""
  /// Why the last change in the Settings window wasn't saved.
  @Published var settingsError: String?
  /// Config values being saved, shown until the reload brings the saved ones.
  @Published private var pendingConfig: [String: String] = [:]
  @Published var appearance: AppAppearance {
    didSet {
      if !demo { UserDefaults.standard.set(appearance.rawValue, forKey: AppAppearance.key) }
      appearance.apply()
    }
  }
  /// Read when Settings opens: asking macOS takes a call to another process.
  @Published var loginEnabled = false
  @Published var loginError: String? { didSet { announce(loginError) } }
  @Published var importURL: URL?
  @Published var importName = ""
  @Published var importPreview: ImportPreview?
  @Published var importAccount = ""
  @Published var importProfile = "auto"
  @Published var showImport = false
  @Published var hotKeyEnabled: Bool {
    didSet {
      if !demo { UserDefaults.standard.set(hotKeyEnabled, forKey: "hotKeyEnabled") }
      configureHotKey()
    }
  }
  @Published var refreshSeconds: Int {
    didSet {
      if !demo { UserDefaults.standard.set(refreshSeconds, forKey: "refreshSeconds") }
      schedule()
    }
  }
  @Published var terminal: String {
    didSet { if !demo { UserDefaults.standard.set(terminal, forKey: "terminal") } }
  }
  /// Settings › General › Check for updates automatically. Off means no request at all.
  @Published var checkForUpdates: Bool {
    didSet {
      guard checkForUpdates != oldValue else { return }
      if !demo { UserDefaults.standard.set(checkForUpdates, forKey: Self.checkForUpdatesKey) }
      updateCheckResult = nil
      if checkForUpdates { checkForUpdatesIfDue() }
    }
  }
  /// A newer release, from the last check. Kept between launches, so a check a day is enough.
  @Published private(set) var availableUpdate: UpdateAvailable?
  /// The version whose banner the user closed; a newer one shows again.
  @Published private var dismissedUpdate: String?
  @Published private(set) var checkingForUpdates = false
  @Published private(set) var lastUpdateCheck: Date?
  /// The outcome of Check Now, shown in Settings. Automatic checks fail silently.
  @Published private(set) var updateCheckResult: String?
  /// The fictional read-only demo is showing instead of the user's ledger.
  @Published private(set) var demo: Bool
  /// Launched with `--demo` (screenshots, QA): the demo for the whole session, with no way out
  /// to the real ledger.
  let demoOnly = CommandLine.arguments.contains("--demo")
  /// The real ledger's folder, kept while the demo shows its temporary one.
  @Published private(set) var dataDir: String?
  enum WelcomeRequest { case firstRun, help }
  /// Asks the portfolio window to show the welcome sheet. It stays pending while another sheet
  /// is open; the window clears it once the welcome is showing.
  @Published var welcomeRequest: WelcomeRequest?
  /// Asks the portfolio window to switch workspace (Settings › Data › Show backups).
  @Published var workspaceRequest: Workspace?
  /// What a menu asks of the portfolio window.
  enum WindowRequest { case transaction, palette, details }
  @Published var windowRequest: WindowRequest?
  /// The Tax workspace's report. Loaded when the workspace opens, not on every refresh: it
  /// needs historical FX rates.
  @Published private(set) var taxReport = OnDemandReport<TaxPayload>()
  /// The Performance workspace's report. Loaded when the workspace opens: its history is long.
  @Published private(set) var performanceReport = OnDemandReport<PerformanceReport>()
  /// Verify Backups in the Automation workspace (AutomationViews.swift).
  private(set) lazy var backupVerifier = BackupVerifier()
  private var portfolioController: PortfolioWindowController?
  private var settingsController: SettingsWindowController?
  var menuBarOnly: Bool { Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool ?? false }

  /// Shows the portfolio window, creating it on first use.
  func showPortfolio() {
    let controller = portfolioController ?? PortfolioWindowController(model: self)
    portfolioController = controller
    controller.present()
  }

  /// `tab` picks a tab (0 is General); nil keeps the last one shown.
  func showSettingsWindow(tab: Int? = nil) {
    let controller = settingsController ?? SettingsWindowController(model: self)
    settingsController = controller
    controller.present(tab: tab)
  }

  func showWorkspace(_ workspace: Workspace) {
    showPortfolio()
    workspaceRequest = workspace
  }

  func newTransaction() {
    guard canEdit else { return }
    ask(.transaction)
  }

  /// The command palette, which finds anything and does what the menus do.
  func findAnything() { ask(.palette) }

  func toggleDetails() { ask(.details) }

  private func ask(_ request: WindowRequest) {
    showPortfolio()
    windowRequest = request
  }

  private var timer: Timer?
  /// Goes up when the ledger may have changed. A refresh that started before then is out of date.
  private var reloadGeneration = 0
  /// The refresh running now, and whether another is wanted as soon as it ends.
  private var refreshing = false
  private var refreshAgain = false
  /// Privacy as just switched, until the engine has saved it: a refresh that ends meanwhile
  /// still carries the old setting.
  private var pendingPrivacy: Bool?
  /// Real-ledger refreshes still running, superseded ones included: dropping a result doesn't stop
  /// the backend from finishing its refresh. Not published: `loading` is true for as long as there's one,
  /// and every view that follows the model would run once more for each refresh.
  private var realReloads = 0
  /// What `wait(while:)` has suspended.
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// Entering the demo waits for every real refresh, which may still record snapshots, take
  /// backups or fire alerts after the window has switched.
  var canEnterDemo: Bool { !demo && !saving && !loading && !showImport && realReloads == 0 }
  // A background refresh doesn't block edits: the edit's own reload supersedes it.
  var canEdit: Bool { !demo && !saving && desktop != nil }

  init() {
    // Before anything else: the engine takes longer to answer than the app does to open.
    let first: Task<LedgerSnapshot, Error>? =
      demoOnly
      ? nil
      : Task.detached(priority: .userInitiated) { try await StatusModel.snapshot(["--cached"], held: nil) }
    demo = demoOnly
    let defaults = UserDefaults.standard
    hotKeyEnabled = defaults.object(forKey: "hotKeyEnabled") as? Bool ?? true
    let seconds = defaults.integer(forKey: "refreshSeconds")
    refreshSeconds = seconds > 0 ? seconds : 60
    terminal = defaults.string(forKey: "terminal") ?? "auto"
    appearance = AppAppearance.saved
    checkForUpdates = defaults.object(forKey: Self.checkForUpdatesKey) as? Bool ?? true
    lastUpdateCheck = defaults.object(forKey: Self.lastUpdateCheckKey) as? Date
    dismissedUpdate = defaults.string(forKey: Self.dismissedUpdateKey)
    if Self.updatesSupported, let saved = defaults.data(forKey: Self.availableUpdateKey),
      let update = try? JSONDecoder().decode(UpdateAvailable.self, from: saved)
    {
      // Dropped once this app is that version or newer.
      availableUpdate = UpdateCheck.decide(
        current: UpdateCheck.currentVersion, latestTag: update.tag, notesURL: update.notesURL,
        prerelease: false, draft: false)
    }
    configureHotKey()
    schedule()
    menuUpdates = objectWillChange.sink { [weak self] _ in self?.queueMenuUpdate() }
    _ = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
    ) { [weak self] _ in
      Task { @MainActor in await self?.refreshAfterWake() }
    }
    loading = true
    Task { await reload(first: first) }
    checkForUpdatesIfDue()
  }

  /// Once per turn of the main thread, however many values change in it, and after they have.
  private func queueMenuUpdate() {
    guard !menuUpdateQueued else { return }
    menuUpdateQueued = true
    Task {
      menuUpdateQueued = false
      menu.show(
        MenuValues(
          title: menuTitle, canEdit: canEdit, privacy: status?.privacy ?? false, demo: demo,
          canEnterDemo: canEnterDemo, canLeaveDemo: demo && !demoOnly && !saving,
          canCheckForUpdates: checkForUpdates && !demo,
          update: showUpdateBanner ? availableUpdate?.version : nil))
    }
  }

  var palette: Palette { Palette(status?.theme) }
  var menuTitle: String {
    let title = localizedTitle ?? status?.title ?? (errorMessage == nil ? "MarketPulse" : "MarketPulse ⚠︎")
    // Fictional numbers in the menu bar must never pass for the user's own.
    return demo ? String(localized: "Demo \(title)") : title
  }

  /// `status` is the current snapshot's, not a `status --json` fallback beside an older one.
  private(set) var statusFromSnapshot = false

  /// The engine formats the title in English ("▲ +5.25%"). In another language, rebuild the
  /// numeric displays from the payload (5,25 %). A symbol's quote, a masked title, English, and
  /// a status that didn't come with the current snapshot (whose display setting may be stale)
  /// keep the engine's.
  private var localizedTitle: String? {
    guard !Loc.english, statusFromSnapshot, let s = status, !s.privacy,
      let display = desktop?.settings?.menubarDisplay
    else { return nil }
    switch display {
    case "day_pct":
      return "\(Format.arrow(s.dayChange)) \(Format.pct(s.dayChangePct))"
    case "day_change":
      return
        "\(Format.arrow(s.dayChange)) \(Format.money(s.dayChange, s.base, privacy: false, decimals: 0, sign: true))"
    case "net_worth":
      return s.netWorth.map { value in
        // "412,5 k $": a compact number where the locale puts an amount (currency
        // notation needs macOS 15).
        let compact = abs(value).formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
        let one = Format.money(1, s.base, privacy: false, decimals: 0)
        return (value < 0 ? "-" : "") + one.replacingOccurrences(of: "1", with: compact)
      }
    default:
      return nil
    }
  }

  func schedule() {
    timer?.invalidate()
    guard !demo else { return }
    let interval = TimeInterval(max(refreshSeconds, 15))
    timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.refresh(asked: false)
        self?.checkForUpdatesIfDue()
      }
    }
    // Lets macOS run it along with other work instead of waking the Mac for it.
    timer?.tolerance = interval / 10
  }

  func refreshIfStale() {
    guard let lastUpdated else { return refresh(asked: false) }
    if Date().timeIntervalSince(lastUpdated) > 20 { refresh(asked: false) }
  }

  func refresh(asked: Bool = true) {
    if asked { refreshAsked = true }
    guard !loading && !saving && !showImport else { return }
    startRefresh()
  }

  /// The timer doesn't count the time the Mac sleeps, so after a night the numbers could stay
  /// yesterday's for up to a whole interval.
  private func refreshAfterWake() async {
    // The network takes a few seconds to come back.
    try? await Task.sleep(nanoseconds: 5_000_000_000)
    guard !demo else { return }
    // One the sleep interrupted may have given up on the network, so another runs right after it.
    if refreshing { refreshAgain = true } else { refresh(asked: false) }
  }

  /// Shows the ledger as it is now, with the prices already saved, then refreshes in the
  /// background. Nothing the user does waits for the network. `first` is the launch's own reading,
  /// already on its way.
  private func reload(first: Task<LedgerSnapshot, Error>? = nil) async {
    let shown = await showSaved(first)
    startRefresh()
    // An engine older than `--cached`: only the refresh can show what changed.
    if !shown { await wait { loading } }
  }

  /// Returns false when the engine couldn't say. The refresh that always follows reports why.
  private func showSaved(_ first: Task<LedgerSnapshot, Error>?) async -> Bool {
    reloadGeneration += 1
    let generation = reloadGeneration
    // The demo has no saved prices to show first: its refresh makes no requests.
    guard !demo else { return true }
    let reading = first ?? Task { try await read(["--cached"]) }
    guard let snapshot = try? await reading.value else { return false }
    if generation == reloadGeneration { show(snapshot) }
    return true
  }

  /// One refresh at a time: the engine would only make a second one wait for the first. One asked
  /// for meanwhile runs right after, since the running one may have missed a change.
  private func startRefresh() {
    loading = true
    refreshAgain = refreshing
    guard !refreshing else { return }
    refreshing = true
    Task {
      var generation = reloadGeneration
      repeat {
        refreshAgain = false
        generation = reloadGeneration
        await refreshNow()
        resumeWaiting()
      } while refreshAgain
      refreshing = false
      refreshAsked = false
      // Otherwise a reload is reading the ledger and starts the next refresh, so it isn't over:
      // a window with nothing to show yet would say it couldn't load.
      if generation == reloadGeneration { loading = false }
      resumeWaiting()
    }
  }

  /// Suspends while `busy` holds, asking again each time a ledger is shown or a refresh ends.
  private func wait(while busy: () -> Bool) async {
    while busy() { await withCheckedContinuation { waiting.append($0) } }
  }

  private func resumeWaiting() {
    let resumed = waiting
    waiting = []
    for continuation in resumed { continuation.resume() }
  }

  private func refreshNow() async {
    let generation = reloadGeneration
    let demo = self.demo
    if !demo { realReloads += 1 }
    defer { if !demo { realReloads -= 1 } }
    let desktopError: String
    var fallBack = !demo
    do {
      let snapshot = try await read([demo ? "--demo" : "--fresh"])
      // One that started before an edit, or on the other side of the demo, shows the wrong ledger.
      guard generation == reloadGeneration else { return }
      show(snapshot)
      if refreshError != nil { refreshError = nil }
      lastUpdated = Date()
      return
    } catch let error as DecodingError {
      let detail = String(describing: error)
      desktopError = String(
        localized: "Unexpected portfolio data (\(detail)). Update MarketPulse and reinstall the app.")
    } catch {
      desktopError = error.localizedDescription
      switch error {
      // It can't be run, or didn't answer in time: asking it again would end the same way.
      case CLIError.launch, CLIError.timedOut: fallBack = false
      default: break
      }
    }
    // The menu bar must not depend on the desktop bridge: fall back to the stable
    // `status --json` API. Never in the demo, which must not touch the real ledger.
    // A superseded refresh stops here: after entering the demo, it must not query the real ledger.
    guard generation == reloadGeneration else { return }
    guard fallBack else {
      refreshError = desktopError
      return
    }
    do {
      let fallback = try await Self.decode(StatusPayload.self, from: try await CLI.run(["status", "--json"]))
      guard generation == reloadGeneration else { return }
      status = fallback
      statusFromSnapshot = false
      valuesKey = nil
      valuesVersion += 1
      // The window keeps its last payload; it must still honour the current privacy setting.
      applyPrivacy(pendingPrivacy ?? fallback.privacy)
      lastUpdated = Date()
      refreshError = String(localized: "The portfolio window couldn't refresh: \(desktopError)")
    } catch {
      guard generation == reloadGeneration else { return }
      refreshError = desktopError
    }
  }

  private func show(_ snapshot: LedgerSnapshot) {
    let payload = snapshot.payload
    desktop = payload
    status = payload.status
    statusFromSnapshot = true
    if let pendingPrivacy { applyPrivacy(pendingPrivacy) }
    held = demo ? nil : snapshot.entries
    activityIndex = snapshot.entries.index
    if snapshot.ledgerKey != ledgerKey {
      ledgerKey = snapshot.ledgerKey
      ledgerVersion += 1
    }
    if snapshot.valuesKey != valuesKey {
      valuesKey = snapshot.valuesKey
      valuesVersion += 1
    }
    if !demo, let folder = payload.storage?.dataDir, folder != dataDir { dataDir = folder }
    if !demo && payload.ledgerEmpty && !UserDefaults.standard.bool(forKey: Self.welcomeShownKey) {
      welcomeRequest = welcomeRequest ?? .firstRun
    } else if welcomeRequest == .firstRun {
      // The ledger has something in it now, so a first-run offer still waiting is moot.
      welcomeRequest = nil
    }
    resumeWaiting()
  }

  /// Asks the engine for the ledger. After an answer that can't be used, the next one is read whole.
  private func read(_ options: [String]) async throws -> LedgerSnapshot {
    do {
      return try await Self.snapshot(options, held: demo ? nil : held)
    } catch {
      held = nil
      throw error
    }
  }

  /// A watched symbol has no quote, and the refresh that may bring one is running.
  var awaitsWatchlistPrices: Bool {
    guard loading, let symbols = desktop?.watchlistSymbols else { return false }
    let priced = Set((status?.watchlist ?? []).map(\.symbol))
    return symbols.contains { !priced.contains($0) }
  }

  private nonisolated static func snapshot(_ options: [String], held: LedgerEntries?) async throws -> LedgerSnapshot {
    let data = try await CLI.run(["desktop", "snapshot"] + options + (held?.arguments ?? []))
    let snapshot = try LedgerSnapshot(decoding: data, held: held, day: { shownDay($0) })
    guard snapshot.payload.version == 2 else {
      throw CLIError.failed(String(localized: "Unsupported desktop bridge version. Reinstall the app."))
    }
    return snapshot
  }

  /// Off the main thread: a ledger of a few thousand entries takes long enough to drop frames.
  private nonisolated static func decode<T: Decodable>(_ type: T.Type, from data: Data) async throws -> T {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(type, from: data)
  }

  /// The numbers on screen are old because the network couldn't be reached, not because a
  /// refresh that's running has yet to bring new ones.
  var showsStaleQuotes: Bool { status?.stale == true && !(loading && desktop?.cached == true) }

  // MARK: Confirmations

  /// Keeps the confirmation on screen while `held`: the pointer is over it, or a sheet covers the
  /// window (a save shows its confirmation before the sheet has closed). It counts down again,
  /// from the start, once nothing holds it.
  func holdMessage(_ reason: MessageHold, _ held: Bool) {
    guard messageHolds.contains(reason) != held else { return }
    if held {
      messageHolds.insert(reason)
      confirmationTimer?.cancel()
      confirmationTimer = nil
    } else {
      messageHolds.remove(reason)
      scheduleConfirmationDismissal()
    }
  }

  private func confirmationChanged() {
    confirmationGeneration += 1
    confirmationTimer?.cancel()
    confirmationTimer = nil
    guard let text = message else {
      // Gone from the screen, so the pointer can't still be over it.
      messageHolds.remove(.pointer)
      return
    }
    // VoiceOver users hear it even though it doesn't take the focus, and before it goes away.
    announce(text)
    scheduleConfirmationDismissal()
  }

  /// A tax export with issues says what may be missing from the file: like an error, it stays.
  private var confirmationDismissesItself: Bool {
    if case .taxExport(let result, _, _) = confirmation { return result.issues.isEmpty }
    return confirmation != nil
  }

  private func scheduleConfirmationDismissal() {
    confirmationTimer?.cancel()
    confirmationTimer = nil
    guard confirmationDismissesItself, messageHolds.isEmpty, let text = message else { return }
    let generation = confirmationGeneration
    // About 5 seconds, longer for a long message (up to 12), to leave time to read it, and for one with an
    // Undo to press.
    let seconds = min(12, max(undo == nil ? 5 : 10, Double(text.count) / 15))
    confirmationTimer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard let self, !Task.isCancelled, generation == self.confirmationGeneration else { return }
      if self.messageHolds.isEmpty { self.confirmation = nil }
    }
  }

  // MARK: Updates

  static let checkForUpdatesKey = "checkForUpdates"
  static let lastUpdateCheckKey = "lastUpdateCheck"
  static let availableUpdateKey = "availableUpdate"
  static let dismissedUpdateKey = "dismissedUpdate"
  /// QA only: a file with a fictional GitHub release, read instead of the network.
  static let updateFeed = ProcessInfo.processInfo.environment["MARKETPULSE_UPDATE_FEED"].flatMap {
    $0.isEmpty ? nil : $0
  }
  /// Release builds check GitHub. A checkout install (`MarketPulse Bar.app`) updates from its
  /// checkout instead, and the release's install command would install a second app.
  static var updatesSupported: Bool {
    Bundle.main.bundleIdentifier == "dev.marketpulse.app" || updateFeed != nil
  }

  var showUpdateBanner: Bool {
    guard let availableUpdate, checkForUpdates && !demo else { return false }
    return availableUpdate.tag != dismissedUpdate
  }

  /// At most once a day; never when turned off, in the demo, or in a checkout install.
  func checkForUpdatesIfDue() {
    guard UpdateCheck.isDue(lastCheck: lastUpdateCheck) else { return }
    runUpdateCheck(manual: false)
  }

  /// Settings › Check Now.
  func checkForUpdatesNow() {
    runUpdateCheck(manual: true)
  }

  /// Checks, and shows the answer where Settings has it.
  func checkForUpdatesInSettings() {
    showSettingsWindow(tab: 0)
    checkForUpdatesNow()
  }

  private func runUpdateCheck(manual: Bool) {
    guard Self.updatesSupported && checkForUpdates && !demo && !checkingForUpdates else { return }
    checkingForUpdates = true
    updateCheckResult = nil
    Task {
      let latest = await Self.latestRelease()
      checkingForUpdates = false
      // Turned off, or the demo entered, while the request ran.
      guard checkForUpdates && !demo else { return }
      // A failed check (offline, rate limited) counts too: it tries again tomorrow.
      let now = Date()
      lastUpdateCheck = now
      UserDefaults.standard.set(now, forKey: Self.lastUpdateCheckKey)
      guard let latest else {
        if manual {
          updateCheckResult = String(localized: "Couldn't reach GitHub. Check your connection and try again later.")
        }
        return
      }
      let update = UpdateCheck.decide(current: UpdateCheck.currentVersion, latest: latest)
      availableUpdate = update
      if let update, let data = try? JSONEncoder().encode(update) {
        UserDefaults.standard.set(data, forKey: Self.availableUpdateKey)
      } else {
        UserDefaults.standard.removeObject(forKey: Self.availableUpdateKey)
      }
      if manual {
        // Asked for, so show it again even if its banner was closed.
        if update != nil { setDismissedUpdate(nil) }
        updateCheckResult =
          update.map { String(localized: "MarketPulse \($0.version) is available.") }
          ?? String(localized: "MarketPulse is up to date.")
      }
    }
  }

  private static func latestRelease() async -> LatestRelease? {
    guard let updateFeed else { return await UpdateCheck.fetchLatest() }
    return (try? Data(contentsOf: URL(fileURLWithPath: updateFeed))).flatMap {
      try? JSONDecoder().decode(LatestRelease.self, from: $0)
    }
  }

  func openReleaseNotes() {
    if let update = availableUpdate, let url = URL(string: update.notesURL) { NSWorkspace.shared.open(url) }
  }

  /// The release's one-line install command, to paste into Terminal. Never run for the user.
  func copyInstallCommand() {
    guard let update = availableUpdate else { return }
    var command = update.installCommand
    // The script installs to ~/Applications; a DMG copy lives in /Applications. Replace that one
    // rather than leaving two.
    if Bundle.main.bundleURL.deletingLastPathComponent().path == "/Applications" {
      command += command.contains(" -s -- ") ? " --dir /Applications" : " -s -- --dir /Applications"
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(command, forType: .string)
    message = String(
      localized:
        "Install command for MarketPulse \(update.version) copied. Paste it into Terminal and press Return. Your portfolio isn't changed."
    )
  }

  func dismissUpdate() { setDismissedUpdate(availableUpdate?.tag) }

  private func setDismissedUpdate(_ tag: String?) {
    dismissedUpdate = tag
    UserDefaults.standard.set(tag, forKey: Self.dismissedUpdateKey)
  }

  // MARK: Welcome and demo

  static let welcomeShownKey = "welcomeShown"

  /// The Help menu's way back to the welcome, whatever the ledger holds.
  func showWelcome() {
    showPortfolio()
    welcomeRequest = .help
  }

  /// Called when the window shows the welcome, so a new ledger offers it only once.
  func markWelcomeShown() {
    if !demo { UserDefaults.standard.set(true, forKey: Self.welcomeShownKey) }
  }

  /// Shows the fictional portfolio in place of the user's. The demo has its own temporary
  /// ledger in the backend: nothing is read from or written to the real one until `leaveDemo`.
  func enterDemo() {
    guard canEnterDemo else { return }
    demo = true
    switchLedger()
  }

  func leaveDemo() {
    Task { await leaveDemoAndReload() }
  }

  /// Returns once the real portfolio has reloaded, so a follow-up edit (say, an import) can run.
  func leaveDemoAndReload() async {
    guard demo && !demoOnly && !saving else { return }
    demo = false
    switchLedger()
    await wait { desktop == nil && loading }
  }

  private func switchLedger() {
    // Clear first, so neither portfolio is ever shown under the other's label.
    desktop = nil
    status = nil
    statusFromSnapshot = false
    refreshError = nil
    operationError = nil
    message = nil
    lastUpdated = nil
    held = nil
    activityIndex = nil
    (ledgerKey, valuesKey) = (nil, nil)
    ledgerVersion += 1
    valuesVersion += 1
    taxReport.clear()
    performanceReport.clear()
    backupVerifier.reset()
    schedule()
    pendingPrivacy = nil
    // Invalidate in-flight refreshes now, not when the queued reload starts, so none of them can
    // still act on the ledger being left.
    reloadGeneration += 1
    loading = true
    Task { await reload() }
  }

  /// `success` is nil for a change that shows by itself.
  @discardableResult
  func perform(
    _ args: [String], success: String?, privateFailure: String? = nil, undo: (() -> Void)? = nil
  ) async -> Bool {
    await perform(args, privateFailure: privateFailure, undo: undo) { _ in success }
  }

  func recordTransaction(_ request: TransactionSaveRequest, success: String = String(localized: "Transaction recorded"))
    async
    -> TransactionSaveResult
  {
    guard !demo && !saving else { return .unknown(String(localized: "Another save is in progress.")) }
    saving = true
    defer { saving = false }
    let result = await request.submit { try await CLI.run($0) }
    switch result {
    case .recorded, .recovered:
      operationError = nil
      message =
        result == .recovered
        ? String(localized: "\(success). Its confirmation failed.") : success
      await reload()
    case .notRecorded(let error), .unknown(let error):
      operationFailure = (error, result.privateError)
    }
    return result
  }

  /// Runs a write command, then shows the ledger it left. `success` builds the confirmation from
  /// the command's output, or nil when the change speaks for itself. `input` goes to the
  /// command's stdin, for secrets that mustn't appear in its arguments.
  private func perform(
    _ args: [String], input: Data? = nil, privateFailure: String? = nil, undo: (() -> Void)? = nil,
    success: (Data) -> String?
  ) async -> Bool {
    guard !demo && !saving else { return false }
    saving = true
    defer { saving = false }
    operationError = nil
    do {
      let output = try await CLI.run(args, input: input)
      if let text = success(output) {
        confirmation = if let undo { .undoable(text, undo: undo) } else { .text(text) }
      } else {
        confirmation = nil
      }
      await reload()
      return true
    } catch {
      await writeFailed(error, privateDetail: privateFailure)
      return false
    }
  }

  /// Says why a change wasn't saved. One stopped at the time limit may have been saved all the
  /// same, so this also shows the ledger as it is now.
  private func writeFailed(_ error: Error, privateDetail: String? = nil) async {
    guard case CLIError.timedOut = error else {
      operationFailure = (error.localizedDescription, privateDetail)
      return
    }
    operationError = String(
      localized:
        "MarketPulse took more than 2 minutes, so it was stopped. Check whether your change was saved before trying again."
    )
    await reload()
  }

  /// Reads the comparison without startup maintenance or changes to either file.
  func previewRestore(from path: String) async throws -> RestorePreview {
    let output = try await CLI.run(["desktop", "restore-preview", "--", path])
    do {
      return try RestorePreview.decode(output)
    } catch {
      throw CLIError.failed(String(localized: "Couldn't read the restore preview."))
    }
  }

  /// Replaces the ledger with a backup; the backend saves the current one as a pre-restore
  /// backup first and refuses a damaged or newer file without changing anything.
  func restoreBackup(_ backup: BackupInfo, from path: String, fingerprint: String) async -> Bool {
    guard canEdit else { return false }
    saving = true
    defer { saving = false }
    // A refresh still running could record today's snapshot, valued from the ledger being
    // replaced, into the restored one. `saving` keeps new refreshes from starting meanwhile.
    await wait { realReloads > 0 }
    do {
      _ = try await CLI.run(["backup", "restore", "--yes", "--expect-fingerprint", fingerprint, "--", path])
      operationError = nil
      message = String(
        localized: "Restored the backup from \(backup.when). Your previous portfolio was saved as a backup first.")
      await reload()
      return true
    } catch {
      await writeFailed(error)
      return false
    }
  }

  /// Saves an engine setting with `marketpulse config set`, then reloads so it takes effect.
  /// The value goes after `--`: it may be text the user typed.
  func setConfig(_ key: String, _ value: String) {
    guard !demo && !saving else { return }
    pendingConfig[key] = value
    Task {
      let saved = await perform(["config", "set", key, "--", value], success: String(localized: "Settings updated"))
      settingsError = saved ? nil : errorMessage
      pendingConfig[key] = nil
    }
  }

  /// Brings an archived account back (Settings › Data, the only place archived accounts are listed).
  func unarchiveAccount(_ account: ArchivedAccount) {
    guard !demo && !saving else { return }
    Task {
      let saved = await perform(
        ["accounts", "edit", "--unarchive"] + account.revisionArguments + ["--", String(account.id)],
        success: String(localized: "\(account.name) is back in your portfolio"))
      settingsError = saved ? nil : errorMessage
    }
  }

  /// Saves the fallback quote provider's API key with `marketpulse provider key`. The key goes
  /// to stdin, never into the arguments, and is never logged or shown; the confirmation is fixed
  /// text rather than the command's output. Returns whether it was saved.
  func saveQuoteProviderKey(provider: String, key: String) async -> Bool {
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !demo && !saving, !provider.isEmpty, !key.isEmpty else { return false }
    let label = desktop?.providerLabel(provider) ?? provider
    let saved = await perform(["provider", "key", "--", provider], input: Data(key.utf8)) { _ in
      String(localized: "\(label) key saved. It's used only when the primary provider can't be reached.")
    }
    settingsError = saved ? nil : errorMessage
    return saved
  }

  /// Removes the fallback provider and its key (`marketpulse provider clear`).
  func clearQuoteProviderKey() {
    guard !demo && !saving else { return }
    Task {
      let saved = await perform(["provider", "clear"], success: String(localized: "Fallback quote provider removed"))
      settingsError = saved ? nil : errorMessage
    }
  }

  /// A setting as the Settings window shows it: the value being saved, else the engine's.
  func configValue(_ key: String, _ path: KeyPath<SettingsInfo, String>) -> String {
    pendingConfig[key] ?? desktop?.settings?[keyPath: path] ?? ""
  }

  func configBinding(_ key: String, _ path: KeyPath<SettingsInfo, String>) -> Binding<String> {
    Binding(
      get: { self.configValue(key, path) },
      set: { if $0 != self.configValue(key, path) { self.setConfig(key, $0) } })
  }

  func setLoginItem(_ on: Bool) {
    guard !demo else { return }
    do {
      try LoginItem.set(on)
      loginError = nil
    } catch {
      loginError = error.localizedDescription
    }
    loginEnabled = LoginItem.enabled
  }

  func togglePrivacy() {
    if demo {
      // Demo is read-only, including configuration writes.
      message = String(localized: "Demo is read-only. Privacy mode is available in your real portfolio.")
      return
    }
    guard !saving else { return }
    let enable = !(status?.privacy ?? false)
    // At once, and put back if it can't be saved: amounts must never stay on screen while the
    // engine works.
    pendingPrivacy = enable
    applyPrivacy(enable)
    Task {
      let saved = await perform(["config", "set", "privacy", enable ? "true" : "false"]) { _ in nil }
      pendingPrivacy = nil
      if !saved { applyPrivacy(!enable) }
      settingsError = saved ? nil : errorMessage
    }
  }

  /// Every view reads privacy from `status` or `desktop.status`. Keeping both identical means
  /// the toolbar can never say "hidden" while a cached payload still shows amounts.
  private func applyPrivacy(_ enabled: Bool) {
    // The menu bar title was formatted by the backend and may be an amount; hide it outright
    // until the next refresh brings a correctly masked one.
    if enabled, status?.privacy == false {
      status?.title = Format.mask
      desktop?.status.title = Format.mask
    }
    if status?.privacy != enabled { status?.privacy = enabled }
    if desktop?.status.privacy != enabled { desktop?.status.privacy = enabled }
  }

  func chooseImport() {
    guard canEdit else { return }
    // The preview, or why the file can't be read, shows there. The File menu works without it.
    showPortfolio()
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.commaSeparatedText, .plainText]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    // Preview and import read the same private copy, so edits to the original file
    // after previewing can't change what gets imported.
    let pinned = FileManager.default.temporaryDirectory
      .appendingPathComponent("marketpulse-import-\(UUID().uuidString).csv")
    do {
      try FileManager.default.copyItem(at: url, to: pinned)
    } catch {
      let (file, reason) = (url.lastPathComponent, error.localizedDescription)
      operationError = String(localized: "Couldn't read \(file): \(reason)")
      return
    }
    closeImport()
    importURL = pinned
    importName = url.lastPathComponent
    showImport = true
  }

  func closeImport() {
    if let importURL { try? FileManager.default.removeItem(at: importURL) }
    importURL = nil
    importPreview = nil
    importAccount = ""
    importProfile = "auto"
    showImport = false
  }

  private var importArguments: [String] {
    (importAccount.isEmpty ? [] : ["--account", importAccount]) + ["--profile", importProfile]
  }

  func previewImport() async {
    guard !demo && !saving, let url = importURL else { return }
    saving = true
    importPreview = nil
    defer { saving = false }
    let arguments = importArguments
    // A preview answers for the file, broker format and account it was run with; if any of
    // them changed while it ran, its result (or error) no longer describes the sheet.
    var current: Bool { importURL == url && importArguments == arguments }
    do {
      let data = try await CLI.run(["desktop", "import", "--dry-run"] + arguments + ["--", url.path])
      let preview = try await Self.decode(ImportPreview.self, from: data)
      guard current else { return }
      importPreview = preview
      operationError = nil
    } catch {
      if current { operationError = error.localizedDescription }
    }
  }

  func commitImport() async {
    guard let url = importURL, let preview = importPreview, preview.added > 0 else { return }
    // The backend writes nothing, and fails, if the ledger or the file changed since this preview.
    let args =
      ["desktop", "import", "--expect-fingerprint", preview.fingerprint] + importArguments + [
        "--", url.path,
      ]
    let imported = await perform(args) { data in
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let added = (try? decoder.decode(ImportPreview.self, from: data))?.added ?? preview.added
      return added == 1
        ? String(localized: "Imported 1 entry. A safety backup was created first.")
        : String(localized: "Imported \(added) entries. A safety backup was created first.")
    }
    // On failure the error stays on screen, and the stale preview must be redone.
    if imported { closeImport() } else { importPreview = nil }
  }

  // MARK: Reports

  /// Loads the tax report unless the one shown already matches the portfolio. `force`
  /// recalculates anyway (say, after FX rates were unavailable).
  func loadTax(force: Bool = false) {
    let unsupported = String(localized: "Unsupported tax report version. Reinstall the app.")
    load(\.taxReport, "tax", force: force, unsupported: unsupported) {
      String(localized: "Unexpected tax report (\($0)). Update MarketPulse and reinstall the app.")
    }
  }

  /// Loads the performance report unless the one shown already matches the ledger. `force` works it out
  /// again, for today's value after prices moved.
  func loadPerformance(force: Bool = false) {
    load(
      \.performanceReport, "performance", force: force,
      unsupported: String(localized: "Unsupported performance report version. Reinstall the app.")
    ) {
      String(localized: "Unexpected performance report (\($0)). Update MarketPulse and reinstall the app.")
    }
  }

  /// Runs `desktop <command>` for the ledger on screen, and keeps the last report until it answers.
  private func load<Report: VersionedReport>(
    _ report: ReferenceWritableKeyPath<StatusModel, OnDemandReport<Report>>, _ command: String, force: Bool,
    unsupported: String, unexpected: @escaping (String) -> String
  ) {
    // Asked first: changing the report, even to the same one, would redraw the window.
    guard let key = ledgerKey, force || !self[keyPath: report].covers(key) else { return }
    let ticket = self[keyPath: report].start(key)
    let demo = self.demo
    Task {
      do {
        let data = try await CLI.run(["desktop", command] + (demo ? ["--demo"] : []))
        let loaded = try await Self.decode(Report.self, from: data)
        guard loaded.version == Report.supportedVersion else { throw CLIError.failed(unsupported) }
        // Entered or left the demo, or a newer load started: this one is for another ledger.
        guard self[keyPath: report].awaits(ticket) else { return }
        self[keyPath: report].finish(loaded)
      } catch {
        guard self[keyPath: report].awaits(ticket) else { return }
        self[keyPath: report].fail(
          error is DecodingError ? unexpected(String(describing: error)) : error.localizedDescription)
      }
    }
  }

  /// Where new money would bring the portfolio closest to its targets (`desktop invest`). `amount` is as
  /// typed. `fromCash` spends cash the ledger already has, rather than money not recorded yet. Records
  /// nothing, and makes no request.
  func investPlan(amount: String, fromCash: Bool) async -> Result<InvestPlan, CLIError> {
    guard let value = NumberInput.parse(amount), value > 0 else {
      return .failure(.failed(String(localized: "Enter an amount greater than zero.")))
    }
    let options = (demo ? ["--demo"] : []) + (fromCash ? ["--from-cash"] : [])
    do {
      let data = try await CLI.run(["desktop", "invest"] + options + ["--", String(value)])
      let plan = try await Self.decode(InvestPlan.self, from: data)
      guard plan.version == InvestPlan.supportedVersion else {
        return .failure(.failed(String(localized: "Unsupported investment plan version. Reinstall the app.")))
      }
      return .success(plan)
    } catch let error as DecodingError {
      return .failure(
        .failed(
          String(
            localized:
              "Unexpected investment plan (\(String(describing: error))). Update MarketPulse and reinstall the app.")))
    } catch {
      return .failure(
        .failed(InvestPlan.refusal(error.localizedDescription, privacy: status?.privacy ?? false)))
    }
  }

  /// One year's dispositions as CSV for an accountant (`marketpulse desktop tax-csv`). Reads
  /// the ledger only. Not in the demo, whose ledger the CLI can't reach.
  func exportTax(year: Int) {
    guard !demo && desktop != nil else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "marketpulse-capital-gains-\(year).csv"
    panel.allowedContentTypes = [.commaSeparatedText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      do {
        let data = try await CLI.run(["desktop", "tax-csv", "--year", String(year), "--", url.path])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(TaxExportResult.self, from: data)
        operationError = nil
        confirmation = .taxExport(result, year: year, file: url.lastPathComponent)
        // The export found other issues than the shown report: it's out of date.
        if result.issues != taxReport.value?.issues { loadTax(force: true) }
      } catch {
        operationError = error.localizedDescription
      }
    }
  }

  func exportLedger() {
    guard canEdit else { return }
    showPortfolio()  // where it says whether the file was saved
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "marketpulse-ledger.csv"
    panel.allowedContentTypes = [.commaSeparatedText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task { await perform(["export", url.path], success: String(localized: "Ledger exported")) }
  }

  /// A safety copy of the ledger. The window says whether it was made, wherever it was asked for.
  func backUp() {
    guard canEdit else { return }
    showPortfolio()
    Task { await perform(["backup", "now"], success: String(localized: "Safety backup created")) }
  }

  func openTUI() {
    guard !demo else { return }
    Task {
      do {
        try await TerminalLauncher.open(command: CLI.path)
      } catch {
        let reason = error.localizedDescription
        operationError = String(localized: "Couldn't open the terminal app: \(reason)")
        // The hot key works with no window open, and the message needs one.
        showPortfolio()
      }
    }
  }

  private func configureHotKey() {
    guard !demo else { return }
    if hotKeyEnabled {
      HotKey.shared.register { [weak self] in self?.openTUI() }
    } else {
      HotKey.shared.unregister()
    }
  }
}
