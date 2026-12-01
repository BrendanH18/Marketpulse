# Tax and contribution-room audit reports

Use these offline reports to audit Canadian tax classification, cost-base pools,
non-trade ACB adjustments, stock splits, and registered-account contribution flows
against broker slips before filing. For example, to find foreign-currency
registered-account flows that still need a broker FX rate:

```bash
marketpulse report registered-flow-audit --preset missing-fx --fields date,account,flow_kind,currency,amount
```

| Source | What each row represents | Presets |
| --- | --- | --- |
| `foreign-property-assets` | T1135 foreign-property classification for one symbol referenced by active accounts or saved assets, showing whether it was overridden or inferred and how many active taxable and registered accounts use it. | `foreign`, `overridden`, `taxable` |
| `identical-property-pools` | One saved identical-property ACB pool, with its linked symbols, active and taxable account counts, date span and recorded split count. | `multi-account`, `taxable`, `with-splits` |
| `cost-base-adjustments` | Annual return-of-capital (`ROC`) and cost-base-increase (`ACB_INCREASE`) totals for one active account, symbol and currency, with net ACB impact and missing foreign-currency broker rates. | `taxable`, `missing-fx`, `net-increase` |
| `split-history` | One recorded stock split in an active account, with its direction (`forward`, `reverse` or `neutral`), resolved ACB pool and count of distinct split dates for that pool in the same calendar year. | `forward`, `reverse`, `taxable` |
| `registered-flow-audit` | One deposit, withdrawal or transfer into an active registered account, with flow kind (`deposit`, `withdrawal`, `in-kind-contribution`, `same-type-transfer` or `registered-transfer`), FX status and in-kind valuation status. | `missing-fx`, `in-kind`, `missing-price` |

To review annual T3 box 42 adjustments in taxable accounts:

```bash
marketpulse report cost-base-adjustments --preset taxable --fields year,account,symbol,currency,roc_total,acb_increase_total,net_adjustment
```

To spot staggered splits recorded on different dates across accounts or linked
lines in the same ACB pool:

```bash
marketpulse report split-history --gt pool_year_dates=1 --fields date,account,symbol,pool,ratio,pool_year_dates
```

Run `marketpulse report SOURCE --describe` for the field names and each preset's
equivalent filter. Each of the five datasets supports the 197 shared operations
listed by `marketpulse report report-operations`. Those 985 dataset–operation
pairs and the 15 source-specific presets give 1,000 new capabilities. An
operation available through both `report` and `summarize` counts once.
