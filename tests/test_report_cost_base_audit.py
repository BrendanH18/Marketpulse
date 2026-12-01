"""Saved cost-base adjustments and stock splits on a fictional ledger."""

import pytest

from marketpulse.cli.base import App
from marketpulse.cli.report_cost_base_audit import SOURCES, load_source
from marketpulse.models import Account, AccountType, Transaction, TxnType


@pytest.fixture
def app(tracker, monkeypatch, fake):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    taxable = store.add_account(Account("Fictional Cash")).saved_id
    registered = store.add_account(Account("Fictional TFSA", type=AccountType.TFSA)).saved_id
    archived = store.add_account(Account("Fictional Archived", archived=True)).saved_id
    store.add_transactions(
        [
            Transaction(taxable, TxnType.ROC, "2024-01-03", "BERRY.TO", amount=10),
            Transaction(taxable, TxnType.ACB_INCREASE, "2024-03-01", "BERRY.TO", amount=4),
            Transaction(taxable, TxnType.ROC, "2024-01-20", "BERRY.TO", amount=3, currency="USD", fx_rate=1.32),
            Transaction(taxable, TxnType.ROC, "2024-02-01", "BERRY.TO", amount=2, currency="USD"),
            Transaction(
                taxable, TxnType.ACB_INCREASE, "2024-03-01", "BERRY.TO", amount=9, currency="USD", fx_rate=1.35
            ),
            Transaction(registered, TxnType.ACB_INCREASE, "2024-03-01", "BERRY.TO", amount=7),
            Transaction(archived, TxnType.ROC, "2024-01-03", "BERRY.TO", amount=99),
            Transaction(taxable, TxnType.ROC, "2025-01-03", "BERRY.TO", amount=2),
            Transaction(registered, TxnType.SPLIT, "2024-01-10", "BERRY.TO", ratio=2.0),
            Transaction(taxable, TxnType.SPLIT, "2024-01-10", "BERRY.TO", ratio=2.0),
            Transaction(taxable, TxnType.SPLIT, "2024-05-10", "BRAMBLE", ratio=0.25),
            Transaction(registered, TxnType.SPLIT, "2025-01-10", "BRAMBLE", ratio=1.0),
            Transaction(archived, TxnType.SPLIT, "2024-08-10", "BRAMBLE", ratio=4.0),
            Transaction(taxable, TxnType.DIVIDEND, "2024-04-01", "BERRY.TO", amount=5),
        ]
    )
    store.link_identical("BRAMBLE", "BERRY.TO")
    # Simulate malformed legacy rows that would be rejected on entry.
    roc = store.add_transaction(Transaction(taxable, TxnType.ROC, "2024-01-31", "BERRY.TO", amount=100))
    split = store.add_transaction(Transaction(taxable, TxnType.SPLIT, "2024-01-31", "BRAMBLE", ratio=2.0))
    store._exec("UPDATE transactions SET date = ? WHERE id IN (?, ?)", ("2024-02-30", roc.saved_id, split.saved_id))
    store._exec("UPDATE transactions SET ratio = ? WHERE id = ?", (float("inf"), split.saved_id))
    for ratio in (0, -2):
        split = store.add_transaction(Transaction(taxable, TxnType.SPLIT, "2024-05-10", "BRAMBLE", ratio=2.0))
        store._exec("UPDATE transactions SET ratio = ? WHERE id = ?", (ratio, split.saved_id))
    changes = store._conn.total_changes
    yield App()
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_cost_base_adjustments_groups_by_year_account_symbol_and_currency(app):
    app.config.base_currency = "EUR"
    rows = load_source("cost-base-adjustments", app)
    assert all(tuple(row) == SOURCES["cost-base-adjustments"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        ("2024", 1, "Fictional Cash", "taxable", "BERRY.TO", "CAD", 2, 1, 1, 10.0, 4.0, -6.0, 0),
        ("2024", 1, "Fictional Cash", "taxable", "BERRY.TO", "USD", 3, 2, 1, 5.0, 9.0, 4.0, 1),
        ("2024", 2, "Fictional TFSA", "registered", "BERRY.TO", "CAD", 1, 0, 1, 0.0, 7.0, 7.0, 0),
        ("2025", 1, "Fictional Cash", "taxable", "BERRY.TO", "CAD", 1, 1, 0, 2.0, 0.0, -2.0, 0),
    ]


def test_split_history_counts_distinct_dates_in_each_pool_and_year(app):
    rows = load_source("split-history", app)
    assert all(tuple(row) == SOURCES["split-history"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        (10, "2024-01-10", 1, "Fictional Cash", "taxable", "BERRY.TO", "BERRY.TO", 2.0, "forward", 2),
        (9, "2024-01-10", 2, "Fictional TFSA", "registered", "BERRY.TO", "BERRY.TO", 2.0, "forward", 2),
        (16, "2024-02-30", 1, "Fictional Cash", "taxable", "BRAMBLE", "BERRY.TO", None, "unknown", 0),
        (11, "2024-05-10", 1, "Fictional Cash", "taxable", "BRAMBLE", "BERRY.TO", 0.25, "reverse", 2),
        (17, "2024-05-10", 1, "Fictional Cash", "taxable", "BRAMBLE", "BERRY.TO", 0.0, "unknown", 2),
        (18, "2024-05-10", 1, "Fictional Cash", "taxable", "BRAMBLE", "BERRY.TO", -2.0, "unknown", 2),
        (12, "2025-01-10", 2, "Fictional TFSA", "registered", "BRAMBLE", "BERRY.TO", 1.0, "neutral", 1),
    ]


@pytest.mark.parametrize(
    "txn_type,overflow_field,empty_field",
    [
        (TxnType.ROC, "roc_total", "acb_increase_total"),
        (TxnType.ACB_INCREASE, "acb_increase_total", "roc_total"),
    ],
)
def test_overflowing_adjustments_have_no_representable_total(tracker, fake, txn_type, overflow_field, empty_field):
    store = tracker.store
    account = store.add_account(Account("Fictional Cash")).saved_id
    store.add_transactions([Transaction(account, txn_type, "2024-01-01", "BERRY.TO", amount=1e308)] * 2)
    changes = store._conn.total_changes
    app = App()
    app._tracker = tracker
    (row,) = load_source("cost-base-adjustments", app)
    assert row["adjustments"] == 2
    assert row[overflow_field] is None
    assert row[empty_field] == 0.0
    assert row["net_adjustment"] is None
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_unknown_source_raises_key_error(app):
    with pytest.raises(KeyError, match="unknown-source"):
        load_source("unknown-source", app)
