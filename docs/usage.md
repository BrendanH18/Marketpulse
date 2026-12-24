# User guide

[Back to the README](../README.md) · [Configuration](configuration.md) · [Data and backups](data.md)

For additional offline search, value bounds and saved-alert inspection, see
[Offline report filters](cli-report-filters.md).
For position and cash selection, cash pages, and activity amount/fee filters,
see [Offline ledger selection](cli-ledger-selection.md).

For account metadata summaries, configured-asset rate and term selection, and
saved watchlist/alert filters, see [Offline inventory selection](cli-inventory-selection.md).

For more account inventory, income report, and snapshot history controls, see
[Offline report refinements](cli-report-refinements.md).

For backup inventories, configuration inspection, the offline quote cache and
selective diagnostics, see [Offline maintenance and diagnostics](cli-maintenance-diagnostics.md).

For capital gains report filters and exports, allocation targets and drift checks, and
priced holdings and performance output, see
[Offline tax, allocation and holdings inspection](cli-portfolio-inspection.md).

For recording previews and checks, ledger maintenance, imports and exports,
chart, compare and search output, status and income options, and terminal app
keys, see [One hundred improvements](cli-hundred-improvements.md).
The next [100 offline CLI workflow improvements](cli-next-hundred-improvements.md)
add deeper ledger and inventory selection, saved-item tools, configuration
previews and receipts, and a searchable command catalog (`marketpulse commands`).
Another [100 offline inspection improvements](cli-more-hundred-improvements.md)
extend realized gains, payouts, asset metadata, snapshots and backup browsing,
and add saved target inspection (`marketpulse targets`) and command selectors.
[One hundred CLI and terminal app workflow improvements](cli-tui-hundred-improvements.md)
and [one hundred more](cli-tui-more-hundred-improvements.md) add JSON Lines output,
filters, dry runs and receipts, recording helpers, automation and T1135 reports, and
terminal app keys for row details, find, go-to and copying.

For a shared offline query and export interface across 89 datasets, see
[Composable offline reports](cli-composable-reports.md) (`marketpulse report SOURCE`),
including [1,000 more filtering and output capabilities](cli-report-improvements.md)
and [1,000 grouped-summary capabilities](cli-report-summaries.md)
(`marketpulse summarize SOURCE`). [25 more datasets and 50 derived-field
functions](cli-report-derived-datasets.md) (`--derive`) add calendar periods, decimal
arithmetic and text helpers to both commands: 5,000 more combinations. [7 more
datasets and 30 operations](cli-report-expansion.md) add regular-expression, date and
JSON filters, duplicate selection, date and spread summaries, `--having`, `--totals`
and HTML, text, records, lines and column exports: 2,760 more combinations.
[One thousand more improvements](thousand-improvements.md) add 10 `--derive`
functions and 7 summary operations on every dataset (969 combinations), plus
[16 CLI](cli-thousand-improvements.md) and
[15 terminal app](tui-thousand-improvements.md) improvements.
[Two hundred discovery improvements](cli-discovery-improvements.md) add a searchable
field catalog (`report report-fields`) and typo suggestions for sources and derived-field functions.
[Two hundred command discovery improvements](cli-command-parameter-improvements.md)
add a searchable command-parameter catalog and typo suggestions for summary operations,
`--having` filters and derived-field inputs.
[One thousand offline reporting improvements](cli-offline-reporting-1000.md)
cover automation history, monthly activity, account symbols, broker transaction
codes and transaction CSV columns, with three filter presets for each dataset.
[Offline audit reports](cli-offline-audit-reports.md) add 1,000 more capabilities
for transaction currencies, transfer routes, watchlist and alert quote coverage,
and monthly snapshot coverage. [Ledger history reports](cli-ledger-history-reports.md)
add 1,000 more for likely duplicate transactions, asset usage, income payment
months, holding periods and changes between saved snapshots.
[Trade and posting history](cli-trade-history-reports.md) covers broker FX rates,
monthly fees, gaps between postings, annual activity by symbol and transfer counterparties.
[Tax and contribution-room audit reports](cli-tax-audit-reports.md) add 1,000 more
for T1135 foreign-property classification, identical-property ACB pools, annual
cost-base adjustments, stock split history and registered-account contribution flows.
[Offline valuation audit reports](cli-valuation-audit-reports.md) cover saved
manual marks, cached quotes for open positions and saved asset-class breakdowns.

