"""Foreign-property classifications and identical-property pools from saved activity."""

from __future__ import annotations

from collections import defaultdict
from typing import Any

from ..models import Account, AssetKind, Transaction, TxnType
from ..tax import is_foreign_property, pool_symbol
from .base import App
from .report_dates import parse_date_argument

GROUP = "ledger"
SOURCES = {
    "foreign-property-assets": (
        "symbol",
        "asset_kind",
        "classification",
        "source",
        "override",
        "taxable_accounts",
        "registered_accounts",
        "transactions",
        "last_date",
    ),
    "identical-property-pools": (
        "pool",
        "linked_symbols",
        "linked_count",
        "active_accounts",
        "taxable_accounts",
        "transactions",
        "first_date",
        "last_date",
        "splits",
    ),
}
DESCRIPTIONS = {
    "foreign-property-assets": (
        "T1135 foreign-property classification and account usage for active symbols and saved assets."
    ),
    "identical-property-pools": (
        "Saved identical-property ACB pools with linked symbols, active account counts and split counts."
    ),
}
PRESETS = {
    "foreign-property-assets": {
        "foreign": ("ieq", "classification=foreign"),
        "overridden": ("ieq", "source=override"),
        "taxable": ("gt", "taxable_accounts=0"),
    },
    "identical-property-pools": {
        "multi-account": ("gt", "active_accounts=1"),
        "taxable": ("gt", "taxable_accounts=0"),
        "with-splits": ("gt", "splits=0"),
    },
}


def _activity_by_symbol(transactions: list[Transaction], accounts: dict[int, Account]) -> dict[str, list[Transaction]]:
    groups: dict[str, list[Transaction]] = defaultdict(list)
    for txn in transactions:
        if txn.symbol and txn.account_id in accounts:
            groups[txn.symbol.upper()].append(txn)
    return groups


def _account_usage(transactions: list[Transaction], accounts: dict[int, Account]) -> tuple[int, int]:
    involved = {txn.account_id for txn in transactions}
    involved.update(
        txn.target_account_id
        for txn in transactions
        if txn.type is TxnType.TRANSFER and txn.target_account_id is not None and txn.target_account_id in accounts
    )
    taxable = sum(1 for account_id in involved if not accounts[account_id].type.registered)
    return len(involved), taxable


def _valid_dates(transactions: list[Transaction]) -> list[str]:
    return [txn.date for txn in transactions if isinstance(txn.date, str) and parse_date_argument(txn.date) is not None]


def _foreign_property_assets(app: App) -> list[dict[str, Any]]:
    store = app.store
    # activity_snapshot opens its own transaction. Read the activity and assets together here.
    with store._read_snapshot():
        active_accounts, transactions = store.accounts(), store.transactions()
        assets = store.assets()
        links = store.identical_property()
    accounts = {account.saved_id: account for account in active_accounts}
    activity = _activity_by_symbol(transactions, accounts)
    symbols = {symbol.upper() for symbol in assets if symbol} | activity.keys()

    rows = []
    for symbol in sorted(symbols):
        asset = assets.get(symbol)
        pool = pool_symbol(symbol, links)
        pool_asset = assets.get(pool)
        override = pool_asset.foreign_property if pool_asset is not None else None
        matching = activity.get(symbol, [])
        active, taxable = _account_usage(matching, accounts)
        rows.append(
            {
                "symbol": symbol,
                "asset_kind": asset.kind.value if asset is not None else AssetKind.MARKET.value,
                "classification": "foreign" if is_foreign_property(pool, pool_asset) else "excluded",
                "source": "override" if override is not None else "inferred",
                "override": override,
                "taxable_accounts": taxable,
                "registered_accounts": active - taxable,
                "transactions": len(matching),
                "last_date": max(_valid_dates(matching), default=None),
            }
        )
    return rows


def _identical_property_pools(app: App) -> list[dict[str, Any]]:
    store = app.store
    with store._read_snapshot():
        links = store.identical_property()
        active_accounts, transactions = store.accounts(), store.transactions()
    accounts = {account.saved_id: account for account in active_accounts}
    activity = _activity_by_symbol(transactions, accounts)
    pools: dict[str, list[str]] = defaultdict(list)
    for symbol, pool in links.items():
        pools[pool].append(symbol)

    rows = []
    for pool, members in sorted(pools.items()):
        linked_symbols = sorted(members)
        pool_symbols = {pool, *linked_symbols}
        matching = [txn for symbol in pool_symbols for txn in activity.get(symbol, [])]
        active, taxable = _account_usage(matching, accounts)
        dates = _valid_dates(matching)
        rows.append(
            {
                "pool": pool,
                "linked_symbols": linked_symbols,
                "linked_count": len(linked_symbols),
                "active_accounts": active,
                "taxable_accounts": taxable,
                "transactions": len(matching),
                "first_date": min(dates, default=None),
                "last_date": max(dates, default=None),
                "splits": sum(1 for txn in matching if txn.type is TxnType.SPLIT),
            }
        )
    return rows


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name == "foreign-property-assets":
        return _foreign_property_assets(app)
    if name == "identical-property-pools":
        return _identical_property_pools(app)
    raise KeyError(name)
