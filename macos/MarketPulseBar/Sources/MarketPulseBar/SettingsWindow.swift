import AppKit
import SwiftUI

/// The standard Settings window (⌘,), with a toolbar tab per section. Like the portfolio window
/// it's created on first use and kept, so the menu, the popover's More menu and the Automation
/// workspace all bring back the same window.
@MainActor
final class SettingsWindowController: NSWindowController {
  /// The Data tab's index, for links that open it (e.g. to archived accounts).
  static let dataTab = 3

  init(model: StatusModel) {
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    let sections: [(String, String, AnyView)] = [
      (String(localized: "General"), "gearshape", AnyView(GeneralSettings(model: model))),
      (String(localized: "Appearance"), "circle.lefthalf.filled", AnyView(AppearanceSettings(model: model))),
      (String(localized: "Portfolio"), "chart.pie", AnyView(PortfolioSettings(model: model))),
      (String(localized: "Data"), "externaldrive", AnyView(DataSettings(model: model))),
    ]
    for (label, icon, view) in sections {
      let host = NSHostingController(rootView: view)
      // The tab view controller shows the selected tab's title as the window's.
      host.title = label
      // Each tab sizes the window to its own content.
      host.sizingOptions = [.preferredContentSize]
      let item = NSTabViewItem(viewController: host)
      item.label = label
      item.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
      tabs.addTabViewItem(item)
    }
    let window = NSWindow(contentViewController: tabs)
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.center()
    if !model.demo { window.setFrameAutosaveName("MarketPulseSettings") }
    super.init(window: window)
  }

  required init?(coder: NSCoder) { nil }

  func present(tab: Int? = nil) {
    if let tab, let tabs = contentViewController as? NSTabViewController { tabs.selectedTabViewItemIndex = tab }
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
}

/// Every tab: groups of settings with a rule between two, the demo's read-only notice, and the last failed save.
private struct SettingsPage<Content: View>: View {
  @ObservedObject var model: StatusModel
  /// The tab writes the user's settings, so it's read-only in the demo.
  var writes = true
  @ViewBuilder let content: Content

  var body: some View {
    BoundedPanel(reservedHeight: 110) {
      VStack(alignment: .leading, spacing: 16) {
        if model.demo && writes {
          FormMessage(String(localized: "You're exploring the demo. Settings are read-only until you leave it."))
        }
        if let error = model.settingsError { FormMessage(error, tint: Studio.loss) }
        VStack(alignment: .leading, spacing: 16) { content }.disabled(writes && model.demo)
      }
      .font(Studio.body).foregroundStyle(Studio.text).environment(\.formNames, 140)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, Studio.margin).padding(.vertical, 20)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(width: 540)
    .background(Studio.background)
  }
}

/// A picker as wide as its longest choice. `name` is in the row before it.
private struct SettingsPicker<Value: Hashable, Choices: View>: View {
  let name: String
  @Binding var selection: Value
  @ViewBuilder let choices: Choices

  init(_ name: String, selection: Binding<Value>, @ViewBuilder choices: () -> Choices) {
    self.name = name
    _selection = selection
    self.choices = choices()
  }

  var body: some View {
    Picker(name, selection: $selection) { choices }.labelsHidden().fixedSize()
  }
}

private struct GeneralSettings: View {
  @ObservedObject var model: StatusModel
  private static let intervals = [30, 60, 120, 300]
  private static let displays = [
    ("day_pct", String(localized: "Day change %")), ("day_change", String(localized: "Day change $")),
    ("net_worth", String(localized: "Net worth")), ("symbol", String(localized: "A symbol's price")),
  ]

  var body: some View {
    SettingsPage(model: model) {
      FormGroup {
        FormRow(String(localized: "Refresh prices every")) {
          SettingsPicker(String(localized: "Refresh prices every"), selection: $model.refreshSeconds) {
            ForEach(Self.intervals, id: \.self) { interval($0).tag($0) }
          }
        }
        FormRow(String(localized: "Startup"), note: model.loginError.map(FormNote.problem)) {
          Toggle("Launch at login", isOn: Binding(get: { model.loginEnabled }, set: model.setLoginItem))
            .help(
              "Refreshes, daily snapshots, backups and alerts run while MarketPulse is open, even with the window closed."
            )
        }
      }
      Hairline(color: Studio.line)
      updates
      Hairline(color: Studio.line)
      menuBar
      Hairline(color: Studio.line)
      MarketDataSection(model: model)
      Hairline(color: Studio.line)
      FormGroup {
        FormRow(String(localized: "Open the terminal app in")) {
          SettingsPicker(String(localized: "Open the terminal app in"), selection: $model.terminal) {
            ForEach(TerminalLauncher.choices, id: \.self) { choice in
              Text(verbatim: terminalName(choice)).tag(choice)
            }
          }
        }
        FormRow("") { Toggle("⌥⌘M opens the terminal app from anywhere", isOn: $model.hotKeyEnabled) }
      }
    }
    .onAppear {
      model.loginEnabled = LoginItem.enabled
      model.symbolDraft = current
    }
  }

