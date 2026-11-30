"""Broker rate coverage and monthly trading commissions from saved activity."""

from __future__ import annotations

import math
from collections import Counter, defaultdict
from typing import Any

from ..ledger import transaction_currency
from ..models import Transaction, TxnType
from . import report_ledger
from .base import App
from .report_dates import parse_date_argument

GROUP = "ledger"
SOURCES = {
    "trade-fx-coverage": (
        "account_id",
        "account",
        "currency",
        "into_currency",
        "trades",
        "recorded",
        "unrecorded",
        "coverage",
        "unrecorded_ids",
    ),
    "trade-fee-activity": (
        "month",
        "account_id",
        "account",
        "currency",
        "charges",
        "buy_charges",
        "sale_charges",
        "drip_charges",
        "total_fees",
    ),
}
DESCRIPTIONS = {
    "trade-fx-coverage": "Broker FX rate coverage on foreign-currency buys, sells and reinvestments by active account.",
    "trade-fee-activity": "Positive buy, sale and reinvestment fees by calendar month, active account and currency.",
}
PRESETS = {
    "trade-fx-coverage": {
        "fully-recorded": ("ieq", "coverage=full"),
        "partly-recorded": ("ieq", "coverage=partial"),
        "unrecorded": ("ieq", "coverage=none"),
    },
    "trade-fee-activity": {
        "buy-fees": ("gt", "buy_charges=0"),
        "sale-fees": ("gt", "sale_charges=0"),
        "reinvestment-fees": ("gt", "drip_charges=0"),
    },
}

_TRADE_TYPES = (TxnType.BUY, TxnType.SELL, TxnType.DRIP)


def _fx_coverage(app: App) -> list[dict[str, Any]]:
    active_accounts, transactions = app.store.activity_snapshot()
    accounts = {account.saved_id: account for account in active_accounts}
    groups: dict[tuple[int, str], list[Transaction]] = defaultdict(list)
    for txn in transactions:
        if txn.type in _TRADE_TYPES:
            currency = transaction_currency(txn, accounts)
            if currency != "CAD":  # Broker rates are CAD per unit, regardless of the display currency.
                groups[txn.account_id, currency].append(txn)

    rows = []
    for (account_id, currency), trades in sorted(groups.items()):
        missing = sorted(txn.saved_id for txn in trades if txn.fx_rate is None)
        recorded = len(trades) - len(missing)
        rows.append(
            {
                "account_id": account_id,
                "account": accounts[account_id].name,
                "currency": currency,
                "into_currency": "CAD",
                "trades": len(trades),
                "recorded": recorded,
                "unrecorded": len(missing),
                "coverage": "none" if not recorded else "partial" if missing else "full",
                "unrecorded_ids": missing,
            }
        )
    return rows


def _fee_activity(app: App) -> list[dict[str, Any]]:
    # The fees source already resolves a sale's charged currency from its realized gain.
    with app.store._read_snapshot():
        fees = report_ledger.load_source("fees", app)
    groups: dict[tuple[str, int, str], list[dict[str, Any]]] = defaultdict(list)
    for fee in fees:
        if fee["type"] in _TRADE_TYPES and parse_date_argument(fee["date"]) is not None:
            groups[fee["date"][:7], fee["account_id"], fee["currency"]].append(fee)

    rows = []
    for (month, account_id, currency), charges in sorted(groups.items()):
        counts = Counter(fee["type"] for fee in charges)
        total = None
        if all(fee["fee"] is not None for fee in charges):
            try:
                total = math.fsum(fee["fee"] for fee in charges)
            except OverflowError:
                pass  # As in the fees source, an unrepresentable amount is null.
        rows.append(
            {
                "month": month,
                "account_id": account_id,
                "account": charges[0]["account"],
                "currency": currency,
                "charges": len(charges),
                "buy_charges": counts[TxnType.BUY],
                "sale_charges": counts[TxnType.SELL],
                "drip_charges": counts[TxnType.DRIP],
                "total_fees": total,
            }
        )
    return rows


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name == "trade-fx-coverage":
        return _fx_coverage(app)
    if name == "trade-fee-activity":
        return _fee_activity(app)
    raise KeyError(name)
