"""Saved manual prices and their coverage of open holdings in active accounts."""

from __future__ import annotations

import math
from typing import Any

from ..ledger import Holding, replay, transaction_currency
from ..models import Account, AssetKind, Transaction, TxnType
from .base import App
from .report_dates import parse_date_argument

GROUP = "ledger"
SOURCES = {
    "manual-valuation-history": (
        "transaction_id",
        "date",
        "account_id",
        "account",
        "symbol",
        "price",
        "currency",
        "status",
        "previous_date",
        "previous_price",
        "previous_currency",
        "price_change",
    ),
    "manual-valuation-coverage": (
        "account_id",
        "account",
        "symbol",
        "quantity",
        "currency",
        "mark_status",
        "mark_transaction_id",
        "mark_date",
        "mark_price",
        "mark_currency",
        "mark_account",
        "currency_matches",
    ),
}
DESCRIPTIONS = {
    "manual-valuation-history": "Saved manual prices in active accounts, with status and changes by symbol.",
    "manual-valuation-coverage": "Open manual holdings and the status of the latest saved mark for each symbol.",
}
PRESETS = {
    "manual-valuation-history": {
        "latest": ("ieq", "status=latest"),
        "superseded": ("ieq", "status=superseded"),
        "invalid": ("ieq", "status=invalid"),
    },
    "manual-valuation-coverage": {
        "has-mark": ("in_values", 'mark_status=["visible","redacted"]'),
        "missing-mark": ("in_values", 'mark_status=["missing","invalid"]'),
        "currency-mismatch": ("in_values", "currency_matches=[false]"),
    },
}


def _valid_price(txn: Transaction) -> float | None:
    price = txn.price
    return price if isinstance(price, (float, int)) and math.isfinite(price) and price >= 0 else None


def _valid_date(txn: Transaction) -> bool:
    return isinstance(txn.date, str) and parse_date_argument(txn.date) is not None


def _history(marks: list[Transaction], accounts: dict[int, Account]) -> list[dict[str, Any]]:
    latest: dict[str, dict[str, Any]] = {}
    rows: list[dict[str, Any]] = []
    for mark in marks:
        price = _valid_price(mark)
        valid = price is not None and _valid_date(mark)
        currency = transaction_currency(mark, accounts)
        previous = latest.get(mark.symbol) if valid else None
        price_change = None
        if price is not None and previous and currency == previous["currency"]:
            price_change = price - previous["price"]
        row = {
            "transaction_id": mark.saved_id,
            "date": mark.date if isinstance(mark.date, str) else None,
            "account_id": mark.account_id,
            "account": accounts[mark.account_id].name,
            "symbol": mark.symbol,
            "price": price,
            "currency": currency,
            "status": "latest" if valid else "invalid",
            "previous_date": previous["date"] if previous else None,
            "previous_price": previous["price"] if previous else None,
            "previous_currency": previous["currency"] if previous else None,
            "price_change": price_change,
        }
        if valid:
            if previous:
                previous["status"] = "superseded"
            latest[mark.symbol] = row
        rows.append(row)
    return rows


def _coverage(holdings: list[Holding], marks: list[Transaction], accounts: dict[int, Account]) -> list[dict[str, Any]]:
    # As in replay, the last mark by date and transaction ID wins across accounts.
    latest = {mark.symbol: mark for mark in marks}
    rows = []
    for holding in holdings:
        mark = latest.get(holding.symbol)
        if mark is None:
            status = "missing"
        elif mark.account_id not in accounts:
            status = "redacted"
            mark = None
        elif not _valid_date(mark) or _valid_price(mark) is None:
            status = "invalid"
            mark = None
        else:
            status = "visible"
        mark_currency = transaction_currency(mark, accounts) if mark is not None else None
        rows.append(
            {
                "account_id": holding.account_id,
                "account": accounts[holding.account_id].name,
                "symbol": holding.symbol,
                "quantity": holding.quantity if math.isfinite(holding.quantity) else None,
                "currency": holding.currency,
                "mark_status": status,
                "mark_transaction_id": mark.saved_id if mark is not None else None,
                "mark_date": mark.date if mark is not None else None,
                "mark_price": mark.price if mark is not None else None,
                "mark_currency": mark_currency,
                "mark_account": accounts[mark.account_id].name if mark is not None else None,
                "currency_matches": holding.currency == mark_currency if mark_currency is not None else None,
            }
        )
    return rows


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name not in SOURCES:
        raise KeyError(name)
    store = app.store
    if name == "manual-valuation-history":
        active_accounts, transactions = store.activity_snapshot()
        marks = [txn for txn in transactions if txn.type is TxnType.VALUATION]
        return _history(marks, {account.saved_id: account for account in active_accounts})
    with store._read_snapshot():
        accounts = store.account_map()
        manual_symbols = {symbol for symbol, asset in store.assets().items() if asset.kind is AssetKind.MANUAL}
        transactions = store.transactions()
    active = {account_id: account for account_id, account in accounts.items() if not account.archived}
    marks = [txn for txn in transactions if txn.type is TxnType.VALUATION and txn.symbol in manual_symbols]
    # Keep positions transferred in from archives. Manual prices never change a position's units.
    postings = [txn for txn in transactions if txn.type is not TxnType.VALUATION]
    open_holdings = replay(postings, accounts).open_holdings()
    holdings = [h for h in open_holdings if h.account_id in active and h.symbol in manual_symbols]
    return _coverage(holdings, marks, active)