On short terminals, transaction forms scroll to the field or validation message. Enter
decimals with a point (for example `12.5`). Commas group thousands (`1,234.56`).
Below 100 columns, the dashboard opens at the summary tiles. Use Page Down and Home
to scroll it. Tax places the account list above the report.
Press `r` to retry a failed portfolio, income or tax load.

## Accounts and transactions

If a terminal account save fails, the form keeps your entries and shows the error.
Address the error, then press `Ctrl+S` or select **Save** to try again.

Create accounts before recording transactions. Names, IDs, and account types
can be used with `--account`; a type must resolve to a single account.
If you have one account, you can omit the option. With several accounts, set a
default or select an account explicitly:

```bash
marketpulse accounts add "My TFSA" --type TFSA --track-cash
marketpulse config set default_account "My TFSA"
marketpulse deposit 7000 --account "My TFSA"
marketpulse buy XEQT.TO 20 30.00 --account "My TFSA" --date 2024-01-02
marketpulse sell XEQT.TO 5 35.00 --account "My TFSA" --date 2024-06-03
marketpulse dividend XEQT.TO 22.00 --account "My TFSA"
marketpulse drip XEQT.TO 0.62 35.40 --account "My TFSA"
marketpulse split XEQT.TO 2 --account "My TFSA"
marketpulse roc XEQT.TO 1.10 --account "My TFSA" --date 2024-12-31
marketpulse activity
```

Prices and amounts are in the transaction's currency. Use Yahoo symbols such
as `XEQT.TO` for a Toronto listing and `BTC-USD` for Bitcoin. Omit a buy or
sell price to use the current quote; for historical records, provide the actual
execution price and date. `--fees` records commissions. `marketpulse undo`
deletes the latest transaction after confirmation.
In the terminal app, entering `0` keeps the price at zero when you retry a failed
save, edit the trade or duplicate it. Leave the price blank to use today's quote.

#### The FX rate your broker charged

For an entry in a currency other than CAD, `--fx-rate RATE` records the exchange rate the
broker actually used, in Canadian dollars per unit of the entry's currency (for example
`1.3612` CAD per USD), as it appears on the trade confirmation or statement. It is always
CAD per unit, whatever your base currency. `buy`, `sell`, `drip`, `deposit`, `withdraw`,
`roc`, `acb-increase` and `transfer` take it:

```bash
marketpulse buy AAPL 10 150.00 --account "My Taxable" --date 2025-01-02 --fx-rate 1.4352
marketpulse deposit 1000 --currency USD --account "My TFSA" --fx-rate 1.3801
```

Calculations in CAD then convert that entry at the recorded rate instead of the rate
looked up for its date, so they match the broker's slips, and in them the entry is never
missing a rate, even offline: contribution room and the T1135 estimate (always in CAD,
whatever your base currency), and capital gains, including in-kind transfers, when your
base currency is CAD. With another base currency, capital gains ignore recorded rates and
convert at the looked-up ones. Holdings and net worth are still valued at today's rates.
The rate must be positive, and an entry in CAD can't have one. In the transaction
form, **FX rate to CAD** does the same in the terminal app, and **Exchange rate to CAD** in the Mac app. `txn edit` refuses to
change the currency of an entry with a recorded rate unless you also give a new
`--fx-rate` or remove it with `--fx-rate ""`.

`drip` records a reinvested dividend: new shares at a price, counted as income. `split`
takes the new shares per old share: `2` for a 2-for-1 split, `0.1` for a 1-for-10
consolidation; the cost base doesn't change. `roc` records a return of capital (positive box 42 of
a T3 slip), which lowers the cost base; once that reaches zero, the rest counts as a
capital gain. In non-registered accounts that is the cost base pooled across all of them,
as `marketpulse tax` works it out; `roc` says so when it can tell without exchange rates. A split, or a transfer (below), is checked against what the account held on
its date, and refused if the shares weren't there or a later sale needs them.

