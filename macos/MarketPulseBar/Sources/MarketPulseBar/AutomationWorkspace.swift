import AppKit
import SwiftUI

final class AutomationDraft: ObservableObject {
  @Published var showsAllRuns = false
  @Published var showsAllBackups = false
  @Published var backupFolderExists = false
}

/// What MarketPulse does by itself and how that's going, then the backups. A state is a sentence with at
/// most one button; what only a script needs comes last.
struct AutomationWorkspace: View {
  @Environment(\.detailWidth) private var width
  let payload: DesktopPayload
  let refreshSeconds: Int
  /// Not observed: for actions only.
  let model: StatusModel
  @ObservedObject var draft: AutomationDraft
  let previewRestore: (BackupInfo, String) -> Void
  @StateObject private var opened = AutomationOpened()

  var body: some View {
    let page = width - 2 * Studio.margin
    LedgerPage {
      problems
      if width < Studio.twoColumns {
        states
        sources
      } else {
        HStack(alignment: .top, spacing: Studio.gap) {
          states
          sources.frame(width: ((page - Studio.gap) * 0.46).rounded())
        }
      }
      AutomationRuns(history: payload.automationHistory, width: page, draft: draft)
      BackupsPanel(
        demo: payload.demo, storage: payload.storage, width: page, draft: draft, verifier: model.backupVerifier,
        previewRestore: previewRestore)
      if width < Studio.twoColumns {
        scripts
        about
      } else {
        HStack(alignment: .top, spacing: Studio.gap) {
          scripts
          about.frame(width: ((page - Studio.gap) * 0.46).rounded())
        }
      }
    }
  }

  // MARK: What went wrong

  /// First: it's why the sidebar sends the reader here.
  @ViewBuilder private var problems: some View {
    let errors = payload.automation.errors
    if !errors.isEmpty {
      problem(String(localized: "Needs attention"), errors.map { (nil, $0, $0) }, tint: Studio.loss)
    }
    let unquoted = QuoteProblem.grouped(payload.automation.quoteErrors)
    if !unquoted.isEmpty {
      problem(
        String(localized: "Prices unavailable"),
        unquoted.map { ($0.symbols.isEmpty ? nil : $0.symbols.formatted(.list(type: .and)), $0.words, $0.technical) },
        tint: Studio.caution)
    }
    let warnings = payload.localizedWarnings
    if !warnings.isEmpty {
      problem(String(localized: "Ledger checks"), warnings.map { (nil, $0, "") }, tint: Studio.caution)
    }
  }

