"""Saved tax classifications and identical-property pools on a fictional ledger."""

import pytest

from marketpulse.cli.base import App
from marketpulse.cli.report_tax_audit import SOURCES, load_source
from marketpulse.models import Account, AccountType, Asset, AssetKind, Transaction, TxnType


@pytest.fixture
def app(tracker, monkeypatch, fake):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    taxable = store.add_account(Account("Fictional Taxable")).saved_id
    registered = store.add_account(Account("Fictional Registered", AccountType.TFSA)).saved_id
    archived = store.add_account(Account("Fictional Archived", archived=True)).saved_id
    store.upsert_asset(Asset("FIGMENT.V", foreign_property=True))
    store.upsert_asset(Asset("FIGMENT-LOCAL", foreign_property=False))
    store.upsert_asset(Asset("FIGMENT-UNUSED", kind=AssetKind.MANUAL))
    store.add_transactions(
        [
            Transaction(taxable, TxnType.BUY, "2024-01-02", "figment", 10, 10, currency="USD"),
            Transaction(registered, TxnType.BUY, "2024-01-03", "FIGMENT.TO", 2, 10),
            Transaction(taxable, TxnType.BUY, "2024-01-04", "FIGMENT.V", 3, 10),
            Transaction(taxable, TxnType.BUY, "2024-01-05", "FIGMENT-LOCAL", 3, 10),
            Transaction(taxable, TxnType.TRANSFER, "2024-01-06", "FIGMENT", 1, target_account_id=registered),
            Transaction(taxable, TxnType.TRANSFER, "2024-01-07", "FIGMENT", 1, target_account_id=archived),
            Transaction(registered, TxnType.SPLIT, "2024-01-08", "FIGMENT.TO", ratio=2),
            Transaction(archived, TxnType.BUY, "2023-12-01", "FIGMENT", 5, 10),
            Transaction(archived, TxnType.SPLIT, "2024-02-01", "FIGMENT.TO", ratio=2),
            Transaction(archived, TxnType.BUY, "2024-02-02", "FIGMENT-HIDDEN", 5, 10),
            Transaction(taxable, TxnType.DEPOSIT, "2024-02-03", amount=10),
        ]
    )
    # Simulate an invalid date in saved activity.
    bad = store.add_transaction(Transaction(taxable, TxnType.BUY, "2024-02-04", "FIGMENT", 1, 10))
    store._exec("UPDATE transactions SET date = ? WHERE id = ?", ("2024-02-30", bad.saved_id))
    store.link_identical("FIGMENT.V", "FIGMENT")
    store.link_identical("FIGMENT.TO", "FIGMENT")
    store.link_identical("FIGMENT-HIDDEN", "FIGMENT-UNUSED")
    changes = store._conn.total_changes
    yield App()
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_foreign_property_assets_reports_inference_overrides_and_active_usage(app):
    rows = load_source("foreign-property-assets", app)
    assert all(tuple(row) == SOURCES["foreign-property-assets"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        ("FIGMENT", "market", "foreign", "inferred", None, 1, 1, 4, "2024-01-07"),
        ("FIGMENT-LOCAL", "market", "canadian", "override", False, 1, 0, 1, "2024-01-05"),
        ("FIGMENT-UNUSED", "manual", "canadian", "inferred", None, 0, 0, 0, None),
        ("FIGMENT.TO", "market", "canadian", "inferred", None, 0, 1, 2, "2024-01-08"),
        ("FIGMENT.V", "market", "foreign", "override", True, 1, 0, 1, "2024-01-04"),
    ]


def test_identical_property_pools_reports_links_and_active_activity(app):
    rows = load_source("identical-property-pools", app)
    assert all(tuple(row) == SOURCES["identical-property-pools"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        ("FIGMENT", ["FIGMENT.TO", "FIGMENT.V"], 2, 2, 1, 7, "2024-01-02", "2024-01-08", 1),
        ("FIGMENT-UNUSED", ["FIGMENT-HIDDEN"], 1, 0, 0, 0, None, None, 0),
    ]


def test_load_source_rejects_unknown_source():
    with pytest.raises(KeyError, match="unknown-source"):
        load_source("unknown-source", App())