For a negative T3 box 42 amount or a phantom distribution that increases
adjusted cost base without changing unit count, record the positive increase
in the holding's currency. For example, a CAD 25 increase on a CAD holding
can be recorded with `marketpulse acb-increase XEQT.TO 25 -a "My Taxable" -d 2025-12-31 -c CAD`.
In the terminal app, press `N` and choose **Increase cost base**. Use the
adjustment's effective date. This entry changes book cost and taxable pooled
ACB without adding income, cash, or shares.

To fix a mistake, find the entry's id with `marketpulse activity`, then change it with
`marketpulse txn edit ID` (`--date`, `--account`, `--symbol`, `--quantity`, `--price`,
`--amount`, `--fees`, `--currency`, `--fx-rate` (`--fx-rate ""` removes a recorded rate),
`--note`) or remove it with `marketpulse txn delete ID`.
The type can't be changed; delete the entry and record a new one. A change that leaves a
sale of more shares than were held at the time is refused, such as deleting the purchase
a later sale relies on: change or delete the sale first.

With cash tracking, purchases debit cash and sales, deposits, and income credit
it. Without cash tracking, valuation includes holdings without a cash balance.
Cash tracking can be changed with `accounts edit --track-cash`.

### Find activity and inspect records offline

```bash
marketpulse activity --since 2024-01-01 --until 2024-12-31 --type BUY --type SELL
marketpulse activity --search winter --currency CAD --oldest-first --offset 20 --limit 20
marketpulse txn show 12
marketpulse txn check --json
marketpulse accounts list --offline --type TFSA
marketpulse asset list --kind fixed_income --json
```

Activity filters compose before paging; dates are inclusive. `txn check` returns
exit 1 when existing ledger issues are found. Account JSON and offline listings
do not fetch quotes or record valuation snapshots. See
[Offline CLI workflows](cli-workflows.md) for all 30 additions, including the
JSON fields, safe edit revisions, inventory filters, and alert controls.
The next [30 reporting and backup improvements](cli-reporting-tools.md) add
CSV activity exports, grouped counts, detailed inventories, and backup verification.
The third [30 productivity improvements](cli-productivity.md) extend activity
reports, offline watchlist and alert management, and configuration tools.
The fourth [30 ledger report and diagnostics improvements](cli-ledger-reports.md) add
offline positions, cash, realized gains, payouts, snapshot history, cached quotes,
and scriptable `doctor` checks.
The [30 discovery and export improvements](cli-discovery-exports.md) add
inventory exports and paging, account and calendar activity filters, and saved
watchlist and alert reporting.
The [30 report browsing improvements](cli-report-browsing.md) extend positions,
cash, realized gains, payouts and snapshots with more filters, counts, ordering
and pagination, all offline.

## Contribution room and tax estimates

Record a known room balance and the year it applies to:

```bash
marketpulse accounts room TFSA 2026 21500
marketpulse tax --year 2025
```

The balance above is fictional; enter your own verified amount. MarketPulse
derives later room in CAD from recorded cash contributions and annual limits.
TFSA withdrawals restore room the following year, and all recorded FHSA
contributions count toward the lifetime cap, including those before the saved
balance. Archived accounts still count.

Share transfers into a TFSA or FHSA from a non-registered account count at the
market price recorded on the transfer, even when the destination does not track
cash. Direct transfers between accounts of the same plan and purchases inside
the plan leave contribution room alone. A relevant transfer without a price makes
the estimate unavailable until you add the price. Room JSON counts these transfers
in `missing_transfer_values`.

Run `marketpulse tax --room --details` to see the recorded flows used in
each estimate, with their original currencies and CAD amounts. Withdrawals are
shown as negative cash flows, even when they add back TFSA room. The FHSA
lifetime-cap label identifies contributions made before the saved balance.
Archived account names are hidden and privacy mode masks amounts in the terminal.
Add `--json` for unmasked amounts and a `flows` array on each room row.

