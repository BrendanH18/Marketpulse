"""Contribution-room flow coverage from saved registered account activity."""

from __future__ import annotations

import math
from typing import Any

from ..ledger import transaction_currency
from ..models import AccountType, Transaction, TxnType
from .base import App

GROUP = "ledger"
SOURCES = {
    "registered-flow-audit": (
        "transaction_id",
        "date",
        "account_id",
        "account",
        "account_type",
        "flow_kind",
        "symbol",
        "currency",
        "amount",
        "fx_status",
        "price_status",
    ),
}
DESCRIPTIONS = {
    "registered-flow-audit": (
        "Contribution-room flows into and out of active registered accounts with FX and valuation status."
    ),
}
PRESETS = {
    "registered-flow-audit": {
        "missing-fx": ("ieq", "fx_status=missing"),
        "in-kind": ("ieq", "flow_kind=in-kind-contribution"),
        "missing-price": ("ieq", "price_status=missing"),
    },
}


def _transfer_value(txn: Transaction) -> float | None:
    quantity, price = txn.quantity, txn.price
    if (
        quantity is None
        or price is None
        or not math.isfinite(quantity)
        or not math.isfinite(price)
        or quantity <= 0
        or price <= 0
    ):
        return None
    value = quantity * price
    return value if math.isfinite(value) else None


def _registered_flows(app: App) -> list[dict[str, Any]]:
    active_accounts, transactions = app.store.activity_snapshot()
    accounts = {account.saved_id: account for account in active_accounts}
    rows: list[dict[str, Any]] = []
    for txn in transactions:
        source = accounts[txn.account_id]
        price_status = "not-applicable"
        if txn.type in (TxnType.DEPOSIT, TxnType.WITHDRAWAL) and source.type.registered:
            target = source
            flow_kind = "deposit" if txn.type is TxnType.DEPOSIT else "withdrawal"
            symbol = None
            amount = txn.amount if isinstance(txn.amount, (int, float)) and math.isfinite(txn.amount) else None
        elif (
            txn.type is TxnType.TRANSFER
            and txn.target_account_id is not None
            and txn.target_account_id in accounts
            and txn.target_account_id != txn.account_id
            and accounts[txn.target_account_id].type.registered
        ):
            target = accounts[txn.target_account_id]
            symbol = txn.symbol.upper() if txn.symbol else None
            amount = _transfer_value(txn)
            if not source.type.registered and target.type in (AccountType.TFSA, AccountType.FHSA):
                flow_kind = "in-kind-contribution"
                price_status = "recorded" if amount is not None else "missing"
            elif not source.type.registered:
                flow_kind = "in-kind-transfer"
            elif source.type is target.type:
                flow_kind = "same-type-transfer"
            else:
                flow_kind = "registered-transfer"
        else:
            continue

        currency = transaction_currency(txn, accounts)
        rows.append(
            {
                "transaction_id": txn.saved_id,
                "date": txn.date,
                "account_id": target.saved_id,
                "account": target.name,
                "account_type": target.type.value,
                "flow_kind": flow_kind,
                "symbol": symbol,
                "currency": currency,
                "amount": amount,
                "fx_status": "cad" if currency == "CAD" else "recorded" if txn.fx_rate is not None else "missing",
                "price_status": price_status,
            }
        )
    return sorted(rows, key=lambda row: (row["date"], row["account_id"], row["transaction_id"]))


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name == "registered-flow-audit":
        return _registered_flows(app)
    raise KeyError(name)