  /// `about` is what it's about, when the words don't say; `technical` is what the engine said, for a help tag.
  private func problem(
    _ title: String, _ lines: [(about: String?, words: String, technical: String)], tint: Color
  ) -> some View {
    LedgerSection(title) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
        LedgerLine {
          VStack(alignment: .leading, spacing: 3) {
            if let about = line.about { Text(verbatim: about) }
            Text(verbatim: line.words).font(line.about == nil ? Studio.body : Studio.detail).foregroundStyle(tint)
          }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.help(line.technical == line.words ? "" : line.technical)
      }
    }
  }

  // MARK: States

  private var states: some View {
    LedgerSection(String(localized: "While MarketPulse is open")) {
      // The time since the last check goes on by itself.
      TimelineView(.everyMinute) { _ in
        state(prices, checked) { RefreshNowButton(model: model) }
      }
      state(valueSaved, String(localized: "Saved each day for your charts, once every price is current.")) {
        EmptyView()
      }
      state(alerts, alertsOn == 0 ? noAlerts : checkedAlerts) {
        Button("Show alerts") { model.showWorkspace(.watchlist) }
      }
      state(
        backedUp,
        payload.demo
          ? String(localized: "Your own portfolio is backed up each day.")
          : payload.storage?.backups?.isEmpty == false
            ? String(localized: "A backup is made each day, and before every import and restore.")
            : String(localized: "A backup is created once your ledger contains transactions.")
      ) {
        Button("Back up now") { model.backUp() }.needsEditing()
      }
      LedgerNote(
        String(localized: "Closing the window keeps all of this going in the menu bar. Quitting MarketPulse stops it."))
    } trailing: {
      Button("Open Settings…") { model.showSettingsWindow() }.linkButton()
        .help("How often prices refresh, launch at login, alerts and more")
    }
  }

  private func state(_ words: String, _ detail: String, @ViewBuilder control: () -> some View) -> some View {
    LedgerLine {
      LedgerLabel(words, detail: detail)
      Spacer(minLength: 0)
      control()
    }
  }

  private var prices: String {
    let automation = payload.automation
    if payload.demo { return String(localized: "The demo's prices are fictional") }
    if automation.lastRun.isEmpty { return String(localized: "Prices haven't been checked yet") }
    if automation.stale { return String(localized: "Some prices are cached") }
    if !automation.quoteErrors.isEmpty { return String(localized: "Some prices are missing") }
    // The app was closed or the Mac asleep, and the next refresh hasn't ended.
    if let last = BridgeDate.parse(automation.lastRun),
      last.timeIntervalSinceNow < -Double(max(2 * refreshSeconds, 600))
    {
      return String(localized: "Prices are due for a refresh")
    }
    return String(localized: "Prices are current")
  }

  /// "Checked 2 minutes ago. Refreshes every 5 minutes.", after how old the cached ones are.
  private var checked: String {
    let automation = payload.automation
    if payload.demo { return String(localized: "Nothing is looked up online.") }
    var parts: [String] = []
    if automation.stale { parts.append(cached(automation.staleCount ?? 0, since: automation.staleSinceDate)) }
    if let date = BridgeDate.parse(automation.lastRun) {
      parts.append(String(localized: "Checked \(BridgeDate.relative(date))."))
    }
    // One sentence per interval, so each language can word (and pluralize) its own.
    switch refreshSeconds {
    case ..<60: parts.append(String(localized: "Refreshes every \(refreshSeconds) seconds."))
    case 60: parts.append(String(localized: "Refreshes every minute."))
    default: parts.append(String(localized: "Refreshes every \(refreshSeconds / 60) minutes."))
    }
    return parts.joined(separator: " ")
  }

  private func cached(_ count: Int, since: Date?) -> String {
    // Only an exchange rate or a watchlist price.
    if count == 0 { return String(localized: "Some prices or exchange rates are from the offline cache.") }
    guard let since else {
      return count == 1
        ? String(localized: "1 price is from the offline cache.")
        : String(localized: "\(count) prices are from the offline cache.")
    }
    let when = BridgeDate.relative(since)
    return count == 1
      ? String(localized: "1 price is from the offline cache; it's from \(when).")
      : String(localized: "\(count) prices are from the offline cache; the oldest is from \(when).")
  }

  private var valueSaved: String {
    guard let day = payload.automation.snapshotDate else { return String(localized: "No value saved yet") }
    return day == LedgerDate.string(.now)
      ? String(localized: "Today's value is saved") : String(localized: "Last value saved on \(shownDay(day))")
  }

  private var alertsOn: Int { payload.alerts.filter(\.active).count }
  private var noAlerts: String {
    String(localized: "Create one in Watchlist to hear when a price gets where you want it.")
  }
  private var checkedAlerts: String {
    String(
      localized: "Checked at each refresh. An alert that went off is ready again once its condition is no longer met.")
  }

  private var alerts: String {
    switch alertsOn {
    case 0: String(localized: "No price alerts are on")
    case 1: String(localized: "1 price alert is on")
    case let count: String(localized: "\(count) price alerts are on")
    }
  }

  private var backedUp: String {
    if payload.demo { return String(localized: "The demo isn't backed up") }
    return payload.storage?.backups?.first?.date.map(ShellStatus.backedUp) ?? String(localized: "No backup yet")
  }

  private var sources: some View {
    PriceSources(
      demo: payload.demo, providers: payload.providers ?? [],
      offersFallback: payload.settings?.quoteProvidersAvailable?.isEmpty == false, model: model)
  }

  // MARK: What only a script or a bug report needs

  private var scripts: some View {
    LedgerSection(String(localized: "For scripts")) {
      LedgerLine {
        VStack(alignment: .leading, spacing: 6) {
          Text("With the app closed, launchd or cron can do one round of all this with:")
            .fixedSize(horizontal: false, vertical: true)
          code("marketpulse automation run --once")
        }
      }
      LedgerLine {
        VStack(alignment: .leading, spacing: 6) {
          Text("The engine this app runs: \(opened.engine.source.label)").fixedSize(horizontal: false, vertical: true)
          code(opened.engine.path)
        }
      }
    }
  }

  private func code(_ text: String) -> some View {
    Text(verbatim: text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Studio.muted)
      .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
  }

  private var about: some View {
    LedgerSection(String(localized: "About MarketPulse")) {
      LedgerFact(
        name: String(localized: "App"),
        value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
          ?? String(localized: "Development build"))
      LedgerFact(
        name: String(localized: "Engine"),
        value: payload.backend.map { "MarketPulse \($0.version) · Python \($0.python)" }
          ?? String(localized: "Version unavailable until the first refresh"))
    }
  }
}

