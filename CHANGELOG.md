# Changelog

All notable changes to MarketPulse are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

The Mac app has a new design and opens on your portfolio at once, without waiting for the network. It
gains a **Performance** workspace, a field that finds anything (⌘K), details beside every holding,
account and transaction, and a planner that says where new money should go. The app, the terminal and
the command line all do much less work.

### Added

- A new design for the Mac app, like a well-kept ledger: ruled lines instead of cards, figures in
  columns under their headers, and totals ruled off. The sidebar puts your portfolio first and its
  records under it, says when prices were updated and when the portfolio was backed up, counts
  triggered alerts, and marks Automation when a run failed or prices came from the offline cache.
- **Overview** in the Mac app puts your net worth on its own line, drawn from edge to edge. Point at a day,
  or move to it with the arrow keys, and the figure becomes that day's, with its change and what you
  recorded. The change over a range says how much of it is money you added or took out. Under it: what
  needs your attention, how each account did, what moved your portfolio today, and your asset classes
  beside their targets.
- **Performance**, a new workspace in the Mac app: your gain in dollars, with your net worth drawn over
  the money you put in, and a statement of how that money, your gains, your income and your fees add up to
  what you have. Then your money-weighted and time-weighted returns, your largest drop, your volatility and
  the return of every month, each explained in a line. A figure that can't be worked out says why.
  After a total loss, Performance shows the date and leaves the time-weighted return blank.
  If an archived account has deposits but doesn't track cash, Performance explains why the return
  is unavailable even when Activity is empty.
  When you change currencies, Performance and the investment planner hide old amounts until the new
  figures arrive.
- **Holdings** in the Mac app adds up to your net worth: each account with its cash and its total, today's
  change in dollars as well as percent, and each holding's share. Sort it by any column, narrow it to an
  account, an asset class or a search, or list a symbol you hold in several accounts once. Select a holding for
  everything about it: where today's price stands in the year's range and against your average cost, its
  income and yield on cost, the gain on past sales, each account's part, its latest entries and its alerts.
- **Allocation** in the Mac app says how far you are from your targets, in one figure, two bars and a
  table that adds up. **Put new money to work** shows how to divide an amount over your asset classes to get
  closest to your targets without selling, or does the same for cash you already have. It only suggests:
  nothing is recorded or traded. In the terminal, it's `marketpulse allocation --invest AMOUNT`, with
  `--from-cash` for cash you hold.
