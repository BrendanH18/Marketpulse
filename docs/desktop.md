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
same interface as a menu bar utility. **Open MarketPulse** in the menu bar's popover opens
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
opens with a welcome sheet, once. It offers to create your first account, import a
CSV, or explore the demo portfolio, lets you pick the currency totals are shown in
(`base_currency`), and says where your portfolio is kept and when the app goes online.
**Help › Welcome to MarketPulse** brings it back at any time, and the empty Overview's
**Other ways to start…** button opens it too. The app remembers that it showed the welcome in its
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
  its quantity and the second its price; the account comes last or after "in". When that can be more than one
  account, such as either of two TFSAs, there's a row for each. French works too, whichever language the app is
  in: `acheter 10 xeqt 35,10`, `vendre`, `dépôt 500 celi`, `retrait`. Where your system puts a space between
  thousands, `1 000` is one number, and `1 250`, which can also be two, gives a row for each reading.
- **Type a symbol** to go to its details, record a purchase or a sale of it, or create an alert.
- **Matches** at the start of a word come first, in a row's title before the rest of it, then matches
  inside a word. Letters in order (`hldg` for Holdings) count when nothing else fits. Of equal
  matches, what you opened last comes first. Up to five transactions are listed, newest first;
  **Show all in Activity** has the rest.
- **Before you type**, it lists the last five things you opened from it, then the workspaces. The
  app remembers which ones in its own preferences (`paletteRecents`): symbols, accounts and
  commands, never an amount or what you typed. The demo neither reads nor changes them.
- While the portfolio can't be changed, as in the demo, it leaves out the commands that would.

## Menu bar

The waveform in the menu bar shows the day's change (or what you pick in **Settings › General**).
Click it for a glance at your portfolio: net worth, today's change and the last 30 days, each account
with its change today and its value, ruled off with their total, the three holdings that moved your
portfolio most today, in dollars, triggered alerts, and up to five watched symbols you don't own. Point
at the line and the figure becomes that day's, with its change as [Overview](#workspaces) gives it. While you
owe more than you have, today's change has no percentage, and the menu bar shows a dash for it.

The last row opens the window (**Open MarketPulse**), hides amounts and refreshes. Its **…** menu
records a transaction, finds anything, and has the terminal, Settings and **Quit MarketPulse**.

## Settings

**MarketPulse › Settings…** (⌘,), **Settings…** in the **More** (…) menu of the portfolio
window or the menu bar popover, or **Automation › Open Settings…**
opens the Settings window. Every change applies straight away, without a restart.

