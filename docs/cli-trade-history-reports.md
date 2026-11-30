# Trade and posting history reports

Use these offline reports to reconcile a broker statement with saved transactions.
For example, to find trades that still need a broker rate, list the groups with
missing rates and the transaction IDs to check:

```bash
marketpulse report trade-fx-coverage --gt unrecorded=0 --fields account,currency,unrecorded_ids
```

| Source | What each row represents | Presets |
| --- | --- | --- |
| `trade-fx-coverage` | Buys, sells and dividend reinvestments in one foreign currency in an active account. Coverage is the share of trades with a saved broker rate into CAD, classified as full, partial or none. | `fully-recorded`, `partly-recorded`, `unrecorded` |
| `trade-fee-activity` | Positive commissions paid in one month, account and charged currency, using the same fees as the `fees` report. Standalone fee postings are excluded. | `buy-fees`, `sale-fees`, `reinvestment-fees` each select rows containing that kind of charge. |
| `transaction-intervals` | Two successive distinct posting dates in one account, with the elapsed calendar days and posting count on each date. An account needs two posting dates to appear. | `consecutive-days` selects a one-day gap, `long-break` selects at least 30 days, and `multiple-postings` selects intervals ending on a day with several postings. |
| `symbol-activity-years` | One calendar year, account and symbol, with its first and last dates, distinct posting days and counts by transaction type. | `bought-and-sold` requires both a buy and a sell, `single-day` selects one posting day, and `transfers` selects activity including a transfer. |
| `transfer-counterparties` | Transfers between two distinct active accounts, viewed from the named account. Each transfer appears in both accounts’ counts. The range uses valid dates only, with null endpoints if none qualify. | `two-way`, `sent-only`, `received-only` |

For monthly fees, keep each charged currency in its own group:

```bash
marketpulse summarize trade-fee-activity --group-by month --group-by currency --metric total=number-sum:total_fees
```

Posting intervals and annual symbol activity include transfers at both active
ends of a visible posting. Both reports require valid calendar dates. To see
one account’s transfer relationships, use its name:

```bash
marketpulse report transfer-counterparties --where 'account=Fictional Margin' --fields counterparty,sent,received,symbols
```

Run `marketpulse report SOURCE --describe` for the field names and each preset’s
equivalent filter. Each of the five datasets supports the 197 shared operations
listed by `marketpulse report report-operations`. Those 985 dataset–operation
pairs and the 15 source-specific presets give 1,000 new capabilities. An
operation available through both `report` and `summarize` counts once.