- **Activity** in the Mac app reads like a statement, a line for each entry with its quantity, note and exchange
  rate. Filter it by type and date, sort it by its headers, and it adds up the money in and out of what's
  listed. Select an entry to see everything recorded about it, and **Duplicate…** it to record the same again
  today. **Edit…** also corrects a transfer's market price, its currency and its exchange rate, which needed
  `marketpulse txn edit ID --price PRICE` ([#288](https://github.com/BrendanH18/Marketpulse/issues/288)).
- **Accounts** in the Mac app is one table that adds up to your net worth, over the contribution room you've used
  and have left. Select an account for its cash, its room, its largest holdings and its latest entries.
- **Watchlist** in the Mac app shows how many of each symbol you own and how far its price is from your alert.
  Drag symbols into the order you like, and undo removing one. A symbol is listed as soon as you add it, also
  one no price was found for, so a mistyped one can be removed. Alerts can be edited and paused.
- **Income** in the Mac app says what each holding paid you, over the last 12 months and in all, and its
  yield on cost. Click a month or a holding to see more.
- Find anything in the Mac app with ⌘K, or **Search** in the toolbar: a workspace, a holding, an account, an
  alert or a transaction, and everything the menus do. Type an entry, such as `buy 10 xeqt 35.10` or
  `dépôt 500 celi`, and the form opens with it filled in; nothing is saved until you save it.
- Record a transaction from anywhere in the Mac app with ⌘N, also with its window closed, in fewer steps. The
  form shows only what each type needs, with the account you're likely to want already chosen. It suggests
  symbols you hold, watch or have traded, offers the latest price and how many you hold, and says what will
  be saved and what it comes to. **Save and add another** (⇧⌘Return) keeps it open for the next one.
- For scripts, `marketpulse desktop performance` prints your returns, where the portfolio's value came from and
  returns by month and year as JSON, and `desktop invest` the `--invest` plan. `desktop snapshot --cached`
  prints the portfolio from saved prices without going online, `--known-revision REVISION` leaves out
  activity a program already has, and the snapshot gains what each security has earned and what needs
  attention. See [integrations](docs/usage.md#integrations).

### Changed

- Simpler menus in the Mac app. The sidebar is just the workspaces, and ⌘1 to ⌘9 follow its new order; import,
  export, back up, the terminal and Settings moved to a **…** menu in the toolbar. **View** has what changes how
  the window looks: the sidebar, the details, hidden amounts and Refresh.
- The menu bar popover is laid out like the window: net worth and its last 30 days, where pointing at a day
  shows its value; each account's change today and value, with their total; and the three holdings that moved
  your portfolio most, in dollars. It lists an alert only once it has triggered, and of your watchlist
  only what you don't own. Its **…** menu has the terminal, Settings and Quit. It keeps your terminal
  theme's colours, made readable where they were too faint.
- The Mac app's window can be made narrower, down to 800 points wide (from 980): sections, tables and filters
  rearrange instead of clipping. In a narrow window the details open over the table.
- The Mac app's forms share one layout. They open with the cursor in the first field you need, and Save says
  what's missing beside its field instead of being greyed out.
- Import in the Mac app previews the file as soon as you choose it, and starts with the numbers: what's new,
  what you already have and which lines can't be read, with the reason for each.
- Tax in the Mac app is laid out as a statement that adds up, from proceeds to the taxable capital gain. Sales by
  security, the year-end plan, T1135 and contribution room each start with their answer. When a sale is left
  out, it says whether an exchange rate, a transfer's market price or both are missing, and lists the
  transactions to correct, with **Edit…** for those the app can edit.
- Automation in the Mac app says how things stand in words, such as "Prices are current", with what went wrong
  first and what to do about it. Runs and backups are tables, and **Verify backups** puts each result
  beside its backup.
- Privacy mode in the Mac app follows one rule in every workspace, tooltip and menu, and in what VoiceOver
  reads: amounts, quantities, costs, contribution room and shares of net worth are hidden; market prices,
  returns and percentage changes stay. See [Privacy mode](docs/desktop.md#privacy-mode).
- Dates in the Mac app read "Dec 11", with the year only when it isn't this one, and it says "exchange rate"
  everywhere instead of "FX rate".
- Confirmations in the Mac app, such as "Transaction recorded", close by themselves after a few seconds; errors
  stay until you close them. VoiceOver reads out both, and what a form is missing when you save it.
- The Mac app refreshes shortly after the Mac wakes. When a command takes too long, it says so, and after a save
  that timed out it reloads the ledger and asks you to check whether the change was saved. It also says why
  a terminal couldn't be opened or a privacy change couldn't be saved.
- The demo portfolio's history now follows its transactions and prices.

### Faster

- The Mac app no longer waits for the network. It opens on your portfolio with the prices it already has and
  refreshes them in the background, a form closes as soon as its entry is saved, and amounts hide the moment
  you ask. A refresh that finds nothing new redraws no chart or table, and Activity's search keeps up with your
  typing in a ledger of thousands of entries.
- With 5,000 transactions, a save in the Mac app takes about half as long, showing the portfolio about a third
  less and opening Tax about a quarter less ([measurements](docs/performance.md)).
- The terminal app opens on your saved ledger and prices straight away, then refreshes in the background.
  Filtering, refreshing and saving no longer rebuild the whole activity list, and a refresh keeps your
  scroll position, selected holding and open chart.
- Commands start with less work, and long tables such as `activity --all` and `realized` take far less work to
  print. Their output is unchanged.
- The tax report, the year-end plan and CSV imports do much less work on long ledgers, above all ones with
  many losses.
- Refreshes make one quote request for holdings, exchange rates, the watchlist and alerts together, instead of up
  to four in turn. A refresh during an outage gives up sooner and shows the saved prices.

### Fixed

- The Mac app no longer stops responding after repeated attempts to run a missing `marketpulse`, or when a
  background process kept a command's output open. Leaving the demo during a refresh no longer shows a
  loading error or ignores **Import a CSV**.
- The Mac app's net worth chart includes an entry dated today as soon as it's saved. Offline, today's value stayed
  the one from before it.
- A holding worth what it cost no longer shows a gain of "-$0.00" in red in the Mac app.
- In an account or a portfolio in debt, the Mac app no longer gives a gain today a negative percentage, as in
  "▲ -2.83%". There's no percentage to give, so the menu bar shows a dash.
- The Mac app shows small quantities and prices with at least four digits: 0.00004 of a coin no longer reads as 0,
  nor a price of 0.0000183 as 0.0000.
- VoiceOver no longer reads money you added as growth when it sums up the net worth chart in the Mac app. It says
  how much was added, as the screen does.
- The Mac app names cost base increases "Cost base increase" instead of "Acb_Increase", and its forms no longer say
  how a decimal such as "21,55" is read where decimals follow a comma, as in French.
- The Mac app's transaction form saves an entry in the currency it shows. A purchase or sale of something the
  account already holds goes in the currency it's held in; left blank, it could be saved in another one and counted in
  the holding's cost base without being converted. The form warns when you choose a different currency, also for
  something you've sold all of, and when a transfer goes to an account that has the symbol in another one.
  When you buy again, the form uses the original currency even offline, after several transfers or
  after archiving the account you bought in.
- Price alerts in the Mac app show the listing's price and currency even when you hold the shares in
  another currency. **Duplicate…** keeps a zero price on a buy, sale or reinvestment. **Show in Holdings**
  from an account clears the previous search and asset class.
- When the Mac app can't save something, the reason no longer starts with "Error:". Selling more than the account holds
  and a duplicate account name are explained in French too, and importing one transaction says "Imported 1 entry".
  The menu bar popover says why prices are missing in the app's words, no longer the engine's.
- In French, the Mac app's settings and welcome say plainly that totals are converted to the currency chosen there;
  they could be read as each account's own.
- In privacy mode, the Mac app's contribution room form no longer shows the room you entered. The desktop JSON no
  longer names an archived account that a transfer went to.
- `marketpulse tax --incomplete` now points to the transaction missing an exchange rate or transfer price and
  shows how to correct it. Privacy mode hides the source transactions and the details of accompanying tax
  warnings. The accountant CSV identifies which input is missing, including when both are missing, and
  `desktop tax` and `tax --json` rows gain `missing_rate`, `missing_price` and `missing_sources`, with counts of
  each per year and security.
- The CLI and terminal app now show how many sales and other dispositions each year excludes from capital gains.
  Missing exchange rates or transfer prices leave dashes in place of uncertain amounts, including yearly
  totals when no rows are complete. `tax --superficial` skips unconfirmed losses. The terminal reports also
  hide archived account names and mask quantities in privacy mode.
- Tax reports can use saved exchange rates written as numeric text without crashing.
- MarketPulse now skips the first net-worth snapshot if it lacks an exchange rate needed to
  total contributions. This also applies after a change of base currency. Previously, the incomplete
  total carried forward to later days ([#295](https://github.com/BrendanH18/Marketpulse/issues/295)).
- An entry saved while the portfolio was refreshing could briefly count as a gain or loss in returns, and one
  saved while the tax report was loading could appear in the year-end plan but not in the rest of the report.
- A price that arrives as zero, negative or unreadable is never used; the last saved price is shown as stale
  instead. A stale watchlist quote no longer masks a fresh holding price when the terminal app or
  `marketpulse status` checks alerts.
- The terminal app's forms: changing the symbol and saving quickly could record the previous symbol's price and
  currency. Pressing Save twice no longer repeats a write, closes the screen underneath or crashes the app, and
  repeating Ctrl+S as the form closes no longer saves the watchlist's sort order by accident. An entry that
  can't be saved comes back in its form, a price of zero is kept when you retry, edit or duplicate a trade, and an
  entry in an archived account can be edited.
- The terminal app checks alerts on holdings and the watchlist before looking up symbols used only in alerts, and
  announces fired alerts even when another refresh has started. A locked database or an unexpected response no
  longer closes it, quitting no longer waits for a dead network, and closing it no longer risks a crash when an
  automatic refresh starts or a price highlight expires.
- CSV preview and import now reject quoted fields that reach the end of the file without a closing quote. Errors
  point to the affected record. Remove any spaces or text after a closing quote and double quotes within quoted
  fields.
- A damaged, busy or newer ledger, a full disk or an unusable folder gives one clear error instead of a
  traceback, and a damaged ledger comes with the steps to
  [recover it](docs/data.md#recover-a-damaged-ledger). Automatic backups, verification and restore now check for
  transactions with missing accounts before an older backup can be pruned or the ledger replaced.
- A full disk or a busy ledger no longer stops a refresh: the portfolio is shown, with a warning that today's
  snapshot wasn't saved. While another program keeps the ledger locked, a refresh waits for it once instead of
  before every write.
- Opening MarketPulse no longer waits for another window that is saving, and two windows upgrading a ledger at once
  can no longer leave it unopenable.
- Changing a setting no longer undoes settings saved in another window, and an unreadable settings file is kept
  as `config.toml.invalid`. A setting changed in the terminal app applies even when the file can't be
  written, with a warning, so privacy mode always hides the amounts. `marketpulse tui --theme` and `--refresh` no
  longer become permanent when another setting is saved, and an unreadable Omarchy theme file no longer stops
  commands from running.

## [3.2.0] - 2026-12-11

MarketPulse 3.2.0 helps your tax and contribution-room figures reconcile with
your broker's slips. Record the exchange rate your broker charged, non-cash
increases to a holding's cost base, and identical property listed under two
symbols. Plan tax-loss sales before year end. Foreign-currency and in-kind
contributions now count correctly toward TFSA and FHSA room, and 2027 TFSA room
uses the $7,500 limit. This release also previews backup restores before
replacing your ledger, checks managed backups in bulk, keeps a history of
automation runs, adds a T1135 foreign-property estimate, and keeps local files
and CSV exports private.

### Added

- Choose whether a holding counts toward the T1135 estimate in the Mac app: in **Holdings**, **Foreign property (T1135)…** sets it to decide by listing, count or not count, like `marketpulse asset foreign`, in English and French. For a listing linked with `tax link`, the setting is saved on its pool symbol, which is the one Tax reads; the desktop snapshot gains an optional `identical_property` list for this.
- See the latest automation runs in the Mac app's **Automation › Recent runs**: when each ran, whether an app refresh or `marketpulse automation run` started it, whether it succeeded, whether it took a backup, the alerts it sent and any errors, with totals over the kept runs. **Verify backups** checks that every backup could be restored, without changing the ledger or the backups, and shows the result for each. Both read in English and French. The snapshot gains an optional `automation_history` field, automation reports gain `trigger` and `backup_taken`, and `marketpulse desktop verify-backups` prints the check as JSON.
- See which holdings you could sell at a loss before year end, how much of each loss you couldn't claim, and the last day to sell, with [`marketpulse tax plan`](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/usage.md#plan-sales-before-year-end) or the terminal app's Tax workspace.
- See the year-end tax-loss plan in the Mac app's Tax workspace: under **Before year end**, what selling each taxable holding today would do, largest loss first, with any denied loss and the day you could claim all of it, the last day to sell and the first day to buy back, in English and French. `desktop tax` adds an optional `plan`; if it can't be built, the rest of the report still loads.
- `buy`, `drip` and the terminal app warn when a purchase may cancel a tax loss from the last 30 days.
- The tax report flags sales made too late in December to settle that year.
- Review saved manual valuations, open holdings' cached quote coverage, and the availability and history of saved asset-class breakdowns with [five offline reports](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-valuation-audit-reports.md) and 15 named filter presets.
- Preview skipped snapshot dates and see the missing historical prices and exchange rates with `marketpulse backfill --dry-run --explain`.
- Audit T1135 foreign-property classification, identical-property ACB pools, annual cost-base adjustments (`ROC` and `ACB_INCREASE`), stock split history and registered-account contribution flows with [five new offline reports](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-tax-audit-reports.md) (197 shared operations and 15 presets, for 1,000 new offline reporting capabilities).
- Audit recorded broker FX rates, monthly trade fees, gaps between postings, annual activity by symbol and two-way transfers with [five new offline reports](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-trade-history-reports.md).
- Find likely duplicate transactions, see how each saved symbol is used, check which months each holding paid income, list holding periods from opening to closing, and compare each saved snapshot with the previous one with `report` and `summarize`. The five datasets support 197 shared operations and 15 named filter presets, for [1,000 new offline reporting capabilities](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-ledger-history-reports.md).
- Count in-kind share contributions to TFSAs and FHSAs at their recorded market value in room estimates. The estimate identifies transfers that still need a price.
- See which cash flows affect contribution room, including their original currencies, CAD amounts and any missing rates, with `marketpulse tax --room --details`.
- See the estimated T1135 filing status and peak recorded cost in CAD in the Mac Tax workspace, including years with foreign property and no taxable sales.
- Audit saved transaction currencies, transfer routes, quote coverage for watched symbols and alerts, and monthly snapshot gaps with `report` and `summarize`. The five datasets support 197 shared operations and 15 named filter presets, for [1,000 new offline reporting capabilities](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-offline-audit-reports.md).
- Record non-cash increases to a holding's adjusted cost base with `marketpulse acb-increase` or **Increase cost base** in the terminal app. The adjustment affects later gains without adding cash or shares. Existing ledgers get an automatic pre-upgrade backup before moving to schema version 4.
- Verify release downloads against the MarketPulse release workflow and expected tag using GitHub CLI artifact attestations.
- Pool identical property listed under two symbols, such as a fund's CAD and USD lines, into one adjusted cost base with `marketpulse tax link SYMBOL POOL` (`tax links` and `tax unlink` manage the links). Sales use the combined cost, a purchase of either line can make a loss on the other superficial, and the T1135 estimate shows the pool once. `asset foreign` on a linked listing sets its pool's T1135 setting, and its JSON receipt gains `pool`. Existing ledgers get an automatic pre-upgrade backup before moving to schema version 5.
- Record the CAD exchange rate your broker charged on a foreign-currency trade, deposit, withdrawal, DRIP, return of capital, cost-base increase or transfer with `--fx-rate` (and `txn edit --fx-rate`), the **FX rate** field in the terminal app's transaction form, or an optional `fx_rate_to_cad` CSV column on import and export. The T1135 cost and contribution room then convert that entry at the recorded rate instead of the looked-up one, as do capital gains and in-kind transfers when the base currency is CAD, so they reconcile with broker slips, and it no longer counts as missing a rate. Desktop activity rows carry `fx_rate`. Existing ledgers get an automatic pre-upgrade backup before moving to schema version 6.
- See the FX rate your broker charged in the Mac app's Activity, and record, change or remove it with the transaction form's **FX rate to CAD** field on a foreign-currency buy, sell, DRIP, deposit, withdrawal, transfer or return of capital. The form explains, in English or French, a rate that isn't positive, one with no currency to convert, and an edit that moves a recorded rate to another currency; skipped CSV rows with an unusable `fx_rate_to_cad` now read in French too.
- Five offline datasets cover automation history, monthly activity, account
  symbols, broker transaction codes and transaction CSV columns. All 197 shared
  report operations and 15 named filter presets provide
  [1,000 new reporting capabilities](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-offline-reporting-1000.md).

- Holdings and Activity on Mac keep independent searches, offer a clear-filters action when
  nothing matches, and support ⌘F. Activity also accepts account names and dates.

- `backup restore --dry-run` compares account counts, transaction counts and latest transaction dates
  before replacing the ledger ([#171](https://github.com/BrendanH18/Marketpulse/issues/171)).
- The Mac app validates backups and compares them with your current ledger before asking you
  to confirm a restore ([#173](https://github.com/BrendanH18/Marketpulse/issues/173)).
- `backup verify --all` checks every managed backup newest first and reports any failures
  ([#176](https://github.com/BrendanH18/Marketpulse/issues/176)).
- Automation keeps a history of its newest 50 runs (schema version 2): `automation history
  [--failures] [--limit N] [--json]` lists them newest first, and `doctor` warns when a run in the
  last 24 hours failed ([#180](https://github.com/BrendanH18/Marketpulse/issues/180)).
- `marketpulse tax foreign-property [--year] [--json]` estimates the cost of specified
  foreign property in non-registered accounts and flags years when form T1135 may be
  required, with the simplified or detailed method. The terminal app's tax view shows the
  status and `desktop tax` carries it as `foreign_property`. `asset foreign SYMBOL yes|no|auto`
  corrects the listing-based rule; the setting is stored on the asset (schema version 3)
  ([#179](https://github.com/BrendanH18/Marketpulse/issues/179)).
- One hundred more CLI and terminal app improvements
  ([inventory](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-tui-more-hundred-improvements.md)):
  - 80 opt-in CLI additions across `buy`, `sell`, `transfer`, `dividend`, `withdraw`,
    `split`, `realized`, `payouts`, `holdings`, `status`, `summary`, `perf`, `income`,
    `quote`, `chart`, `compare`, `search`, `activity`, `txn check`, `automation run`,
    `automation history` and `tax foreign-property`, including `buy SYMBOL max`,
    percentage sells, fee and withholding helpers, grouped realized gains, return
    correlations, automation run filters and summaries, and T1135 headroom.
  - 20 terminal app additions including row details (`P`), watchlist toggle (`W`),
    account focus (`;`), go to row or date (`:`), activity date windows (`%`), chart
    high/low (`^`/`_`), group jumps (`(`/`)`), table find (`ctrl+f`/`ctrl+g`), pane and
    JSON copies (`ctrl+t`/`"`), paused auto-refresh (`ctrl+r`), per-symbol alerts (`&`),
    ledger issue jumps (`ctrl+e`), previous chart (`'`), saved watchlist sort (`ctrl+s`),
    new command palette entries and today's change in the holdings footer.
- One hundred CLI and terminal app workflow improvements
  ([inventory](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/cli-tui-hundred-improvements.md)):
  - 80 opt-in CLI additions across `tax`, `allocation`, `targets`, `doctor`,
    `provider`, `commands`, `theme`, `config`, `accounts`, `watch`, `alerts`,
    `positions`, `cash`, `snapshots`, `asset`, `import`, `export` and `backup`.
  - 20 terminal app additions including sort reset (`0`), half-page jumps
    (`ctrl+d`/`ctrl+u`), CSV/Markdown/summary clipboard copy (`#`/`X`/`Q`),
    context filter modes (`M`), activity account filter (`@`), archived account
    toggle (`I`), jump to holding (`S`), movers metric cycler (`m`), tax/income
    year steppers (`-`/`+`), bulk alert controls (`U`), local backup and auto
    theme restore.

### Fixed

- CSV exports from `export`, `tax --csv`, `tax foreign-property --csv`, `desktop tax-csv` and the terminal app are now created owner read/write only (0600); overwritten files are tightened to 0600, and exports refuse to write through a symlink or into a named pipe or other non-regular file.
- CSV and TSV exports and the terminal app's table copies prefix text cells starting with `=`, `+`, `-`, `@`, tab, CR or LF with `'` so spreadsheets don't run them as formulas; importing a MarketPulse export strips that prefix, so the ledger round-trips.
- The Mac app says "1 unit" rather than "1 units" ("1 unité" in French) for a single share in Tax and for an unpriced transfer in Activity.
- `marketpulse backup verify` and `doctor --verify-backup` no longer leave empty `-wal` and `-shm` files beside the backups they check: the check now reads a temporary copy of each file.
- Each share bought within 30 days of a loss sale now counts as a replacement for only one sale. When several loss sales share a purchase, from different accounts or on different days, the earlier sales are matched first instead of each sale counting the whole purchase, so less of the loss is denied.
- Contribution room uses the 2027 TFSA limit of $7,500.
- Snapshot backfill skips dates when a tracked cash balance is missing an exchange rate and lists those dates in `--dry-run --explain`.
- Mac Activity gives transfer account names more room at the default window size.
- Terminal forms scroll to the full error message after a failed save, including in short windows.
- New backups written with `backup now PATH` have owner-only file permissions.
- Mac refreshes and scheduled automation runs wait for any active cycle on the same ledger, preventing overlapping runs from taking duplicate daily backups.
- Superficial-loss estimates use sale-date share counts across stock splits, including when allocating denied losses to taxable cost basis.
- A sale missing an FX rate whose estimate shows no loss now flags the shares bought back within 30 days, and the gain when they're sold, as incomplete: at the real rates it could be a superficial loss that changes their cost.
- Superficial-loss estimates convert each account's shares by its own split rows, so a split recorded on different days in two accounts or on two linked lines counts once, and a split row in an account that held none of the shares no longer changes the result. The tax report no longer flags linked lines whose split dates differ.
- A sale or transfer into a registered account made between the days two accounts, or two linked lines, record one split now takes its pooled cost in post-split units, so the cost isn't averaged over a mix of pre- and post-split shares.
- Contribution-room estimates convert recorded foreign-currency cash flows to CAD at historical rates, including earlier FHSA contributions toward the lifetime cap. Room is unavailable when a required rate is missing. Offline contribution-room reports flag rows that require FX, and the desktop snapshot and tax bridges are now version 2.
- Local ledgers and managed backups now have owner-only permissions, including existing files on startup.

- Backup restore asks for a fresh confirmation if the current portfolio changes while
  the Mac preview or the interactive CLI prompt is open ([#193](https://github.com/BrendanH18/Marketpulse/issues/193)).

- Terminal account forms keep your entries and show how to retry when a save fails.
- Mac transaction entry explains which field needs attention. Form errors are shown separately
  from refresh errors, and the portfolio window and menu bar offer a retry after a load failure.
  A failed backup restore offers a fresh preview before the next restore attempt.
- Privacy mode masks manually valued holdings and GIC prices, share counts in transaction
  hints and tax details, acquisition costs, and sensitive details in transaction confirmations and errors.
- On compact terminals the dashboard scrolls and the tax report gets the full width. Terminal
  activity search includes full notes and account names, and failed tax and income loads can be retried.
- Tall Mac forms, Settings pages, and menu bar portfolios scroll to fit the display.
- Terminal forms scroll on short screens and reveal validation errors. Malformed numbers such
  as `1,5` are rejected before saving, and `1,234.56` still reads as 1234.56.

### Upgrade notes

- Before upgrading, use **Automation › Back up now** in the Mac app or run
  `marketpulse backup now` in the CLI.
- The first 3.2.0 launch migrates a 3.1.0 ledger from schema 1 to schema 6 and
  creates an automatic `pre-v6` backup. 3.1.0 can't open the migrated ledger. To
  return to 3.1.0, verify and restore the pre-upgrade backup. Keep a copy of the
  upgraded ledger to preserve any changes made after the upgrade.
  [Rollback guide](https://github.com/BrendanH18/Marketpulse/blob/v3.2.0/docs/data.md#roll-back-from-320-to-310)
- Capital gains, superficial losses and contribution room can differ from
  3.1.0's for the same ledger: each fix above that changes a figure is listed
  under **Fixed**. Contribution room is unavailable until every foreign-currency
  contribution has an exchange rate.
- The `desktop snapshot` and `desktop tax` JSON bridges are now version 2. The Mac
  app and its bundled engine update together; scripts that read these bridges
  should check `version`. `status --json` is unchanged.

## [3.1.0] - 2026-11-18

MarketPulse now checks sales against the ledger on the sale date, including
sales imported from CSV. This release also expands offline CLI reporting and
improves transaction editing and navigation in the terminal app.

### Added

- `marketpulse doctor --verify-backup` checks the newest backup's integrity as well as its age
  ([#167](https://github.com/BrendanH18/Marketpulse/issues/167)).

- Two hundred offline command discovery improvements
  ([#164](https://github.com/BrendanH18/Marketpulse/issues/164),
  [inventory](https://github.com/BrendanH18/Marketpulse/blob/v3.1.0/docs/cli-command-parameter-improvements.md)).
  `report command-parameters` exposes each registered CLI option and argument
  supported by the command catalog through all 197 shared operations.
  Misspelled summary operations, `--having` filters and derived-field inputs
  suggest close matches.

- Two hundred offline discovery improvements
  ([#162](https://github.com/BrendanH18/Marketpulse/issues/162); see the
  [inventory](https://github.com/BrendanH18/Marketpulse/blob/v3.1.0/docs/cli-discovery-improvements.md)): `report report-fields` exposes
  each dataset's ordered columns with all 197 shared report operations, and
  misspelled report sources, summary sources and derived-field functions suggest close matches.

- One thousand offline improvements
  ([#153](https://github.com/BrendanH18/Marketpulse/issues/153); see the
  [inventory](https://github.com/BrendanH18/Marketpulse/blob/v3.1.0/docs/thousand-improvements.md)):
  - 10 `--derive` functions for `marketpulse report` and `marketpulse summarize`
    (`add-days`, `add-months`, `divide`, `at-least`, `at-most`, `percent-of-field`,
    `right`, `contains`, `starts-with`, `ends-with`) and 7 `summarize --metric`
    operations (`number-p10`, `number-p90`, `number-iqr`,
    `number-mean-absolute-deviation`, `present-percent`, `date-distinct`,
    `longest-text`), on all 57 datasets: 969 dataset/operation combinations.
    `report report-operations` lists 197 shared operations.
  - 16 CLI improvements: `--dry-run` previews for `accounts add`, `edit` and
    `remove`, `alerts add` and `edit`, and `watch add` and `rm`; `--json` receipts
    for `accounts add` and `alerts add`; and several alert ids at once for
    `alerts pause`, `resume`, `rearm` and `rm`. See the
    [CLI guide](https://github.com/BrendanH18/Marketpulse/blob/v3.1.0/docs/cli-thousand-improvements.md).
  - 15 terminal app improvements: sorting for the watchlist, accounts and alerts
    tables (`o`/`O`), `d` to duplicate a transaction, `!` to list problems,
    `ctrl+y` to copy a table, `$` to hide cash rows, direct sort commands in the
    command palette, and fuller pane footers. See the
    [terminal app guide](https://github.com/BrendanH18/Marketpulse/blob/v3.1.0/docs/tui-thousand-improvements.md).

### Changed

- A new sale is checked against what the account held on the sale's date, not today
  ([#149](https://github.com/BrendanH18/Marketpulse/issues/149)). A sale dated before its
  shares were bought is refused ("Cannot sell 10 XEQT.TO — only 0 held in this account
  on 2026-02-01."), as is one that would leave a later sale short. A backdated sale of
  shares held then is accepted even if they were sold or consolidated since. This applies
  in the CLI, terminal app and Mac app.
- CSV imports check sales, transfers and splits in date order against what each account
  held on that date, and skip a row that fails with the reason, in both the preview and
  the import. Before, imported sales weren't checked, so a file could leave the ledger
  with an oversell.
- `accounts add` and `accounts edit -c` require a 3-letter currency code and trim
  spaces from it. `accounts room` refuses `nan`, infinity and years outside 1957 to
  next year. `asset classify` accepts the class in any case and trims the symbol.
- In the terminal app, `b`, `s`, `D` and `N` on the activity workspace start the
  form in the selected entry's account instead of the first account.

### Fixed

- The Mac app's Settings said "Get a Alpha Vantage key"; it now says "Get an API key
  from Alpha Vantage".
- `alerts add` trims spaces around the symbol; a padded symbol was saved as-is and
  never matched a quote.
- `alerts rm` and `asset remove` report an error for an alert or symbol that
  doesn't exist instead of reporting a removal.
- `backup now PATH` refuses to back up the database onto itself.
- Editing a transaction in the terminal app no longer rounds unchanged numbers to six
  significant digits when it is saved (123.456789 shares were saved as 123.457).
- A lone `=` in the terminal app's activity filter no longer hides every entry
  with a symbol.
- The chart keys `[`, `]`, `c` and `C` explain what to do outside the chart
  instead of doing nothing.

### Upgrade notes

- Back up your ledger before upgrading. In the Mac app, use **Automation ›
  Back up now**, or run `marketpulse backup now` in the CLI.
- Upgrading from 3.0.0 requires no database migration. The desktop bridge
  version and the `status --json` payload are unchanged.

## [3.0.0] - 2026-11-14

The first release with the standalone Mac app (App 1.0): `MarketPulse.app` for Apple
silicon and Intel, with its own copy of the engine, installed with one command or from a
DMG. The app covers everyday work without a terminal: onboarding, editing transactions and
accounts, every transaction type, broker CSV imports, the tax workspace, GICs and manually
valued assets, allocation targets, backups and restore, settings, an update check, keyboard
and VoiceOver support, and French (Canada). The CLI gains offline `report` and `summarize`
commands over 57 saved datasets, and quotes fall back to a second provider when Yahoo
can't be reached.

MarketPulse supports macOS (the app, CLI and TUI) and Linux (CLI and TUI); there is no
Windows build ([ADR 0002](docs/adr/0002-no-windows-build.md)). Version 2.2.0 was prepared
but never published, so this release includes its changes. Major bump for the app: the
CLI and `status --json` keep their commands and structure (see **Changed** for stricter
checks and for archived accounts leaving the totals), and the database needs no
migration (see **Upgrade notes** before rolling back).

### Added

- Seven more offline report datasets (57 in total) and 30 shared operations for
  `marketpulse report` and `marketpulse summarize`: 2,760 new dataset/operation
  combinations. New datasets cover remaining contribution room, saved snapshot
  asset-class breakdowns, alert conditions, chart periods, terminal app keys and
  workspaces, and the catalog of all 180 shared operations. New operations add
  regular-expression, case-insensitive wildcard, any/all text, date-range, array
  item and object key filters; `--duplicates`, `--singletons` and `--unique-last`;
  date, variance, deviation, quartile and value-count summaries; `--having` and
  `--totals`; and `html`, `text`, `records`, `lines` and `json-columns` formats.
  Printed reports now keep escape sequences when piped, and `--output` reports text
  UTF-8 cannot encode as a clean error. See the
  [capability inventory](docs/cli-report-expansion.md)
  ([#143](https://github.com/BrendanH18/Marketpulse/issues/143)).

- Twenty-five more offline report datasets (50 in total) and 50 derived-field
  functions for `marketpulse report` and `marketpulse summarize`: 5,000 new
  dataset/operation combinations. New datasets cover pooled holdings, closed
  positions, cash flows, fees, ledger warnings, symbol and currency usage,
  account activity, contribution-room baselines, the local database schema,
  paths, data files, environment overrides, runtime versions and reference
  catalogs. `--derive NAME=FUNCTION:FIELD[:ARGUMENT]` adds calendar periods,
  decimal arithmetic, buckets and text or JSON helpers that can be filtered,
  sorted, grouped and exported like saved fields. See the
  [capability inventory](docs/cli-report-derived-datasets.md)
  ([#142](https://github.com/BrendanH18/Marketpulse/issues/142)).

- Offline grouped summaries through `marketpulse summarize SOURCE`: 40 summary
  operations across 25 saved datasets (1,000 dataset/operation combinations),
  typed grouping, filtering, sorting, pagination and atomic file exports.
  See the [capability inventory](docs/cli-report-summaries.md)
  ([#140](https://github.com/BrendanH18/Marketpulse/issues/140)).

- Forty additional operations across 25 offline report datasets: 1,000 new
  dataset/operation combinations, including numeric and typed filters, text/JSON
  output transformations, column aliases, constants, row numbering, case-insensitive
  sorting and row windows. See the [capability inventory](docs/cli-report-improvements.md)
  ([#138](https://github.com/BrendanH18/Marketpulse/issues/138)).

- Composable offline reports through `marketpulse report SOURCE`: 25 saved datasets
  with 20 shared query and export operations each (500 dataset/operation
  capabilities), schema discovery, and atomic file output without overwriting.
  See the [capability inventory](docs/cli-composable-reports.md) ([#136](https://github.com/BrendanH18/Marketpulse/issues/136)).

- One hundred more offline CLI inspection improvements ([#134](https://github.com/BrendanH18/Marketpulse/issues/134)):
  realized gains and payout selection, asset metadata filters and exports,
  snapshot and backup inventory tools, saved allocation target inspection,
  and command discovery selectors. See the
  [numbered inventory](docs/cli-more-hundred-improvements.md) for all 100.

- One hundred offline CLI workflow improvements ([#132](https://github.com/BrendanH18/Marketpulse/issues/132)):
  ledger selection and exports, position/cash/account inspection, watchlist and
  alert filters, theme discovery, configuration receipts and previews, a
  searchable command catalog, and provider/doctor exports and filters. See the
  [numbered inventory](docs/cli-next-hundred-improvements.md) for all 100.

- One hundred recording, ledger, lookup, overview and terminal app improvements ([#130](https://github.com/BrendanH18/Marketpulse/issues/130)).
  See [One hundred improvements](docs/cli-hundred-improvements.md) for the numbered guides.
  - Recording commands gain `--dry-run`, `--json` receipts with the position and
    cash afterwards, `--quiet`, `--balance`, `--confirm`, `--once`, and
    `--check`/`--strict` warnings (archived account, same-day duplicate, weekend
    trade, negative cash, price far from the cached quote), plus `--total`,
    `sell`/`transfer`/`withdraw … all`, `dividend`/`roc --per-unit` and split
    ratios such as `3:1`.
  - `undo` gains `--dry-run`, `-a`/`--symbol` and `--json`; `txn show` takes
    several ids and `--with-effect` (holdings and cash before and after);
    `txn check` gains `--code` and `-a`; `txn edit --dry-run` shows a field
    diff; `txn delete` takes several ids with one confirmation, plus
    `--dry-run`.
  - `export` gains `-a`, `--symbol`, `--type`, `--since`/`--until`,
    `--columns`, `--count` and `--jsonl`; `import` gains `--summary` and
    `--exit-code`; `backfill` gains `--dry-run` and `--json`.
  - `chart` gains `--json`, `--csv`, `--stats`, `--from`/`--to`, `--last`,
    `--normalize`, `--width` and `--no-card`; `compare` gains `--json`, `--csv`,
    `--sort`/`--reverse`, `--base`, `--top` and `--no-chart`; `search` gains
    `--json`/`--csv`, `--type`/`--exchange`, `--limit` and `--first`; `quote`
    gains `--field` and `--strict`. Each reuses the plain command's request.
  - `status` gains `--field`, `--format`, `--exit-code`, `--accounts` and `-a`;
    `summary` gains `--json`, `--section`, `--top`, `--months` and
    `--allocation-by`; `income` gains `--json`, `--csv`, `--months`, `--year`,
    `-a`, `--symbol`, `--kind`, `--by`, `--top` and `--forecast-only`.
    `status --json` and `--waybar` are unchanged.
  - The terminal app adds `backspace` for the previous workspace, `{`/`}`,
    `j`/`k` and `<`/`>` to move around, `F` to filter holdings and `escape` to
    clear filters, `o`/`O` to sort, `y`/`Y` to copy, `v` to chart, `T` for a
    symbol's transactions, `N` to pick any transaction type, `z` to zoom and
    `F1` for the current workspace's keys. The footer shows the row position
    and refresh age, and the command palette lists every key-only action.

- Thirty offline tax, allocation and holdings inspection improvements ([#128](https://github.com/BrendanH18/Marketpulse/issues/128)):
  capital gains report filters, sorting, paging, summaries, issue and room views,
  and JSON/CSV output; allocation target listing, removal, dry runs, drift
  thresholds with exit codes, and JSON/CSV output; and priced holdings filters,
  sorting, JSON/CSV, stale and excluded listings, plus `perf --json` and
  `perf --metric`. `tax --csv -` now prints to stdout instead of writing a file
  named `-`, and allocation targets must be from 0 to 100. See
  [Offline tax, allocation and holdings inspection](docs/cli-portfolio-inspection.md).

- Thirty offline maintenance and diagnostics improvements ([#126](https://github.com/BrendanH18/Marketpulse/issues/126))
  for backup inventories, configuration and theme inspection, the offline quote
  cache, and selective `doctor` checks. See
  [Offline maintenance and diagnostics](docs/cli-maintenance-diagnostics.md).

- Thirty offline reporting refinements ([#124](https://github.com/BrendanH18/Marketpulse/issues/124))
  extend saved account inventories, native-currency realized and payout reports,
  and snapshot history. See [Offline report refinements](docs/cli-report-refinements.md)
  for the numbered feature guides and examples.

- Thirty offline inventory selection improvements ([#122](https://github.com/BrendanH18/Marketpulse/issues/122)):
  account exclusions, registration and metadata filters with grouped counts;
  configured-asset rate, term and compounding selection; and saved watchlist
  position/alert filters with alert summaries. See
  [Offline inventory selection](docs/cli-inventory-selection.md).

- Thirty offline ledger selection improvements ([#120](https://github.com/BrendanH18/Marketpulse/issues/120)):
  position metadata and quantity/book filters, average-cost ordering, cash pages
  and balance/account filters, and activity month, amount, fee and exclusion
  filters with quarterly and account-type counts. See
  [Offline ledger selection](docs/cli-ledger-selection.md).

- Thirty offline report filtering improvements ([#118](https://github.com/BrendanH18/Marketpulse/issues/118)):
  search and amount bounds for sales and income, snapshot book/contribution/change
  filters, and saved-alert threshold, note, trigger-date and paging controls.
  Alert list thresholds now respect privacy mode in human output. See
  [Offline report filters](docs/cli-report-filters.md).

- Thirty offline report browsing improvements ([#116](https://github.com/BrendanH18/Marketpulse/issues/116)):
  position pages and holding-date filters, searchable and sortable cash balances,
  currency filters and pages for realized gains and payouts, and calendar,
  value, change and ordering controls for snapshot history. See
  [Offline report browsing](docs/cli-report-browsing.md).

- The version-1 desktop snapshot adds `watchlist_symbols`, the saved watchlist order
  including symbols without a quote, and `storage.restore_revision`, which changes when
  saved assets, watchlists, alerts or allocation targets change. Both are additive.

- Thirty offline ledger report and diagnostics improvements ([#111](https://github.com/BrendanH18/Marketpulse/issues/111)):
  `positions` and `cash` cost-base views with filters, sorting and an overdraft exit code,
  native-currency `realized` gain and `payouts` income logs with grouped totals, `snapshots`
  history, `quote --cached` and `--json`, and `doctor --offline`, `--json` and `--strict`.
  See [Ledger reports and diagnostics](docs/cli-ledger-reports.md).

- Thirty offline CLI discovery and export improvements ([#110](https://github.com/BrendanH18/Marketpulse/issues/110)):
  account and asset CSV exports, counts and page metadata; account, symbol and
  calendar activity filters and grouped counts; watchlist exports and page
  metadata; and alert exports, text search, ordering and pagination.
  See [CLI discovery and exports](docs/cli-discovery-exports.md).

- Thirty offline CLI productivity improvements ([#108](https://github.com/BrendanH18/Marketpulse/issues/108)):
  activity exclusions and date filters, grouped CSV reports and page metadata,
  saved-watchlist browsing and alert editing, and redacted configuration inspection,
  defaults, individual resets and validation. See [CLI productivity](docs/cli-productivity.md).

- Thirty more offline CLI improvements ([#106](https://github.com/BrendanH18/Marketpulse/issues/106)):
  activity CSV exports, counts and grouped summaries, note and ID filters,
  detailed account/asset inspection, inventory sorting and paging, and backup
  discovery, inspection, read-only verification and JSON creation receipts.
  See [Offline reporting and backup tools](docs/cli-reporting-tools.md).

- Thirty local-first CLI improvements ([#104](https://github.com/BrendanH18/Marketpulse/issues/104)):
  activity date/type/text/currency filters, ordering and pagination, transaction
  inspection with edit revisions, offline ledger checks, offline account and asset
  inventories with composable filters, watchlist reordering, alert pause/resume/rearm
  and filtering, and full JSON reports for these workflows, backups, and CSV imports.
  See [Offline CLI workflows](docs/cli-workflows.md) for the numbered list and examples.
  JSON reports contain unmasked values even in privacy mode.

- An on-demand macOS desktop benchmark in the CI workflow, with raw samples, source
  commit, runtime metadata and a run link retained in the report.
  See [desktop refresh measurements](docs/performance.md) for how to run it.

- An offline desktop latency benchmark using a fictional 5,000-transaction ledger.
  [Desktop refresh measurements](docs/performance.md) explains the startup, refresh,
  and edit-plus-refresh boundaries and the evidence for the next performance decision.

- The Mac app is available in French (Canada)
  ([#46](https://github.com/BrendanH18/Marketpulse/issues/46)). The desktop bridge adds
  stable codes for the engine's messages so the app can word them in French: `warning_items`
  next to the snapshot's `warnings`, and `code` and `args` on tax report and import preview
  `issues`. These are additive; the bridge stays at version 1, `status --json` is unchanged,
  and the CLI and the English text in the bridge read exactly as before.
- An optional fallback quote provider for when Yahoo can't be reached
  ([#49](https://github.com/BrendanH18/Marketpulse/issues/49)): Alpha Vantage, whose free
  tier covers the TSX, with a key you get yourself. Set it with `marketpulse provider key
  alphavantage` (the key is read from a prompt or standard input) or in the Mac app's
  **Settings › General › Market data**. Check it with `provider test` and `provider status`,
  and remove it with `provider clear`. It's used only for prices that are missing or more than
  an hour old, within its free limits (5 symbols per 15 minutes, 25 a day). Its free prices
  are end-of-day closes and never replace a newer cached price. The key never appears in
  `config`, `doctor`, errors, exports or the desktop bridge, and the config file becomes
  owner-only once it holds one.
- Clearer stale prices ([#23](https://github.com/BrendanH18/Marketpulse/issues/23)):
  `summary` and the TUI say how many prices are cached and how old the oldest is, and
  `quote` shows a cached price's age or the provider that supplied it. The Mac app's
  **Automation › Quote providers** panel shows each provider's status and the stale count,
  and a stale Holdings price's tooltip gives its age.
  [Market data and stale prices](docs/data.md#market-data-and-stale-prices) explains
  what stale means and the fallback order.
- Desktop bridge (still version 1, fields added): `providers`, `automation.stale_count` and
  `stale_since`, each position's `quote_source` and `quote_age_seconds`, and the provider
  fields in `settings`.

- Keyboard and VoiceOver support in the Mac app. A new **Workspace** menu opens each
  workspace with ⌘1 to ⌘9, and ⇧⌘H hides or shows amounts. VoiceOver names every
  icon-only button (in the window and the menu bar popover), summarizes each chart in
  words (start, end, change, range; allocation shares; income total and best month), and
  reads Overview's accounts and recent activity and each tax row as one line, with gains and
  losses spoken rather than shown only in colour. Light-mode mint is slightly darker so banner
  text meets WCAG AA contrast, and a selected Holdings row no longer draws green or red
  text on the selection colour. See [keyboard and accessibility](docs/desktop.md#keyboard-and-accessibility).

- GICs, bonds, and assets you value yourself, and allocation targets, in the Mac app.
  In **Holdings**, **Add asset** adds a GIC or bond (principal, rate, start, maturity,
  compounding; valued by the interest it earns) or a property or other asset with its
  value and asset class. Right-click a row to **Record a valuation…** of an asset you
  value yourself, or **Change asset class…** of any symbol. A new **Allocation**
  workspace shows each asset class against your targets, with the amount to add or
  reduce to reach them (suggestions only; MarketPulse never trades), and **Set
  targets…** edits them. `asset fixed`, `asset manual`, and `asset value` accept
  `--request-id`, so the app can retry a save without recording it twice. `allocation`
  gains `--quiet` (save targets without pricing holdings), and `--clear-targets` with
  `--target` now replaces the targets in one step, keeping the old ones if a new one is
  rejected. `desktop snapshot` gains `targets`, `rebalance`, and `assets`. The demo
  portfolio gains a fictional GIC and targets.

- Broker CSV profiles for **Questrade** account activity exports and **Wealthsimple**
  monthly statements, detected from the header row. `marketpulse import` and
  `desktop import` accept `--profile auto|questrade|wealthsimple|generic`. Broker codes
  are translated through a table; transfers, currency conversions, corporate actions,
  withholding tax, and amounts with the wrong sign for their type are skipped with a
  reason rather than guessed. A Wealthsimple dividend goes to the listing the account
  holds (a converted US stock keeps its US symbol). See [usage](docs/usage.md#import-and-export).
- Clearer import reports: each skipped row names its line, field, value, and what was
  expected, and duplicates are listed with a one-line summary. `desktop import` results
  gain `profile`, `profile_label`, `issues` (`line`, `field`, `value`, `reason`) and
  `duplicate_rows` (`line`, `summary`); existing fields are unchanged.
- The Mac app's import sheet has a **Broker format** menu (Auto-detect, Questrade,
  Wealthsimple, Generic CSV), names the format the preview used, lists skipped lines in
  a table of line, field, value, and reason, and lists duplicates under a disclosure.

- Record transfers, DRIPs, splits, and returns of capital in the Mac app. The transaction
  form gains **Transfer in kind** (from and to accounts; a market price is required, with
  the reason, between a registered and a non-registered account), **Reinvested dividend
  (DRIP)**, **Stock split** (entered as new shares for old, such as 2 for 1), and
  **Return of capital**, and says how much of the symbol the account holds now. Activity
  labels them DRIP and ROC, and shows a transfer without a price as the units moved. They
  can be deleted, not edited. New `marketpulse roc SYMBOL AMOUNT` records a return of
  capital and says the new cost base, and any part that counts as a capital gain under
  the pooled cost base `marketpulse tax` uses (never in a registered account).
  `drip` and `transfer` accept `--currency`, and `transfer` accepts `--request-id`, so
  the app can retry a save without recording it twice. `desktop snapshot` accounts gain
  `registered`.

- A **Tax** workspace in the Mac app: capital gains for each year with a sale in a
  taxable account, with the same figures as `marketpulse tax` (pooled cost base,
  trade-date exchange rates). It shows net and taxable capital gain, denied losses with
  the reason (superficial losses show what was bought back and held), gains by security
  with each sale (including exact fractional quantities), sales missing an exchange
  rate, contribution room with its working, and a "not tax advice" note. Amounts
  follow privacy mode. **Export CSV…** saves a
  year's sales for an accountant. New `marketpulse desktop tax` (versioned JSON, with
  `--demo`) feeds it, and `marketpulse tax --csv FILE` writes the CSV (and warns about
  ledger issues that may leave sales out; `desktop tax-csv` does the same for the app, in
  JSON). `desktop snapshot` gains `ledger_revision`, so the app recalculates when something
  the report reads has changed, or a new day has started. The demo
  portfolio gains three NVDA trades in its taxable account (a superficial loss, then a
  gain), so the demo's Tax workspace has something to show.

- Manage accounts in the Mac app: in **Accounts**, **Edit account…** renames an account or
  changes its type, currency, institution, or cash tracking, and **Archive…** hides it
  after a confirmation that explains the consequences. **Settings › Data** lists archived
  accounts so they can be unarchived. **Set…** / **Update…** enters TFSA, RRSP, and FHSA
  contribution room without the terminal, even before you open an account of that type.
  `desktop snapshot` gains `archived_accounts` (id, name, type, and revision only), and
  each account gains a `revision`. `accounts edit --revision` refuses the change if the
  account was changed elsewhere, or the portfolio restored, since it was loaded; the app
  always sends it.

- Edit and delete transactions in the Mac app: in **Activity**, right-click an entry for
  **Edit…** (or double-click it) and **Delete…** (or press Delete). Edit opens the
  transaction form filled in, with the type fixed; delete asks first and names the entry.
  Buys, sells, deposits, withdrawals, dividends, interest, and fees can be edited;
  every type can be deleted. Errors show in the form or the window.

- A Settings window in the Mac app (**MarketPulse › Settings…**, ⌘,), with General
  (refresh interval, launch at login, menu bar display, terminal), Appearance (System,
  Light, or Dark), Portfolio (currency for totals, default account, privacy), and Data
  (where the portfolio and settings live, backups) tabs. The portfolio window now has a
  light palette and follows the system appearance instead of always being dark. The
  default account is preselected when recording a transaction. The popover's settings
  panel and the Automation workspace's preferences moved into the window.
  `desktop snapshot` gains a `settings` object.

- Update checks in the Mac app: at most once a day, the release app asks GitHub for its
  latest release. A newer version shows a banner, an **Update Available** menu item and a
  popover line, each offering the release notes and the one-line install command to
  paste into Terminal. Nothing is installed automatically. Turn it off in **Settings ›
  General**; the demo and checkout builds never check. The request and what it sends are
  documented in `docs/desktop.md`.

- Restore from a backup: `marketpulse backup restore PATH` (or a name from `backup list`,
  or `--latest`), and **Automation › Backups** in the Mac app with Restore and Show in
  Finder. The backup is checked first (integrity, a MarketPulse database, a schema this
  version reads), the current ledger is saved as a `pre-restore` backup, and the swap
  happens in one step without quitting other MarketPulse windows. `desktop snapshot`'s
  `storage` object gains `backup_dir` and `backups`.

- First-run onboarding in the Mac app: a new ledger opens with a welcome sheet that
  offers to create an account, import a CSV, or explore the demo, sets the currency
  for totals, and says where data is stored. **Help › Welcome to MarketPulse** brings
  it back. The fictional demo can now be entered and left inside the app.
  `desktop snapshot` gains a `storage` object (`data_dir`, `empty`), and
  `scripts/qa_app.py --empty` builds the QA app on an empty ledger.

- A one-line install for the Mac app: `scripts/install.sh`, attached to each release,
  downloads the app with `curl`, checks it against `SHA256SUMS`, its bundle ID, version,
  and signature, and installs it to `~/Applications` without a Gatekeeper prompt.
  A new [install guide](docs/install.md) covers the DMG route with Open Anyway, verifying
  downloads, why the app is unsigned, and uninstalling; `SECURITY.md` explains how
  releases are produced and verified.

- A native macOS portfolio window with charts, holdings/activity search,
  account/transaction/alert forms, CSV preview/import, export, income, and
  automation status. Install from an editable checkout with `marketpulse desktop install`.
- Versioned `desktop snapshot` JSON bridge and a fictional read-only `--demo`.
- Shared maintenance cycle and `automation run` worker (continuous or `--once`)
  for refresh, daily snapshots, alert checks, and daily safety backups.
- Native checks that decode the real Python demo payload and CI coverage for them.
- A CI coverage gate for the financial core: `scripts/check_coverage.py` fails when branch
  coverage of the ledger, tax, database and migration, valuation, analytics, or import modules
  drops below its floor in `pyproject.toml`. New tests cover selling or transferring more
  than is held and legacy JSON files with unreadable files or bad rows.
- An app icon for the Dock, Finder, and Login Items.
- `scripts/build_app.py` builds a standalone `MarketPulse.app` (arm64 and x86_64) that
  carries its own pinned Python and locked dependencies, so it runs without Python, uv,
  or Xcode tools. It is ad-hoc signed and smoke-tested in a clean environment.
  `scripts/qa_app.py --bundled` builds the QA app the same way.
- The app prefers its bundled backend after `MARKETPULSE_CLI`, and **Automation › About
  MarketPulse** shows the app and backend versions and which backend is running.
- `python -m marketpulse` runs the CLI, and `desktop snapshot` reports a `backend`
  object (engine and Python versions).
- Version tags build the release: a workflow checks that the tag matches the package
  version, builds the wheel and `MarketPulse.app` for Apple silicon and Intel as zips and
  DMGs with `SHA256SUMS`, verifies and runs every app, and opens a draft GitHub Release
  with that version's changelog section. A manual run is a dry run with no release.

### Changed

- Desktop refreshes reuse transaction rows and revision hashes within each snapshot,
  reducing repeated ledger reads and serialization. The desktop JSON payload and edit
  revision values stay the same. See [refresh measurements](docs/performance.md).

- Recording a transfer or a split (in the CLI, TUI, or app) is checked against what the
  account held on its date, and refused with the reason if it moves more shares than
  were held, moves shares a later sale needs, or splits a position the account didn't
  hold. A split with nothing held, already in a ledger, is now listed as a ledger issue
  instead of being ignored silently, so deleting the purchase it relies on is refused.
  A DRIP or return of capital in a currency other than the holding's is refused, since
  both change a cost base kept in the holding's currency.

- `marketpulse txn edit`, `txn delete`, and `undo` (and edits and deletes in the TUI)
  now check the ledger the way it's replayed, each entry at its own date, and refuse a
  change that leaves a sale of more than was held then: for example, an edit that
  oversells, a purchase moved after the sale that needs it, or deleting that purchase.
  A transfer that would move more shares than were held counts too.
  Change or delete the sale first. Problems already in the ledger don't block other
  changes. Edits are also validated like new entries (positive quantities, no future
  dates), and an edit or delete that a backup restore overtook is refused.
- A transfer of more shares than were held moves what was held, as before, and is now
  listed with the ledger's other warnings instead of passing silently.
- `txn edit --symbol` without `--currency` works the currency out again for a different
  symbol, and `--currency ""` uses the listing currency.
- `txn edit` and `txn delete` accept `--revision`, and each `desktop snapshot` activity
  row gains a `revision`: the app sends it back, so an entry changed or replaced since the
  window loaded it (in another window, by a restore, or a reused id) is refused, not overwritten.
  Without `--revision`, `txn edit`, `txn delete`, and `undo` (and the TUI) check against the
  entry as they read it, so a change made elsewhere before they write is refused too.

- Archived accounts are now left out of every total (net worth, allocation,
  account lists and movers, including `status --json`), as the TUI's archive
  setting always described. Their history, income, realized gains, room, tax
  reports, and returns (total gain, XIRR) still include them. If an archived account still holds something, you're
  warned, and daily snapshots and history rebuilds (`backfill`) wait until it's resolved.
- CSV imports skip rows that name an archived account, with that reason.

### Fixed

- `marketpulse report` and `marketpulse summarize` no longer end in a traceback when
  saved data holds a NaN or infinity, such as `capital_gains_inclusion = nan` in
  `config.toml`. Text formats print `NaN`, `Infinity` or `-Infinity`; JSON formats,
  which cannot represent them, stop with an error naming the field; and sorting a
  summary on such a column no longer fails
  ([#145](https://github.com/BrendanH18/Marketpulse/issues/145)).

- Backup filenames without recognized timestamps no longer interrupt startup
  or prevent offline backup inspection on a populated ledger.

- `summary` no longer crashes on 29 February when working out the start of its
  one-year history window.
- Ordinary CLI activity and transaction inspection hide archived accounts, including
  transfers touching archived accounts. CSV previews no longer create a default
  account in the live ledger when a file omits account names; create an account first.
- An alert check already fetching prices no longer overwrites an alert paused or
  edited during that fetch, or fires the paused alert from its stale state.

- Configuration and CSV file exports use UTF-8 explicitly, preserving non-ASCII
  account names on Windows. Saving a provider key no longer calls Unix-only
  permission APIs on Windows.
- `marketpulse doctor` said "Yahoo reachable" even when Yahoo couldn't be reached and
  prices came from the offline cache. It now reports the failure, and the fallback
  provider's status.

- `allocation --clear-targets --target …` no longer clears the saved targets when one of
  the new ones is rejected.
- CSV import no longer reads an unreadable number (such as `2x` in a price or fees
  column) as zero; the row is skipped and reported with the column and value.
- Contribution room still counts deposits to archived accounts. Archiving a TFSA, RRSP
  or FHSA used to drop its contributions, overstating the room left. Archived accounts
  stay out of the room table's account list.
- `accounts edit` reports a clear error instead of a traceback when the new name is
  taken, and refuses a blank name (the TUI's account form too).
- Native transaction saves use durable request receipts: a confirmation failure or timeout
  can be recovered or retried without recording the transaction twice.
- The native window reopens from the Dock and shows its toolbar on macOS 14.
- Opening the TUI in Terminal or iTerm from the app works when the CLI's path contains spaces.
- Transaction validation rejects NaN/infinity; alerts require a finite positive threshold.
- CSV previews (`--dry-run`) run the real import against a temporary copy of the
  ledger, so they always match the import exactly. Imports are all-or-nothing, and
  the app's import refuses to run if the file or ledger changed since its preview.
- macOS installation preserves configuration overrides and clears obsolete paths.
- Native CLI subprocesses time out instead of leaving refresh stuck indefinitely.

### Upgrade notes

1. **Back up before upgrading.** Quit the TUI and menu bar companion, then run
   `marketpulse backup` (or copy `~/.marketpulse/` to another disk).
2. **No database migration.** The schema is unchanged from 2.1.0. To roll back,
   restore the backup from step 1 before running 2.1.0: this version caches quotes
   with a field 2.1.0 doesn't know, so 2.1.0 on an upgraded ledger fails when it
   falls back to cached prices. Entries made after step 1 are not in that backup;
   `marketpulse backup restore`, run while this version is installed, keeps the
   ledger it replaces as a `pre-restore` backup.
3. **Mac app.** Install it with the one-line command or the DMG in the
   [install guide](docs/install.md). It shares `~/.marketpulse` with the CLI and TUI.
   A companion installed from a checkout (`MarketPulse Bar.app`) is a separate app; if you
   switch, quit it and [remove it](docs/install.md#uninstall) so two apps don't refresh one ledger.
4. **Update the CLI from a release tag:**

   ```bash
   marketpulse backup
   uv tool install --python 3.11 --reinstall git+https://github.com/BrendanH18/Marketpulse.git@v3.0.0
   marketpulse --version
   ```

5. Archived accounts no longer count in totals or `status --json` (see **Changed**), and
   tax figures remain **estimates**: check them against your slips before filing.

## [2.1.0] - 2026-10-06

First tagged release after MarketPulse 2.0. Minor bump (not a patch): this cut
ships new backward-compatible public functionality from the September post-2.0
work — Canadian tax engine, schema/backup workflows, CLI/TUI hardening, and
documentation/CI professionalization — so SemVer calls for `2.1.0`.

### Added

- Schema versioning via SQLite `PRAGMA user_version`, sequential migrations,
  and automatic pre-upgrade database backups (retained until removed manually
  for `pre-vN` copies).
- Canadian capital-gains tax engine with pooled ACB across taxable accounts,
  trade-date FX on both legs, CRA-style superficial-loss handling, and deemed
  dispositions for in-kind transfers into registered accounts.
- `marketpulse tax` reporting (CLI and Accounts workspace estimates).
- Daily and pre-import backup retention, plus clearer `marketpulse backup`
  workflow documentation.
- Project docs and contributor materials: user/config/data guides, security and
  third-party notices, issue/PR templates, Dependabot, and expanded CI
  (multi-Python, macOS, package smoke checks, mypy).

### Changed

- FHSA contribution-room tracking now caps carry-forward at $8,000 and applies
  the $40,000 lifetime limit.
- Contribution FX, stale FX handling, and analytics time bucketing.
- Ledger backfill replays once for consistent holdings.
- Runtime and tooling dependency bumps (Click, curl-cffi, Textual, Ruff,
  pytest, GitHub Actions).

### Fixed

- CLI input validation and CSV import hardening (safer parsing and clearer
  rejection of bad rows).
- TUI refresh, privacy-mode gaps, form validation, and empty-state presentation.

### Upgrade notes

1. **Back up before upgrading.** Quit the TUI and menu bar companion, then run
   `marketpulse backup` (or copy `~/.marketpulse/` to another disk).
2. **Schema migrations.** Opening this build adopts an unversioned MarketPulse
   2.0 database as schema v1. Later schema steps run transactionally with a
   `pre-vN` backup first. A newer-schema database is refused by older builds —
   restore a pre-upgrade backup if you need to roll back the application.
3. **Update from a source checkout** (PyPI publish is out of scope for this
   release):

   ```bash
   marketpulse backup
   git fetch --tags
   git checkout v2.1.0
   uv tool install --python 3.11 --editable --reinstall .
   marketpulse --version
   ```

4. Tax figures are **estimates** for planning; review them against your own
   records before filing. See [docs/data.md](docs/data.md) for backup and
   restore details.

## [2.0.0] - 2026-09-15

Initial 2.0 overhaul: transaction ledger engine, SQLite store, Yahoo market
client, Omarchy-styled Textual TUI, and native macOS menu bar companion.
See PR [#3](https://github.com/BrendanH18/Marketpulse/pull/3).

[Unreleased]: https://github.com/BrendanH18/Marketpulse/compare/v3.2.0...HEAD
[3.2.0]: https://github.com/BrendanH18/Marketpulse/compare/v3.1.0...v3.2.0
[3.1.0]: https://github.com/BrendanH18/Marketpulse/compare/v3.0.0...v3.1.0
[3.0.0]: https://github.com/BrendanH18/Marketpulse/compare/v2.1.0...v3.0.0
[2.1.0]: https://github.com/BrendanH18/Marketpulse/compare/08b9aff...v2.1.0
[2.0.0]: https://github.com/BrendanH18/Marketpulse/tree/08b9aff
