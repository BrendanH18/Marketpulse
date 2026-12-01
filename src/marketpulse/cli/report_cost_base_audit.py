"""Cost-base adjustments and stock splits from saved activity."""

from __future__ import annotations

import math
from collections import defaultdict
from typing import Any

from ..ledger import transaction_currency
from ..models import Transaction, TxnType
from .base import App
from .report_dates import parse_date_argument

GROUP = "ledger"
SOURCES = {
    "cost-base-adjustments": (
        "year",
        "account_id",
        "account",
        "account_scope",
        "symbol",
        "currency",
        "adjustments",
        "roc_count",
        "acb_increase_count",
        "roc_total",
        "acb_increase_total",
        "net_adjustment",
        "fx_missing",
    ),
    "split-history": (
        "transaction_id",
        "date",
        "account_id",
        "account",
        "account_scope",
        "symbol",
        "pool",
        "ratio",
        "direction",
        "pool_year_dates",
    ),
}
DESCRIPTIONS = {
    "cost-base-adjustments": (
        "Annual return-of-capital and cost-base-increase adjustments by active account, symbol and currency."
    ),
    "split-history": (
        "Recorded stock splits in active accounts with direction, ACB pool and same-year pool split dates."
    ),
}
PRESETS = {
    "cost-base-adjustments": {
        "taxable": ("ieq", "account_scope=taxable"),
        "missing-fx": ("gt", "fx_missing=0"),
        "net-increase": ("gt", "net_adjustment=0"),
    },
    "split-history": {
        "forward": ("ieq", "direction=forward"),
        "reverse": ("ieq", "direction=reverse"),
        "taxable": ("ieq", "account_scope=taxable"),
    },
}


def _finite_sum(values: list[float | None]) -> float | None:
    if any(value is None or not math.isfinite(value) for value in values):
        return None
    try:
        total = math.fsum(value for value in values if value is not None)
    except OverflowError:
        return None
    return total if math.isfinite(total) else None


def _valid_date(value: object) -> bool:
    return isinstance(value, str) and parse_date_argument(value) is not None


def _cost_base_adjustments(app: App) -> list[dict[str, Any]]:
    active_accounts, transactions = app.store.activity_snapshot()
    accounts = {account.saved_id: account for account in active_accounts}
    groups: dict[tuple[str, int, str, str], list[Transaction]] = defaultdict(list)
    for txn in transactions:
        if txn.type in (TxnType.ROC, TxnType.ACB_INCREASE) and _valid_date(txn.date):
            symbol = (txn.symbol or "").upper()
            currency = transaction_currency(txn, accounts)
            groups[txn.date[:4], txn.account_id, symbol, currency].append(txn)

    rows = []
    for (year, account_id, symbol, currency), entries in sorted(groups.items()):
        account = accounts[account_id]
        roc_txns = [txn for txn in entries if txn.type is TxnType.ROC]
        increase_txns = [txn for txn in entries if txn.type is TxnType.ACB_INCREASE]
        roc_total = _finite_sum([txn.amount for txn in roc_txns])
        increase_total = _finite_sum([txn.amount for txn in increase_txns])
        net_adjustment = None
        if increase_total is not None and roc_total is not None:
            difference = increase_total - roc_total
            if math.isfinite(difference):
                net_adjustment = difference
        rows.append(
            {
                "year": year,
                "account_id": account_id,
                "account": account.name,
                "account_scope": "registered" if account.type.registered else "taxable",
                "symbol": symbol,
                "currency": currency,
                "adjustments": len(entries),
                "roc_count": len(roc_txns),
                "acb_increase_count": len(increase_txns),
                "roc_total": roc_total,
                "acb_increase_total": increase_total,
                "net_adjustment": net_adjustment,
                "fx_missing": sum(1 for txn in entries if currency != "CAD" and txn.fx_rate is None),
            }
        )
    return rows


def _split_history(app: App) -> list[dict[str, Any]]:
    store = app.store
    # Read the links and ledger together. activity_snapshot opens its own transaction.
    with store._read_snapshot():
        accounts = {account.saved_id: account for account in store.accounts()}
        transactions = store.transactions()
        links = store.identical_property()
    splits = [txn for txn in transactions if txn.type is TxnType.SPLIT and txn.account_id in accounts]
    pool_year_dates: dict[tuple[str, str], set[str]] = defaultdict(set)
    for txn in splits:
        if _valid_date(txn.date):
            symbol = (txn.symbol or "").upper()
            pool_year_dates[links.get(symbol, symbol), txn.date[:4]].add(txn.date)

    rows = []
    for txn in sorted(splits, key=lambda txn: (txn.date, txn.account_id, (txn.symbol or "").upper(), txn.saved_id)):
        account = accounts[txn.account_id]
        symbol = (txn.symbol or "").upper()
        pool = links.get(symbol, symbol)
        ratio = txn.ratio if isinstance(txn.ratio, (int, float)) and math.isfinite(txn.ratio) else None
        if ratio is None or ratio <= 0:
            direction = "unknown"
        elif ratio > 1:
            direction = "forward"
        elif ratio < 1:
            direction = "reverse"
        else:
            direction = "neutral"
        rows.append(
            {
                "transaction_id": txn.saved_id,
                "date": txn.date,
                "account_id": txn.account_id,
                "account": account.name,
                "account_scope": "registered" if account.type.registered else "taxable",
                "symbol": symbol,
                "pool": pool,
                "ratio": ratio,
                "direction": direction,
                "pool_year_dates": len(pool_year_dates[pool, txn.date[:4]]) if _valid_date(txn.date) else 0,
            }
        )
    return rows


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name == "cost-base-adjustments":
        return _cost_base_adjustments(app)
    if name == "split-history":
        return _split_history(app)
    raise KeyError(name)
