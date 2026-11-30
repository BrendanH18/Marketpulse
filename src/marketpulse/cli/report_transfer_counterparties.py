"""Two-sided transfer history between an active account and each of its counterparties."""

from __future__ import annotations

from collections import defaultdict
from typing import Any

from ..models import Transaction, TxnType
from .base import App
from .report_dates import parse_date_argument

GROUP = "ledger"
SOURCES = {
    "transfer-counterparties": (
        "account_id",
        "account",
        "counterparty_id",
        "counterparty",
        "direction",
        "sent",
        "received",
        "transfers",
        "first_date",
        "last_date",
        "symbols",
    ),
}
DESCRIPTIONS = {
    "transfer-counterparties": "Transfers sent and received by each active account with each active counterparty.",
}
PRESETS = {
    "transfer-counterparties": {
        "two-way": ("ieq", "direction=two-way"),
        "sent-only": ("ieq", "direction=sent-only"),
        "received-only": ("ieq", "direction=received-only"),
    },
}


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name not in SOURCES:
        raise KeyError(name)
    active, transactions = app.store.activity_snapshot()
    accounts = {account.saved_id: account.name for account in active}
    groups: dict[tuple[int, int], list[Transaction]] = defaultdict(list)
    for txn in transactions:
        target = txn.target_account_id
        if txn.type is TxnType.TRANSFER and target is not None and target in accounts and target != txn.account_id:
            groups[txn.account_id, target].append(txn)
            groups[target, txn.account_id].append(txn)

    rows = []
    for (account_id, counterparty_id), entries in sorted(groups.items()):
        dates = [txn.date for txn in entries if isinstance(txn.date, str) and parse_date_argument(txn.date)]
        sent = sum(txn.account_id == account_id for txn in entries)
        received = len(entries) - sent
        direction = "two-way"
        if not received:
            direction = "sent-only"
        elif not sent:
            direction = "received-only"
        rows.append(
            {
                "account_id": account_id,
                "account": accounts[account_id],
                "counterparty_id": counterparty_id,
                "counterparty": accounts[counterparty_id],
                "direction": direction,
                "sent": sent,
                "received": received,
                "transfers": len(entries),
                "first_date": min(dates, default=None),
                "last_date": max(dates, default=None),
                "symbols": sorted({txn.symbol for txn in entries if txn.symbol}),
            }
        )
    return rows