  @ViewBuilder private var updates: some View {
    if StatusModel.updatesSupported {
      FormGroup {
        FormRow(
          String(localized: "Updates"),
          note: .help(
            String(
              localized:
                "Once a day, MarketPulse asks GitHub for the version number of its latest release. Nothing about you or your portfolio is sent, and updates are never installed for you: paste the install command into Terminal."
            ))
        ) {
          Toggle("Check for updates automatically", isOn: $model.checkForUpdates)
        }
        FormRow("") {
          Button("Check now") { model.checkForUpdatesNow() }
            .disabled(!model.checkForUpdates || model.checkingForUpdates)
          Text(updateStatus).foregroundStyle(Studio.muted)
          if model.checkingForUpdates { ProgressView().controlSize(.small) }
        }
        if model.checkForUpdates, let update = model.availableUpdate {
          FormRow("") {
            VStack(alignment: .leading, spacing: 8) {
              Text("MarketPulse \(update.version) is available")
              HStack(spacing: 8) {
                Button("Release notes") { model.openReleaseNotes() }
                Button("Copy install command") { model.copyInstallCommand() }
              }
            }
          }
        }
      }
    } else {
      FormRow(String(localized: "Updates")) {
        Text(
          "This copy was built from a MarketPulse checkout. Update the checkout, then run marketpulse desktop install again."
        ).foregroundStyle(Studio.muted)
      }
    }
  }

  private var menuBar: some View {
    FormGroup {
      FormRow(String(localized: "Menu bar shows")) {
        SettingsPicker(
          String(localized: "Menu bar shows"), selection: model.configBinding("menubar_display", \.menubarDisplay)
        ) {
          ForEach(Self.displays, id: \.0) { Text($0.1).tag($0.0) }
        }
      }
      if model.configValue("menubar_display", \.menubarDisplay) == "symbol" {
        FormRow(String(localized: "Symbol")) {
          FormText(String(localized: "Symbol"), text: $model.symbolDraft, prompt: "XEQT.TO")
            .frame(width: 130).onSubmit(saveSymbol)
          Button("Set", action: saveSymbol).disabled(symbol.isEmpty || symbol == current)
        }
      }
    }
    // A save reloads the portfolio, and setConfig ignores changes made until it finishes.
    .disabled(model.desktop?.settings == nil || model.saving)
  }

  private func terminalName(_ choice: String) -> String {
    switch choice {
    case "auto": String(localized: "Automatic")
    case "iterm": "iTerm"
    default: choice.capitalized
    }
  }

  /// One sentence per interval, so each language can word (and pluralize) its own.
  private func interval(_ seconds: Int) -> Text {
    if seconds < 60 { return Text("\(seconds) seconds") }
    if seconds == 60 { return Text("1 minute") }
    return Text("\(seconds / 60) minutes")
  }

  private var updateStatus: String {
    if let result = model.updateCheckResult { return result }
    guard model.checkForUpdates else { return String(localized: "Off") }
    guard let last = model.lastUpdateCheck else { return String(localized: "Not checked yet") }
    return String(localized: "Last checked \(BridgeDate.relative(last))")
  }

  private var current: String { model.configValue("menubar_symbol", \.menubarSymbol) }
  private var symbol: String { model.symbolDraft.trimmingCharacters(in: .whitespaces).uppercased() }
  private func saveSymbol() {
    guard !symbol.isEmpty && symbol != current else { return }
    model.setConfig("menubar_symbol", symbol)
  }
}

/// The optional fallback quote provider and its API key. The key goes to the CLI on stdin and is
/// never shown again: the engine reports only whether one is saved.
private struct MarketDataSection: View {
  @ObservedObject var model: StatusModel
  @StateObject private var draft = MarketDataDraft()