/// What's looked up once for each time the workspace opens.
private final class AutomationOpened: ObservableObject {
  /// The engine the app runs, which it looks for on disk.
  let engine = CLI.resolved
}

/// Follows the model by itself: a refresh changes this button twice, and nothing else here until it ends.
private struct RefreshNowButton: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    Button("Refresh") { model.refresh() }.disabled(model.loading || model.saving)
  }
}

/// Prices the last refresh couldn't get, by reason: offline, every symbol has the same one.
struct QuoteProblem {
  private(set) var symbols: [String]
  let words: String
  /// The engine's own words.
  let technical: String

  /// The engine writes each as "XEQT.TO: symbol not found".
  static func grouped(_ errors: [String]) -> [QuoteProblem] {
    var problems: [QuoteProblem] = []
    for error in errors {
      let parts = error.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
      let (symbol, reason) = parts.count == 2 ? (parts[0], parts[1]) : ("", error)
      let words = said(reason)
      if let index = problems.firstIndex(where: { $0.words == words }) {
        if !symbol.isEmpty { problems[index].symbols.append(symbol) }
      } else {
        problems.append(QuoteProblem(symbols: symbol.isEmpty ? [] : [symbol], words: words, technical: error))
      }
    }
    return problems
  }

  /// The usual reasons as a person would say them; the engine's English for the rest.
  static func said(_ reason: String) -> String {
    if reason.contains("network error") { return String(localized: "Couldn't be reached. Check your connection.") }
    if reason.contains("HTTP 429") { return String(localized: "Too many requests for now. It's tried again later.") }
    if reason.contains("symbol not found") { return String(localized: "No price found for this symbol.") }
    // Before the first refresh, for a symbol or a currency.
    if reason.contains("no saved price") {
      return String(localized: "Some prices or exchange rates haven't been saved yet.")
    }
    return reason
  }
}

/// Where prices come from, and how each source did in the last refresh.
private struct PriceSources: View {
  let demo: Bool
  let providers: [QuoteProvider]
  /// The engine has a second provider that could be set up.
  let offersFallback: Bool
  /// Not observed: for actions only.
  let model: StatusModel

  var body: some View {
    LedgerSection(String(localized: "Where prices come from")) {
      if demo {
        EmptyLine(String(localized: "The demo uses fictional prices, so no quote provider is contacted."))
      } else {
        if providers.isEmpty {
          EmptyLine(String(localized: "Provider status appears here after the next refresh."))
        }
        ForEach(providers) { row($0) }
        if offersFallback && !providers.contains(where: { !$0.primary }) {
          LedgerLine {
            LedgerLabel(
              String(localized: "No fallback provider is set up"),
              detail: String(localized: "One keeps prices current when the first can't be reached."))
            Spacer(minLength: 0)
            Button("Set up…") { model.showSettingsWindow(tab: 0) }
          }
        }
      }
    }
  }

  private func row(_ p: QuoteProvider) -> some View {
    let error = p.health == .failing ? p.lastError.flatMap { $0.isEmpty ? nil : $0 } : nil
    let lines = [error.map(QuoteProblem.said), detail(p)].compactMap { $0 }
    return LedgerLine {
      LedgerLabel(
        state(p), detail: lines.joined(separator: " "), tint: p.health == .failing ? Studio.loss : Studio.text)
      Spacer(minLength: 0)
      if p.health == .notConfigured { Button("Set up…") { model.showSettingsWindow(tab: 0) } }
    }
    .help(error ?? "")
    .accessibilityElement(children: .contain)
  }

  private func state(_ p: QuoteProvider) -> String {
    switch p.health {
    case .ok: String(localized: "\(p.label) is working")
    case .failing: String(localized: "\(p.label) isn't working")
    case .notTried: String(localized: "\(p.label) is ready")
    case .notConfigured: String(localized: "\(p.label) needs an API key")
    }
  }

  private func detail(_ p: QuoteProvider) -> String {
    var parts: [String] = []
    if p.health == .ok {
      if p.quotes > 0 {
        parts.append(
          p.quotes == 1
            ? String(localized: "1 price in the last refresh.")
            : String(localized: "\(p.quotes) prices in the last refresh."))
      }
    } else if let success = p.lastSuccessDate {
      parts.append(String(localized: "Last worked \(BridgeDate.relative(success))."))
    }
    if !p.primary { parts.append(String(localized: "Asked only when the first can't be reached.")) }
    return parts.joined(separator: " ")
  }
}
