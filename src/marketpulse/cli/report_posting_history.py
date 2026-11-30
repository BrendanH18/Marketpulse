"""Posting intervals and annual symbol activity from the saved ledger."""

from __future__ import annotations

from collections import Counter, defaultdict
from collections.abc import Iterable, Iterator
from datetime import date
from itertools import pairwise
from typing import Any

from ..models import Transaction, TxnType
from .base import App
from .report_dates import parse_date_argument

GROUP = "ledger"
SOURCES = {
    "transaction-intervals": (
        "account_id",
        "account",
        "previous_date",
        "date",
        "days_elapsed",
        "previous_transactions",
        "transactions",
    ),
    "symbol-activity-years": (
        "year",
        "account_id",
        "account",
        "symbol",
        "first_date",
        "last_date",
        "posting_days",
        "transactions",
        "type_counts",
        "bought_and_sold",
    ),
}
DESCRIPTIONS = {
    "transaction-intervals": "Elapsed calendar days between successive posting dates in an active account.",
    "symbol-activity-years": "Annual posting days and transaction type counts per active account and symbol.",
}
PRESETS = {
    "transaction-intervals": {
        "consecutive-days": ("in_values", "days_elapsed=[1]"),
        "long-break": ("ge", "days_elapsed=30"),
        "multiple-postings": ("gt", "transactions=1"),
    },
    "symbol-activity-years": {
        "bought-and-sold": ("in_values", "bought_and_sold=[true]"),
        "single-day": ("in_values", "posting_days=[1]"),
        "transfers": ("has_key", "type_counts=TRANSFER"),
    },
}

Posting = tuple[int, date, Transaction]


def _postings(transactions: list[Transaction], accounts: dict[int, str]) -> Iterator[Posting]:
    for txn in transactions:
        day = parse_date_argument(txn.date) if isinstance(txn.date, str) else None
        if day is None:
            continue
        yield txn.account_id, day, txn
        # As in transaction-months, a transfer between active accounts posts at both ends.
        target = txn.target_account_id
        if txn.type is TxnType.TRANSFER and target is not None and target != txn.account_id and target in accounts:
            yield target, day, txn


def _intervals(postings: Iterable[Posting], accounts: dict[int, str]) -> list[dict[str, Any]]:
    counts: dict[int, Counter[date]] = defaultdict(Counter)
    for account_id, day, _ in postings:
        counts[account_id][day] += 1
    rows = []
    for account_id, daily in sorted(counts.items()):
        for previous, current in pairwise(sorted(daily)):
            rows.append(
                {
                    "account_id": account_id,
                    "account": accounts[account_id],
                    "previous_date": previous.isoformat(),
                    "date": current.isoformat(),
                    "days_elapsed": (current - previous).days,
                    "previous_transactions": daily[previous],
                    "transactions": daily[current],
                }
            )
    return rows


def _symbol_years(postings: Iterable[Posting], accounts: dict[int, str]) -> list[dict[str, Any]]:
    groups: dict[tuple[int, int, str], list[Transaction]] = defaultdict(list)
    for account_id, day, txn in postings:
        if txn.symbol:
            groups[day.year, account_id, txn.symbol].append(txn)
    rows = []
    for (year, account_id, symbol), entries in sorted(groups.items()):
        dates = {txn.date for txn in entries}
        types = Counter(txn.type.value for txn in entries)
        rows.append(
            {
                "year": year,
                "account_id": account_id,
                "account": accounts[account_id],
                "symbol": symbol,
                "first_date": min(dates),
                "last_date": max(dates),
                "posting_days": len(dates),
                "transactions": len(entries),
                "type_counts": dict(sorted(types.items())),
                "bought_and_sold": "BUY" in types and "SELL" in types,
            }
        )
    return rows


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name not in SOURCES:
        raise KeyError(name)
    active_accounts, transactions = app.store.activity_snapshot()
    accounts = {account.saved_id: account.name for account in active_accounts}
    postings = _postings(transactions, accounts)
    return _intervals(postings, accounts) if name == "transaction-intervals" else _symbol_years(postings, accounts)