  var body: some View {
    let settings = model.desktop?.settings
    let saved = settings?.quoteProvider ?? ""
    let keySet = settings?.quoteProviderKeySet ?? false
    FormGroup {
      if let available = settings?.quoteProvidersAvailable {
        FormRow(
          String(localized: "Fallback provider"),
          note: .help(
            String(
              localized:
                "Optional. Used only when Yahoo can't be reached. Your key stays in your config file on this Mac."))
        ) {
          SettingsPicker(String(localized: "Fallback provider"), selection: $draft.provider) {
            Text("None").tag("")
            ForEach(available) { Text($0.label).tag($0.name) }
            // A provider saved by a newer engine, or one no longer offered, still shows by name.
            if !saved.isEmpty && !available.contains(where: { $0.name == saved }) {
              Text(model.desktop?.providerLabel(saved) ?? saved).tag(saved)
            }
          }
        }
        if !saved.isEmpty || keySet {
          FormRow(String(localized: "Saved key")) {
            Text(
              keySet
                ? model.desktop?.providerLabel(saved) ?? String(localized: "Key saved") : String(localized: "No key")
            ).foregroundStyle(Studio.muted)
            Button("Remove key") {
              draft.key = ""
              model.clearQuoteProviderKey()
            }
            .accessibilityLabel(removeKeyLabel(saved))
          }
        }
        if !draft.provider.isEmpty {
          key(available.first { $0.name == draft.provider }, replaces: draft.provider == saved && keySet)
        }
      } else {
        FormRow(String(localized: "Fallback provider")) {
          Text(
            settings == nil
              ? String(localized: "Available after the next refresh.")
              : String(localized: "This version of the MarketPulse engine doesn't support a fallback quote provider.")
          ).foregroundStyle(Studio.muted)
        }
      }
    }
    .disabled(settings == nil || model.saving)
    .onAppear { draft.provider = saved }
    // After a save or removal, show what the engine now has.
    .onChange(of: saved) { _, value in draft.provider = value }
    // Choosing None turns the saved fallback off, as Remove key does.
    .onChange(of: draft.provider) { _, value in
      if value.isEmpty && !saved.isEmpty {
        draft.key = ""
        model.clearQuoteProviderKey()
      }
    }
  }

  @ViewBuilder private func key(_ chosen: QuoteProviderOption?, replaces: Bool) -> some View {
    FormRow(replaces ? String(localized: "Replace key") : String(localized: "API key")) {
      SecureField("API key", text: $draft.key, prompt: Text("Paste your key"))
        .fieldEdge().labelsHidden().onSubmit(save)
        .accessibilityLabel("\(chosen?.label ?? draft.provider) API key")
      Button("Save", action: save).disabled(trimmedKey.isEmpty)
    }
    if let chosen, let url = chosen.signup {
      FormRow("") {
        Link("Get an API key from \(chosen.label)", destination: url).foregroundStyle(Color(nsColor: .linkColor))
      }
    }
  }

  private func removeKeyLabel(_ saved: String) -> String {
    guard let name = model.desktop?.providerLabel(saved) else {
      return String(localized: "Remove the fallback provider key")
    }
    return String(localized: "Remove the \(name) key")
  }

  private var trimmedKey: String { draft.key.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func save() {
    let provider = draft.provider
    guard !provider.isEmpty, !trimmedKey.isEmpty, !model.saving else { return }
    let key = draft.key
    Task {
      if await model.saveQuoteProviderKey(provider: provider, key: key) { draft.key = "" }
    }
  }
}

private final class MarketDataDraft: ObservableObject {
  /// The provider being set up: the saved one until the user picks another.
  @Published var provider = ""
  /// Typed into the SecureField; cleared once saved. Never written anywhere else.
  @Published var key = ""
}

private struct AppearanceSettings: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    SettingsPage(model: model) {
      FormRow(
        String(localized: "Appearance"),
        note: .help(
          String(
            localized:
              "System follows your Mac's Light or Dark setting. The menu bar panel keeps the colours of your MarketPulse terminal theme."
          ))
      ) {
        Picker("Appearance", selection: $model.appearance) {
          ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
      }
    }
  }
}

private struct PortfolioSettings: View {
  @ObservedObject var model: StatusModel
  private static let currencies = ["CAD", "USD", "EUR", "GBP"]