| Tab | Settings | Stored in |
| --- | --- | --- |
| General | How often prices refresh, launch at login, [update checks](#update-checks), what the menu bar shows (day change, net worth, or a symbol's price), an optional [fallback provider](data.md#market-data-and-stale-prices) of prices and its key, the terminal app and the ⌥⌘M shortcut | App preferences; the menu bar display is `menubar_display` / `menubar_symbol` in the config file; the provider is `quote_provider` / `quote_api_key`, saved with `marketpulse provider key` (the key goes to standard input, never into the command line) |
| Appearance | System, Light, or Dark for the portfolio and Settings windows and their sheets | App preferences (`appearance`) |
| Portfolio | The currency totals are shown in, the account chosen first in a new transaction, and [privacy mode](#privacy-mode) | Config file: `base_currency`, `default_account`, `privacy` |
| Data | Where the portfolio and the settings file are, with **Show in Finder**, the backups kept, and archived accounts to unarchive | — |

Config-file settings are saved with `marketpulse config set`, so the CLI and TUI see
the same values. The default account is chosen first when you [record a transaction](#recording-a-transaction)
and saved by name (by id for a name made only of digits, which the CLI reads as an id);
an id or account type written by the CLI works too. In the demo, Settings is read-only. The menu bar's
popover keeps the colours of your MarketPulse terminal theme (`marketpulse theme set`), a little stronger
where a theme's own would be too faint to read.

## Update checks

The app downloaded from GitHub Releases checks for a newer version at most once a day,
while it runs. When there is one, the portfolio window shows a banner, the app menu
gains **Update Available**, and the menu bar popover gets a line. Each offers the release
notes and **Copy install command**: the [one-line install](install.md#update) for that
version (with `--dir /Applications` if the app runs from there), to paste into Terminal.
Nothing is downloaded or installed for you, and your portfolio isn't touched. Closing the
banner hides it until the next version. **MarketPulse › Check for Updates…** or
**Settings › General › Check now** checks straight away.

**What's sent:** one HTTPS `GET` to
`https://api.github.com/repos/BrendanH18/Marketpulse/releases/latest`, with the headers
`Accept: application/vnd.github+json` and `User-Agent: MarketPulse/<app version>`, plus
the standard `Accept-Encoding` and `Accept-Language` headers macOS adds. No cookies,
identifiers, portfolio data, or settings. GitHub sees your IP address, as with any
request. The answer is only compared with the app's version.

**Turning it off:** **Settings › General › Check for updates automatically**. Off means no
request at all, including **Check now**. The demo never checks. Copies built from a checkout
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
    since Nov 21, 2025, with $71,472 added". Sometimes that can't be known: an exchange rate is missing,
    an account with deposits doesn't track its cash, or money was recorded or corrected after its date,
    such as an older account you add later. Then it gives no percentage and no colour, and the tooltip
    says why.
  - **Worth a look** lists what needs attention, if anything does: a triggered alert, an account
    over its contribution room or overdrawn, a GIC about to mature, an old valuation, targets you're
    far from, or something wrong in the ledger. Click one to go where you can put it right.
  - **Accounts** adds up to your net worth. **What moved today** gives the four holdings that moved
    it most, in dollars, and what the others add up to, with the interest on GICs and bonds.
    **Latest activity** is your last five transactions, and **Allocation** your asset classes with their
    targets. Click an account, a holding or a transaction to open it in its own workspace.
  - Today's change is what prices did since the markets' last close, at today's exchange rates. What
    the exchange rates did isn't in it, though it's in your net worth. What you bought today counts from
    that close too, not from the price you paid, and a line under the list says so. Another says when the
    prices come from the offline cache, as the moves may then be an earlier day's. Without a price or an
    exchange rate for something you hold, net worth leaves it out: Worth a look names it, and
    Accounts, Allocation and the popover say it under their totals.
- **Performance:** how you got here, and how fast.
  - The figure is your **gain**: your net worth less the money you put in, over all of your history. The
    green line is your net worth and the grey one the money you put in, so the space between them is what
    you gained. Point at a day, or move to it with the arrow keys, for what you had and what you had put
    in by then. A shorter range adds your time-weighted return over it. In an account that doesn't track
    its cash, a purchase counts as money put in, and a sale or a dividend as money taken out.
  - **How you got to** your net worth is a statement that adds up to it: the money you put in less what you
    took out, the gain on what you still hold and on what you sold, dividends and interest, and account
    fees. Past sales use today's exchange rate, so their gain isn't the one in Tax, which uses each
    trade's own. If rounding to cents would make a fee positive or a deposit negative, the app hides
    the breakdown and explains why. Your net worth and gain are still shown.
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
    `marketpulse backfill` works them out again. If losses reach or exceed the portfolio's full value
    after accounting for deposits and withdrawals, the app shows the date and leaves the time-weighted
    return, largest drop, volatility and calendar returns blank. The net worth line stays visible.
- **Holdings:** what you own and the cash beside it, under the account it's in. Each account has its
  total, and the last row adds everything up to your net worth. A row gives the quantity and the price
  of one, the value and its share of your net worth, the gain on cost, and today's change in dollars
  and percent. **Not grouped** makes one row of a symbol you hold in several accounts, and of each
  currency of cash.

  The controls over the table narrow it to an account, an asset class or a search (⌘F; Escape clears
  it). The last row is then the total of what's shown, with its share of your net worth. Search for an
  account's name and only what that account holds is shown, also when the table isn't grouped. **Clear
  filters** on an empty result brings everything back. Click a column header to sort, within each
  account when they're grouped; Today sorts in dollars, and cash stays under the holdings. The app
  remembers the sort and the grouping.
  A holding without a price reads "No price" and one without an exchange rate "No exchange rate":
  it's never counted as zero, it stays at the bottom however the table is sorted, and the total says
  how many aren't counted. A price from the offline cache is marked "cached". A choice that leaves rows
  out is in bold, with **Clear filters** (✕) after it.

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
  out the gain on cost when there's no room for it.

  **Add asset** adds what the market can't price (`marketpulse asset`): a **GIC or bond**, valued by the
  interest it earns from its start date to maturity, or a **property or other asset** you value yourself, with
  its asset class. The symbol is a short code of your own and can't be one already in your portfolio. From the
  details, or by right-clicking a row, you can **Update value…** of an asset you value yourself (its value is
  the latest one), **Change asset class…** of any symbol, which moves it in Allocation, or set whether it counts
  toward the T1135 estimate in Tax with **Foreign property (T1135)…**
  ([`marketpulse asset foreign`](usage.md#foreign-property-form-t1135)): **Decide by listing** (the default:
  market-priced symbols listed outside Canada count; GICs, assets you value yourself, crypto and cash don't),
  **Counts as foreign property**, or **Doesn't count**. A listing linked to another with `marketpulse tax link`
  shares its pool's setting, so the sheet saves it on the pool symbol and says so.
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
    than 100%, the part without a class is on a row of its own. **Record a purchase…** opens the transaction form
    for you to fill in. Escape clears the amount, and so does starting or leaving the demo. A note under the plan
    says when it leaves out something without a price, or uses prices that are out of date. In the terminal,
    it's `marketpulse allocation --invest`.
  - These are suggestions only; MarketPulse never places trades. When a negative balance, such as overdrawn
    cash, puts a class below 0% or above 100%, the bars are left out with a note; the numbers stay.
- **Activity:** every transaction, newest first, a line each: its date, type, symbol, quantity and
  price, account, note, and amount in the currency it was in, with the exchange rate your broker
  charged under it when one was recorded. **+** is money that came into the account (sells, deposits,
  income) and **-** money that left it (buys, withdrawals, fees). Reinvested dividends and transfers move
  shares rather than cash, so they have no sign. A narrower window leaves out the note, and the
  narrowest puts each transaction on two lines. With one account, or filtered to one, its name isn't
  repeated on every line. Beside the details there's room for the quantity alone: its tooltip has the price.
  - Filter by account, by type and by date (this year, the last 12 months, or any year with an entry), or
    search by symbol, type, note, account name, or date (as displayed or YYYY-MM-DD). Capital letters and
    accents make no difference. **Clear filters** (✕) brings everything back. Click the Date, Type, Symbol
    or Account header to sort.
  - The line under the table counts what's listed, and adds up the money in and out when it's all in one
    currency, with the fees on your trades, which a trade's own amount leaves out. Select several rows with ⇧ or ⌘
    to add up only those.
  - Select a transaction for its details: everything recorded about it, and links to its holding and to
    everything about its symbol. They're beside the table, or over it when the window is under 960 points
    wide.
  - **Edit…** opens it in the form it was recorded with; so does double-clicking it. The type can't
    change. Buys, sells, deposits, withdrawals, dividends, interest and fees can be edited; of a transfer,
    only its market price, the price's currency and the exchange rate. To change anything else, delete the entry
    and record it again.
  - **Duplicate…** opens the form with the same details, dated today and without that day's exchange
    rate. A zero price stays zero on a buy, sale or reinvestment. Nothing is recorded until you save.
  - **Delete…**, or the Delete key, removes it after a confirmation. A change that would leave a sale of
    more than was held at the time is refused, with the reason, and nothing is changed. All three are also
    in the row's right-click menu.
- **Accounts:** each account with its type and institution, what its holdings and its cash are worth,
  today's change, its gain on cost, its share of net worth and its value, ruled off with your net worth.
  A narrower window leaves out holdings and cash, then the gain. "—" means that a price or an exchange
  rate is missing. Shares are left out when there's one account, or while an account's balance is
  negative.
  - Select an account for its details: its cash in each currency, the contribution room left for its type,
    and its largest holdings and latest transactions. Click one of those to open it. **Show in Holdings**
    opens the account with the previous search and asset class cleared.
  - **Edit…** renames it or changes its type, currency, institution, or cash tracking. **Archive…** in the
    same sheet hides an account after a confirmation that says what will happen. If the account was changed
    in another window, or the portfolio restored from a backup, since the sheet opened, the change is
    refused and nothing is saved.
  - **Contribution room** shows what's left for a TFSA, RRSP and FHSA, over a bar of what was used since
    January 1 of the year you entered. It's red when you've over-contributed.
    **Set…** or **Update…** enters the room CRA reported for January 1 of a year (`marketpulse accounts
    room`), in Canadian dollars. Foreign-currency cash contributions and eligible TFSA withdrawals use
    historical CAD exchange rates; if one is missing, Accounts and Tax say so instead of showing room.
    If an in-kind transfer has no market price, **Show transfers** opens Activity on them, to enter it.
- **Watchlist:** the symbols you follow, with today's prices as a line, today's change and the price.
  Beside each, how many you own, and how far its price is from the nearest of your alerts on it ("4.9%
  below your 150.00 alert").
  - Add a symbol at the end of the list. Ones the app already knows are suggested as you type, without
    going online.
  - Drag a row, or press ⌥↑ and ⌥↓, to put the list in the order you like. The menu bar and the terminal
    use the same order.
  - Press Delete, or right-click, to remove a symbol. **Undo** in the message that follows puts it back
    where it was.
  - **Alerts** are under the list, each in words with its note, the listing's price now, and whether it's being
    watched, was triggered (and when), or is paused. A triggered alert starts watching again by itself once
    the price is back on the other side. Double-click one to change its level or its note, and right-click
    to pause or delete it. Set a price alert in the currency the listing trades in, even if you recorded
    the purchase in another currency. The sidebar counts triggered alerts.
- **Income:** dividends, reinvested dividends and interest, at today's exchange rates: this year's
  total, the last 12 months' and what that makes a month.
  - The chart has a bar for each of 12 months. The current one is lighter, since it isn't over. Point at a
    month, or use ← and →, to read its amount above the chart, and click it to list its entries in Activity.
  - **By holding** says where it came from: over the last 12 months, as a yield on cost (what each unit
    paid, as a part of its average cost), as a share of the total, and since your first entry. Click a
    holding to open it, also one you've sold. Income in a currency without an exchange rate is left out,
    and a note says which.
- **Tax:** the year's capital gains as a statement that adds up: proceeds less cost base, plus any
  denied losses, is the net gain, and half of it is taxable. The figures are `marketpulse tax`'s: a pooled
  cost base across your taxable accounts, and each trade day's exchange rate. Pick the year at the top;
  a year with foreign property and no sale is listed too. Then, each starting with its answer:
  - **Needs attention**, when the ledger lacks something these figures need or doesn't add up, with **Edit…** where a
    transfer's price would settle it.
  - **Sales left out**, when there are any: a sale without an exchange rate or a transfer price isn't in the
    totals. It lists the transactions behind it, what each one needs, and **Edit…** for those the
    app can edit.
  - **Sales by security:** click one for each of its sales, with its full fractional quantity and rate.
  - **Denied losses**, when there are any, with the reason: what was bought back and still held.
  - **Before year end:** what selling everything you hold in a taxable account today would do, as
    [`marketpulse tax plan`](usage.md#plan-sales-before-year-end) works it out. The largest loss comes first,
    with the part of a loss that a purchase in the last 30 days would deny and the first day you could
    claim all of it. It says the last day to sell for the year and the first day you could buy
    back without losing the loss. A holding with no price says so instead of a gain, and a
    cached price is marked. The plan uses the prices from when the report loaded; if they can't
    be fetched or read from the cache, the rest of the report still shows. Nothing is recorded.
  - **Foreign property (T1135):** whether you likely have to file, and the highest cost in the year, in CAD.
    A missing exchange rate can make it incomplete, and then it says so.
  - **Contribution room:** what's left in each registered account, and how it was worked out.

  **Export CSV…** saves the year's sales for your accountant (`marketpulse tax --year YYYY --csv FILE`).
  The report loads when you open the workspace and again after the portfolio changes; **Recalculate**
  fetches exchange rates and the plan's prices again. Sales in archived accounts still count, as they do
  for CRA, but the account is shown only as "Archived account". The figures are
  estimates, not tax advice: check them against your T5008, T3, and T5 slips.
- **Automation:** whether prices are current, today's value and a backup are saved and price alerts are
  on, then where prices come from, the latest runs and the backups. What went wrong comes first.
  See [Automation](#automation).

## Recording a transaction

**⌘N** records a transaction from anywhere in the app. Buy, Sell, Dividend and Deposit are at the top of the
form, and the menu beside them has the rest: withdrawal, interest, fee, reinvested dividend (DRIP), in-kind
transfer between your accounts, stock split (new shares for old, such as 2 for 1, or 1 for 10 for a
consolidation) and return of capital. The form shows only the fields that type uses.

- **Account:** your only one, the only one that holds the symbol when the form opens with one, the one Holdings or
  Activity is narrowed to, the default one from **Settings › Portfolio**, or the one your latest entry is in.
- **Symbol:** as you type, it suggests symbols you hold, watch or have traded, without going online. Click
  one, or use ↓ and ↑ and press Return.
- **Quantity:** for a sale or a transfer, how many the account holds, and **All** to fill that in.
- **Price:** **Use 455.20** fills in the latest price the app has. It's only a suggestion, and only for
  today's date; nothing is filled in by itself.
- **Currency and exchange rate:** they appear when the symbol's currency isn't the account's, when the account
  holds the symbol in another currency than it trades in, or with **Different currency or rate**. Left blank, the
  currency is the one in the field's hint. Purchases, sales, reinvestments and returns of capital use the
  account's recorded currency for that symbol, even after the last shares were sold. For a new symbol,
  the app uses its listing currency. The form warns about an entry in a different currency because the
  ledger doesn't convert it. It also warns before a transfer to an account that has the
  symbol in another currency. These warnings still work after shares have passed through several
  accounts, even if the original account is archived.

The line ruled off above the buttons says what will be saved and what it comes to: "Buy 10 XEQT.TO at 42.00 CAD
+ 9.99 fee", in Everyday TFSA, 429.99 CAD. What it says is exactly what's saved. When the app can't tell the
currency without looking up a quote, as for a symbol you've never held or watched, the line has none, and the form
says that it's looked up when you save. If something is missing, Save says what beside its field.
**Save and add another** (⇧⌘Return) keeps the form open, with the same type, account and date, for the next one.

A transfer between a registered and a non-registered account needs the market price on its date, because
tax treats it as a sale (or a new cost base); between two accounts of the same kind, shares move at cost
and no price is needed. A sale, transfer or split is checked against what the account
held on its date: one of shares it didn't hold yet, or that a later sale needs, is refused
with the reason, and a backdated sale of shares held then is accepted even if they've
been sold or consolidated since.

Number fields accept your system's format (`12,5` in French or German, as well as
`12.5`). When an entry could be read more than one way, such as `1.000`, the form
shows how it reads it before you save.

The optional **Exchange rate to CAD** is for a buy, sell, DRIP, deposit, withdrawal, in-kind transfer or
return of capital in another currency than CAD. Enter the rate from the broker's confirmation,
in CAD for 1 unit of the currency; it is sent as `--fx-rate`, and
[used in CAD calculations](usage.md#the-fx-rate-your-broker-charged). Editing a buy, sell, deposit or
withdrawal with a recorded rate sends the field: clearing it, or changing the currency to CAD, removes the
rate (`--fx-rate ""`). Changing the currency while keeping the old rate is refused in the form, since that
rate is for the old currency: enter a new one or clear it.

Transaction saves have a unique request identity. If the command fails after saving,
the app checks its receipt and confirms "Transaction recorded. Its confirmation failed."
If it cannot check the outcome, the form keeps the original entry locked and offers
**Retry save**, which reuses the same request and cannot add a duplicate. When a receipt
check confirms nothing was saved, you can correct or cancel the entry normally. If you
force-quit during an uncertain save, check Activity before entering it in a new form.

Some things stay in the terminal: changing a transfer's accounts, symbol, quantity or date, editing a DRIP, a
split or a return of capital (the app records and deletes them), and rebuilding the saved history
(`marketpulse backfill`).

## Importing a CSV

**⌘I** asks for a file, then shows what importing it would do; nothing is saved until you click **Import**.
First come the numbers: how many transactions are new, how many are already in your ledger, how many
lines can't be read, and the accounts it would create. Then each line that's skipped, with the field at fault,
its value and the reason, and the ones that are duplicates, with a one-line summary of the entry you
already have.

The preview runs the real import against a temporary copy of your
ledger, so it reports exactly what Import will do. The app imports its own copy
of the file taken when you chose it, so later edits to the file don't apply.
**Default account** is for lines that don't name one. **Broker format** detects Questrade activity
exports and Wealthsimple statements from the header row (or choose one), and the preview names the
format it used; changing either previews again. See [Import and export](usage.md#import-and-export) for
what each broker profile reads and skips. Importing adds the new entries, leaves out the ones it can't
read, and takes a safety backup first. **⌘E** exports the ledger.

## Privacy mode

⇧⌘H, the eye in the toolbar or the popover, or **Settings › Portfolio** hides how much you have, for
when someone can see your screen. The rule is the same in every workspace and its details, in ⌘K, the menu
bar and its popover, tooltips, and what VoiceOver reads:

- **Hidden**, as "••••": amounts, quantities, what you paid, contribution room, and shares of net worth or of
  your income, since one known amount and its share give away the rest. The price of a GIC or of an asset you
  value yourself is hidden too: it's all of what you have in it.
- **Still shown:** market prices, percentage changes, returns, gains in percent and yields, dates, and names.
- What would draw or tell the hidden figures isn't there at all: the lines on Overview, Performance and the
  popover, the bars of Income and of contribution room, the asset classes on Allocation and Overview, what the
  ledger checks found, whether a T1135 is due, and the values in a CSV's skipped lines.

The form that edits or duplicates an entry shows that entry's own figures, so you can correct them. The setting is
the terminal's too, which masks its amounts. CSV and JSON exports always contain the original data.

## Archived accounts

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
| ⌥⌘I | Show or hide the details of what's selected in **Holdings**, **Activity** or **Accounts** (**View** menu) |
| ⌃⌘S | Show or hide the sidebar (**View** menu) |
| Space / Return | Open the details of what's selected, and Space closes them; Return edits the selected transaction in **Activity**, or opens its details when it can't be edited, and either one edits a selected alert |
| Escape | Close details that are over the table, or clear the selection |
| ⌥↑ / ⌥↓ | Move the selected symbol up or down in **Watchlist** |
| ← / → | Go from month to month in **Income**'s chart; Return lists that month's entries |
| ⌘, | Settings |
| Return / Esc | Save / cancel in every form. ⇧⌘Return saves a transaction and starts another. While a symbol suggestion is highlighted with ↓, Return picks it instead |
| Delete | Delete the selected transaction in **Activity** or alert (asks first), or remove the selected symbol from **Watchlist** |

With **Keyboard navigation** on (System Settings › Keyboard), Tab reaches every button and field. VoiceOver
names every icon-only button, reads each chart as a summary (the value line's figures, then a day at a time as
you adjust it, with what was recorded; each asset class's share; income's total and best month, then a month at
a time as you adjust it), with an audio graph of the value line, and reads an account, recent transaction, or
tax row as one line. The Holdings and Activity tables read row by row, each figure after its column's name.
Gains and losses always carry a sign or the words "gain"/"loss", never colour alone. The window's text colours
meet WCAG AA contrast (4.5:1) in light and dark appearance, including on tinted banners;
`tests/test_palette_contrast.py` keeps it that way. With **Reduce motion** on, the value line changes range
without moving. VoiceOver reads confirmations such as "Transaction recorded", errors, and what a form still
needs as they appear. Confirmations close by themselves after a few seconds (not while the pointer is over
them), and errors stay until you close them.

## Automation

When it opens, and after every change you make, the app shows your ledger straight away
with the prices it already has, then refreshes them in the background (the bottom of the sidebar says
"Refreshing…"). Saving never waits for the network, and you can keep working
during a refresh.

While the app runs, every refresh checks quotes and alerts, records a daily
snapshot when valuation is fresh and complete, and takes a daily backup when
the latest backup is at least 24 hours old. Missing or stale prices are visible;
stale quotes do not fire alerts or create performance snapshots.

**Automation › While MarketPulse is open** says how each of these stands, in words: "Prices are current" or,
after a while without a refresh, "Prices are due for a refresh", with when they were checked and how often they
are; "Today's value is saved"; how many price alerts are on; and when the latest backup was made, with **Back up
now**. A problem comes before all of it, such as the symbols no
price was found for. The app's own words are in the workspace and the engine's in their tooltips.

**Where prices come from** lists Yahoo and, if you set one up, the fallback
provider: whether it's working, when it last did, and how many prices it gave on the last refresh. When
prices come from the offline cache, the first line says how many and how old the
oldest is. A stale price in **Holdings** has a tooltip giving its age, and a price from
the fallback names its provider. See [market data and stale prices](data.md#market-data-and-stale-prices).

If the portfolio window's data can't be refreshed, the menu bar falls back to
`marketpulse status --json` and keeps working; the window shows the error.

Closing the window leaves the menu bar running. Click the Dock icon, choose **Window › Open MarketPulse** (⌘0),
or click **Open MarketPulse** in the menu bar popover to bring it back. Quitting the app stops its maintenance
timer. Only enable **Settings › General › Launch at login** if you want that behavior. For a terminal worker or
an external scheduler:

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

In the app, **Automation › Recent runs** lists the newest 20 runs: when each ran, what started it (**App
refresh** or **Automation runner**), what it did (took a backup, triggered alerts, couldn't get some prices) and
whether it succeeded or failed, with why. The line above the table counts every kept run, and says when
the last failure was. The list comes from the snapshot's `automation_history` field and updates
with each refresh. **For scripts**, at the end, has the command to run it all with the app closed, and where the
engine is that the app runs.

**Automation › Backups** lists the backups on this Mac, newest first, with why each was taken and its size. The
file's name is in the row's tooltip, and **Show in Finder** in its right-click menu selects the file.
**Restore…** previews a backup first: it validates the backup and compares account counts, transaction
counts, and latest transaction dates with the ledger you have now. If the backup changes before you restore
it, choose **Preview again** to review the updated comparison. After confirmation, the app backs up your
current portfolio, restores the selected backup, and reloads the window
([details](data.md#restore-a-database)).

**Verify backups** checks every backup in the
folder, newest first, the way `marketpulse backup verify --all` does: it runs the
restore preflight (integrity, foreign keys, MarketPulse tables and schema version) on a
temporary copy of each file. The table gains a **Check** column (**Can be restored**, or
**Can't be restored** with the reason), with the overall result under it. The check runs in the
background, so the window stays usable, and it never changes the ledger or the backups. The demo has no
backups to verify.

## Read-only demo

In the app, choose **Help › Explore a Demo Portfolio** (or the option on the welcome
sheet). The window and menu bar switch to a fictional portfolio with a "Demo" banner
and a **Leave the demo** button; writes, refreshes on a timer, and the terminal are off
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

## The desktop JSON

The app gets everything from `marketpulse desktop` commands that print versioned JSON, and saves with the
ordinary commands. Scripts can use both; [integrations](usage.md#integrations) has the commands made for them.
The JSON holds the amounts even in privacy mode, as `status --json` does.

- **`desktop snapshot`** is the whole portfolio. With `--cached`, it's what the app shows before a refresh: the
  same JSON from saved prices and exchange rates, with `cached` set to `true`. It makes no requests, checks no
  alerts, records no snapshot and takes no daily backup; the refresh does all of that. Prices less than
  10 minutes old count as current. With `--demo`, it's the demo's.
- **A position** gives its `price` in the holding's `currency`. Its `listing` gives the original quote's
  `price` and `currency` for alerts, or `null` when no quote is available.
- **An activity row** has `fx_rate`, the rate the broker charged (CAD per unit) or `null`; `value`, which is
  unsigned; and `direction`, 1 for money that came into the account, -1 for money that left it and 0 for an
  entry that moves none. Its `revision` goes back with an edit or a deletion (`txn edit --revision`, `txn delete
  --revision`), so an entry that changed since is refused with "has changed since it was loaded" instead of
  being overwritten; refresh and try again. When a purchase or reinvestment first established the holding,
  `next_book_currency` gives the currency to compare it with during an edit. It's empty if no more shares
  came in. Each account's `closed_currencies` maps symbols it no longer holds to their book currencies.
- **`flows`** is the money put in (+) or taken out (-) on each day the ledger has any, or `null` when it isn't
  known. **`late_flows`** says where the values in `status.history` don't follow those days: an entry made after
  its date counts as less on that date, and as more on the day it was made. Where these don't cancel out, a
  change in value isn't explained by `flows`.
- **`--request-id <uuid>`** makes a transaction command safe to run again: the same ID with another command or
  other arguments is refused. `marketpulse desktop transaction-status <uuid>` returns `recorded` and
  `transaction_id` without fetching prices. Receipts are saved with their entries, stay when an entry is
  edited or deleted, and are included in backups.
- **`desktop tax`** is the Tax workspace's report, and `desktop tax --demo` the demo's. Each row has `missing_rate`,
  `missing_price` and `missing_sources`, the transactions to fix, oldest first, with `transaction_id`, `date`,
  `symbol`, `type`, `currency`, `needs_rate` and `needs_price`. Each year and security counts excluded rows
  in `missing_fx`, and how many need an exchange rate or a transfer price in `missing_rate` and
  `missing_price` (a row can need both). Its optional `plan` holds the figures `marketpulse tax plan` shows:
  `today`, `year`, `last_sale_day`, `buy_back_date`, `base`, `realized_net_gain`, `realized_missing_fx`,
  `realized_missing_rate`, `realized_missing_price`, and `sales` with `symbol`, `symbols`, `quantity`, `acb`,
  `value`, `gain`, `allowed_gain`, `denied`, `clear_date` and `stale`. It's `null`, with `plan_unavailable`
  true, when the plan couldn't be built.
- **`desktop verify-backups`** checks the backups as the app does and prints
  `{version, checked_at, backup_dir, ok, backups: [{name, path, reason, taken_at, size, ok, error}]}`. It exits 0
  whatever the results; `backup verify --all` exits 1 when a backup fails.
- **Messages** the engine words in English also carry a stable code and the values that fill them in, so the app
  can show them in the user's language: the snapshot's `warning_items` (`{code, args, text}`, in the same order
  and with the same text as `warnings`), and `code` and `args` on tax report `issues` and import preview
  `issues`. A code of `""` has no translation and the app shows the English. Fixed text, such as tax notes,
  disposition tags, asset classes and broker skip reasons, is listed in `desktop.BACKEND_STRINGS` and translated in
  `fr.lproj/Backend.strings`. The CLI's output and the English text in the JSON don't change.
