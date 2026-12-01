"""Saved registered account flows on a fictional ledger."""

import pytest

from marketpulse.cli.base import App
from marketpulse.cli.report_registered_audit import SOURCES, load_source
from marketpulse.models import Account, AccountType, Transaction, TxnType


@pytest.fixture
def app(tracker, monkeypatch, fake):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    nonreg = store.add_account(Account("Fictional Investing", AccountType.NONREG)).saved_id
    tfsa = store.add_account(Account("Fictional TFSA", AccountType.TFSA)).saved_id
    usd_tfsa = store.add_account(Account("Fictional USD TFSA", AccountType.TFSA, currency="USD")).saved_id
    rrsp = store.add_account(Account("Fictional RRSP", AccountType.RRSP)).saved_id
    archived = store.add_account(Account("Fictional Archived TFSA", AccountType.TFSA, archived=True)).saved_id
    store.add_transactions(
        [
            Transaction(usd_tfsa, TxnType.DEPOSIT, "2024-01-01", amount=80, fx_rate=1.32),
            Transaction(tfsa, TxnType.DEPOSIT, "2024-01-01", amount=100),
            Transaction(tfsa, TxnType.WITHDRAWAL, "2024-01-01", amount=20, currency="USD"),
            Transaction(nonreg, TxnType.TRANSFER, "2024-01-02", "FIC.TO", 3, 7, target_account_id=tfsa),
            Transaction(nonreg, TxnType.TRANSFER, "2024-01-03", "FIC.TO", 2, target_account_id=tfsa),
            Transaction(tfsa, TxnType.TRANSFER, "2024-01-04", "FIC.TO", 1, target_account_id=usd_tfsa),
            Transaction(tfsa, TxnType.TRANSFER, "2024-01-05", "FIC.TO", 1, 9, target_account_id=rrsp),
            Transaction(nonreg, TxnType.DEPOSIT, "2024-01-01", amount=100),
            Transaction(nonreg, TxnType.WITHDRAWAL, "2024-01-02", amount=20),
            Transaction(archived, TxnType.DEPOSIT, "2024-01-01", amount=100),
            Transaction(archived, TxnType.TRANSFER, "2024-01-02", "FIC.TO", 1, 7, target_account_id=tfsa),
            Transaction(tfsa, TxnType.TRANSFER, "2024-01-02", "FIC.TO", 1, 7, target_account_id=archived),
            Transaction(tfsa, TxnType.TRANSFER, "2024-01-02", "FIC.TO", 1, 7, target_account_id=nonreg),
            Transaction(tfsa, TxnType.BUY, "2024-01-02", "FIC.TO", 1, 7),
            Transaction(nonreg, TxnType.TRANSFER, "2024-01-06", "FIC.TO", 1, target_account_id=rrsp),
        ]
    )
    changes = store._conn.total_changes
    yield App()
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_registered_flows_classify_active_registered_destinations(app):
    rows = load_source("registered-flow-audit", app)
    assert all(tuple(row) == SOURCES["registered-flow-audit"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        (2, "2024-01-01", 2, "Fictional TFSA", "TFSA", "deposit", None, "CAD", 100, "cad", "not-applicable"),
        (3, "2024-01-01", 2, "Fictional TFSA", "TFSA", "withdrawal", None, "USD", 20, "missing", "not-applicable"),
        (1, "2024-01-01", 3, "Fictional USD TFSA", "TFSA", "deposit", None, "USD", 80, "recorded", "not-applicable"),
        (4, "2024-01-02", 2, "Fictional TFSA", "TFSA", "in-kind-contribution", "FIC.TO", "CAD", 21, "cad", "recorded"),
        (5, "2024-01-03", 2, "Fictional TFSA", "TFSA", "in-kind-contribution", "FIC.TO", "CAD", None, "cad", "missing"),
        (
            6,
            "2024-01-04",
            3,
            "Fictional USD TFSA",
            "TFSA",
            "same-type-transfer",
            "FIC.TO",
            "CAD",
            None,
            "cad",
            "not-applicable",
        ),
        (
            7,
            "2024-01-05",
            4,
            "Fictional RRSP",
            "RRSP",
            "registered-transfer",
            "FIC.TO",
            "CAD",
            9,
            "cad",
            "not-applicable",
        ),
        (
            15,
            "2024-01-06",
            4,
            "Fictional RRSP",
            "RRSP",
            "in-kind-transfer",
            "FIC.TO",
            "CAD",
            None,
            "cad",
            "not-applicable",
        ),
    ]


def test_in_kind_transfer_with_overflowing_value_has_missing_price(tracker):
    store = tracker.store
    nonreg = store.add_account(Account("Fictional Investing", AccountType.NONREG)).saved_id
    tfsa = store.add_account(Account("Fictional TFSA", AccountType.TFSA)).saved_id
    store.add_transaction(
        Transaction(nonreg, TxnType.TRANSFER, "2024-01-01", "FIC.TO", 2, 1e308, target_account_id=tfsa)
    )
    app = App()
    app._tracker = tracker
    (row,) = load_source("registered-flow-audit", app)
    assert row["amount"] is None
    assert row["price_status"] == "missing"


def test_unknown_source_raises_key_error():
    with pytest.raises(KeyError, match="unknown-source"):
        load_source("unknown-source", App())