  var body: some View {
    let settings = model.desktop?.settings
    SettingsPage(model: model) {
      FormRow(
        String(localized: "Show totals in"),
        note: .help(
          String(localized: "Each account keeps its own currency. Totals and charts are converted to this one."))
      ) {
        SettingsPicker(
          String(localized: "Show totals in"), selection: model.configBinding("base_currency", \.baseCurrency)
        ) {
          let base = model.configValue("base_currency", \.baseCurrency)
          ForEach(
            Self.currencies.contains(base) || base.isEmpty ? Self.currencies : [base] + Self.currencies, id: \.self
          ) {
            Text($0).tag($0)
          }
        }
      }
      FormRow(String(localized: "Default account"), note: accountNote(settings)) {
        SettingsPicker(String(localized: "Default account"), selection: defaultAccount) {
          Text("None").tag(0)
          ForEach(model.desktop?.accounts ?? []) { Text($0.name).tag($0.id) }
        }
      }
      FormRow(
        String(localized: "Privacy"),
        note: .help(
          String(
            localized:
              "Privacy mode hides amounts, quantities and shares of net worth, here and in the menu bar. Prices, returns and percentage changes stay."
          ))
      ) {
        Toggle(
          "Hide amounts",
          isOn: Binding(
            get: { model.status?.privacy ?? false },
            set: { if $0 != (model.status?.privacy ?? false) { model.togglePrivacy() } }))
      }
    }.disabled(settings == nil || model.saving)
  }

  private func accountNote(_ settings: SettingsInfo?) -> FormNote {
    if let settings, !settings.defaultAccount.isEmpty, settings.defaultAccountId == nil {
      return .caution(String(localized: "“\(settings.defaultAccount)” doesn't match an active account."))
    }
    return .help(String(localized: "Chosen first when you record a transaction."))
  }

  /// Saved by name, as the CLI suggests: SQLite reuses a deleted account's id, so an id could
  /// later pick an unrelated account. The CLI reads an all-digit value (any script's digits) as
  /// an id, so such a name is saved as its id instead.
  private var defaultAccount: Binding<Int> {
    Binding(
      get: { model.desktop?.settings?.defaultAccountId ?? 0 },
      set: { id in
        let name = model.desktop?.accounts.first { $0.id == id }?.name ?? ""
        let numeric = !name.isEmpty && name.allSatisfy(\.isNumber)
        model.setConfig("default_account", numeric ? String(id) : name)
      })
  }
}

private struct DataSettings: View {
  @ObservedObject var model: StatusModel

  var body: some View {
    let storage = model.desktop?.storage
    SettingsPage(model: model, writes: false) {
      FormGroup {
        location(String(localized: "Portfolio"), model.demo ? nil : model.dataDir)
        location(
          String(localized: "Settings file"), model.demo ? nil : model.desktop?.settings?.configPath,
          note: .help(
            String(
              localized:
                "Your portfolio stays on this Mac and is never uploaded. MarketPulse goes online only for prices, exchange rates and the update check."
            )))
        FormRow(String(localized: "Backups kept")) {
          Text(
            verbatim: model.demo ? String(localized: "None in the demo") : (storage?.backups?.count ?? 0).formatted()
          )
          .foregroundStyle(Studio.muted)
          Spacer(minLength: 0)
          Button("Show backups") { model.showWorkspace(.automation) }.disabled(model.demo)
        }
      }
      // The only place archived accounts appear, solely so they can be brought back.
      if let archived = model.desktop?.archivedAccounts, !archived.isEmpty {
        Hairline(color: Studio.line)
        DisclosureGroup("Archived accounts (\(archived.count))") {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(archived) { account in
              LedgerLine {
                LedgerLabel(account.name, detail: DesktopAccount.typeLabel(account.type))
                Spacer(minLength: 0)
                Button("Unarchive") { model.unarchiveAccount(account) }.disabled(!model.canEdit)
                  .accessibilityLabel(String(localized: "Unarchive \(account.name)"))
              }
            }
            LedgerNote(
              String(
                localized:
                  "Archived accounts are hidden everywhere else and left out of your totals. Their transactions are kept. Unarchive one to bring it back."
              ))
          }.padding(.top, 8)
        }
      }
    }
  }

  private func location(_ title: String, _ path: String?, note: FormNote? = nil) -> some View {
    FormRow(title, note: note) {
      Text(path.map(abbreviate) ?? String(localized: "Not available")).foregroundStyle(Studio.muted).lineLimit(1)
        .truncationMode(.middle).textSelection(.enabled).help(path ?? "")
      Spacer(minLength: 0)
      Button("Show in Finder") {
        if let path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
      }.disabled(path.map { !FileManager.default.fileExists(atPath: $0) } ?? true)
    }
  }

  private func abbreviate(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
  }
}
