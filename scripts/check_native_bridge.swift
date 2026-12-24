import Foundation

// Compiled alongside the app's actual model files; works with Command Line Tools alone.
@main
struct NativeBridgeCheck {
  static func main() async throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let payload = try decoder.decode(DesktopPayload.self, from: data)
    precondition(payload.version == 2 && payload.demo)
    precondition(payload.watchlistSymbols == ["AAPL", "MSFT", "NVDA", "XEQT.TO"])
    precondition(payload.accounts.count == 3 && payload.positions.count == 6)
    precondition(payload.status.history.count == 181 && payload.incomeMonths.count == 12)
    precondition(payload.warnings.isEmpty && payload.automation.backup == nil)
    precondition(payload.automation.errors.isEmpty && payload.automation.quoteErrors.isEmpty)
    precondition(payload.status.netWorth! > 0)
    precondition(payload.positions.allSatisfy { $0.value != nil })
    // VFV.TO is held but isn't watched, so the alert sheet gets its listing from the position.
    precondition(KnownSymbol("VFV.TO", in: payload)?.listing == ListingQuote(price: 143.26, currency: "CAD"))
    precondition(KnownSymbol("GIC-DEMO", in: payload)?.listing == nil)
    precondition(payload.backend?.version.isEmpty == false && payload.backend?.python.isEmpty == false)
    precondition(payload.ledgerRevision?.count == 16)  // the Tax workspace reloads when it changes
    // The demo's folder is temporary and never shown; a populated ledger never offers the welcome.
    precondition(payload.storage?.dataDir == nil && payload.storage?.empty == false && !payload.ledgerEmpty)
    let storage = try decoder.decode(
      StorageInfo.self, from: Data(#"{"data_dir":"/tmp/marketpulse","empty":true}"#.utf8))
    precondition(storage.dataDir == "/tmp/marketpulse" && storage.empty)
    precondition(storage.backupDir == nil && storage.backups == nil)  // an older engine
    precondition(payload.storage?.backupDir == nil && payload.storage?.backups?.isEmpty == true)
    // The demo's settings are its own: no config file to reveal.
    precondition(payload.settings?.baseCurrency == "CAD" && payload.settings?.configPath == nil)
    precondition(payload.settings?.defaultAccountId == nil && payload.settings?.menubarDisplay == "day_pct")
    let settings = try decoder.decode(
      SettingsInfo.self,
      from: Data(
        #"{"base_currency":"USD","privacy":true,"default_account":"tfsa","default_account_id":3,"menubar_display":"symbol","menubar_symbol":"XEQT.TO","config_path":"/tmp/config.toml"}"#
          .utf8))
    precondition(settings.defaultAccount == "tfsa" && settings.defaultAccountId == 3 && settings.privacy)
    precondition(settings.menubarSymbol == "XEQT.TO" && settings.configPath == "/tmp/config.toml")
    // Quote providers (issues #23, #49): additive fields, so an engine without them still decodes.
    precondition(settings.quoteProvider == nil && settings.quoteProviderKeySet == nil)
    precondition(settings.quoteProvidersAvailable == nil)
    if let providers = payload.providers {
      precondition(providers.filter(\.primary).count == 1, "Expected exactly one primary provider")
    }
    let withProvider = try decoder.decode(
      SettingsInfo.self,
      from: Data(
        #"{"base_currency":"CAD","privacy":false,"default_account":"","default_account_id":null,"menubar_display":"day_pct","menubar_symbol":"","config_path":null,"quote_provider":"fictional","quote_provider_key_set":true,"quote_providers_available":[{"name":"fictional","label":"Fictional Quotes","signup_url":"https://example.com/signup"},{"name":"plain","label":"Plain","signup_url":"http://example.com"}]}"#
          .utf8))
    precondition(withProvider.quoteProvider == "fictional" && withProvider.quoteProviderKeySet == true)
    let options = withProvider.quoteProvidersAvailable ?? []
    precondition(options.map(\.label) == ["Fictional Quotes", "Plain"])
    precondition(options[0].signup?.host == "example.com" && options[1].signup == nil)  // https links only
    let providers = try decoder.decode(
      [QuoteProvider].self,
      from: Data(
        #"[{"name":"primary","label":"Primary Quotes","role":"primary","configured":true,"ok":false,"last_attempt":"2026-11-05T14:02:11","last_success":"2026-11-05T09:30:00.123456","last_error":"HTTP 429","quotes":0},{"name":"fictional","label":"Fictional Quotes","role":"fallback","configured":true,"ok":null,"last_attempt":null,"last_success":null,"last_error":null,"quotes":12},{"name":"bare"}]"#
          .utf8))
    precondition(providers.map(\.health) == [.failing, .notTried, .notTried])
    precondition(providers[0].primary && !providers[1].primary && providers[0].lastError == "HTTP 429")
    precondition(providers[0].lastAttemptDate != nil && providers[0].lastSuccessDate != nil)
    precondition(providers[1].quotes == 12 && providers[2].label == "bare" && providers[2].quotes == 0)
    precondition(BridgeDate.parse("2026-11-05T14:02:11+00:00") != nil && BridgeDate.parse("soon") == nil)
    let automation = try decoder.decode(
      AutomationReport.self,
      from: Data(
        #"{"last_run":"","stale":true,"snapshot_date":null,"backup":null,"fired":[],"errors":[],"quote_errors":[],"stale_count":2,"stale_since":"2026-11-05T09:30:00"}"#
          .utf8))
    precondition(automation.staleCount == 2 && automation.staleSinceDate != nil)
    // Automation history (#266): the demo's own refresh, then runs an engine recorded with and
    // without a trigger and a backup (runs recorded before #266 have neither).
    guard let history = payload.automationHistory else { preconditionFailure("The demo has no automation history") }
    precondition(!history.runs.isEmpty && history.runs.count == history.summary.runs && history.summary.failed == 0)
    precondition(history.runs.allSatisfy { $0.trigger == "app" && $0.backupTaken == nil && !$0.failed })
    precondition(history.runs[0].triggerLabel == "App refresh" && history.runs[0].date != nil)
    let runs = try decoder.decode(
      [AutomationRunRow].self,
      from: Data(
        #"[{"id":2,"ran_at":"2026-03-01T04:00:00","failed":true,"trigger":"runner","backup_taken":"marketpulse-20260301-040000-daily.db","fired":["AAPL ≥ 150.00","MSFT ≥ 390.00"],"errors":["Backup failed: fictional disk full"],"quote_error_count":1,"stale_count":0},{"id":1,"ran_at":"2026-03-01T03:00:00","failed":false,"fired":[],"errors":[],"quote_error_count":0},{"id":0,"ran_at":"2026-03-01T02:00:00","failed":true,"fired":[],"errors":["Fictional error"],"quote_error_count":0}]"#
          .utf8))
    precondition(runs[0].detail == "Automation runner · Backup taken · 2 alerts triggered · 1 price unavailable")
    precondition(runs[0].outcomeLabel == "Failed" && runs[0].errors == ["Backup failed: fictional disk full"])
    precondition(runs[1].trigger == nil && runs[1].triggerLabel == nil && runs[1].staleCount == nil)
    precondition(runs[1].detail == "Prices refreshed" && runs[1].outcomeLabel == "Succeeded")
    precondition(runs[2].detail == "No details" && runs[2].outcomeLabel == "Failed")  // no claim it refreshed
    let summary = try decoder.decode(
      AutomationSummary.self,
      from: Data(
        #"{"runs":2,"failed":1,"succeeded":1,"quote_errors":1,"alerts_fired":2,"first_run":"2026-03-01T03:00:00","last_run":"2026-03-01T04:00:00","last_failure":"2026-03-01T04:00:00"}"#
          .utf8))
    precondition(summary.lastFailureDate != nil && summary.alertsFired == 2)
    let position = try decoder.decode(
      DesktopPosition.self,
      from: Data(
        #"{"id":"1:FAKE","account_id":1,"account":"TFSA","symbol":"FAKE","name":"Fictional Co","asset_class":"equity","quantity":1,"price":10,"currency":"CAD","value":10,"book":9,"gain":1,"gain_pct":11.1,"day_change_pct":null,"weight":100,"stale":true,"quote_source":"fictional","quote_age_seconds":5400.0}"#
          .utf8))
    precondition(position.quoteSource == "fictional" && position.quoteAgeSeconds == 5400)
    precondition(position.listing == nil)
    // Before quote_source, the asset definitions distinguished public quotes from accrued prices.
    var legacyJSON = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    legacyJSON["positions"] = (legacyJSON["positions"] as! [[String: Any]]).map { fields in
      fields.filter { $0.key != "quote_source" }
    }
    var legacy = try decoder.decode(DesktopPayload.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
    legacy.status.privacy = true
    precondition(legacy.positions.contains { $0.symbol == "GIC-DEMO" && legacy.masksPrice(of: $0) })
    precondition(legacy.positions.contains { $0.symbol == "AAPL" && !legacy.masksPrice(of: $0) })
    let ledger = try decoder.decode(
      StorageInfo.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4])))
    let backups = ledger.backups ?? []
    precondition(ledger.restoreRevision?.count == 64)
    precondition(ledger.backupDir?.hasSuffix("/backups") == true && backups.count >= 2)
    precondition(Set(backups.map(\.reasonLabel)) == ["Daily backup", "Before a restore"])
    precondition(backups.allSatisfy { $0.date != nil && $0.size > 0 && $0.when != $0.name })
    let restorePreview = try RestorePreview.decode(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[19])))
    precondition(restorePreview.version == 1)
    precondition(restorePreview.current.accounts == 2 && restorePreview.current.transactions == 1)
    precondition(restorePreview.current.latestDate == "2025-06-02")
    precondition(restorePreview.backup.accounts == 1 && restorePreview.backup.transactions == 0)
    precondition(restorePreview.backup.latestDate == nil)
    precondition(restorePreview.fingerprint.count == 64)
    // Archived accounts: none in the demo; listed with just enough to unarchive them.
    precondition(payload.archivedAccounts?.isEmpty == true)
    let archived = try decoder.decode(
      [ArchivedAccount].self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[5])))
    precondition(archived.count == 1 && archived[0].name == "Old RRSP" && archived[0].type == "RRSP")
    // Edits, archive and unarchive send the account's revision, so a changed or restored one is refused.
    precondition(archived[0].revisionArguments.count == 2 && archived[0].revision?.count == 16)
    precondition(payload.accounts.allSatisfy { $0.revisionArguments.count == 2 && $0.revision?.count == 16 })
    precondition(payload.accounts.allSatisfy { DesktopAccount.types.contains($0.type) })
    // The transfer form asks for a market price between registered and non-registered accounts.
    precondition(payload.accounts.allSatisfy { $0.registered == ["TFSA", "RRSP", "FHSA"].contains($0.type) })
    precondition(Set(payload.accounts.compactMap(\.registered)) == [true, false])
    // The demo's TFSA room, as entered: the room sheet edits it from these fields.
    let year = Calendar.current.component(.year, from: .now)
    precondition(payload.room.count == 1 && payload.room[0].accountType == "TFSA")
    precondition(payload.room[0].asOfYear == year && payload.room[0].startingRoom == 18000)
    precondition(ContributionRoom.firstYear("FHSA") == 2023 && ContributionRoom.firstYear("TFSA") == 2009)
    precondition(payload.room[0].newLimits != nil && payload.room[0].contributions == 0)
    precondition(payload.room[0].remaining == 18000 && payload.room[0].missingFx?.isEmpty == true)

    // The Tax workspace (`desktop tax`): the demo's superficial loss, then a gain on the rebought shares.
    let demoTax = try decoder.decode(
      TaxPayload.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[6])))
    precondition(demoTax.version == 2 && demoTax.demo && demoTax.baseCurrency == "CAD" && demoTax.inclusionRate == 0.5)
    let demoSales = demoTax.years.reversed().flatMap(\.rows)
    precondition(demoSales.map(\.superficial) == [true, false] && demoSales.allSatisfy(\.complete))
    precondition(
      demoSales.allSatisfy { $0.allowedGain != nil && $0.fx != nil && $0.accountLabel == "Personal investing" })
    precondition(demoSales[0].allowedGain == 0 && demoSales[0].denied! > 0 && demoSales[0].note == "superficial")
    precondition(demoTax.years.allSatisfy { $0.securities.map(\.symbol) == ["NVDA"] && $0.missingFx == 0 })
    precondition(demoTax.room.count == 1 && demoTax.issues.isEmpty)
    precondition(demoTax.notes.contains { $0.contains("not tax advice") })
    // Foreign property (T1135): the demo's NVDA, a US listing bought in a taxable account, in CAD.
    let demoForeign = demoTax.foreignProperty!
    precondition(!demoForeign.isEmpty && demoForeign.allSatisfy { $0.currency == "CAD" && !$0.incomplete })
    precondition(demoForeign[0].holdings.map(\.symbol) == ["NVDA"] && demoForeign[0].status == "not_required")
    let ledgerTax = try decoder.decode(
      TaxPayload.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[7])))
    precondition(!ledgerTax.demo && ledgerTax.years.map(\.year) == [2025] && ledgerTax.years[0].missingFx == 1)
    precondition(ledgerTax.room.count == 1 && ledgerTax.room[0].accountType == "RRSP")
    let rrsp = ledgerTax.room[0]
    precondition(rrsp.startingRoom == 15000 && rrsp.remaining == nil && rrsp.contributions == nil)
    precondition(rrsp.missingFx?.first?.currency == "EUR" && rrsp.missingFx?.first?.date == "2025-01-09")
    let unpriced = ledgerTax.years[0].rows.first { $0.symbol == "SAP.DE" }!
    precondition(!unpriced.complete && unpriced.proceeds == nil && unpriced.allowedGain == nil && unpriced.fx == nil)
    precondition(unpriced.note == "FX missing" && unpriced.accountLabel == "Fictional Taxable")
    // What it lacks (#286): a EUR rate on the buy and the sale, never a transfer price.
    precondition(ledgerTax.years[0].missingRate == 1 && ledgerTax.years[0].missingPrice == 0)
    precondition(
      ledgerTax.years[0].missing == .rate && ledgerTax.years[0].securities.allSatisfy { $0.missing == .rate })
    precondition(unpriced.missingRate == true && unpriced.missingPrice == false && unpriced.missing == .rate)
    let unpricedSources = unpriced.missingSources!
    precondition(
      unpricedSources.map(\.type) == ["BUY", "SELL"] && unpricedSources.allSatisfy { $0.transactionId != nil })
    precondition(
      unpricedSources.allSatisfy { $0.needsRate && !$0.needsPrice && $0.currency == "EUR" && $0.symbol == "SAP.DE" })
    precondition(
      unpricedSources[1].line(day: "Apr 1", base: "CAD")
        == "#\(unpricedSources[1].transactionId!) · Apr 1 · Sell SAP.DE: needs a EUR/CAD exchange rate")
    let archivedSale = ledgerTax.years[0].rows.first { $0.symbol == "ZAG.TO" }!
    precondition(
      archivedSale.archived && archivedSale.account == nil && archivedSale.accountLabel == "Archived account")
    precondition(archivedSale.allowedGain == 100 && ledgerTax.years[0].netGain == 100)
    precondition(archivedSale.missingSources?.isEmpty == true && archivedSale.missingRate == false)
    precondition(demoSales.allSatisfy { $0.missingSources?.isEmpty == true && $0.missingPrice == false })
    precondition(demoTax.years.allSatisfy { $0.missingRate == 0 && $0.missingPrice == 0 })
    // A sale left out for a transfer's missing unit price, and the same row from an engine older than #286.
    let excludedRow =
      #"{"id":"t1","date":"2025-06-02","account_id":1,"account":"Fictional Taxable","archived":false,"symbol":"XEQT.TO","quantity":5,"currency":"CAD","fx":1,"kind":"sale","complete":false,"denied_reason":"","superficial":false,"acquired_in_window":0,"held_after_window":0,"window_open":false,"note":"FX missing","transaction_id":9"#
    let olderRow = try decoder.decode(TaxDisposition.self, from: Data((excludedRow + "}").utf8))
    precondition(olderRow.missingRate == nil && olderRow.missingPrice == nil && olderRow.missingSources == nil)
    precondition(olderRow.missing == .rate)
    let priceRow = try decoder.decode(
      TaxDisposition.self,
      from: Data(
        (excludedRow
          + #","missing_rate":false,"missing_price":true,"missing_sources":[{"transaction_id":7,"date":"2025-03-01","symbol":"XEQT.TO","type":"TRANSFER","currency":"CAD","needs_rate":false,"needs_price":true},{"transaction_id":null,"date":"2025-03-02","symbol":"VTI","type":"TRANSFER","currency":"USD","needs_rate":true,"needs_price":true}]}"#)
          .utf8))
    let priceSources = priceRow.missingSources!
    precondition(priceRow.missing == .price && priceSources.count == 2)
    precondition(
      priceSources[0].line(day: "Mar 1", base: "CAD")
        == "#7 · Mar 1 · Transfer XEQT.TO: needs a transfer price (CAD per unit)")
    precondition(
      priceSources[1].line(day: "Mar 2", base: "CAD")
        == "Mar 2 · Transfer VTI: needs a transfer price (USD per unit) and a USD/CAD exchange rate")
    let olderSecurity = try decoder.decode(
      TaxSecurity.self,
      from: Data(
        #"{"symbol":"SAP.DE","dispositions":1,"quantity":0,"proceeds":0,"acb":0,"denied":0,"net_gain":0,"missing_fx":1}"#
          .utf8))
    precondition(
      olderSecurity.missingRate == nil && olderSecurity.missingPrice == nil && olderSecurity.missing == .rate)
    // Only a missing rate says to go online; a missing transfer price says to record it.
    precondition(TaxMissingInput(rates: nil, prices: nil) == .rate && TaxMissingInput(rates: 2, prices: 0) == .rate)
    precondition(TaxMissingInput(rates: 0, prices: 1) == .price && TaxMissingInput(rates: 1, prices: 2) == .both)
    precondition(
      TaxMissingInput.rate.excluded(2)
        == "2 sales are missing an exchange rate, so they're left out of these totals. Recalculate when you're online.")
    precondition(
      TaxMissingInput.price.excluded(1)
        == "1 sale depends on a transfer with no unit price, so it's left out of these totals. Record the transfer's price to include it."
    )
    precondition(
      TaxMissingInput.both.excluded(3)
        == "3 sales are missing an exchange rate or a transfer price, so they're left out of these totals.")
    precondition(TaxMissingInput.both.title == "Missing an exchange rate and a transfer price")
    // The engine's own: sales left out for a transfer with no price, a EUR rate, and both; one counts.
    let missingTax = try decoder.decode(
      TaxPayload.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[22])))
    let missingYear = missingTax.years[0]
    precondition(missingYear.missingFx == 3 && missingYear.missingRate == 2 && missingYear.missingPrice == 2)
    precondition(missingYear.missing == .both)
    let lacking = Dictionary(uniqueKeysWithValues: missingYear.securities.map { ($0.symbol, $0.missing) })
    precondition(lacking == ["FICT.TO": .price, "FICTB.DE": .both, "SAP.DE": .rate, "XEQT.TO": .rate])
    let excluded = Dictionary(uniqueKeysWithValues: missingYear.rows.filter { !$0.complete }.map { ($0.symbol, $0) })
    precondition(excluded.count == 3 && excluded["FICT.TO"]?.missing == .price)
    precondition(excluded["FICTB.DE"]?.missing == .both && excluded["SAP.DE"]?.missing == .rate)
    precondition(missingYear.rows.filter(\.complete).allSatisfy { $0.missingSources?.isEmpty == true })
    let transfer = excluded["FICT.TO"]!.missingSources!
    precondition(
      transfer.count == 1 && transfer[0].type == "TRANSFER" && transfer[0].needsPrice && !transfer[0].needsRate)
    precondition(
      transfer[0].line(day: "Mar 5", base: "CAD")
        == "#\(transfer[0].transactionId!) · Mar 5 · Transfer FICT.TO: needs a transfer price (CAD per unit)")
    let neither = excluded["FICTB.DE"]!.missingSources!
    precondition(
      neither.count == 1
        && neither[0].line(day: "Mar 10", base: "CAD")
          == "#\(neither[0].transactionId!) · Mar 10 · Transfer FICTB.DE: needs a transfer price (EUR per unit) and a EUR/CAD exchange rate"
    )
    let euroBuy = excluded["SAP.DE"]!.missingSources!
    precondition(euroBuy.map(\.type) == ["BUY"] && euroBuy[0].needsRate && !euroBuy[0].needsPrice)
    // SAP.DE is foreign property with no EUR rate: flagged, never guessed. ZAG.TO is Canadian.
    let ledgerForeign = ledgerTax.foreignProperty!
    precondition(ledgerForeign.map(\.year) == [2025] && ledgerForeign[0].incomplete)
    let sap = ledgerForeign[0].holdings
    precondition(sap.map(\.symbol) == ["SAP.DE"] && sap[0].dispositions == 1 && sap[0].incomplete)
    // Before year end (`marketpulse tax plan`): selling the demo's 45 NVDA today would bring a gain.
    let demoPlan = demoTax.plan!
    precondition(demoTax.planUnavailable == false && demoPlan.base == "CAD" && demoPlan.year >= year)
    precondition(demoPlan.sales.map(\.label) == ["NVDA"] && demoPlan.sales[0].quantity == 45)
    precondition(demoPlan.sales[0].gain! > 0 && demoPlan.sales[0].denied == 0 && demoPlan.sales[0].clearDate == nil)
    precondition(ledgerTax.plan?.sales.isEmpty == true)  // nothing held in a taxable account
    precondition(demoPlan.realizedMissingRate == 0 && demoPlan.realizedMissingPrice == 0)
    // A fictional loss, part of it denied by a TFSA purchase five days ago, then a holding with no price.
    let planTax = try decoder.decode(
      TaxPayload.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[20])))
    let plan = planTax.plan!
    precondition(plan.sales.map(\.symbol) == ["XEQT.TO", "NOPRICE"] && plan.realizedNetGain == 0)
    precondition(plan.lastSaleDay >= plan.today && plan.buyBackDate > plan.today)
    let loss = plan.sales[0]
    precondition(loss.acb == 4000 && loss.value == 3482 && abs(loss.gain! + 518) < 0.005 && !loss.stale)
    precondition(abs(loss.denied - 129.5) < 0.005 && abs(loss.allowedGain! + 388.5) < 0.005)
    precondition(loss.clearDate! > plan.today && loss.label == "XEQT.TO")
    let noPrice = plan.sales[1]
    precondition(noPrice.acb == 30 && noPrice.value == nil && noPrice.gain == nil && noPrice.allowedGain == nil)
    // An older engine sends no plan, and a plan that failed is null: the rest of the report still decodes.
    let noPlan = #"{"version":2,"demo":false,"base_currency":"CAD","inclusion_rate":0.5,"years":[],"issues":[]"#
    let olderTax = try decoder.decode(TaxPayload.self, from: Data((noPlan + #","room":[],"notes":[]}"#).utf8))
    precondition(olderTax.plan == nil && olderTax.planUnavailable == nil)
    let failedPlan = try decoder.decode(
      TaxPayload.self, from: Data((noPlan + #","room":[],"notes":[],"plan":null,"plan_unavailable":true}"#).utf8))
    precondition(failedPlan.plan == nil && failedPlan.planUnavailable == true)
    // Export CSV reports what the export itself found.
    let export = try decoder.decode(
      TaxExportResult.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[8])))
    precondition(export.exported == 2 && export.issues == ledgerTax.issues)  // the shown report is current
    precondition(export.message(year: 2025, file: "gains.csv") == "Saved 2 sales from 2025 to gains.csv")
    let withIssue = try decoder.decode(
      TaxExportResult.self,
      from: Data(#"{"exported":1,"issues":[{"date":"2024-07-02","message":"No price"}]}"#.utf8))
    precondition(
      withIssue.message(year: 2024, file: "g.csv")
        == "Saved 1 sale from 2024 to g.csv. 1 issue may leave sales out of it: \(shownDay("2024-07-02")) No price")
    precondition(
      withIssue.message(year: 2024, file: "g.csv", privacy: true)
        == "Saved 1 sale from 2024 to g.csv. 1 issue may leave sales out of it. Details are hidden in privacy mode."
    )

    let transactions = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
    for row in try decoder.decode([ValuedTransaction].self, from: transactions) {
      precondition(
        row.transaction.revisionArguments.count == 2 && row.transaction.revision?.count == 16,
        "Missing revision for \(row.transaction.type)")
      precondition(
        row.transaction.signedValue == row.expectedSignedValue,
        "Activity value differs for \(row.transaction.type)")
      precondition(
        (row.transaction.type == "TRANSFER") == (row.transaction.targetAccount == "RRSP"),
        "Transfer target differs for \(row.transaction.type)")
      // check_native_bridge.py records 1.35 on every type that converts, and no rate on the rest.
      let converts = ["BUY", "SELL", "DRIP", "DEPOSIT", "WITHDRAWAL", "ROC", "ACB_INCREASE", "TRANSFER"]
      let expectedFxRate: Double? = converts.contains(row.transaction.type) ? 1.35 : nil
      precondition(row.transaction.fxRate == expectedFxRate, "FX rate differs for \(row.transaction.type)")
      precondition(row.transaction.fxRateLabel == expectedFxRate.map { _ in "1.3500 CAD per USD" })
    }
    precondition(payload.activity.contains { $0.type == "BUY" && $0.signedValue < 0 })
    precondition(payload.activity.contains { $0.type == "DIVIDEND" && $0.signedValue > 0 })

    let preview = Data(
      #"{"added":2,"duplicates":1,"skipped":[[4,"Invalid date"]],"accounts_created":["TFSA"],"backup":null,"fingerprint":"abc"}"#
        .utf8)
    let result = try decoder.decode(ImportPreview.self, from: preview)
    precondition(result.added == 2 && result.duplicates == 1)
    precondition(result.skipped.first?.line == 4 && result.skipped.first?.reason == "Invalid date")
    precondition(result.accountsCreated == ["TFSA"] && result.backup == nil && result.fingerprint == "abc")
    precondition(result.profile == nil && result.issues == nil && result.duplicateRows == nil)  // an older engine
    // A real Questrade preview from the CLI, after the same file was imported once.
    let broker = try decoder.decode(
      ImportPreview.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[10])))
    precondition(broker.profile == "questrade" && broker.profileLabel == "Questrade")
    precondition(broker.added == 0 && broker.duplicates == 8 && broker.duplicateRows?.count == 8)
    let firstDuplicate = broker.duplicateRows?.first
    precondition(firstDuplicate?.line == 2 && firstDuplicate?.summary.contains("DEPOSIT") == true)
    let issues = broker.issues ?? []
    precondition(issues.map(\.line) == broker.skipped.map(\.line))
    precondition(issues.map(\.reason) == broker.skipped.map(\.reason))
    precondition(issues.first?.field == "amount" && issues.first?.value == "-22.00")
    let profileIds = try JSONDecoder().decode(
      [String].self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[11])))
    precondition(ImportProfile.all.map(\.id) == profileIds, "Import profiles differ from the engine's")
    precondition(CurrencyInput.normalize(" usd\n") == "USD" && CurrencyInput.isValid("USD"))
    precondition(!CurrencyInput.isValid("12$") && !CurrencyInput.isValid("CA") && !CurrencyInput.isValid("ÉUR"))
    precondition(Format.money(12345, "CAD", privacy: true) == Format.mask)
    precondition(Format.money(nil, "CAD", privacy: true) == "—")
    precondition(Format.pct(-1.25) == "-1.25%")
    let french = Locale(identifier: "fr_CA")
    let german = Locale(identifier: "de_DE")
    let english = Locale(identifier: "en_CA")
    precondition(NumberInput.parse("12,5", locale: french) == 12.5)
    precondition(NumberInput.parse("1.000", locale: german) == 1000)
    precondition(NumberInput.parse("12.5", locale: german) == 12.5)
    precondition(NumberInput.parse("1,000", locale: english) == 1000)
    precondition(NumberInput.parse("12,5", locale: english) == nil)
    precondition(NumberInput.parse("inf", locale: english) == nil)
    precondition(NumberInput.cli("12,5", locale: french) == "12.5")
    precondition(NumberInput.hint("12.50", locale: english) == nil)
    precondition(NumberInput.hint("1.000", locale: german)?.hasPrefix("Reads as") == true)
    precondition(NumberInput.hint("1234,50", locale: german) == nil)
    precondition(NumberInput.hint("1,000", locale: german)?.hasPrefix("Reads as") == true)
    precondition(NumberInput.hint("12,5", locale: english)?.hasPrefix("Enter a number") == true)
    // The edit form prefills stored numbers; they must read back unchanged, with no hint.
    for locale in [french, german, english] {
      for value in [
        0, 1234.5, 0.000125, 10, 33.333333, 0.123456789012, 1.0 / 3, 0.1 + 0.2, 1e-12, 0.000012345678901234568, 1e-21,
        123456789.123456789,
      ] {
        let text = NumberInput.editable(value, locale: locale)
        precondition(NumberInput.parse(text, locale: locale) == value, "\(text) in \(locale.identifier)")
      }
    }
    precondition(NumberInput.editable(1234.5, locale: french) == "1234,5")
    precondition(NumberInput.editable(10, locale: english) == "10")
    // Tax sale details and superficial-loss explanations must not turn fractional units into zero.
    precondition(NumberInput.editable(0.000125, locale: english) == "0.000125")
    precondition(NumberInput.editable(1.25e-9, locale: english) == "0.00000000125")
    precondition(NumberInput.editable(0.000125, locale: french) == "0,000125")
    for day in ["2024-01-02", "2024-03-10", "2024-11-03", "2025-12-31"] {
      precondition(LedgerDate.date(day).map(LedgerDate.string) == day, day)
    }
    let receipt = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
    let request = TransactionSaveRequest(
      arguments: ["deposit", "--note", "--a literal note", "--", "12.5"],
      id: "00000000-0000-0000-0000-000000000055")
    precondition(
      request.arguments == [
        "deposit", "--request-id", request.id, "--note", "--a literal note", "--", "12.5",
      ])
    let failed = NSError(domain: "Save confirmation failed", code: 1)
    var calls: [[String]] = []
    let recovered = await request.submit { args in
      calls.append(args)
      if args == request.statusArguments { return receipt }
      throw failed
    }
    precondition(recovered == .recovered)
    precondition(calls == [request.arguments, request.statusArguments])
    let notRecorded = await request.submit { args in
      if args == request.statusArguments { return Data(#"{"recorded":false,"transaction_id":null}"#.utf8) }
      throw failed
    }
    precondition(notRecorded == .notRecorded(failed.localizedDescription))
    let unknown = await request.submit { _ in throw failed }
    guard case .unknown(let warning) = unknown else { preconditionFailure("Unknown save unlocked the form") }
    precondition(warning.contains("Retry save"))
    let oversell = NSError(
      domain: "Fictional ledger", code: 1, userInfo: [NSLocalizedDescriptionKey: "only 12.3456 held"])
    let privateRejected = await request.submit { args in
      if args == request.statusArguments { return Data(#"{"recorded":false,"transaction_id":null}"#.utf8) }
      throw oversell
    }
    precondition(privateRejected == .notRecorded(oversell.localizedDescription))
    precondition(privateRejected.privateError == TransactionSaveResult.privateRejection)
    let privateUnknown = await request.submit { _ in throw oversell }
    guard case .unknown = privateUnknown, let privateWarning = privateUnknown.privateError else {
      preconditionFailure("Unknown private save unlocked the form")
    }
    precondition(privateWarning.contains("Retry save") && !privateWarning.contains("12.3456"))
    let malformed = await request.submit { args in
      if args == request.statusArguments { return Data(#"{"recorded":true,"transaction_id":null}"#.utf8) }
      throw failed
    }
    guard case .unknown = malformed else { preconditionFailure("Invalid receipt unlocked the form") }
    // Retrying an unknown outcome uses the original immutable ID and arguments.
    let retry = await request.submit { args in
      precondition(args == request.arguments)
      return Data()
    }
    precondition(retry == .recorded)

    // The transaction form: the commands tests/test_cli.py runs on a fictional ledger.
    let forms = try JSONDecoder().decode(
      FormCases.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[9])))
    let us = Locale(identifier: "en_US")
    precondition(forms.cases.count > 10)
    for form in forms.cases {
      let f = form.entry
      let entry = TransactionEntry(
        type: f["type"]!, account: f["account"] ?? "", target: f["target"] ?? "", date: f["date"] ?? "",
        symbol: f["symbol"] ?? "", quantity: f["quantity"] ?? "", price: f["price"] ?? "", amount: f["amount"] ?? "",
        fees: f["fees"] ?? "0", currency: f["currency"] ?? "", fxRate: f["fxRate"] ?? "", note: f["note"] ?? "",
        splitNew: f["splitNew"] ?? "2", splitOld: f["splitOld"] ?? "1", priceRequired: f["priceRequired"] == "true")
      precondition(entry.isValid(locale: us) == form.valid, "Form validity differs for \(f)")
      if let expected = form.arguments {
        let sent = entry.arguments(locale: us)
        precondition(sent == expected, "Form arguments differ: \(sent)")
      }
    }
    precondition(Set(forms.cases.map { $0.entry["type"]! }).isSuperset(of: ["DRIP", "TRANSFER", "SPLIT", "ROC"]))
    precondition(TransactionEntry.types.count == 11 && TransactionEntry.editableTypes.count == 8)
    // An edit sends the FX rate of a type that converts when one is typed or recorded: blank, or hidden
    // for CAD, removes a recorded one. With neither, the option is left out for older engines.
    var edited = TransactionEntry(
      type: "BUY", account: "2", date: "2024-01-02", symbol: "AAPL", quantity: "2", price: "150", fees: "0",
      currency: "usd", fxRate: "1.3612", recordedFxRate: 1.3612, recordedCurrency: "USD")
    let editHead = ["txn", "edit", "--account", "2", "--date", "2024-01-02"]
    let editTail = ["--symbol", "AAPL", "--quantity", "2.0", "--price", "150.0", "--fees", "0.0", "--", "7"]
    let usdEdit = edited.editArguments(id: 7, revision: [], locale: us)
    precondition(usdEdit == editHead + ["--currency", "USD", "--note", "", "--fx-rate", "1.3612"] + editTail)
    edited.currency = "CAD"
    let cadEdit = edited.editArguments(id: 7, revision: [], locale: us)
    precondition(cadEdit == editHead + ["--currency", "CAD", "--note", "", "--fx-rate", ""] + editTail)
    // The rate recorded for USD can't follow the entry to EUR (fx_rate_currency_changed).
    edited.currency = "EUR"
    let changed = EngineMessage.fxRateCurrencyChanged(from: "USD", to: "EUR")
    precondition(
      edited.problems(locale: us)[.fxRate] == changed && changed.hasPrefix("This entry has an exchange rate"))
    edited.fxRate = "1.47"
    precondition(edited.isValid(locale: us))
    var unrated = TransactionEntry(
      type: "BUY", account: "2", date: "2024-01-02", symbol: "AAPL", quantity: "2", price: "150", fees: "0",
      currency: "USD")
    precondition(!unrated.editArguments(id: 7, revision: [], locale: us).contains("--fx-rate"))
    unrated.fxRate = "1.35"
    let ratedEdit = unrated.editArguments(id: 7, revision: [], locale: us)
    precondition(ratedEdit == editHead + ["--currency", "USD", "--note", "", "--fx-rate", "1.35"] + editTail)
    let dividend = TransactionEntry(
      type: "DIVIDEND", account: "2", date: "2024-01-02", symbol: "AAPL", amount: "5", currency: "USD", fxRate: "1.35")
    precondition(!dividend.editArguments(id: 8, revision: [], locale: us).contains("--fx-rate"))
    // A transfer's edit sends only its price, the price's currency and the FX rate; blank stores no price.
    var moved = TransactionEntry(
      type: "TRANSFER", account: "2", target: "1", date: "2024-06-03", symbol: "XEQT.TO", quantity: "4", price: "33.5",
      currency: "cad", note: "In kind", priceRequired: true)
    let pricedEdit = moved.editArguments(id: 9, revision: ["--revision", "r"], locale: us)
    precondition(pricedEdit == ["txn", "edit", "--price", "33.5", "--currency", "CAD", "--revision", "r", "--", "9"])
    moved.price = " "
    precondition(!moved.isValid(locale: us))
    moved.priceRequired = false
    moved.currency = "USD"
    moved.fxRate = "1.36"
    precondition(moved.isValid(locale: us))
    let clearedEdit = moved.editArguments(id: 9, revision: [], locale: us)
    precondition(clearedEdit == ["txn", "edit", "--price", "0.0", "--currency", "USD", "--fx-rate", "1.36", "--", "9"])
    precondition(TransactionEntry.label("ROC") == "ROC" && TransactionEntry.label("TRANSFER") == "Transfer")

    // Linked listings: the demo has none, and a linked listing's tax settings are its pool's.
    precondition(payload.identicalProperty == [])
    let links = try decoder.decode([IdenticalLink].self, from: Data(#"[{"symbol":"FICT-U.TO","pool":"FICT.TO"}]"#.utf8))
    precondition(IdenticalLink.pool(of: "FICT-U.TO", in: links) == "FICT.TO")
    precondition(IdenticalLink.pool(of: "FICT.TO", in: links) == "FICT.TO")
    precondition(IdenticalLink.pool(of: "X", in: nil) == "X")

    // Assets and allocation: the demo's GIC and targets, and the forms' commands.
    let gic = payload.assets?.first { $0.symbol == "GIC-DEMO" }
    precondition(payload.assets?.count == 1 && gic?.fixedIncome == true && gic?.assetClass == "fixed_income")
    precondition(gic?.valuedOn == nil && gic?.shownRate == "4.1%" && gic?.compounding == "annual")
    precondition(payload.positions.contains { $0.symbol == "GIC-DEMO" && ($0.value ?? 0) > 8000 })
    precondition(payload.targets?.map(\.bucket) == ["equity", "etf", "fixed_income"])
    let rebalance = payload.rebalance ?? []
    precondition(Set(rebalance.map(\.bucket)) == ["equity", "etf", "fixed_income", "cash"])
    precondition(rebalance.allSatisfy { abs($0.drift - ($0.weight - $0.target)) < 1e-9 })
    let manual = try decoder.decode(
      DesktopAsset.self,
      from: Data(
        #"{"symbol":"COTTAGE","kind":"manual","name":"Cottage","asset_class":"real_estate","asset_class_label":"Real Estate","currency":"CAD","rate":0,"compounding":"annual","start_date":"","maturity_date":"","valued_on":"2024-06-01"}"#
          .utf8))
    precondition(manual.manual && manual.valuedOn == "2024-06-01")
    let classes = try JSONDecoder().decode(
      [[String]].self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[13])))
    precondition(AssetClassOption.all.map { [$0.key, $0.label] } == classes, "Asset classes differ from Python's")
    let assetForms = try JSONDecoder().decode(
      AssetFormCases.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[12])))
    precondition(assetForms.assets.count >= 9 && assetForms.targets.count >= 4)
    for form in assetForms.assets {
      let f = form.entry
      let entry = AssetEntry(
        kind: f["kind"]!, account: f["account"] ?? "", symbol: f["symbol"] ?? "", name: f["name"] ?? "",
        value: f["value"] ?? "", rate: f["rate"] ?? "", date: f["date"] ?? "", maturity: f["maturity"] ?? "",
        compounding: f["compounding"] ?? "annual", assetClass: f["assetClass"] ?? "real_estate",
        currency: f["currency"] ?? "")
      precondition(entry.isValid(locale: us) == form.valid, "Asset form validity differs for \(f)")
      if let expected = form.arguments {
        let sent = entry.arguments(locale: us)
        precondition(sent == expected, "Asset form arguments differ: \(sent)")
        let save = TransactionSaveRequest(arguments: sent, id: "R", commandWords: AssetEntry.commandWords)
        precondition(Array(save.arguments.prefix(4)) == [sent[0], sent[1], "--request-id", "R"])
      }
    }
    precondition(Set(assetForms.assets.map { $0.entry["kind"]! }) == Set(AssetEntry.kinds))
    for form in assetForms.targets {
      let entry = TargetsEntry(weights: form.weights)
      precondition(entry.isValid(locale: us) == form.valid, "Targets validity differs for \(form.weights)")
      if let expected = form.arguments {
        precondition(
          entry.arguments(locale: us) == expected, "Targets arguments differ: \(entry.arguments(locale: us))")
      }
    }
    // Other commands keep the request ID right after the command, as before.
    precondition(
      TransactionSaveRequest(arguments: ["deposit", "--", "1"], id: "R").arguments == [
        "deposit", "--request-id", "R", "--", "1",
      ])
    // Engine messages by code (issue #46): in English they read exactly as the engine's text.
    let enUS = Locale(identifier: "en_US")
    precondition(payload.warningItems?.isEmpty == true)
    let olderEngine = try decoder.decode(
      TaxIssue.self, from: Data(#"{"date":"2025-01-02","message":"Something new"}"#.utf8))
    precondition(olderEngine.transactionId == nil)
    precondition(olderEngine.code == nil && olderEngine.localizedMessage == "Something new")
    let unknownCode = try decoder.decode(
      DesktopWarning.self, from: Data(#"{"code":"from_the_future","args":{"x":1},"text":"Later"}"#.utf8))
    precondition(unknownCode.localized(locale: enUS) == "Later")
    let coded = try decoder.decode(
      DesktopPayload.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[14])))
    let items = coded.warningItems ?? []
    let saved = try decoder.decode(
      DesktopPayload.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[23])))
    precondition(payload.cached == false && coded.cached == false && saved.cached == true && !saved.demo)
    precondition(saved.ledgerRevision == coded.ledgerRevision && saved.activity.map(\.id) == coded.activity.map(\.id))
    precondition(coded.room.count == 1 && coded.room[0].accountType == "TFSA" && coded.room[0].remaining == nil)
    precondition(coded.room[0].missingFx?.first?.currency == "EUR")
    precondition(coded.room[0].missingTransferValues == 1)
    // Editing a transfer keeps its destination, which the engine's row gives (`target_account_id`).
    let codedCash = coded.accounts.first { $0.name == "Fictional Cash" }?.id
    let codedTfsa = coded.accounts.first { $0.name == "Fictional TFSA" }?.id
    for snapshot in [coded, saved] {
      let closed = snapshot.accounts.first { $0.id == codedCash }?.closedCurrencies
      precondition(closed == ["XEQT.TO": "CAD", "VCN.TO": "CAD"])
      precondition(snapshot.accounts.first { $0.id == codedTfsa }?.closedCurrencies == ["AAPL": "CAD"])
      precondition(snapshot.activity.first { $0.type == "BUY" && $0.symbol == "AAPL" }?.nextBookCurrency == "")
    }
    let codedTransfers = coded.activity.filter { $0.type == "TRANSFER" }
    precondition(codedCash != nil && codedTfsa != nil && codedTransfers.count == 3)
    precondition(
      codedTransfers.allSatisfy { $0.targetAccountId == ($0.accountId == codedCash ? codedTfsa : codedCash) })
    precondition(items.map(\.text) == coded.warnings && items.allSatisfy { !$0.code.isEmpty })
    let expectedCodes: Set = [
      "sell_exceeds_held", "split_nothing_held", "transfer_nothing_held", "transfer_exceeds_held",
      "excluded_unpriced", "excluded_unconverted_cash", "excluded_archived_holding", "excluded_archived_cash",
      "archived_account_value",
    ]
    precondition(Set(items.map(\.code)) == expectedCodes, "Warning codes: \(items.map(\.code))")
    // The engine's text as the app words it: its days as everywhere else, and "exchange rate" for "FX rate".
    func shown(_ text: String) -> String {
      text.replacing(#/\d{4}-\d{2}-\d{2}/#) { shownDay(String($0.output), locale: enUS) }
        .replacing(#/^FX rate/#, with: "Exchange rate").replacing("n FX rate", with: "n exchange rate")
    }
    let worded = coded.localizedWarnings(locale: enUS)
    for (got, want) in zip(worded, coded.warnings.map(shown)) { precondition(got == want, "\(got) != \(want)") }
    precondition(worded.contains("Jan 3, 2025: Sell of 2,000.0000 XEQT.TO exceeds 1,234.5000 held"))
    precondition(
      coded.localizedWarnings(locale: Locale(identifier: "fr_CA")).contains {
        $0.contains("2\u{202F}000,0000") || $0.contains("2\u{A0}000,0000")
      }, "Quantities use the locale's format")
    let codedTax = try decoder.decode(
      TaxPayload.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[15])))
    precondition(
      Set(codedTax.issues.compactMap(\.code)) == [
        "transfer_to_registered_unpriced", "transfer_from_registered_unpriced",
      ])
    for issue in codedTax.issues {
      let source = codedTransfers.first { $0.id == issue.transactionId }
      precondition(source != nil && source?.date == issue.date && source?.symbol == issue.args?["symbol"]?.text)
    }
    precondition(codedTax.issues.allSatisfy { $0.localizedMessage(locale: enUS) == $0.message })
    precondition(codedTax.localizedNotes == codedTax.notes)
    let withCodedIssue = TaxExportResult(exported: 1, issues: [codedTax.issues[0]])
    precondition(
      withCodedIssue.message(year: 2025, file: "g.csv", locale: enUS)
        == "Saved 1 sale from 2025 to g.csv. 1 issue may leave sales out of it: \(shownDay(codedTax.issues[0].date, locale: enUS)) \(codedTax.issues[0].message)"
    )
    let badRows = try decoder.decode(
      ImportPreview.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[16])))
    let rowIssues = badRows.issues ?? []
    precondition(rowIssues.count == 15, "Expected 15 skipped rows, got \(rowIssues.map(\.reason))")
    let fxCodes: Set = ["fx_rate_not_positive", "fx_rate_unused", "fx_rate_cad_entry"]
    precondition(Set(rowIssues.compactMap(\.code)).isSuperset(of: fxCodes))
    precondition(
      rowIssues.contains { $0.code == "sell_exceeds_held" } && rowIssues.contains { $0.code == "breaks_later_entry" })
    precondition(
      rowIssues.allSatisfy { $0.code?.isEmpty == false },
      "Uncoded: \(rowIssues.filter { $0.code?.isEmpty != false }.map(\.reason))")
    for issue in rowIssues + issues {
      let (got, want) = (issue.localizedReason(locale: enUS), shown(issue.reason))
      precondition(got == want, "\(got) != \(want)")
    }
    precondition(issues.contains { $0.code == "not_imported" } && issues.contains { $0.code == "negative_amount" })
    precondition(broker.localizedProfileLabel == "Questrade" && ImportProfile.all.map(\.label).last == "Generic CSV")
    let labels = try JSONDecoder().decode(
      [String: String].self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[17])))
    precondition(BackupInfo.reasonLabels == labels, "Backup reason labels differ from desktop.BACKUP_REASON_LABELS")
    let alerts = try decoder.decode(
      [DesktopAlert].self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[18])))
    precondition(
      alerts.map(\.words) == [
        "XEQT.TO at or above 1,234.50", "XEQT.TO at or below 30.00",
        "AAPL up 2.5% or more in a day", "AAPL down 5% or more in a day",
      ])
    precondition(AssetClassOption.all.map(\.localizedLabel) == AssetClassOption.all.map(\.label))
    precondition(TransactionEntry.title("BUY") == "Buy" && TransactionEntry.title("ROC") == "Return of capital")
    precondition(DesktopAccount.typeLabel("NONREG") == "Non-registered" && DesktopAccount.typeLabel("TFSA") == "TFSA")
    precondition(BackupInfo.reasonLabels["pre-v"] == "Before an upgrade")
    // Verify Backups (#266): the real `desktop verify-backups` on a good backup and a bad one.
    let verification = try decoder.decode(
      BackupVerification.self, from: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[21])))
    precondition(verification.version == 1 && !verification.ok && verification.backups.count == 2)
    precondition(verification.failures == 1 && verification.summary == "1 of 2 backups can't be restored.")
    precondition(!verification.backups[0].ok && verification.backups[0].error?.isEmpty == false)
    precondition(verification.backups[1].ok && verification.backups[1].error == nil)
    precondition(verification.backups[1].backup.reasonLabel == "Daily backup")
    precondition(BridgeDate.parse(verification.checkedAt) != nil)
    let noBackups = try decoder.decode(
      BackupVerification.self,
      from: Data(
        #"{"version":1,"checked_at":"2026-03-01T04:00:00","backup_dir":"/tmp/backups","ok":true,"backups":[]}"#.utf8))
    precondition(noBackups.ok && noBackups.summary == "There are no backups to verify yet.")
    try checkModels(demo: data, full: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[24])))
    // The entries left out for an app that holds them, and the reports loaded on demand.
    try checkUnchanged(
      saved: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[23])),
      unchanged: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[25])))
    try checkPerformance(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[26])))
    try checkPlan(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[27])))

    print(
      "Native bridge checks passed: real Python demo, storage and backups, restore preview, archived accounts, room, tax report and year-end plan, settings, quote providers, activity values, import result, broker import preview and profiles, privacy formatting, number entry, editable numbers and dates, transaction save recovery, transaction form commands, assets, allocation targets and rebalancing, asset and targets form commands, engine messages by code, automation history, backup verification, excluded sales' missing inputs, which field redraws what, kept entries, activity search, performance and investment reports, attention, derived figures, typed entries, the value line, command palette"
    )
  }
}

private struct ValuedTransaction: Decodable {
  let transaction: DesktopTransaction
  let expectedSignedValue: Double
}

private struct AssetFormCases: Decodable {
  struct Asset: Decodable {
    let entry: [String: String]
    let valid: Bool
    let arguments: [String]?
  }
  struct Targets: Decodable {
    let weights: [String: String]
    let valid: Bool
    let arguments: [String]?
  }
  let assets: [Asset]
  let targets: [Targets]
}

private struct FormCases: Decodable {
  struct Case: Decodable {
    let entry: [String: String]
    let valid: Bool
    let arguments: [String]?
  }
  let cases: [Case]
}
