"""Manual valuation evidence reflects visible saved marks without repricing the ledger."""

import math

import pytest

from marketpulse.cli.base import App
from marketpulse.cli.report_manual_valuations import SOURCES, load_source
from marketpulse.models import Account, Asset, AssetKind, Transaction, TxnType


@pytest.fixture
def app(tracker, fake):
    app = App()
    app._tracker = tracker
    store = tracker.store
    cad = store.add_account(Account("Fictional CAD")).saved_id
    usd = store.add_account(Account("Fictional USD", currency="USD")).saved_id
    archived = store.add_account(Account("Fictional Archived", archived=True)).saved_id
    for symbol in ("ART", "LAND", "COLLECTION", "HIDDEN"):
        store.upsert_asset(Asset(symbol, kind=AssetKind.MANUAL))
    store.upsert_asset(Asset("FORMER-MANUAL", kind=AssetKind.MANUAL))
    store.add_transactions(
        [
            Transaction(cad, TxnType.BUY, "2024-01-01", "ART", quantity=2, price=80),
            Transaction(usd, TxnType.BUY, "2024-01-01", "ART", quantity=1, price=70),
            Transaction(cad, TxnType.VALUATION, "2024-01-03", "ART", price=100),
            Transaction(usd, TxnType.VALUATION, "2024-01-03", "ART", price=115, currency="CAD"),
            Transaction(usd, TxnType.VALUATION, "2024-02-03", "ART", price=0),
            Transaction(archived, TxnType.VALUATION, "2024-03-03", "ART", price=900),
            Transaction(archived, TxnType.BUY, "2024-01-01", "LAND", quantity=4, price=200),
            Transaction(archived, TxnType.TRANSFER, "2024-02-01", "LAND", quantity=2, target_account_id=cad),
            Transaction(archived, TxnType.VALUATION, "2024-02-02", "LAND", price=1300),
            Transaction(cad, TxnType.BUY, "2024-01-01", "COLLECTION", quantity=1, price=50),
            Transaction(cad, TxnType.VALUATION, "2024-02-01", "COLLECTION", price=65),
            Transaction(cad, TxnType.SELL, "2024-03-01", "COLLECTION", quantity=1, price=70),
            Transaction(archived, TxnType.BUY, "2024-01-01", "HIDDEN", quantity=1, price=75),
            Transaction(archived, TxnType.VALUATION, "2024-02-03", "HIDDEN", price=80),
            Transaction(cad, TxnType.BUY, "2024-01-01", "FORMER-MANUAL", quantity=1, price=2),
            Transaction(cad, TxnType.VALUATION, "2024-02-01", "FORMER-MANUAL", price=3),
        ]
    )
    store.delete_asset("FORMER-MANUAL")
    changes = store._conn.total_changes
    yield app
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_history_compares_visible_manual_prices_by_symbol_and_currency(app):
    rows = load_source("manual-valuation-history", app)
    assert all(tuple(row) == SOURCES["manual-valuation-history"] for row in rows)
    assert [(row["symbol"], row["transaction_id"], row["status"]) for row in rows] == [
        ("ART", 3, "superseded"),
        ("ART", 4, "superseded"),
        ("COLLECTION", 11, "latest"),
        ("FORMER-MANUAL", 16, "latest"),
        ("ART", 5, "latest"),
    ]
    initial, correction, _, _, latest = rows
    assert initial["price_change"] is None
    assert (correction["previous_date"], correction["previous_price"], correction["price_change"]) == (
        correction["date"],
        100,
        15,
    )
    assert (latest["price"], latest["currency"], latest["previous_price"], latest["previous_currency"]) == (
        0,
        "USD",
        115,
        "CAD",
    )
    assert latest["price_change"] is None


def test_coverage_redacts_archived_marks_and_keeps_holdings_transferred_from_archive(app):
    rows = load_source("manual-valuation-coverage", app)
    assert all(tuple(row) == SOURCES["manual-valuation-coverage"] for row in rows)
    assert [(row["account"], row["symbol"], row["quantity"]) for row in rows] == [
        ("Fictional CAD", "ART", 2),
        ("Fictional CAD", "LAND", 2),
        ("Fictional USD", "ART", 1),
    ]
    assert all(row["mark_status"] == "redacted" for row in rows)
    for field in (
        "mark_transaction_id",
        "mark_date",
        "mark_price",
        "mark_currency",
        "mark_account",
        "currency_matches",
    ):
        assert all(row[field] is None for row in rows)


@pytest.mark.parametrize(
    "date,price,reported_price",
    [("2024-02-30", 999, 999), ("2024-02-01", -1, None), ("2024-02-01", math.inf, None)],
)
def test_coverage_flags_the_latest_invalid_mark(tracker, date, price, reported_price):
    app = App()
    app._tracker = tracker
    store = tracker.store
    account = store.add_account(Account("Fictional Account")).saved_id
    store.upsert_asset(Asset("ART", kind=AssetKind.MANUAL))
    store.add_transaction(Transaction(account, TxnType.BUY, "2024-01-01", "ART", quantity=1, price=50))
    valid = store.add_transaction(Transaction(account, TxnType.VALUATION, "2024-01-03", "ART", price=65))
    (row,) = load_source("manual-valuation-coverage", app)
    assert (row["mark_status"], row["mark_transaction_id"], row["mark_price"]) == ("visible", valid.saved_id, 65)
    invalid = store.add_transaction(Transaction(account, TxnType.VALUATION, "2024-02-01", "ART", price=80))
    store._exec("UPDATE transactions SET date = ?, price = ? WHERE id = ?", (date, price, invalid.saved_id))

    first, last = load_source("manual-valuation-history", app)
    assert (first["status"], last["status"], last["price"], last["date"]) == ("latest", "invalid", reported_price, date)
    (row,) = load_source("manual-valuation-coverage", app)
    assert row["mark_status"] == "invalid"
    assert row["mark_transaction_id"] is None
