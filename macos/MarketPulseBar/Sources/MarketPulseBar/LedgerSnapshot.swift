import Foundation

/// One answer from `marketpulse desktop snapshot`, with what the app works out from it once. Reading a
/// ledger of a few thousand entries takes long enough to drop frames, so it's made off the main thread.
struct LedgerSnapshot: Sendable {
  let payload: DesktopPayload
  let entries: LedgerEntries
  /// Changes when anything the ledger holds does: an entry, an account (archiving included),
  /// contribution room, the base currency, the day, or a restore. `ledgerRevision` also covers archived
  /// accounts' entries and the inclusion rate, which the rest of the payload doesn't show.
  let ledgerKey: Int
  /// Changes when anything else a workspace shows does. The app redraws from these two keys, so a new
  /// payload field belongs in one of them: scripts/check_native_bridge.swift changes each field in turn.
  let valuesKey: Int

  /// `held` are the entries on screen: the same ones aren't decoded again, and an engine that was given
  /// their revision leaves them out. `day` writes a ledger day as the Activity table shows it.
  init(decoding data: Data, held: LedgerEntries? = nil, day: (String) -> String) throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    // The revision is somewhere in the answer when the ledger hasn't changed. Looking for it costs far
    // less than a first decoding would.
    let known = held.flatMap { held in
      held.revision.flatMap { data.range(of: Data($0.utf8)) } == nil ? nil : held
    }
    decoder.userInfo[.knownActivity] = known?.rows
    let payload = try decoder.decode(DesktopPayload.self, from: data)
    if known != nil && payload.ledgerRevision != known?.revision {
      // It was there as something else, a note say.
      self = try LedgerSnapshot(decoding: data, day: day)
      return
    }
    guard known != nil || payload.activityUnchanged != true else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: [], debugDescription: "The activity was left out, but these entries aren't held."))
    }
    self.payload = payload
    entries = known ?? LedgerEntries(payload, day: day)
    ledgerKey = Self.ledgerKey(payload, entries: entries.key)
    valuesKey = Self.valuesKey(payload)
  }

  static func ledgerKey(_ payload: DesktopPayload, entries: Int) -> Int {
    var hasher = Hasher()
    hasher.combine(payload.demo)
    hasher.combine(payload.ledgerRevision)
    hasher.combine(payload.status.base)
    hasher.combine(entries)
    // Not whole: an account also has today's figures.
    for a in payload.accounts {
      hasher.combine(a.id)
      hasher.combine(a.revision)
      hasher.combine([a.name, a.type, a.currency, a.institution])
      hasher.combine(a.trackCash)
      hasher.combine(a.registered)
    }
    hasher.combine(payload.archivedAccounts)
    // Not whole either: what's left of the room depends on exchange rates.
    for r in payload.room {
      hasher.combine(r.accountType)
      hasher.combine(r.asOfYear)
      hasher.combine(r.startingRoom)
    }
    return hasher.finalize()
  }

  /// Leaves out what the ledger key covers, privacy (in each view's own key, since it changes before the
  /// engine has saved it), the menu bar's title, and what changes with every refresh: when it ran, the
  /// run list, the providers' attempts and the backups. Automation, the sidebar and Settings show those,
  /// and follow every payload.
  static func valuesKey(_ payload: DesktopPayload) -> Int {
    var hasher = Hasher()
    var status = payload.status
    (status.generatedAt, status.title, status.privacy) = ("", "", false)
    hasher.combine(status)
    var settings = payload.settings
    settings?.privacy = false
    hasher.combine(settings)
    for var position in payload.positions {
      position.quoteAgeSeconds = position.stale ? position.quoteAgeSeconds.map(shownAge) : nil
      hasher.combine(position)
    }
    hasher.combine(payload.securities)
    hasher.combine(payload.incomeOther)
    hasher.combine(payload.cash)
    hasher.combine(payload.attention)
    hasher.combine(payload.flows)
    hasher.combine(payload.lateFlows)
    hasher.combine(payload.watchlistSymbols)
    hasher.combine(payload.accounts)
    hasher.combine(payload.allocation)
    hasher.combine(payload.targets)
    hasher.combine(payload.rebalance)
    hasher.combine(payload.assets)
    hasher.combine(payload.identicalProperty)
    hasher.combine(payload.incomeMonths)
    hasher.combine(payload.room)
    hasher.combine(payload.alerts)
    // Holdings names the provider a price came from.
    for provider in payload.providers ?? [] { hasher.combine([provider.name, provider.label, provider.role]) }
    hasher.combine(payload.warnings)
    hasher.combine(payload.warningItems)
    return hasher.finalize()
  }

  /// A cached price's age moves the key when its words change ("3 hours ago"), not every second.
  private static func shownAge(_ seconds: Double) -> Double {
    let unit: Double = seconds < 3_600 ? 60 : seconds < 86_400 ? 3_600 : 86_400
    return (seconds / unit).rounded(.down) * unit
  }
}

/// The ledger's entries, and what's worked out from them: kept, and used again, until the ledger changes.
struct LedgerEntries: Sendable {
  /// The ledger these are from. nil from an engine that doesn't say, so they're never used again.
  let revision: String?
  /// The engine leaves out entries the app says it has (`--known-revision`).
  let canBeLeftOut: Bool
  let rows: [DesktopTransaction]
  /// A hash of every field of every entry.
  let key: Int
  let index: ActivityIndex

  init(_ payload: DesktopPayload, day: (String) -> String) {
    revision = payload.ledgerRevision
    canBeLeftOut = payload.activityUnchanged != nil
    rows = payload.activity
    key = payload.activity.hashValue
    index = ActivityIndex(payload, day: day)
  }

  /// What asks the engine to leave them out if the ledger is still the same.
  var arguments: [String] {
    guard canBeLeftOut, let revision else { return [] }
    return ["--known-revision", revision]
  }
}

extension CodingUserInfoKey {
  /// The `[DesktopTransaction]` a payload is about to repeat.
  static let knownActivity = CodingUserInfoKey(rawValue: "knownActivity")!
}

/// A payload's entries: the known ones when the decoder was given them, since decoding them is nearly all
/// of what a payload costs.
@propertyWrapper
struct KnownActivity: Decodable {
  let wrappedValue: [DesktopTransaction]

  init(from decoder: Decoder) throws {
    wrappedValue =
      try decoder.userInfo[.knownActivity] as? [DesktopTransaction] ?? [DesktopTransaction](from: decoder)
  }
}
