# Capital gains report inspection

[User guide](usage.md) · [Offline tax, allocation and holdings inspection](cli-portfolio-inspection.md)

These ten additions under [#128](https://github.com/BrendanH18/Marketpulse/issues/128)
select, sort and export rows of the `marketpulse tax` capital gains report. The
report is always computed in full first (pooled ACB across every taxable
account, trade-date FX, superficial losses), and only then are rows chosen, so
a filter never changes a disposition's ACB, proceeds or gain. The examples use
fictional accounts.

1. `tax --json` prints every disposition as raw, unmasked JSON, oldest first, with its tax `year` and the same fields as the app's Tax workspace. Each row includes `date`, `account_id`, `account`, `account_type`, `archived`, `symbol`, `quantity`, `currency`, `fx`, `kind`, `complete`, `proceeds`, `acb`, `gain`, `denied`, `allowed_gain`, `denied_reason`, `superficial`, `acquired_in_window`, `held_after_window`, `window_open`, `note` and `transaction_id`. Incomplete rows have `null` amounts, whether the missing input is an FX rate or a transfer price. `--year 2025` keeps one year's rows.
2. `tax --csv -` prints the accountant CSV (the same columns as `tax --csv gains.csv`) to stdout with `\n` line endings; ledger issues go to stderr. Every filter below also applies to `--csv -` and to `--csv PATH`, e.g. `tax -a "Birch Margin" --csv birch.csv`.
3. `tax --symbol vfv` keeps dispositions whose symbol contains the text, ignoring case; repeat for any of several (`--symbol aapl --symbol sap`).
4. `tax -a "Birch Margin"` keeps dispositions in one active account (name, id or type). Archived accounts can't be selected and fail like unknown ones.
5. `tax --kind roc` keeps one kind of disposition: `sale`, `roc` (return of capital above ACB) or `deemed` (transfer in kind to a registered account); repeat for several.
6. `tax --gains-only`, `--losses-only` and `--denied` keep rows with a capital gain, a capital loss (denied or not), or a denied loss (superficial or moved into a registered plan). Like these filters, `--superficial` requires a complete row. `--incomplete` shows the rows excluded from totals because of missing exchange rates or transfer prices, including those on earlier transactions.
7. `tax --sort gain --descending` orders by `date` (the default), `symbol`, `account`, `proceeds`, `acb`, `gain` (the reported gain, after any denial) or `denied`. Incomplete rows stay last when sorting by an amount. Archived accounts sort after named ones.
8. `tax --count` prints only the number of matching dispositions; `--limit 2 --offset 3` pages the matching rows in the table, JSON and CSV, and `--json --page-info` wraps them as `{"rows": […], "total": 8, "offset": 3, "limit": 2}`.
9. `tax --summary` prints yearly totals for matching dispositions, including an **Excluded** count when any are incomplete. Without filters the totals match `marketpulse tax`. Filtered totals cover only the selected rows. The summary and selected rows also show issues that may leave sales out of the totals. For scripts, `--summary --json` prints `[{"year": 2025, "dispositions": 4, "proceeds": 2160.0, "acb": 1940.0, "denied": 0.0, "net_gain": 220.0, "taxable": 110.0, "inclusion_rate": 0.5, "missing_fx": 1, "superficial": 0}, …]`.
10. `tax --issues` lists only the tax report's own issues, exactly as plain `tax` shows them, such as an unpriced transfer into a registered plan (ledger-wide problems such as selling more than you held are checked by `marketpulse doctor`; `--json` for raw rows with `code` and `args`, `--year` to narrow them, `--exit-code` to exit 1 when any exist). `tax --room` prints only the contribution room table, or `--room --json` for raw room rows with the active `accounts` of each type. It fetches historical CAD exchange rates only for foreign-currency flows that affect room.

## Rules

- `--json` and `--csv` are exclusive; `--count` can't be combined with `--json`, `--csv` or paging; `--page-info` requires `--json`.
- `--summary`, `--issues` and `--room` are exclusive, and can't be combined with `--count`, `--csv`, `--sort`, `--descending` or paging. `--issues` and `--room` take no disposition filters, and `--room` takes no `--year`. `--exit-code` requires `--issues`.
- `--details` requires `--room`. It shows the cash flows and in-kind transfers used in each estimate. With `--json` it adds `flows` to each room row. Flow fields are `date`, `account` (null when archived), `role`, signed native `amount`, `currency` and signed `cad_amount`. A missing exchange rate leaves `cad_amount` null. A missing transfer price leaves both amounts null. The roles are `contribution`, `withdrawal_added_back`, `fhsa_lifetime_cap` (earlier contributions that count toward the cap), and `fhsa_current_year` (a contribution that reduces current FHSA room and counts toward the cap when the saved baseline is next year). In-kind transfers add an `in_kind_` prefix to the corresponding contribution role.
- `--gains-only` and `--losses-only` are exclusive. `--incomplete` can't be combined with gain or loss filters, including `--denied` and `--superficial`.
- A blank `--symbol` is a usage error. When nothing matches, the table says so and JSON prints `[]`; the exit status stays 0.

## Finding missing inputs

In the terminal, `marketpulse tax --incomplete` lists the transactions behind
each excluded row on the current page. Filters select the dispositions to
explain. For example, `--year 2025 --exact-symbol FICT.TO` can still point to
a 2024 purchase of the linked listing FICT-U.TO. The suggested `txn edit`
commands use the original transaction IDs. Replace `PRICE` or `RATE` with the
value from your records. Privacy mode hides the explanations.

The accountant CSV's **Note** distinguishes `FX missing`, `Transfer price missing`
and `FX and transfer price missing`. The JSON `note` keeps the existing
`FX missing` tag for all three cases.

## Reading the totals

The **Excluded** column in the terminal counts incomplete rows for each year.
The summary counts only rows matching your filters. When every selected row
for a year is incomplete, dashes replace the totals. In JSON the existing
`missing_fx` count includes rows affected by missing transfer prices too.
When it equals `dispositions`, no rows contributed to the zero totals.
Check `complete` before using a raw row's loss flags. They can be provisional
when the amounts are unknown.

Privacy mode masks the tables. Raw JSON and CSV are unmasked. JSON and the tables name
an archived account's dispositions only as archived, as the app does, while the
accountant CSV names every account as it always has. Archived accounts'
dispositions still count in every total and in pooled ACB. Tax figures are
estimates; check them against your T5008, T3 and T5 slips.