`accounts room`, `tax`, and the app use each foreign-currency flow's historical CAD
rate on its date, or the most recent preceding close if there was no close that
day. A flow with a [recorded broker rate](#the-fx-rate-your-broker-charged) uses
that rate instead and needs no lookup. When a required rate is missing, the estimate is unavailable and JSON
includes the affected dates and currencies in `missing_fx`. `report contribution-room`
and `summarize contribution-room` stay offline, so a row that requires FX has a
`null` remaining amount. Live estimates reuse recently fetched rates for up to
ten minutes. CAD-only estimates need no FX request.

MarketPulse cannot discover unrecorded contributions or verify your eligibility.

The tax report implements:

- A pooled adjusted cost base (ACB) across taxable accounts holding an identical symbol.
- Purchase costs and sale proceeds converted using each transaction date's FX rate,
  or the [rate the broker charged](#the-fx-rate-your-broker-charged) when one is recorded
  and the base currency is CAD.
- Proportional superficial-loss estimates using recorded purchases and holdings
  around the sale date, including registered accounts. Each purchased share
  can replace a share from only one loss sale: when several loss sales fall
  within 30 days of a purchase, the earlier sales are matched first. The report expresses
  share counts in sale-date units when the window spans a stock split. Record
  the split with its ratio in each account that held the shares at the time.
  Each account's shares follow its own split row, so a split your brokers post
  on different days counts once: rows with the same ratio up to 60 days apart
  in different accounts are treated as one split. If a security splits twice
  with the same ratio within 60 days, record each split on the same day in
  every account, or the estimate may match rows to the wrong split. The pooled
  ACB follows the same matching: a sale made between the days two accounts post
  one split counts the shares still waiting for their split row in post-split
  units, so the average cost doesn't mix pre- and post-split shares.
- Deemed dispositions for supported in-kind transfers across taxable and
  registered accounts. Registered replacement purchases can permanently deny a loss.

#### Identical property under two symbols

Each symbol has its own cost base unless you link it to another. Link symbols that
list the same units, such as a fund's CAD and USD lines or a share listed in Toronto
and New York, so that they share one pooled ACB:

```bash
marketpulse tax link FICT-U.TO FICT.TO   # FICT-U.TO shares FICT.TO's cost base
marketpulse tax links                    # list the links (--json for scripts)
marketpulse tax unlink FICT-U.TO         # give FICT-U.TO its own cost base again
```

A sale of either line then uses the combined average cost of both, with each
purchase converted at its own date's rate. Buying either line within 30 days of
a loss on the other can make that loss superficial. Units of the two lines count
one for one, and splits and transfers stay with the line they're recorded on.
Record a split on each line you hold, with its ratio. The same split recorded on
different days for the two lines counts once, both for superficial losses and for
the pooled cost of a sale made between the two dates.
The T1135 estimate shows a linked pool once, under the second symbol (the pool),
and decides whether it is foreign from that symbol and its `asset foreign` setting.

Both symbols must already be in your ledger. A symbol links to one pool symbol,
which can't itself be linked to another. Link
only listings of the same security, not merely similar funds. A broker journal
between the two lines is recorded as you'd record it otherwise. Links are saved
in the ledger (schema version 5) and included in backups.

To give a year's sales to an accountant, save them as CSV. Each row has the date,
account, units, trading currency and FX rate, proceeds, ACB, the gain or loss, any
denied loss, and the gain or loss as reported, in your base currency. Without
`--year`, every year is written:

```bash
marketpulse tax --year 2025 --csv capital-gains-2025.csv
```

Account holdings still show their own cost basis, which can differ from the
pooled basis used by the tax report.

If the CLI or terminal app shows an **Excluded** count, that year's totals
cover only complete rows. Dashes replace the proceeds, ACB and gain for an
incomplete row. If every row for a year is incomplete, the totals also show
dashes and the year-end plan marks the realized gain unavailable.

Run `marketpulse tax --incomplete --year 2025` to see which transactions
need attention. Below each excluded sale, look for the transaction number,
date, symbol and missing rate or transfer price. The cause can be a purchase
in a previous year, a linked listing or a loss that affected the cost of
shares you bought back. Privacy mode hides these details.

For example, suppose sale #3 points to a transfer on March 15, 2024.
If the statement shows a market price of CAD 21 per unit for transfer #2,
edit that transfer and check the report again.

```bash
marketpulse txn edit 2 --price 21.00
marketpulse tax --incomplete --year 2025
```

For a missing exchange rate, check the currency pair. With CAD as your base
currency, you can supply the broker's rate with `txn edit ID --fx-rate RATE`
in CAD per unit of the foreign currency. The accountant CSV leaves unknown
amounts blank and its **Note** identifies a missing rate, transfer price or both.

For an in-kind transfer, provide the market price explicitly:

```bash
marketpulse transfer XEQT.TO 10 --from "Taxable" --to "My TFSA" --price 40.00 --date 2024-07-02
```

This requires an existing source account and enough shares. An omitted transfer
price can use the live quote for today's date; it cannot supply a historical
value for a backdated transfer. The report cannot see transactions by a spouse
or controlled corporation. These outputs describe recorded activity and are
not a complete tax filing calculation.

### Plan sales before year end

```bash
marketpulse tax plan
marketpulse tax plan --json
```

For each market-priced holding in your taxable accounts, `tax plan` shows the gain
or loss if you sold all of it today. It also shows the net gain you've already
realized in the plan's tax year, and the last day to sell for that year. After the
last day to sell in December, a plan with listed securities switches to the next
year, so the realized figure then covers that year; crypto, which has no cutoff,
is left out of such a plan. Nothing is recorded. The Tax workspace in the terminal
app and the Mac app shows the same plan.

You can't claim a loss on shares you also bought in the 30 days before or after the
sale, in any account including a TFSA or RRSP, and still hold 30 days after it. The
**Denied** column is the part of a loss you couldn't claim today for that reason, and
**Full loss from** is the first day you could claim all of it. If you record a purchase
that may cancel a recent loss, `buy`, `drip` and the terminal app warn you and still save it.

A sale belongs to the year it settles, one business day after the trade. The tax
report counts a sale in the year of its recorded date, so it flags sales too late in
December to settle that year. Check those against your T5008. The last day follows
Canadian market holidays and doesn't apply to crypto.

### Foreign property (form T1135)

A Canadian resident files form T1135 for any year in which the total cost of
their specified foreign property was over $100,000 CAD at any time. MarketPulse
estimates that cost from the same pooled ACB as the tax report:

```bash
marketpulse tax foreign-property             # every year that held foreign property
marketpulse tax foreign-property --year 2025 # one year, property by property
marketpulse tax foreign-property --year 2025 --json
```

For each year it shows the highest total cost at the end of any day and the
date it was reached, the year-end cost, the gain or loss on that year's sales,
and a status: not required (at or under $100,000 all year), the simplified
method (over $100,000 but under $250,000 all year), or the detailed method
($250,000 or more at some point). A year that peaked mid-year is flagged even
if it ended below the line. Cost amounts are ACB in Canadian dollars, with each
purchase converted at its own date's rate, or at its recorded broker rate, whatever
your base currency.
Missing FX rates are flagged as incomplete, because the totals are then too
low. The tax view in the terminal app shows the same status for the selected
year, and the Mac app's `desktop tax` payload carries it as `foreign_property`.

Only non-registered accounts count. A symbol is foreign when it is listed
outside Canada: no Yahoo suffix (a US listing) or a suffix such as `.L` or `.DE`.
`.TO`, `.V`, `.NE` and `.CN` listings are Canadian, so a Canadian-listed ETF
that holds US stocks doesn't count. Crypto, cash-like, manual and accrual-priced
fixed-income assets (such as GICs) don't count either; a market-priced bond or
bond ETF follows the listing rule. The listing is only a stand-in for where the issuer
is resident, so correct a symbol it gets wrong:

```bash
marketpulse asset foreign FICT no      # a Canadian company listed in New York
marketpulse asset foreign FICT.TO yes  # a foreign company listed in Toronto
marketpulse asset foreign FICT auto    # back to deciding by listing
```

A symbol linked into another's pool with `tax link` shares the pool's setting, so
`asset foreign` saves it on the pool symbol and says so.

This is an estimate, not tax advice. It doesn't see foreign property held
outside MarketPulse, such as foreign bank accounts, or adjustments you haven't
recorded. Check CRA's T1135 guide or a tax professional before you file.

## Fixed income and manual assets

```bash
marketpulse asset fixed EQB-GIC-27 10000 --rate 4.1 --start 2025-03-01 --maturity 2027-03-01 --account "My TFSA"
marketpulse accounts add Property --type OTHER
marketpulse asset manual COTTAGE 450000 --class real_estate --account Property
marketpulse asset value COTTAGE 480000
marketpulse asset classify XEQT.TO equity
```

Fixed-income assets are valued using their configured accrual model rather
than a live bond quote. Manual assets use their latest recorded valuation.
Run `marketpulse asset fixed --help` for compounding and currency options.

## Import and export

```bash
marketpulse import activities.csv --account "My TFSA" --dry-run
marketpulse import activities.csv --account "My TFSA"
marketpulse export ledger.csv
```

The importer reads each file through a **broker profile**, detected from the
header row. `--profile` chooses one explicitly; a named profile refuses a file
that doesn't have its columns.

| Profile | File | Notes |
| --- | --- | --- |
| `questrade` | Questrade account activity export, saved as CSV | A dividend reinvestment is imported as a buy, since its dividend is a separate row. Rows name their account: new accounts are called `Questrade <account type> <account number>` (e.g. `Questrade Individual TFSA 90001234`). Create an account with that exact name first to choose its type and currency. |
| `wealthsimple` | Wealthsimple monthly statement CSV (`date,transaction,description,amount,balance,currency`) | One account per file, so pass `--account`. The symbol and share count are read from the description. Statements give bare tickers: a CAD trade without an FX rate is assumed to be on the TSX (`XEQT` → `XEQT.TO`, `RCI.B` → `RCI-B.TO`); edit NEO or CSE listings afterwards. A dividend paid in CAD doesn't say which listing it is for, so it goes to whichever of the two (`XEQT.TO` or `XEQT`) the account already holds, in the ledger or earlier in the file; if it holds neither or both, the row is skipped for you to record. A US stock bought with conversion is recorded at the CAD price paid. |
| `generic` | Anything else, including MarketPulse's own export | Maps common column names and transaction words. `date` and `type` are required; other fields depend on the transaction type. See [the sample CSV](../examples/transactions.csv). |

```bash
marketpulse import activity.csv --dry-run                       # Questrade, detected
marketpulse import statement.csv --account "WS TFSA" --profile wealthsimple --dry-run
```

Broker profiles translate the broker's own codes through a table and never
guess. Rows they can't represent are skipped with a reason: transfers between
institutions, currency conversions, corporate actions, withholding tax, and any
amount with the wrong sign for its type (a reversal or correction). Record those
by hand. Broker formats change; if rows you expected are skipped, preview with
`--profile generic` or rename the columns to MarketPulse's own.

Quoted fields can span several lines. Double any quote inside a quoted field,
as in `"Bought ""Maple"" shares"`. Put the comma or end of the line immediately
after the closing quote, with no extra spaces or text. If a closing quote is
missing or followed by other text, preview and import stop and point you to
the affected record. Fix the file and preview again. No transactions from the
malformed file are saved.

Every skipped row is listed with its line, the field at fault, its value, and
what was expected (`line 4, date '2024-13-01': Invalid date…`). Sales, transfers
and splits are checked in date order against what each account held on that
date, the same check as recording them by hand: a row that sells shares the
account didn't hold yet is skipped (`2024-02-01: Sell of 10.0000 XEQT.TO exceeds
0.0000 held`), and so is one that would leave a sale already in the ledger short
(`transaction #12 on 2024-03-01 would no longer add up (…)`) or another row of
the file short (`line 7 on …`). A row that doesn't add up in date order is tried
again after the others, so a transfer in later in the file can still cover it.
Row order only matters between entries of the same type on the same day, which
are applied in file order. Each symbol is checked on its own, and problems
already in the ledger don't block an import. Rows that match
a transaction already in the ledger are counted as duplicates, with the first
few shown, so importing the same export twice adds nothing. Always preview and
review the summary first.

CSV and TSV exports, and the terminal app's table copies, prefix text cells
beginning with `=`, `+`, `-`, `@`, tab, carriage return or line feed with an
apostrophe so spreadsheet applications don't interpret them as formulas. Numeric
values and text that is only a plain number, such as `-12.50`, `+3%` or
`-$1,234.56`, are unchanged.
Importing a MarketPulse CSV export removes the protective apostrophe, preserving
the original ledger values on round-trip.

An account column takes precedence over the fallback account. Named accounts
can be created during a real import unless `--no-create-accounts` is supplied.
A preview simulates the same account creation on a temporary copy. Files without
account names need an existing account for preview or JSON reporting.
Create accounts explicitly to control account type,
currency, and cash tracking instead of relying on the importer's guesses.

An optional `fx_rate_to_cad` column records the [rate the broker charged](#the-fx-rate-your-broker-charged)
on each row (CAD per unit of the row's currency, written with a decimal point; leave it blank
for none). A broker's own "FX rate" column isn't read as this rate, since brokers quote it
either way round.
`export` writes it as the last column. A row whose rate isn't positive, is on an entry in
CAD, or is on a type that never converts (a dividend, interest, fee, split or
valuation) is skipped with the reason, in the preview as in the import.

Use `marketpulse import activities.csv --dry-run --json` for the complete report,
including every skipped row and duplicate. JSON reporting and previews require
an existing account when the file does not name its own accounts; they never
silently create a default account. A successful report can still include skipped
rows, so inspect `issues` as well as the exit status.

CSV export contains the transaction ledger. It is **not a complete database
backup**: it does not include all account settings, asset definitions, alerts,
watchlist entries, or snapshots. Use `marketpulse backup` for that.

## Performance and history

```bash
marketpulse perf
marketpulse income
marketpulse allocation --target etf=80 --target fixed_income=15 --target cash=5
marketpulse allocation --clear-targets --target etf=90 --target cash=10 --quiet   # replace them; don't price holdings
marketpulse allocation --invest 2500              # where new money gets you nearest your targets
marketpulse allocation --invest 2500 --from-cash  # the same for cash you already hold
marketpulse chart NVDA --period 1y --vs QQQ
marketpulse compare XEQT.TO VEQT.TO VFV.TO --period 5y
marketpulse backfill
marketpulse backfill --dry-run --explain
```

Portfolio views record daily net-worth snapshots. The first snapshot and the first
after a change of base currency use today's exchange rates for all the money you
put in or took out. Later snapshots keep the previous total and convert only
new amounts. If a required rate is missing, MarketPulse skips the snapshot
until a refresh has the rate, even if you've sold the last holding in that currency.

To correct previously saved totals, `backfill` reconstructs daily history
from the ledger and historical prices. It makes network requests and may take
time for long histories. Missing records or prices affect performance estimates.
Backfill skips any date when a nonzero tracked cash balance has no historical
exchange rate.
Use `--dry-run --explain` to see which dates would be skipped before writing any
snapshots. It lists dates by symbol when a historical price is missing and by
currency pair when a required exchange rate is missing. It also lists dates
with complete data before the first positive net worth. Each skipped date counts
once in the total, even when it appears under several reasons. Earlier prices
and rates still carry forward, so days such as weekends may have enough data.
Add `--json` for a `diagnostics` object with the skipped-day count and exact dates
in ISO format.

`allocation --invest AMOUNT` divides new money over the asset classes so that each ends as
near its target as it can without selling. The classes furthest short of their targets, in
money, are filled first. New money alone may not reach the targets, so the table shows each
class's weight before and after. When your targets add up to less than 100%, what has no
target is listed apart. It assumes the money isn't in your ledger yet; for a deposit you've
already recorded, add `--from-cash`. With `--json`, the plan is under `invest`. It's
arithmetic on your own targets, not advice, and MarketPulse never places a trade.

## Keyboard reference

| Context | Keys |
| --- | --- |
| Everywhere | `1`–`8` workspaces; `ctrl+p` command palette; `?` help; `q` quit |
| Display | `r` refresh; `p` privacy; `t` theme |
| Transactions | `b` buy; `s` sell; `D` dividend; `n` new; `e` edit; `x` delete; `u` undo |
| Symbols | `/` search; `w` add to watchlist; `A` add alert |
| Dashboard | `,` / `.` history range; `g` allocation grouping |
| Holdings | `f` account filter |
| Watchlist | `a` add; `x` remove; `J` / `K` reorder; `o` sort; `ctrl+s` save the sorted order |
| Chart | `[` / `]` period; `←` / `→` crosshair; `c` compare; `C` clear comparisons |
| Activity | `i` import; `E` export |
| Accounts | `R` contribution room; `G` new asset; `V` manual valuation |
| Alerts | `space` pause or resume |
| Forms | `ctrl+s` save; `escape` cancel |

Actions depend on the active workspace and focused widget. The in-app help
shows the available actions. After `Ctrl+S` closes a form, the app ignores repeats
for one second and while the key keeps repeating rapidly. To save the sorted
watchlist order, release the keys and wait a second before pressing `Ctrl+S` again.

## Integrations

### macOS menu bar

`marketpulse menubar install` builds and launches
`~/Applications/MarketPulse Bar.app`. It needs macOS 14+, a Swift toolchain, and
an **editable source checkout**: a git-tag or wheel install does not bundle the
Swift project. See [CONTRIBUTING.md](../CONTRIBUTING.md) for the editable setup.
`marketpulse menubar uninstall` removes the application.

The installer records the CLI's absolute path and, when set, `MARKETPULSE_DATA`.
Reinstall after moving the checkout or changing the installed CLI environment.
The companion runs CLI status commands to read the same portfolio.

### Waybar

Add a custom module to your Waybar configuration, then include
`custom/marketpulse` in a module list:

```jsonc
"custom/marketpulse": {
  "exec": "marketpulse status --waybar",
  "return-type": "json",
  "interval": 60,
  "on-click": "xdg-terminal-exec marketpulse"
}
```

### Scripts and other status bars

`marketpulse status --short` prints a compact line for tmux, SketchyBar, or a
shell prompt. `marketpulse status --json` returns the structured payload used
by the menu bar. JSON contains portfolio amounts even when privacy mode is on.

The Mac app reads versioned JSON from the `marketpulse desktop` commands, which scripts can
use too. These read the prices already saved: they make no requests and record nothing.

| Command | JSON |
| --- | --- |
| `desktop snapshot --cached` | The whole portfolio: accounts, holdings, activity, what each security has earned, and what needs attention. |
| `desktop performance` | Your returns, where the portfolio's value came from, and returns by month and year. |
| `desktop invest -- 2500` | The plan `allocation --invest` shows. Put `--from-cash` before the `--`. |

A figure that can't be worked out is `null`, never a guess, and `notes` says why in a `code`,
its `args` and an English `text`. In `desktop performance`:

- `money_weighted` is the return on your money while it was in the portfolio (XIRR, as in
  `marketpulse perf`). It needs 30 days, and `annual_pct` a year.
- `time_weighted` is the return of the investments themselves, whatever you added and when. It
  covers only the latest part of the saved history that agrees with your ledger, and `since`
  says where that starts. An entry made after its date, a stock split in a history rebuilt by
  `backfill`, or a change of base currency makes the values on either side impossible to
  compare, so the return starts after it. `marketpulse perf` uses the whole history and can be
  wrong in those cases. `marketpulse backfill` rebuilds the saved values from the ledger as it is
  now, after which the return reaches back to the start, or to the latest split.
- `statement` adds up to the portfolio's value: `contributed - withdrawn + held_gain +
  sold_gain + income + fees + other`.

A program that keeps the last snapshot can pass its `ledger_revision` back, with
`desktop snapshot --known-revision REVISION`. If the ledger is still the same,
`activity_unchanged` is `true` and `activity` is empty, which leaves out most of the output.
Each active account's `closed_currencies` maps symbols it no longer holds to their original
book currencies. The ledger keeps that currency if the account acquires the symbol again.

### Alerts

```bash
marketpulse alerts add NVDA above 200
marketpulse alerts check
marketpulse alerts list --symbol NVDA --state armed --json
marketpulse alerts pause 3
marketpulse alerts resume 3
marketpulse alerts rearm 3
```

The TUI and menu bar evaluate alerts during refresh. For scheduled CLI checks,
run `marketpulse alerts check --quiet` from your own cron or launchd setup.
Notifications require the platform's notification tools; no scheduler is installed
automatically.

Pause and resume preserve the last trigger, so resuming does not repeat a
notification while the same condition holds. `rearm` clears the trigger and
activates the alert; the next matching fresh price may notify again. These
controls are offline. Use `watch list --offline` to list saved symbols without
prices, `watch list --json` for an ordered symbol array, or
`watch move NVDA --to 1` to reorder an existing symbol.
