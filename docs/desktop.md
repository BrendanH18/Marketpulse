# Native macOS app

MarketPulse now includes a full SwiftUI portfolio window alongside its menu bar.
It uses your existing SQLite ledger through the Python CLI. Requires macOS 14+.
`MarketPulse.app` [built with its own backend](#build-the-standalone-app) needs
nothing else; installing from a checkout needs the Xcode Command Line Tools and an
editable source checkout.

## Install from this checkout

```bash
uv tool install --python 3.11 --editable .
marketpulse desktop install
```

The installer builds and opens `~/Applications/MarketPulse Bar.app`. Desktop
installation adds a Dock presence. `marketpulse menubar install` installs the
same interface as a menu bar utility. The menu bar's **Portfolio** button opens
the full window. Both install paths replace the same bundle.

The installer records the absolute CLI path and any `MARKETPULSE_DATA` directory
and `MARKETPULSE_CONFIG` file overrides. Reinstall after moving the checkout or
changing which portfolio/configuration the app should use. Installing with no
overrides resets it to the default paths. Launch-at-login preferences remain
under your control in **Settings › General**.

## Build the standalone app

`MarketPulse.app` carries its own Python, so it runs on a Mac with no Python, uv, or
Xcode tools. Building it needs uv and the Swift toolchain:

```bash
uv sync --locked --dev
uv run --locked python scripts/build_app.py                        # this Mac's architecture
uv run --locked python scripts/build_app.py --arch arm64 --arch x86_64
```

Each build lands in `dist/app/<arch>/MarketPulse.app` (`--out` changes the folder).
The script builds the wheel, copies a pinned, relocatable CPython
([python-build-standalone](https://github.com/astral-sh/python-build-standalone),
the builds uv installs) into `Contents/Resources/backend/python`, strips what the
engine never uses (Tk, IDLE, the test suite, headers, pip), installs the wheel and
the dependencies pinned in `uv.lock` (with hash checks), and precompiles bytecode.
`Contents/Resources/backend/bin/marketpulse` is a small launcher that runs that
Python in isolated mode, so `PYTHONPATH` or packages from your own Python setup
never leak in. It works from any folder and through a symlink, so you can also
link it onto your `PATH` and use the bundled CLI and TUI.

The script ad-hoc signs every native library inside, then the app (no Developer ID:
MarketPulse ships unsigned builds by decision, see the [App plan](app-plan.md)),
checks `codesign --verify --deep --strict`, and smoke-tests the bundled CLI with an
empty environment and a scratch ledger: version, demo payload, recording a deposit,
and loading the native `curl_cffi` library. An Intel build on Apple Silicon is smoke
tested only if Rosetta is installed; `--skip-smoke` skips the test.

| Build (MarketPulse 2.1.0, Python 3.14.7) | App | Zipped (`ditto -c -k`) |
| --- | --- | --- |
| arm64 | 77 MB | 32 MB |
| x86_64 | 79 MB | 32 MB |

Releases are built by the tag-triggered workflow, not on anyone's Mac: each version's
GitHub Release has the arm64 and x86_64 apps as zips and DMGs, `SHA256SUMS`, and
`install.sh` (see the release checklist in [CONTRIBUTING.md](../CONTRIBUTING.md#maintainer-release-checklist)).
To install a release, see the [install guide](install.md).

The app uses the same data (`~/.marketpulse`) and settings
(`~/.config/marketpulse/config.toml`) as the CLI and TUI, and honours
`MARKETPULSE_DATA` and `MARKETPULSE_CONFIG`. Its bundle ID is `dev.marketpulse.app`,
so its preferences are separate from a checkout install's `MarketPulse Bar.app`.

### Which backend the app runs

1. `MARKETPULSE_CLI`, for development. Apps opened from Finder or `open` don't see
   your shell's variables, so pass it explicitly:
   `open --env MARKETPULSE_CLI="$PWD/.venv/bin/marketpulse" dist/app/arm64/MarketPulse.app`.
2. The bundled backend, in `MarketPulse.app`.
3. The app's own `cliPath` setting. `marketpulse desktop install` records it for
   `MarketPulse Bar.app` (`defaults read dev.marketpulse.bar cliPath`). `MarketPulse.app`
   doesn't read that setting, so a checkout install never changes which engine it runs.
4. `marketpulse` on `PATH`.

**Automation › About MarketPulse** shows the app version, the backend's MarketPulse
and Python versions, and which of these the app is running.

## First run

On a brand-new ledger (no accounts, including archived ones) the portfolio window
opens with a welcome sheet, once. It offers to create the first account, import a
CSV, or explore the demo portfolio, lets you pick the currency totals are shown in
(`base_currency`), and says where the ledger is stored. **Help › Welcome to
MarketPulse** brings it back at any time, and the empty Overview's **Other ways to
start…** button opens it too. The app remembers that it showed the welcome in its
own preferences (`welcomeShown`), not in your ledger.

## Finding anything (⌘K)

⌘K, the **Search** button in the toolbar, or **Edit › Find Anything…** opens one field over the
window. It finds workspaces, holdings and what you used to hold (by symbol or name), accounts,
watched symbols, price alerts and transactions, and does what the menus do: record any type of
entry, import, export, back up, set targets, hide amounts, open Settings.

- **↑ and ↓** choose a row, **Return** opens it and **Escape** closes the palette and puts the
  keyboard back where it was. The first row is chosen for you. ⌘K does nothing while a form is open.
- **Type an entry** and the first row reads it back: `buy 10 xeqt 35.10`, `sell 5 nvda`,
  `deposit 500 in tfsa`, `dividend 12.40 vfv`. Return opens the transaction form with that filled
  in and the rest left blank. Nothing is saved until you save the form. A trade's first number is
  its quantity and the second its price; the account comes last or after "in". French verbs work
  too, whichever language the app is in: `acheter 10 xeqt 35,10`, `vendre`, `dépôt`, `retrait`.
- **Type a symbol** to go to its details, record a purchase or a sale of it, or create an alert.
- **Matches** at the start of a word come first, in a row's title before the rest of it, then matches
  inside a word. Letters in order (`hldg` for Holdings) count when nothing else fits. Of equal
  matches, what you opened last comes first. Up to five transactions are listed, newest first;
  **Show all in Activity** has the rest.
- **Before you type**, it lists the last five things you opened from it, then the workspaces. The
  app remembers which ones in its own preferences (`paletteRecents`): symbols, accounts and
  commands, never an amount or what you typed. The demo neither reads nor changes them.
- In privacy mode it leaves amounts out. While the portfolio can't be changed, as in the demo, it
  leaves out the commands that would.

## Menu bar

The waveform in the menu bar shows the day's change (or what you pick in **Settings › General**).
Click it for a glance at your portfolio: net worth, today's change and the last 30 days, each account
with its change today and its value, ruled off with their total, the three holdings that moved your
portfolio most today, in dollars, triggered alerts, and up to five watched symbols you don't own. Point
at the line and the figure becomes that day's. Privacy mode hides the line and every amount.

The last row opens the window (**Open MarketPulse**), hides amounts and refreshes. Its **…** menu
records a transaction, finds anything, and has the terminal, Settings and **Quit MarketPulse**.

## Settings

**MarketPulse › Settings…** (⌘,), **Settings…** in the **More** (…) menu of the portfolio
window or the menu bar popover, or **Automation › Open Settings…**
opens the Settings window. Every change applies straight away, without a restart.

| Tab | Settings | Stored in |
| --- | --- | --- |
| General | Refresh interval, launch at login, [update checks](#update-checks), what the menu bar shows (day change, net worth, or a symbol's price), the terminal app, the ⌥⌘M shortcut, and **Market data**: an optional [fallback quote provider](data.md#market-data-and-stale-prices) and its key | App preferences; the menu bar display is `menubar_display` / `menubar_symbol` in the config file; the provider is `quote_provider` / `quote_api_key`, saved with `marketpulse provider key` (the key goes to standard input, never into the command line) |
| Appearance | System, Light, or Dark for the portfolio and Settings windows and their sheets | App preferences (`appearance`) |
| Portfolio | The currency totals are shown in, the default account, and privacy mode | Config file: `base_currency`, `default_account`, `privacy` |
| Data | Where the portfolio and the settings file are, with **Reveal in Finder**, the backups kept, and archived accounts to unarchive | — |

Config-file settings are saved with `marketpulse config set`, so the CLI and TUI see
the same values. The default account is preselected when you record a transaction
and saved by name (by id for a name made only of digits, which the CLI reads as an id);
an id or account type written by the CLI works too. In the demo, Settings is read-only. The menu bar's popover keeps the
colours of your MarketPulse terminal theme (`marketpulse theme set`), a little stronger where a theme's
own would be too faint to read.

## Update checks

The app downloaded from GitHub Releases checks for a newer version at most once a day,
while it runs. When there is one, the portfolio window shows a banner, the app menu
gains **Update Available**, and the menu bar popover gets a line. Each offers the release
notes and **Copy Install Command**: the [one-line install](install.md#update) for that
version (with `--dir /Applications` if the app runs from there), to paste into Terminal.
Nothing is downloaded or installed for you, and your portfolio isn't touched. Closing the
banner hides it until the next version. **MarketPulse › Check for Updates…** or
**Settings › General › Check Now** checks straight away.

**What's sent:** one HTTPS `GET` to
`https://api.github.com/repos/BrendanH18/Marketpulse/releases/latest`, with the headers
`Accept: application/vnd.github+json` and `User-Agent: MarketPulse/<app version>`, plus
the standard `Accept-Encoding` and `Accept-Language` headers macOS adds. No cookies,
identifiers, portfolio data, or settings. GitHub sees your IP address, as with any
request. The answer is only compared with the app's version.

**Turning it off:** **Settings › General › Check for updates automatically**. Off means no
request at all, including **Check Now**. The demo never checks. Copies built from a checkout
(`marketpulse desktop install`) never check: update the checkout and run the install again.
Failures (offline, GitHub rate limits) are silent, and the next check is a day later.

For QA, `MARKETPULSE_UPDATE_FEED=<file>` makes the app read a GitHub-style release JSON
from that file instead of contacting GitHub; `scripts/qa_app.py` sets it to a fictional
v99.0.0.

## Workspaces

The sidebar lists the workspaces: your portfolio first, then its records, then Automation. The
lines at its bottom say when prices were last updated and when the portfolio was last backed
up, or that a refresh or a save is running. When something needs a look, such as a failed
refresh or prices from the offline cache, a line with a warning sign says so; click it to open
**Automation**. The button beside the window's own hides the sidebar (⌃⌘S). [Mac app
design](design.md) explains how the window is laid out.

- **Overview:** what you have, what moved it today, and whether anything needs you.
  - **Net worth** sits on its own line, with today's change and the change over the range you
    pick (1 month to all of it, or since the first saved value when that's later). Point at the
    line, or click it and use the arrow keys, and the figure becomes that day's: its value, its
    change from the day before and since the range began. Ticks under the line mark days with
    transactions, and pointing at one names what you recorded.
  - Net worth also moves when you add or take out money. When that comes to more than 0.5% of the
    value the range started with, the change says how much and gives no percentage: "Up $86,443.47
    since Nov 21, 2025, with $71,472 added". When it can't be known (an exchange rate is missing, or
    an account with deposits doesn't track its cash), the tooltip says so.
  - **Worth a look** lists what needs attention, if anything does: a triggered alert, an account
    over its contribution room or overdrawn, a GIC about to mature, an old valuation, targets you're
    far from, or something wrong in the ledger. Click one to go where you can put it right.
  - **Accounts** adds up to your net worth. **What moved today** gives the four holdings that moved
    it most, in dollars, and what the others and exchange rates add up to. **Latest activity** is
    your last five transactions, and **Mix** your asset classes with their targets. Click an
    account, a holding or a transaction to open it in its own workspace.
- **Performance:** how you got here, and how fast.
  - The figure is your **gain**: your net worth less the money you put in, over all of your history. The
    green line is your net worth and the grey one the money you put in, so the space between them is what
    you gained. Point at a day, or move to it with the arrow keys, for what you had and what you had put
    in by then. A shorter range adds your time-weighted return over it. In an account that doesn't track
    its cash, a purchase counts as money put in, and a sale or a dividend as money taken out.
  - **How you got to** your net worth is a statement that adds up to it: the money you put in less what you
    took out, the gain on what you still hold and on what you sold, dividends and interest, and account
    fees. Past sales use today's exchange rate, so their gain isn't the one in Tax, which uses each
    trade's own.
  - **Returns and risk:** your *money-weighted* return is what your own money earned, counting when you
    added it. Your *time-weighted* return ignores when you added it, as funds report theirs, so it's the
    one to compare with a fund. Both are per year once there's a full year, and since the start before
    that. Your largest drop comes with its dates and whether it has been made up, and volatility is how
    far your returns swing around their average.
  - **Month by month** gives the time-weighted return of each month and year. A star marks one that's only
    partly covered, and ≈ one with no value saved close to its start or its end.
  - A figure that can't be worked out is a dash with its reason: too few saved values, a missing exchange
    rate, or deposits in an account that doesn't track its cash. When the saved values don't match your
    ledger, such as after an import, the time-weighted return starts later and says since when;
    `marketpulse backfill` works them out again.
- **Holdings:** what you own and the cash beside it, under the account it's in. Each account has its
  total, and the last row adds everything up to your net worth. A row gives the quantity and the price
  of one, the value and its share of your net worth, the gain on cost, and today's change in dollars
  and percent. **Not grouped** makes one row of a symbol you hold in several accounts, and of each
  currency of cash.

  The controls over the table narrow it to an account, an asset class or a search (⌘F; Escape clears
  it). The last row is then the total of what's shown, with its share of your net worth. **Clear
  filters** on an empty result brings everything back. Click a column header to sort, within each
  account when they're grouped; Today sorts in dollars. The app remembers the sort and the grouping.
  A holding without a price reads "No price" and one without an exchange rate "No exchange rate":
  it's never counted as zero, it stays at the bottom however the table is sorted, and the total says
  how many aren't counted. A price from the offline cache is marked "cached".

  **Details:** select a row to see more beside the table, and move with ↑ and ↓. For a security, across
  every account that has it: its value and today's change, where today's price stands between the
  lowest and the highest of 52 weeks and against your average cost, what it cost, what it earned in the
  last 12 months, what past sales made, each account's part, its latest entries and its price alerts.
  Click an entry to see its account, fee and note, to edit it, or to find it in Activity. The buttons
  at the bottom record a trade with the symbol and account filled in, and create an alert. **More** (…)
  has the actions on the asset itself. For cash: the balance and the exchange rate.
  The realized gain uses each account's own average cost and today's exchange rate, so it isn't the
  figure in Tax. A symbol you've sold, opened from another part of the app, says you no longer hold it
  and keeps its gain, its income and its entries.

  Double-click, Return or Space opens the details, and Space or ⌥⌘I closes them again; Escape clears the
  selection. In a window narrower than 960 points they open over the table, and the table leaves
  out the gain on cost when there's no room for it. Privacy mode masks quantities, costs and amounts;
  prices, percentages and shares of net worth stay.

  **Add asset** adds what the market can't price (`marketpulse asset`): a **GIC or
  bond**, valued by the interest it earns from its start date to maturity, or a
  **property or other asset** you value yourself, with its asset class. The symbol is a
  short code of your own and can't be one already in your portfolio. From the
  details, or by right-clicking a row, you can **Update value…** of an asset you value yourself (its
  value is the latest one), **Change asset class…** of any symbol, which moves it in Allocation, or set
  whether it counts toward the T1135 estimate in Tax with **Foreign property (T1135)…**
  ([`marketpulse asset foreign`](usage.md#foreign-property-form-t1135)): **Decide by listing** (the default: market-priced
  symbols listed outside Canada count; GICs, assets you value yourself, crypto and cash don't), **Counts as foreign property**, or **Doesn't count**. A
  listing linked to another with `marketpulse tax link` shares its pool's setting, so the
  sheet saves it on the pool symbol and says so.
- **Allocation:** how far you are from your targets, and where new money should go.
  - Set a target percentage for each asset class with **Set targets…** (`marketpulse allocation --target`).
    The sheet adds them up as you type. They can't come to more than 100%, saving replaces them all, and
    **Clear all** removes them. Without targets, Allocation shows your mix alone.
  - The figure is how many points of your portfolio are in the wrong class: at 15.0 points off, 15.0% of it
    would have to move to another class to match your targets. Two bars, one over the other, compare the mix
    now with the mix you aim for. The table gives each class's value, its share now, its target, how far off
    it is in percentage points, and the amount to add or reduce to reach the target at today's prices.
    Click a class to see its holdings.
  - **Put new money to work:** type an amount, and see how much of it to put in each class to get closest to
    your targets without selling anything, the shares you would end up with, and how many points off you
    would then be. **From my cash** does the same with cash you already have. When your targets come to less
    than 100%, the part without a class is on a row of its own. **Record a buy…** opens the transaction form
    for you to fill in. Escape clears the amount. It's `marketpulse allocation --invest` in the app.
  - These are suggestions only; MarketPulse never places trades. When a negative balance, such as overdrawn
    cash, puts a class below 0% or above 100%, the bars are left out with a note; the numbers stay. Privacy
    mode hides all of it.
- **Activity:** search by symbol, transaction type, note, account name, or date (as displayed or YYYY-MM-DD).
  Capital letters and accents make no difference.
  Filter by type (buys and sells; income; deposits, withdrawals and fees; transfers and
  adjustments), and click the Date, Type, Symbol or Account header to sort. **Clear
  filters** on an empty result also resets the type. In a narrow window the table keeps
  Date, Entry (the type and symbol, with the account and note under them) and Amount (with
  the FX rate under it); Entry sorts by type.
  Amounts appear in the original currency,
  signed from the account's point of view: **+** money in (sells, deposits,
  income), **−** money out (buys, withdrawals, fees). DRIPs and transfers move
  shares rather than cash and carry no sign; splits show their ratio. Right-click an
  entry to **Edit…** (or double-click it) or **Delete…** (or select it and press Delete).
  The selected row also has an **Edit…** button. Edit opens the transaction form filled in; the type is fixed, so delete the entry and
  record a new one to change it. Buys, sells, deposits, withdrawals, dividends,
  interest, and fees can be edited. A transfer's market price, the price's currency,
  and the FX rate can be edited; to change its accounts, symbol, quantity, date, or note,
  delete it and record it again. DRIPs, splits, and returns of capital can
  be deleted and recorded again. Any entry can be deleted, after a confirmation. A
  change that would leave a sale of more than was held at the time is refused, with the
  reason, and nothing is changed.
- **Accounts:** create accounts, and **Edit account…** (or right-click) to rename one or
  change its type, currency, institution, or cash tracking. **Archive…** in the same
  sheet hides an account after a confirmation that says what will happen. If the account
  was changed in another window, or the portfolio restored from a backup, since the sheet
  opened, the change is refused and nothing is saved. Contribution
  room for TFSA, RRSP, and FHSA shows what's left; **Set…** or **Update…** enters the
  room CRA reported for January 1 of a year (`marketpulse accounts room`), in Canadian
  dollars. Foreign-currency cash contributions and eligible TFSA withdrawals
  use historical CAD exchange rates. Accounts and Tax show room as unavailable
  if a required rate is missing. A bar shows the room used since January 1 of the year
  you entered against the room available, in the caution colour when you've
  over-contributed; privacy mode hides it. With more than one account, each account
  shows its share of net worth, unless an account's balance is negative.
- **Watchlist:** add/remove symbols and create/delete price or daily-change alerts.
  Right-click a symbol to create an alert or remove it. Each alert says whether it's Watching,
  Triggered or Disabled, and the sidebar counts triggered alerts.
- **Income:** recorded monthly distributions and interest, converted at current FX,
  with the 12-month total and monthly average. Point at a month to see its amount; the
  current month is drawn lighter, as month to date.
- **Tax:** capital gains for each year with a sale in a taxable account, with the same
  figures as `marketpulse tax`: pooled cost base across your taxable accounts, and
  each trade day's exchange rate. It shows the net and taxable capital gain, any
  denied losses with the reason (a superficial loss shows what was bought back and
  still held), and gains by security; expand a security to see each sale and its full
  fractional quantity. Sales missing an exchange rate or a transfer price are flagged
  and left out of the totals. An excluded sale lists the transactions behind it and
  whether each one needs an exchange rate, a unit price or both, with **Edit…** for an
  entry the app can edit, including a transfer's price. Privacy mode shows only what's missing. **Foreign property (T1135)** shows the estimated filing status and peak
  recorded cost in CAD. The year picker includes years with foreign property even
  when there were no taxable sales. A missing exchange rate can make the cost
  incomplete, and privacy mode masks both the amount and the filing status. In a narrow
  window, each row's amounts appear under the security's name instead of in columns.
  **Before year end** shows the same plan as [`marketpulse tax plan`](usage.md#plan-sales-before-year-end):
  what selling every unit of each market-priced holding in your taxable accounts today
  would do, largest loss first, with the cost base, the gain or loss, the part of a loss
  a purchase in the last 30 days would deny, and the first day you could claim all of
  it. It also shows the last day to sell for the year, the first day you could buy back
  without losing the loss, and the net gain realized so far. A holding with no price
  says so instead of a gain, a cached price is marked, and privacy mode masks amounts
  and unit counts. The plan uses the prices from when the report loaded; if they can't
  be fetched or read from the cache, the rest of the report still shows. Nothing is
  recorded.
  Contribution room
  shows how what's left was worked out. **Export CSV…** saves the year's sales for
  your accountant (`marketpulse tax --year YYYY --csv FILE`). The report loads when
  you open the workspace and again after the portfolio changes; **Recalculate**
  fetches exchange rates and the plan's prices again. Sales in archived accounts still count, as they do
  for CRA, but the account is shown only as "Archived account". The figures are
  estimates, not tax advice: check them against your T5008, T3, and T5 slips.
- **Automation:** what runs while the app is open, a link to Settings, backup action, errors,
  snapshot/backup status, and the app and backend versions. **Recent runs** lists the
  latest automation runs and whether each succeeded, and **Backup check › Verify backups**
  checks that every backup could be restored ([details](#automation)). **Backups** lists the
  backups on this Mac with **Restore…** and **Show in Finder**. The restore preview
  validates the backup and compares account counts, transaction counts, and latest
  transaction dates. If the backup changes before you restore it, choose **Preview again**
  to review the updated comparison. After confirmation, the app backs up your current portfolio,
  restores the selected backup, and reloads the window
  ([details](data.md#restore-a-database)).

Use **⌘N** to record a transaction: a buy, sell, deposit, withdrawal, dividend,
interest, fee, reinvested dividend (DRIP), in-kind transfer between your accounts, stock
split (entered as new shares for old, such as 2 for 1, or 1 for 10 for a consolidation),
or return of capital. For a transfer, split, or return of capital the form says how much
of the symbol the account holds now. Once an entry can be saved, a line above **Save**
says what it will record, with the total, for example "Buy 10 XEQT.TO at 42.00 CAD +
9.99 fee = 429.99 CAD in Everyday TFSA"; the currency appears only when the app knows it
without looking up a quote. The symbol field suggests symbols you hold, watch or have
traded, without going online: click one, or use ↓ and ↑ and press Return. A transfer between a registered and a
non-registered account needs the market price on its date, because tax treats it as a
sale (or a new cost base); between two accounts of the same kind, shares move at cost
and no price is needed. A sale, transfer or split is checked against what the account
held on its date: one of shares it didn't hold yet, or that a later sale needs, is refused
with the reason, and a backdated sale of shares held then is accepted even if they've
been sold or consolidated since. Use **⌘R** to refresh, **⌘I** to import, and **⌘E**
to export. Import first previews new entries, duplicates, skipped lines, and new
accounts. The preview runs the real import against a temporary copy of your
ledger, so it reports exactly what Import will do. The app imports its own copy
of the file taken when you chose it, so later edits to the file don't apply.
Select a default account for files without an account column. **Broker format**
detects Questrade activity exports and Wealthsimple statements from the header
row (or choose one); the preview names the format it used. Each skipped line is
listed with the field at fault, its value, and the reason, and duplicates show a
one-line summary of the entry already in the ledger; with privacy on, values and
summaries are hidden. See [Import and export](usage.md#import-and-export) for
what each broker profile reads and skips. Clicking Import adds the valid new
entries, skipping the reported invalid ones, and takes a safety backup first.

Archived accounts never appear in the app: not in lists, pickers, holdings,
activity, totals, or the menu bar. Their history stays in the ledger, and income,
realized gains, contribution room, tax reports, and returns still count it. If an archived
account still holds investments or cash, MarketPulse leaves them out of net worth,
warns you, and pauses daily snapshots and history rebuilds so your history never records a false drop;
move or sell them, or unarchive the account. CSV rows that name an archived
account are skipped with that reason, in both the preview and the import. So are rows
that sell, transfer or split shares the account didn't hold on that date, or that would
leave another sale short.
The one exception is **Settings › Data › Archived accounts**, which lists them only so
you can **Unarchive** one; the Accounts workspace links to it with a count.

Number fields accept your system's format (`12,5` in French or German, as well as
`12.5`). When an entry could be read more than one way, such as `1.000`, the form
shows how it reads it before you save.

Transaction saves have a unique request identity. If the command fails after saving,
the app checks its receipt and confirms "Transaction recorded. Its confirmation failed."
If it cannot check the outcome, the form keeps the original entry locked and offers
**Retry save**, which reuses the same request and cannot add a duplicate. When a receipt
check confirms nothing was saved, you can correct or cancel the entry normally. If you
force-quit during an uncertain save, check Activity before entering it in a new form.

Edits and deletes send the activity row's `revision` (`txn edit --revision`, `txn delete
--revision`), so an entry that changed since the window loaded it is refused with "has
changed since it was loaded" instead of being overwritten; refresh and try again.

Each activity row also carries `fx_rate`: the rate the broker charged (CAD per unit), recorded with
`--fx-rate`, or `null`. Activity shows it in its **FX rate** column ("1.3612 CAD per USD"), and
the delete confirmation names it.

The transaction form has an optional **FX rate to CAD** field for a buy, sell, DRIP, deposit,
withdrawal, in-kind transfer or return of capital whose currency isn't CAD (it shows while the
currency is blank, since a US listing is in USD). Enter the rate from the broker's confirmation,
in CAD per unit of the transaction currency; it is sent as `--fx-rate`, and
[used in CAD calculations](usage.md#the-fx-rate-your-broker-charged). A rate needs a currency
typed in, so the form knows what it converts. Editing a buy, sell, deposit or withdrawal with a
recorded rate sends the field: clearing it, or changing the currency to CAD, removes the rate
(`--fx-rate ""`). Changing the currency while keeping the old rate is refused in the form, since that rate is
for the old currency: enter a new one or clear it.

For clients using the CLI, transaction commands accept `--request-id <uuid>`;
`marketpulse desktop transaction-status <uuid>` returns `recorded` and `transaction_id`
without fetching prices. Reusing an ID with a different command or arguments is refused.
Receipts are stored atomically with entries in SQLite's existing `meta` table, retained
even if an entry is edited/deleted, and included in backups. No schema migration is
required. Commands without a request ID keep their existing output and exit behavior.

Privacy mode masks portfolio amounts and quantities, and hides amount-bearing
charts. Quotes and percentage changes remain visible, and so do Holdings' shares of net worth. CSV and JSON exports
contain the original data. The portfolio window has light and dark palettes
(**Settings › Appearance**); the menu bar continues to follow configured Omarchy themes.

Advanced asset definitions, editing a transfer's accounts, symbol, quantity or date,
editing DRIPs, splits, and returns of capital (the app records and deletes them), and historical backfills
remain in the CLI/TUI. The lines on Overview and Performance show net worth,
which includes the money you add; for returns that leave it out, see **Returns and risk** in Performance.

## Keyboard and accessibility

| Shortcut | Does |
| --- | --- |
| ⌘K | Find anything, and do what the menus do (**Edit** menu) |
| ⌘1 to ⌘9 | Overview, Performance, Holdings, Allocation, Watchlist, Activity, Accounts, Income, Tax (**Workspace** menu, which also has Automation) |
| ⌘N | Record a transaction (**File** menu), from anywhere in the app |
| ⌘R | Refresh (**View** menu) |
| ⇧⌘H | Hide or show amounts, privacy mode (**View** menu) |
| ⌘I / ⌘E | Import a CSV / export the ledger (**File** menu) |
| ⌘0 | Open the portfolio window (**Window** menu) |
| ⌘F | Search in **Holdings** or **Activity** |
| ← / → | On the value line, once you've clicked it or tabbed to it: a day back or forward. With ⇧ a week, Home and End for the first and last day, Esc for today |
| ⌥⌘I | Show or hide the selected holding's details (**View** menu) |
| ⌃⌘S | Show or hide the sidebar (**View** menu) |
| Space / Return | Open the selected holding's details, and Space closes them; Return edits the selected transaction in **Activity** |
| Escape | Close details that are over the table, or clear the selection in **Holdings** |
| ⌘, | Settings |
| Return / Esc | Save / cancel in every form; in Import, Return previews, then imports. While a symbol suggestion is highlighted with ↓, Return picks it instead |
| Delete | Delete the selected transaction in **Activity** (asks first) |

With **Keyboard navigation** on (System Settings › Keyboard), Tab reaches every button and field.
VoiceOver names every icon-only button, reads each chart as a summary (the value line's figures,
then a day at a time as you adjust it, with what was recorded; each asset class's share; income's
total and best month) with an audio graph or each bar on its own, and reads an account, recent
transaction, or tax row as one line. The Holdings and Activity tables read row by row, each figure
after its column's name. Gains and losses always carry a sign or the words "gain"/"loss", never
colour alone. The window's text colours meet WCAG AA contrast (4.5:1) in light and dark appearance,
including on tinted banners; `tests/test_palette_contrast.py` keeps it that way. With **Reduce
motion** on, the value line changes range without moving. VoiceOver reads confirmations such as
"Transaction recorded" as they appear; they close by themselves after a few seconds (not while the
pointer is over them), and errors stay until you close them.

## Automation

When it opens, and after every change you make, the app shows your ledger straight away
with the prices it already has, then refreshes them in the background (the bottom of the sidebar says
"Refreshing…"). Saving never waits for the network, and you can keep working
during a refresh.

While the app runs, every refresh checks quotes and alerts, records a daily
snapshot when valuation is fresh and complete, and takes a daily backup when
the latest backup is at least 24 hours old. Missing or stale prices are visible;
stale quotes do not fire alerts or create performance snapshots.

**Automation › Quote providers** lists Yahoo and, if you set one up, the fallback
provider. Each shows its status in words (OK, Failing, Not tried, or No key), when it last
succeeded, how many quotes it served on the last refresh, and its last error. When
prices come from the offline cache, the panel says how many there are and how old the
oldest is. A stale price in **Holdings** has a tooltip giving its age, and a price from
the fallback names its provider. See [market data and stale prices](data.md#market-data-and-stale-prices).

If the portfolio window's data can't be refreshed, the menu bar falls back to
`marketpulse status --json` and keeps working; the window shows the error.

Closing the window leaves the menu bar running. Click the Dock icon, choose
**Window › Open MarketPulse** (⌘0), or click **Open MarketPulse** in the menu bar popover to bring it back. Quitting the app stops its
maintenance timer. Only enable **Settings › General › Launch at login** if you want that behavior.
For a terminal worker or an external scheduler:

```bash
marketpulse automation run --interval 60
marketpulse automation run --once --json
marketpulse automation run --once --json --quiet
```

Continuous execution retries failed cycles at the next interval. One-shot runs
exit nonzero only when the cycle fails (for example, the backup couldn't be
written). A symbol or exchange rate the provider can't quote is listed under
`quote_errors` and doesn't fail the run. If the app refresh and an automation
command overlap on the same ledger, the second cycle waits for the first to
finish before checking quotes, alerts and backups. The Mac app's two-minute
backend timeout includes that wait. Automation does not create ledger entries.
Backups are local; see [data and restoration](data.md) for retention and recovery.

Every cycle, whether from the app's refreshes or `automation run`, is kept in the
ledger's automation history (the newest 50 runs), so a failure overnight isn't
hidden by the next success:

```bash
marketpulse automation history              # newest first: time, result, errors, quote errors, stale prices, alerts fired
marketpulse automation history --failures   # only runs that recorded errors
marketpulse automation history --limit 5 --json
```

`--json` prints a list, newest first, with `id`, `ran_at`, `failed`, `errors`,
`quote_error_count`, `stale_count`, `fired` and the full `report` the cycle recorded:
what `automation run --json` printed, except for a cycle that raised, where the command
prints only `errors` and `failed`. A run failed when it recorded `errors`; quote
errors alone don't count. `marketpulse doctor` warns when any run in the last
24 hours failed. Each report also says what started the cycle (`trigger`: `app` for
the Mac app's refreshes, `runner` for `automation run`) and which daily backup it took
(`backup_taken`, or null); runs recorded by earlier versions don't have these.

In the app, **Automation › Recent runs** lists the newest 20 runs. Each shows when it
ran, what started it (**App refresh** or **Automation runner**), whether it succeeded or
failed and why, whether it took a backup, how many alerts it triggered and how many quotes
were unavailable. Above the list are the totals over every kept run and when the last
failure was. The list comes from the snapshot's `automation_history` field and updates
with each refresh.

**Automation › Backup check › Verify backups** checks every backup in the backups
folder, newest first, the way `marketpulse backup verify --all` does: it runs the
restore preflight (integrity, foreign keys, MarketPulse tables and schema version) on a
temporary copy of each file. It shows a result for each backup (**Can be restored**, or
**Can't be restored** with the reason) and an overall result. The check runs in the
background, so the window stays usable, and it never changes the ledger or the backups.
The app runs `marketpulse desktop verify-backups`, which prints
`{version, checked_at, backup_dir, ok, backups: [{name, path, reason, taken_at, size, ok, error}]}`
and exits 0 whatever the results; `backup verify --all` exits 1 when a backup fails. The
demo has no backups to verify.

## Read-only demo

In the app, choose **Help › Explore a Demo Portfolio** (or the option on the welcome
sheet). The window and menu bar switch to a fictional portfolio with a "Demo" banner
and a **Leave demo** button; writes, refreshes on a timer, and the terminal are off
until you leave. The demo is built in a temporary folder by
`marketpulse desktop snapshot --demo` (and `desktop tax --demo` for the Tax workspace),
so your ledger isn't read or changed.

For screenshots and QA, build without installing, then launch the app in the demo for
the whole session (it has no way back to a real ledger):

```bash
uv sync --locked --dev
swift build --package-path macos/MarketPulseBar
NATIVE_BIN="$(swift build --show-bin-path --package-path macos/MarketPulseBar)"
MARKETPULSE_CLI="$PWD/.venv/bin/marketpulse" \
  "$NATIVE_BIN/MarketPulseBar" --demo
```

![Native portfolio window with fictional data](assets/desktop.png)

`swift build --show-bin-path --package-path macos/MarketPulseBar` prints the actual
binary directory if your toolchain uses another layout. The demo disables data
writes and notifications and never opens your real portfolio or fetches quotes.
All demo values and history are fictional.

`marketpulse desktop snapshot --cached` is what the app shows before a refresh: the same JSON
from saved prices and exchange rates, with `cached` set to `true`. It makes no requests,
checks no alerts, records no snapshot and takes no daily backup; the refresh does all of that.
Prices less than 10 minutes old count as current.

For integration checks, `marketpulse desktop snapshot --demo` emits the same
versioned JSON used by the app, and `marketpulse desktop tax --demo` the Tax
workspace's report. Its optional `plan` holds the figures `marketpulse tax plan` shows
(`today`, `year`, `last_sale_day`, `buy_back_date`, `base`, `realized_net_gain`,
`realized_missing_fx`, `realized_missing_rate`, `realized_missing_price`, and `sales` with `symbol`, `symbols`, `quantity`, `acb`, `value`,
`gain`, `allowed_gain`, `denied`, `clear_date` and `stale`); it is `null`, with
`plan_unavailable` true, when the plan couldn't be built. Each year and security counts excluded rows in
`missing_fx`, and how many of them need an exchange rate or a transfer price in
`missing_rate` and `missing_price` (a row can need both). Each row has `missing_rate`,
`missing_price` and `missing_sources`, the transactions to fix, oldest first, with
`transaction_id`, `date`, `symbol`, `type`, `currency`, `needs_rate` and `needs_price`.
This bridge includes raw financial amounts even
when privacy mode is enabled, just like the existing `status --json` API.

Messages the engine words in English also carry a stable code and the values that fill them
in, so the app can show them in the user's language: the snapshot's `warning_items`
(`{code, args, text}`, in the same order and with the same text as `warnings`), and `code`
and `args` on tax report `issues` and import preview `issues`. A code of `""` has no
translation and the app shows the English. Fixed text the bridge sends, such as tax notes,
disposition tags, asset classes and broker skip reasons, is listed in
`desktop.BACKEND_STRINGS` and translated in `fr.lproj/Backend.strings`. The CLI's output
and the English text in the bridge don't change.
