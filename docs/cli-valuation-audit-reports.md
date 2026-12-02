# Offline valuation audit reports

These reports use saved transactions, quote-cache metadata and snapshots. Run
`marketpulse report SOURCE --describe` to see the fields and the filter behind
each preset. Presets work with both `report` and `summarize`.

| Source | Rows | Presets |
| --- | --- | --- |
| `manual-valuation-history` | Saved valuation entries from active accounts, including entries for assets whose metadata was removed. | `latest`, `superseded`, `invalid` |
| `manual-valuation-coverage` | Open manual positions in active accounts with the status of the latest saved valuation entry for their symbol. | `has-mark`, `missing-mark`, `currency-mismatch` |
| `holding-quote-coverage` | Open market-priced positions in active accounts with their saved quote source, currency and fetch time. | `uncached`, `missing-fetch-time`, `currency-mismatch` |
| `snapshot-breakdown-coverage` | Saved snapshots with the status of their asset-class breakdown. | `available`, `missing`, `invalid` |
| `snapshot-class-changes` | Asset classes recorded on either side of two consecutive saved snapshots. | `increased`, `decreased`, `not-comparable` |

Find open manual positions with no saved mark or with an invalid latest mark.

```bash
marketpulse report manual-valuation-coverage --preset missing-mark --fields account,symbol,mark_status
```

The history report compares each valid active-account mark with the preceding
valid active-account mark when their currencies match. Entries with the same date
are ordered by transaction ID. The portfolio shares the latest mark across
positions in the same symbol. The coverage report shows `redacted` when that mark
comes from an archived account and leaves its details blank. `has-mark` includes
both visible and redacted marks. When the mark is visible, the report checks its
currency against the position's ledger currency.

Count positions whose saved quote uses a different currency from the ledger.

```bash
marketpulse summarize holding-quote-coverage --preset currency-mismatch --group-by account --metric positions=count
```

The quote reports read cache metadata without fetching a quote or an exchange
rate. A cache entry can exist even when the report cannot show its fetch time.

Review saved asset-class values where consecutive snapshots lack a comparable pair.

```bash
marketpulse report snapshot-class-changes --preset not-comparable --fields date,previous_date,asset_class,value,previous_value
```

Older or backfilled snapshots can lack a breakdown. An empty saved breakdown
has zero recorded classes. A complete breakdown implies zero for omitted
classes, so selling the last holding in a class shows a drop to zero. Missing or
invalid amounts in incomplete breakdowns remain null. Class changes require a
finite value on each date in the same known currency. Percentage changes use the
magnitude of the preceding amount and are blank when that amount is zero. Changes
in saved class values can reflect contributions, trades, reclassification or price
movements.

The five datasets add 985 combinations with the 197 operations in
`marketpulse report report-operations`. The 15 source-specific presets bring
the total to **1,000 capabilities**, counting each source–operation pair once
across the two commands.
