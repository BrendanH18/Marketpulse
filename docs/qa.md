# Native app QA checklist

[Back to the README](../README.md) · [App plan](app-plan.md) · [Native app guide](desktop.md)

For a change to the native app, run only the items the change touches; to verify a
release, run the full checklist. It works for a person or for an agent with computer
use (screenshots, mouse, and keyboard); agents run it using computer use per the global
rule. Everything runs against a fictional scratch ledger: never test against a
real portfolio, and never toggle **Launch at login** on the QA app.

## Set up

```bash
uv sync --locked --dev
uv run --locked python scripts/qa_app.py --fresh      # desktop mode; add --menubar for menu bar mode
"$TMPDIR/marketpulse-qa/launch.sh"                     # opens "MarketPulse QA"
```

Add `--bundled` to build the QA app the way releases ship it, with its own Python
backend ([build guide](desktop.md#build-the-standalone-app)) instead of this checkout's
CLI. Use it for changes to the bundle or to how the app finds its backend, and when
verifying a release.

Add `--empty` to start from an empty ledger instead of the seeded one, as a new user
does (it implies `--fresh`). Only item 17 uses it; rebuild without it for the rest.

`--fresh` resets the scratch ledger, settings, and the QA app's preferences, and the
script quits any QA copy that's still running, so switching between desktop and menu
bar mode always tests the new build. It refuses an `--out` folder that overlaps your real data or
settings, one it didn't create itself, one owned by another user, or one containing symbolic
links, so it can never touch a real portfolio. It builds a separate app (`dev.marketpulse.qa`) with its own data in
`$TMPDIR/marketpulse-qa` (your per-user temp folder), so your installed app, its settings, and `~/.marketpulse`
are untouched. The fictional ledger comes with 60 days of daily net worth up to yesterday, so
Overview's value chart has a line. Wait about 5 seconds for the first refresh (it fetches live quotes).

The seeded ledger has two active accounts (**Everyday TFSA**, **Cash Account**), an
archived **Old RRSP** that still holds MSFT, buys, a sell, a deposit, a fee, a
dividend, a 2:1 split, an always-firing AAPL alert, and a watchlist (NVDA, VFV.TO).

## 3.2.0 CLI upgrade and rollback rehearsal

In a Boat sandbox, from the 3.2.0 candidate checkout, install both CLIs into
separate environments and run the rehearsal.

```bash
git worktree add --detach ../marketpulse-310 v3.1.0
uv sync --locked --no-dev --python 3.11 --project ../marketpulse-310
uv sync --locked --python 3.11
uv run --locked python scripts/check_upgrade_rollback.py \
  ../marketpulse-310/.venv/bin/marketpulse .venv/bin/marketpulse
```

The script creates and cleans up its own temporary data and settings. It
checks that the migration preserves positions, cash, transaction history and
tax dispositions, then restores the automatic pre-upgrade backup into a
clean directory using 3.1.0. Record the output on
[the rehearsal issue](https://github.com/BrendanH18/Marketpulse/issues/197). See the
[rollback instructions](data.md#roll-back-from-320-to-310) for an existing ledger.

## Checklist

Record PASS / FAIL / UNVERIFIED for each item, with what you actually saw (quote
on-screen text). UNVERIFIED means your tool couldn't check it, not that it failed.

1. **Launch.** Desktop mode: the portfolio window opens by itself and the app has
   its Dock icon (dark teal square, mint heartbeat line). Menu bar mode: no window
   at launch. On a second launch the portfolio appears in under a second, while the
   bottom of the sidebar still says "Refreshing…", with no "Cached prices in use" during
   that refresh. The sidebar has three groups (Overview to Watchlist; Activity to Tax, under
   "Records"; Automation), and at the bottom "Updated at …" and "Backed up …". The open
   workspace's name is white on the accent colour while the sidebar has the focus, and dark on
   grey otherwise. The sidebar has it as soon as the window opens, in both modes: ↓ goes to
   Performance.
2. **Overview.** The net worth rests on its line, which runs from the sidebar to a dot at the last
   day and touches the figures on no range. Under it, today's change and the range's: "Up …" or
   "Down …" with "over 6 months" (or "since <date>", or "from <date> to <date>" when the newest
   saved value is days old). With money added or taken out, it says "with $… added" and gives no
   percentage. Moving the pointer along the line turns the figures into that day's: its date, its
   value, its change "that day" and since the range began. A dot and a thin line mark it, the line
   after it pales, and a label on the rule names the day, with what was recorded on a day with a
   tick. Nothing else moves, and leaving brings today back. Click the line: ← and → move a day, ⇧ a
   week, Home and End to the ends, Esc back to today. Changing the range moves the line once, or not
   at all with Reduce Motion. **Worth a look** says "Archived account Old RRSP still holds
   investments or cash…", and clicking it opens Settings › Data. **Accounts** lists only Everyday
   TFSA and Cash Account, and its last row, ruled off, is the net worth. **What moved today** adds
   up to today's change. **Latest activity** shows + / − signs. **Mix** names each class beside its
   colour, with its share. Clicking an account, a holding or a transaction opens it, selected, in
   its own workspace.
3. **Holdings.** No Old RRSP or MSFT row. Search filters. The account filter has no
   Old RRSP. Search for `iShares`, switch to Activity and check the full ledger is visible,
   then return to Holdings and confirm the search is preserved. Search for `no-such-position`
   and choose **Clear filters** to restore all rows and accounts. Choose an asset class, then an
   account: the last row reads "Total" with a share of net worth, and "Net worth" without filters.
   Holdings are under their accounts, the largest first, each account with its totals in bold and
   its cash last; an account can't be selected. Net worth is the one in Overview.
   Value is sorted largest first within each account, with an arrow on its header. Clicking
   Holding sorts A–Z, a second click Z–A; Gain on cost and Today sort largest first, and a
   position with no price stays at the bottom both ways. **Not grouped** makes one row of a symbol
   held in two accounts, with both named. Quit and reopen: the last sort and grouping are kept.
   Privacy mode masks quantities, costs and amounts, also in the tooltips; percentages stay.
   Select a holding: its details open beside the table, ↑ and ↓ move the selection past the
   accounts, and the details follow. The dot and the tick on the 52-week line match the price and the
   average cost written over them. Open an entry and **Edit…** it: the form is that entry's. **Record
   trade…** opens the form with the symbol and the account filled in. Space and ⌥⌘I close the
   details and bring them back, and Escape clears the selection. Select a cash row: its balance and
   exchange rate.
4. **Activity.** BUY and FEE are negative; SELL, DEPOSIT, and DIVIDEND are positive;
   the split shows "×2". No Old RRSP rows. The line under the table reads "+ money in, − money out".
   Clicking Date sorts oldest first, a second click back to newest first; Type, Symbol and
   Account sort too, with entries that have no symbol last. Type › Income leaves only the
   dividend (and any interest or DRIP), and the count under the table follows. With a type chosen, search
   `no-such-entry`: **Clear filters** resets the search, the account and the type.
5. **Accounts.** Exactly the two active accounts, and a "1 archived" link (no names).
   Each shows "…% of net worth" under its value (masked in privacy mode). A contribution
   room row with room entered shows a bar and "… of … used"; privacy mode hides the bar.
6. **Watchlist and alerts.** Add then remove a symbol. It's listed straight away, with
   "Getting its price…" until the refresh ends; a made-up symbol then says "No price yet"
   and can be removed. In Create alert, threshold
   `12,5` shows "Enter a number, like 12.5." (on an English system) and disables
   Create; `1,000` shows "Reads as 1,000". Create an alert, then delete it.
   Watched symbols are rows in one panel; right-click one for **Create Alert…** (the form
   opens with that symbol filled in and the cursor in the threshold) and **Remove from
   Watchlist**. Each alert says Watching, Triggered (with a bell in the caution colour) or
   Disabled, and the sidebar's Watchlist shows a count while an alert has triggered. The alert
   form opens with the cursor in Symbol and says "Enter the symbol to watch." until there is
   one.
7. **Income.** Month labels read like "Nov 25". A line above the chart gives the 12-month
   total and the monthly average (masked in privacy mode). Pointing at a bar shows its month
   and amount; the current month is lighter and its callout says "Month to date".
8. **Automation.** "Back up now" shows "Safety backup created". **About MarketPulse**
   shows the app version, "MarketPulse <version> · Python <version>" for the backend,
   and Runs: "Bundled with the app" with `--bundled`, otherwise "MARKETPULSE_CLI override".
   **Recent runs** lists the refreshes newest first, each "App refresh" and "Succeeded",
   with totals above ("N runs kept · N succeeded, 0 failed"). (None says "Backup taken":
   opening the ledger takes the daily backup before a run can, so a run takes it only when
   that startup backup was skipped; the bridge check covers the label.) Run `marketpulse automation run --once --quiet`
   with the QA app's environment and refresh: a new "Automation runner" entry appears in
   Recent runs.
   **Verify backups** shows a spinner and "Verifying backups…" while the window stays
   usable, then an overall result ("All N backups can be restored.", or "The backup can be
   restored." for one) and a row per backup with its date, reason, file name and "Can be restored".
9. **Record a transaction (⌘N).** The account picker has no Old RRSP. Record a BUY
   of AAPL in Everyday TFSA with the currency left blank ("Automatic"); Activity
   shows it in US dollars, negative. The sheet opens with the cursor in Symbol. Typing `aa`
   suggests AAPL under the field: click it, or press ↓ then Return, and the field reads AAPL
   without saving. Once the entry can be saved, the line above **Save** reads like "Buy 1
   AAPL at 230.00 = 230.00 in Everyday TFSA" (no currency code while it's blank; with USD
   typed, "… USD"), and privacy mode masks its amounts. The sheet closes as soon as the entry is saved, even
   with Wi-Fi off or a refresh running. **File › Record Transaction…** opens the same sheet,
   also with the window closed.
10. **Import (⌘I).** Choose the sample CSV path the script printed (⌘⇧G to type
    the path), Broker format Auto-detect, default account Everyday TFSA, Preview:
    "Detected format: Generic CSV", 2 new, 0 duplicates, 2 skipped, new account New
    FHSA. The Skipped lines table shows line 3 (account, Old RRSP, archived) and
    line 5 (date, 2024-13-40, invalid date). Import shows "Imported 2 entries…".
    Previewing again shows 0 new, 2 duplicates, and the Duplicates disclosure lists
    lines 2 and 4 with a one-line summary each.
    - **Questrade:** import the printed `questrade-export.csv` with Auto-detect and
      "Use accounts named in the CSV": "Detected format: Questrade", 8 new, 3 skipped
      (line 6 amount -22.00 reversal; lines 8 and 12 type, with the reason), new
      accounts Questrade Individual TFSA 90001234 and Questrade Individual margin 90005678.
      Import, then check Holdings: XEQT.TO 100 in the TFSA, AAPL 3 in the margin account.
    - **Wealthsimple:** choose `wealthsimple-export.csv`, Broker format Questrade,
      Preview: the error says the file doesn't look like a Questrade export. Switch to
      Auto-detect, default account Everyday TFSA, Preview: "Detected format:
      Wealthsimple", 7 new, 2 skipped (lines 6 NRT and 9 LOAN). Import, then check
      Activity shows BUY XEQT.TO and BUY AAPL in CAD.
    - With privacy on, the Value column and duplicate summaries are masked.
11. **Privacy.** The eye button masks amounts as "••••" and hides charts, on Overview the line, its
    ticks and the range picker; toggling back restores them.
12. **Menu bar.** The waveform item opens a popover with net worth, today's change, a 30-day
    line, accounts (no Old RRSP) with today's change, their value and a total ruled off, the three
    holdings that moved the portfolio most, in dollars, and only the watched symbols you don't own.
    It lists an alert only once it has triggered. Pointing at the line turns the figure into that
    day's, with its date and change, and the line after it fades; moving off brings today back. The
    eye hides the line and every amount. **Open MarketPulse** brings the window forward. The eye,
    refresh and **…** buttons work, and a spinner takes the refresh arrow's place while one runs;
    **…** has **Record Transaction…**, **Find Anything…**, **Open in Terminal**, **Settings…** and
    **Quit MarketPulse**. The window's toolbar **…** has **Import CSV…**, **Export Ledger…**, **Back
    Up Now**, **Open in Terminal** and **Settings…**.
13. **Reopen.** Close the window (⌘W) and click the Dock icon: exactly one window
    returns. Minimize (⌘M) and click the Dock icon: it restores. **Window ›
    Open MarketPulse** (⌘0) also brings it back.
14. **General.** No crash, hang, endless spinner, clipped or overlapping text, or
    unreadable contrast. Note anything that looks unfinished. Confirmations such as
    "Transaction recorded" close by themselves after about 5 seconds, but not while the
    pointer is over them; errors stay until you close them. Every banner (error,
    confirmation, update, demo) lines up with the page under it. The
    bottom of the sidebar gives the time of the last update, with its date and seconds in the
    tooltip.
15. **Failed transaction save.** With a QA-only CLI wrapper, let a transaction
    command finish successfully, then return an error. Save a fictional deposit:
    the sheet closes, the message reads "Transaction recorded. Its confirmation
    failed.", and Activity contains exactly one entry. Repeat while the wrapper
    also fails `desktop transaction-status`: fields and Cancel stay disabled,
    **Retry save** remains available, and the sheet cannot be dismissed. Restore
    the wrapper and retry: exactly one entry remains. Also reject a transaction
    before executing it while leaving receipt checks working: the form unlocks
    for correction/cancellation and Activity has no new entry. Never change the
    real CLI or point the wrapper at a real ledger.

16. **Fresh install** (release verification only). Only in a new, throwaway macOS
    user account (System Settings › Users & Groups), never your own: the DMG route
    launches from Finder, which can't set `MARKETPULSE_DATA`, so the app uses that
    account's `~/.marketpulse`, which must hold nothing real. Check macOS 14 and macOS
    15 or later when you can, and delete the account afterwards. Run the one-line
    install from the [install guide](install.md) for the release under test, with
    `--version` and `--no-open`: it prints "Checksum verified" and installs to
    `~/Applications`. Open it on scratch data with
    `S=$(mktemp -d); open --env MARKETPULSE_DATA="$S" --env MARKETPULSE_CONFIG="$S/config.toml" ~/Applications/MarketPulse.app`:
    it opens with **no security dialog**. **About MarketPulse** shows that version and
    "Bundled with the app". Then delete the app, download the DMG in Safari, and follow
    the guide's DMG steps: macOS blocks the first launch, **Open Anyway** (macOS 15+) or
    Control-click › Open (macOS 14) opens it, and later launches don't ask. Finally,
    follow the guide's Uninstall steps. (Tampered downloads are covered by
    `tests/test_install_script.py`.)

17. **First-run onboarding.** Build with `--empty` and launch. The window opens with
    a **Welcome to MarketPulse** sheet offering **Create your first account**, **Import
    a CSV**, and **Explore a demo portfolio**, and saying the portfolio stays on this
    Mac in the scratch `data` folder the script printed. The copy has no terminal
    commands. **Not now** closes it, and relaunching (quit with ⌘Q first) doesn't show
    it again; **Help › Welcome to MarketPulse** does. Then, from the welcome each time:
    - **Explore a demo portfolio:** a "Demo portfolio · Fictional data · Read-only" banner
      with **Leave demo**, three fictional accounts, ⌘N and the import and export commands
      disabled, and a menu bar title starting with "Demo". The scratch `data` folder is
      unchanged afterwards (`ls -l` before and after). **Leave demo** returns to the
      empty ledger.
    - **Import a CSV:** a file panel opens; choose the sample CSV. The preview runs, and
      importing adds the rows and creates their accounts.
    - Rebuild with `--empty`, then **Create your first account:** the account form opens,
      and the new account appears on Overview. Changing **Show totals in** to USD before
      that makes Overview's subtitle end "in USD".
    With the seeded ledger (no `--empty`), the welcome never appears by itself. With the
    **Record transaction** sheet open, **Help › Welcome to MarketPulse** shows the welcome
    as soon as you cancel that sheet, not on top of it.

18. **Restore a backup.** In **Automation**, **Back up now**, then record a deposit
    (⌘N). **Backups** lists the new backup first ("Backed up by you"), with its date,
    time, and size. The magnifying glass shows it selected in Finder. Click **Restore…**
    and check the comparison: both ledgers show the same account count (including the
    archived account), the current ledger has one more transaction, and the dates match
    the latest entry in each ledger. The preview says your current portfolio is saved
    first. **Cancel** keeps the deposit and creates no pre-restore backup. Open the
    preview again. With the QA CLI pointed at the same scratch ledger, edit the
    deposit amount and confirm in the app. The app asks you to preview again, the
    edit is retained, and there is no pre-restore backup. Choose **Preview again**
    and confirm. The window reloads, says "Restored the backup from
    <date>…", the deposit is gone from Activity, and a "Before a restore" backup is now
    first in the list. Restore that one and check the edited deposit is back. In the scratch
    `data/backups` folder only, create `marketpulse-20000101-000000-manual.db` containing
    plain text, refresh, and select **Restore…** on that backup. The preview shows the
    validation error, Restore is unavailable, and **Cancel** closes the preview. Choose
    **Backup check › Verify backups**: the overall result says "1 of N backups can't be
    restored.", that file's row says "Can't be restored" with the reason, the others say
    "Can be restored", and the folder holds the same files as before (no `-wal` or `-shm`
    files beside the backups). In the demo, **Backups** says the demo has none, and
    **Verify backups** is unavailable with "The demo has no backups to verify."

19. **Settings and appearance.** **MarketPulse › Settings…** (⌘,) opens a window with
    General, Appearance, Portfolio, and Data tabs; **Settings…** in the popover's **…** menu and
    **Automation › Open Settings…** bring back the same window. Each of the following applies without
    a restart:
    - **General:** set **Refresh quotes every** to 2 minutes; **Automation** now says
      "Every 120 seconds". Set the menu bar to **A symbol's price**, enter `xeqt.to`, and
      **Set**: the menu bar shows XEQT.TO's price. Leave **Launch at login** off.
    - **Appearance:** **Light** turns the portfolio window, Settings, and the ⌘N sheet
      light; **Dark** turns them dark; **System** follows System Settings › Appearance.
      In Light, visit every workspace and open each sheet (⌘N, New account, Create alert,
      Import, Welcome): all text, chart colours, warnings ("Archived account Old RRSP…")
      and errors are readable. The menu bar popover keeps its terminal theme.
    - **Portfolio:** **Show totals in** USD makes Overview's subtitle end "in USD". **Default
      account** Cash Account preselects it in ⌘N. **Hide amounts** masks amounts as
      "••••", the same as the eye button. `marketpulse config` (with the QA app's
      `MARKETPULSE_CONFIG`) shows the new values.
    - **Data:** the portfolio path is the scratch `data` folder; **Reveal in Finder**
      selects it. **Show Backups…** opens **Automation**.
    Quit and relaunch: every setting is kept. In the demo, General, Appearance, and Portfolio say
    "Settings are read-only" and their controls are disabled.

20. **Update check.** The QA app reads the fictional release in the scratch folder's
    `update-feed.json` (v99.0.0) instead of GitHub. After launch, the window shows
    "MarketPulse 99.0.0 is available." with **Release Notes** and **Copy Install Command**;
    the app menu has **Update Available: MarketPulse 99.0.0…** and the popover has a
    "MarketPulse 99.0.0 is available" line. **Copy Install Command** says it was copied,
    and the clipboard holds `curl -fsSL https://github.com/BrendanH18/Marketpulse/releases/download/v99.0.0/install.sh | bash -s -- --version v99.0.0`
    (don't run it). Closing the banner (×) hides it in all three places, also after a
    relaunch; **Check for Updates…** brings it back and Settings says "MarketPulse 99.0.0
    is available." Turn off **Check for updates automatically**: the banner and menu item
    disappear and **Check Now** is disabled. In the demo, no banner appears.

21. **Edit and delete transactions.** In **Activity**, right-click the AAPL sell (Cash
    Account) and choose **Edit…**. The sheet reads "Edit transaction" with Type "Sell"
    (disabled), Quantity 1, Price 230, currency USD, and the sale's date. Set Quantity to 10
    and **Save changes**: the sheet says "Not saved: on <date>, sell of 10.0000 AAPL exceeds
    5.0000 held." and Activity is unchanged. Set it to 2 and save: the window says
    "Transaction updated" and the sale shows +460.00 USD. Double-click the dividend: the
    same sheet opens with its amount (45.5, or 45,5 in French); **Cancel**. Right-click the
    AAPL buy, **Delete…**, **Delete**: the window says "Not deleted: transaction #… would
    no longer add up…" and the buy is still listed. Select the fee and press Delete: the
    confirmation names it (its date, "Fee", the amount, "Cash Account"); **Cancel** changes nothing,
    **Delete** removes it and the totals refresh. On the split, **Edit…** is disabled and
    **Delete…** isn't (don't delete it). In the demo, both are disabled.
    - **FX rate.** Edit the AAPL sell again: **FX rate to CAD** is empty. Enter 1.3612 and
      save: Activity's **FX rate** column reads "1.3612 CAD per USD". Edit it again: the field
      reads 1.3612. Type `EUR` as the currency: the sheet says "This entry has an FX rate for
      USD, and this edit changes its currency to EUR. Enter a new rate, or remove it." and
      **Save changes** is disabled. Type `CAD`: the field disappears; **Cancel**. Edit it once
      more, clear the rate and save: the column is empty. Press ⌘N: a Buy of AAPL in Cash
      Account with the currency blank shows the field, and entering a rate says "Enter the currency this FX rate
      converts, or clear the rate."; a rate of 0 says "FX rate must be a positive number.";
      Dividend shows no field; **Cancel**.

22. **Manage accounts and contribution room.** In **Accounts**, **Edit account…** on Cash
    Account opens "Edit account" with Cash Account, NONREG, USD and **Track cash balance**
    on. Rename it to `everyday tfsa` and **Save changes**: the sheet says "An account named
    'everyday tfsa' already exists." and nothing changes. Pick another type: a caution
    about tax and contribution room appears; pick NONREG again. Rename it to `Spending`
    and save: the window says "Account updated" and Overview, Holdings, Activity and the
    ⌘N picker show Spending. **Edit account…** › **Archive…**: the confirmation says
    Spending will be hidden everywhere and left out of totals, that its transactions are
    kept, and that snapshots pause while it still holds investments or cash. **Cancel**
    changes nothing. Archive it: Spending is gone from every workspace, picker and the menu
    bar, a warning says it still holds investments or cash, and the link reads "2
    archived". The link opens **Settings › Data**, where **Archived accounts (2)** expands
    to Old RRSP and Spending; **Unarchive** Spending brings it back everywhere. Under
    **Contribution room**, TFSA reads "Not set yet"; **Set…**, keep this year, enter
    `7000`, **Save room**: the row reads "From 7,000.00 on January 1, <year>" with 7,000.00
    remaining. **Update…** opens with that year and 7000 filled in. In the demo, Edit,
    Archive and Set are disabled.

23. **Tax.** Open **Tax**. After "Working out your capital gains…", the latest sale's year is
    selected and **AAPL** is listed with 1 sale from **Spending** (Cash Account renamed
    in item 22; the sell edited in item 21).
    Its gain is positive, and **Net capital gain** matches the year's "Net gain" from
    `MARKETPULSE_DATA="$TMPDIR/marketpulse-qa/data" MARKETPULSE_CONFIG="$TMPDIR/marketpulse-qa/config.toml" uv run marketpulse tax`
    (live exchange rates, so compare the two, not a fixed figure). **Taxable capital
    gain** is half of it. Expand AAPL: the sale shows "Sale · 2 units · USD at" a rate.
    MSFT in the archived Old RRSP never appears. **Contribution room** shows the TFSA
    room from item 22 with how it was worked out. The notes at the bottom say the figures
    are estimates and not tax advice. **Export CSV…** suggests
    `marketpulse-capital-gains-<year>.csv`; save it, then open it: one AAPL row with the
    same proceeds, cost, and gain. Turn on privacy (eye button): every amount and unit
    count shows ••••. Turn it off. Record a buy of 1 AAPL in Spending dated today:
    Tax reloads by itself; nothing else changes. Record a sale of `0.000125` AAPL in Spending:
    its expanded detail shows "0.000125 units", preserving every decimal, and privacy
    still masks it. In the demo, **NVDA** has 2 sales across the available years (use the
    year picker if they fall in different years), the first marked superficial, and
    **Denied losses** explains it ("bought 15 within 30 days … held 65"); **Export CSV…**
    is disabled.
    - **Before year end:** Below the year's gains, **Before year end** shows the last
      day to sell for this year, the date to wait for before buying back, and the net
      gain so far, matching `marketpulse tax plan` against the same scratch data and
      config. AAPL in Spending is listed with its cost base and gain or loss. In the scratch
      ledger, record a deposit of CAD 1,000 and a buy of 10 XEQT.TO at CAD 60 in
      Spending, both dated 60 days ago (XEQT.TO trades well below 60), then a buy of 2
      XEQT.TO in Everyday TFSA dated today. After Tax reloads, XEQT.TO is listed
      with a loss, a **Denied** amount and a **Full loss from** date, rows run from the
      largest loss down, and the note explaining "Denied" appears; the figures match
      `marketpulse tax plan`.
      Record a buy of 1 `ZZZQA.TO` (no quote) at CAD 10 in Spending: its row is last and
      reads "No price". With privacy on, the cost base, gain, denied amount, unit
      counts and net gain show ••••; the dates still show. In the demo, the section
      lists NVDA at a gain. Repeat in French: the section, its column headings and
      notes, and VoiceOver's reading of a row are in French.
    - **In-kind contribution:** In the scratch ledger, record a purchase of 10
      XEQT.TO at CAD 40 in Spending. Transfer 3 shares to the TFSA with a
      CAD 42 market price. Confirm both Accounts and Tax show $126 less room,
      matching `marketpulse tax --room --details` against the same scratch data.
      In the same scratch ledger, run `marketpulse transfer XEQT.TO 1 --from
      Spending --to TFSA --price 0 --currency CAD --quiet` to simulate a transfer
      saved without a market price. Both views should ask for that price. In
      **Activity**, choose **Edit…** on that transfer: the sheet says only the market
      price, its currency and the FX rate can change, the accounts, date, symbol, quantity
      and note are disabled, and **Save changes** stays disabled until the price is above
      zero. Enter 42 and save. Confirm the remaining room reappears with another $42
      deducted. Then run `marketpulse transfer XEQT.TO 1 --from TFSA --to Spending
      --price 0 --currency CAD --quiet` and `marketpulse sell XEQT.TO 1 30 -a Spending
      -c CAD --quiet`: Tax leaves that sale out of the totals and lists the transfer with
      **Edit…**. Set its price to 42 and save: the sale is back in the totals.
    - **Foreign property (T1135):** Add a CAD-denominated buy of a foreign-listed
      security in the scratch taxable account, dated January 2 of the year before the
      sale. Switch to that earlier year. Confirm the estimate appears, the year is
      listed once, the capital-gains area says "No sales in taxable accounts this
      year", and the CSV export button is absent. Match the peak recorded cost in
      CAD against `marketpulse tax foreign-property --year YYYY` with the same
      scratch data and config. With privacy on, the cost and filing status both
      show ••••.
    - Record a foreign holding in the scratch ledger using a fictional trade currency
      with no exchange rate. Recalculate and verify that the estimate warns about
      the missing rate. If the recorded cost is below the filing threshold, the
      status is "Filing requirement undetermined". Repeat in French and check the
      translated labels and warning.
    - **Foreign-property setting:** In **Holdings**, right-click AAPL and choose
      **Foreign property (T1135)…**: **Decide by listing** is selected and **Save** is
      disabled. Choose **Doesn't count** and save: the sheet closes, the app says "AAPL
      doesn't count as foreign property", reopening the sheet shows **Doesn't count**, and
      Tax's T1135 estimate for this year matches `marketpulse tax foreign-property` with
      the QA app's data and config. Set it back to **Decide by listing**: the estimate
      returns to what it was. In the demo, the action is disabled.

24. **Transfers, DRIPs, splits, and return of capital.** Press ⌘N and choose **Transfer in
    kind**. The account picker becomes **From account**, with a **To account** picker that
    never lists the account it's moving from. From Spending (item 22 renamed Cash Account) to
    Everyday TFSA, symbol `aapl`: the caption reads "Spending holds … AAPL now." The price field reads
    **Market price per share** and explains the tax effect; **Save transaction** stays
    disabled until it has a price. Enter Quantity 99 and price 230, then save: the sheet
    says "Not recorded: on <date>, transfer of 99.0000 AAPL exceeds … held." Set Quantity
    to 1: before saving, the line above **Save** reads "Transfer 1 AAPL from Spending to
    Everyday TFSA at a market price of 230.00 … = 230.00 …" (between two non-registered
    accounts it would say "… at their cost base"). Save: Activity shows "Transfer · AAPL · Spending → Everyday TFSA ·
    230.00 USD" with no sign, and Holdings lists 1 AAPL in Everyday TFSA. Temporarily rename
    Spending back to Cash Account and check that "Cash Account → Everyday TFSA" fits at
    the default window size. Check that a populated FX rate and a short note are readable
    there too. Restore the Spending name. Record a
    **Reinvested dividend (DRIP)** in Everyday TFSA of 0.5 `XEQT.TO` at 31: Activity shows
    "DRIP" and 15.50 CAD with no sign. Record a **Stock split** of XEQT.TO in Everyday TFSA:
    with 1 and 1, Save is disabled; with 2 and 1, the caption says what the current
    quantity becomes. Save: Activity shows ×2, and Holdings shows twice the units at the same
    cost. A split of XEQT.TO in Spending says "Spending holds no XEQT.TO now…", and
    saving it says "Not recorded: on <date>, split of XEQT.TO with nothing held." Record a
    **Return of capital** of 12.5 on XEQT.TO in Everyday TFSA: Activity shows "ROC" and
    +12.50 CAD, and XEQT.TO's cost in Holdings is 12.50 lower. Right-click each new entry:
    **Delete…** is enabled, and **Edit…** is enabled only on the transfer. Edit the transfer:
    only the price, its currency and the FX rate can change; set the price to 231 and save,
    and Activity shows 231.00 USD. In the demo, Save is disabled.

25. **GICs, other assets, and allocation targets.** In **Holdings**, **Add asset › GIC or
    bond…**: with the maturity date on or before the start date, the sheet says so and
    **Add asset** stays disabled. Add `gic-qa` to Everyday TFSA, principal 10,000 at 4.5%
    annual, starting a year ago and maturing a year from now: Holdings lists GIC-QA with
    "4.5%, matures <date>" and its name, worth about 10,450 CAD, and
    `marketpulse holdings` (with the QA app's `MARKETPULSE_DATA` and `MARKETPULSE_CONFIG`)
    shows the same value. Adding another asset with symbol `AAPL` says it's already in your
    portfolio. **Add asset › Property or other asset…**: `art-qa`, value 3,500, class
    Alternative, in Everyday TFSA. Right-click it: **Update value…** to 3,800; the
    row shows 3,800 and "valued <today>". Right-click AAPL: there's no
    **Update value…**, and **Change asset class…** to Fund moves AAPL under Fund in
    **Allocation**. Open **Allocation**: with no targets, it shows the mix, adding up to the net
    worth, and offers **Set targets…**. Enter ETF 70 and Equity 40: the total reads 110%, the
    sheet says they can't pass 100% and Save is disabled. Enter ETF 60, Fixed Income 30: the bar
    and the total follow, and the sheet says the other 10% has no target. Save: the figure says how
    many points off the portfolio is, two bars compare the mix now with the targets, a colour to each
    class, and the table lists each class with its value, its share now, its target, how far off it is,
    and "Add …" or "Reduce by …". Its last row adds up to the net worth. Clicking a class opens Holdings
    with that class alone. A note says these are suggestions only.
    **Put new money to work:** type 1,000. The rows show how much to put in each class, adding up to
    1,000 with a "No target" row, and the share each would end up with; the sentence says how many
    points off you'd be instead of now. Type another digit: the rows stay until the new ones replace
    them, with no spinner. Switch to **From my cash**, and enter more than Cash Account holds: it says
    how much there is. Letters get "Enter a number, like 12.5." Escape empties the field. **Record a
    buy…** opens a blank form set to Buy; cancel it, and Activity has nothing new. Privacy mode hides
    the whole workspace but **Change targets…**.
    Record a withdrawal larger than Cash Account's cash, so Cash goes negative: the bars
    disappear, a note says why, the numbers stay, and no account in
    **Accounts** shows a share of net worth. Delete the withdrawal afterwards. **Clear all** and save: the workspace
    shows the mix alone and offers **Set targets…** again. In the demo, Allocation shows the demo's
    targets with the fictional GIC under Fixed Income, the planner works, and **Add asset**, **Change
    targets…** and **Record a buy…** are disabled.

26. **Keyboard and VoiceOver.** ⌘1 to ⌘9 switch to the first nine workspaces in sidebar order, and the
    **Workspace** menu lists all ten. The **View** menu has **Refresh** (⌘R), **Hide Amounts** (⇧⌘H) and
    **Show Details** (⌥⌘I), which is greyed out until a holding is selected. In every form sheet, Return
    saves (when allowed) and Esc cancels; in Import, Return previews, then imports. With VoiceOver on
    (⌘F5): the toolbar's eye, refresh and **…** buttons, the same three in the menu bar popover, the
    watchlist's remove button, an alert's delete button, and a backup's magnifying glass each speak a
    name, not "button" or an icon name. The Overview line is a slider: "Net worth", its value and both
    changes, then a day at a time, with what was recorded. The Income chart speaks its total and highest
    month. A Holdings row (each figure after its column's name), an Overview account or recent-activity
    row, and a Tax security row each read as one line, with "gain" or "loss" spoken. Accessibility
    Inspector's audit (Xcode › Open Developer Tool) reports no errors on any workspace.

27. **Quote providers and stale prices.** **Automation › Quote providers** lists Yahoo
    Finance as Primary, with a status word (OK or Failing, not only a colour), when it
    last succeeded, and how many quotes it served. In **Settings › General › Market data**,
    pick Alpha Vantage, enter a made-up key such as `QAFICTIONAL1`, and save: the field
    clears and says "Key saved", and Automation lists Alpha Vantage as Fallback, "Not
    tried". `ps -ax | grep provider` while saving never shows the key, and
    `marketpulse config` (with the QA app's environment) shows `quote_api_key` as `(set)`.
    Turn off Wi-Fi and refresh: Yahoo shows Failing with its error, and Holdings shows a
    stale marker whose tooltip gives the price's age. Once a cached price is more than an
    hour old, Alpha Vantage is tried (with the made-up key it may answer or refuse; either
    way the key never appears in the error). Turn Wi-Fi back on, refresh, then **Remove
    key**: the fallback row disappears.

28. **French.** Quit the QA app, then run `"$TMPDIR/marketpulse-qa/launch.sh" -AppleLanguages
    '(fr)' -AppleLocale fr_CA` (or set the system language to Français). Walk through
    items 2–12, 17–25, 27 and 29–31. Every label, button, menu, tooltip, sheet, alert and
    VoiceOver name reads in French, with no English left and no text truncated or
    overlapping. Amounts read like `1 234,56 $`, percentages like `5,25 %`, and dates are
    French. Account types show as CELI, REER, CELIAPP. A Tax note and an archived-account
    warning read in French. Typing `12,5` in an amount field records 12.5. Then relaunch
    with `-NSShowNonLocalizedStrings YES` added: no text appears in capitals (a capitalized
    string is a key missing from the French table).

29. **Narrow and wide windows.** Drag the window as narrow as it goes (800 points; widen the
    sidebar to its maximum too) and visit every workspace: nothing is clipped or overlaps, and
    the sidebar's status lines stay at the bottom. Overview's sections stack, and the filter
    bar of Activity takes two lines. Holdings shows Holding, Quantity, Value and
    Today, with the gain on cost once there's room; Activity shows Date, Entry and Amount, with
    the account and note under the entry and the FX rate under the amount. Both still sort by
    their headers. Select a holding and press Space: its details open over the table; Space, Escape and
    **Done** close them. Open them again: widening the window past 960 points closes them there and shows them beside it. At the
    size the window opens at (1,200 points) both tables show
    every column. Income's month labels fit under the bars. In Tax, the realized-gains and
    **Before year end** tables keep the gain or loss in its column and put the other amounts
    under each name. Then make the window 1400 points or wider: Overview has
    two sections side by side, and each filter bar is one line. Hide the sidebar with the button
    beside the window's own, and bring it back.

30. **Find anything (⌘K).** Select a holding and press ⌘K: a panel opens over the window with the
    cursor in its field, and the selection behind it turns grey. It lists the workspaces, after
    what was opened last. Type `aa`: AAPL is chosen, with its account and value, then what can be
    recorded for it and its latest entries. ↑ and ↓ choose a row, Tab does nothing, and the pointer
    chooses only once it moves. Escape closes it, and ↓ then moves the holding's selection. From it,
    open a holding (Holdings opens with its details), an account, an entry (Activity opens with it
    selected) and **Show all in Activity**. ⌘K again lists them under **Recent**, without the entry.
    `buy 10 xeqt 35.10` and Return: the form opens with Buy, 10, XEQT.TO and 35.10 filled in and
    nothing is saved until **Save**. `acheter 2 aapl` and `deposit 500 in tfsa` work the same way.
    A click beside the panel closes it. With a form open, ⌘K does nothing. Privacy mode leaves the
    amounts out. In the demo there's no **Recent**, and nothing that records, imports or exports.
    With VoiceOver, typing says how many results there are and reads the chosen one, and so do the
    arrows. In the window's toolbar, **Search** opens the same panel; below 960 points it's an icon.

31. **Performance.** "Working out your returns…" shows once, the first time. The figure is a gain with
    a sign, "Gain since <date>", with "on $… you put in" under it; the green line is the net worth and the
    grey one, named "Money you put in", steps on days money came in. Point at a day: "Net worth on
    <day>", its value, and "with $… put in by then". 1M adds the time-weighted return "over 1 month" when
    it's known. A line under the chart says daily values aren't being saved because archived account Old
    RRSP still holds something. **How you got to $…** adds up, to the cent, from the money put in to its
    last row, "Value, with archived accounts". Under **Returns and risk**, the money-weighted return is
    "Since <date>. It's shown per year after a full year."; the time-weighted return, the largest drop and
    the volatility are dashes that say why. In the demo, all four are known, and **Month by month** has a
    star on its first and last month, explained under the table, with the year at its end. Record a
    deposit in Cash Account: the page keeps its figures until the new ones are in, then the money put in is
    higher and the gain the same. In privacy mode there's no line, amounts are "••••", also in the tooltips,
    and percentages stay.

Quit the QA app with ⌘Q when done.

## Screenshots from CI

CI's `menubar` job uploads an `app-screenshots` artifact: PNGs of every workspace of the packaged
app, light and dark, at 800×680, 1200×850 (the size the window opens at) and 1440×900, plus a few
states (a holding's details, a day pointed at on Overview and on Performance, a plan for new money, the
targets sheet, privacy mode, the demo, the Record Transaction sheet, the command palette, the menu bar
popover), on a fictional offline ledger, then Overview, Performance and Allocation on an empty ledger, a
new one and one with problems (`scripts/screenshot_app.py`). Its `index.md` lists each shot with the
size the window actually got. Download them with `gh run download <run-id> -n app-screenshots -D <dir>`;
on a Mac, run `uv run --locked python scripts/screenshot_app.py --app <MarketPulse.app> --out <dir>` (the
terminal needs the Screen Recording and Accessibility permissions), with `--language fr` for French.
To add a state, add a line to `STATES` in that script: its name, the steps that lead to it and back,
each a command of `scripts/drive_app.swift`, and the window widths to take it at. They show only the
top of each workspace. They're evidence for a review, not a gate, and don't replace this checklist.

## Tool limits and workarounds

Some computer-use tools only see the app's own window, not the Dock or the system
menu bar. Then:

- **Reopen (13):** run `"$TMPDIR/marketpulse-qa/launch.sh"` again instead of clicking the
  Dock. Relaunching a running app sends the same reopen event as a Dock click.
- **Help menu (17):** the Help menu lives in the system menu bar. Use the Overview's
  empty-state **Other ways to start…** button, which opens the same welcome, and report
  the Help menu itself as UNVERIFIED.
- **Dock icon (1) and menu bar (12):** report them as UNVERIFIED and say why. A
  person should check them before a release.

## Reporting

Post results on the PR (or the issue being verified) as a table of the items you ran (all of 1–31 for a release) with
PASS / FAIL / UNVERIFIED and evidence, then any bugs with exact steps to reproduce.
Clean up with `rm -rf "$TMPDIR/marketpulse-qa"`.
