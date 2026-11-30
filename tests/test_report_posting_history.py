"""Posting history on fictional accounts, including archive and transfer boundaries."""

import json

import pytest
from click.testing import CliRunner

from marketpulse.cli import main
from marketpulse.cli.base import App
from marketpulse.cli.report_posting_history import SOURCES, load_source
from marketpulse.models import Account, Transaction, TxnType


@pytest.fixture
def app(tracker, monkeypatch, fake):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    primary = store.add_account(Account("Fictional A")).saved_id
    other = store.add_account(Account("Fictional B")).saved_id
    hidden = store.add_account(Account("Fictional Hidden", archived=True)).saved_id
    store.add_transactions(
        [
            Transaction(primary, TxnType.BUY, "2023-12-31", "FRUIT", 3, 4),
            Transaction(primary, TxnType.DEPOSIT, "2024-01-01", amount=100),
            Transaction(primary, TxnType.BUY, "2024-01-01", "FRUIT", 1, 5),
            Transaction(primary, TxnType.SELL, "2024-01-31", "FRUIT", 1, 6),
            Transaction(primary, TxnType.TRANSFER, "2024-02-29", "FRUIT", 1, target_account_id=other),
            Transaction(other, TxnType.DIVIDEND, "2024-02-29", "FRUIT", amount=2),
            Transaction(other, TxnType.DEPOSIT, "2024-03-01", amount=1),
            Transaction(hidden, TxnType.TRANSFER, "2024-02-15", "HIDDEN", 1, target_account_id=other),
            Transaction(primary, TxnType.TRANSFER, "2024-02-29", "FRUIT", 1, target_account_id=hidden),
        ]
    )
    # Simulate a malformed date retained in an older ledger.
    bad = store.add_transaction(Transaction(primary, TxnType.BUY, "2024-01-01", "BAD", 1, 1))
    store._conn.execute("UPDATE transactions SET date = ? WHERE id = ?", ("2024-02-30", bad.saved_id))
    store._conn.commit()
    changes = store._conn.total_changes
    yield App()
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_intervals_follow_distinct_posting_days_per_account(app):
    rows = load_source("transaction-intervals", app)
    assert all(tuple(row) == SOURCES["transaction-intervals"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        (1, "Fictional A", "2023-12-31", "2024-01-01", 1, 1, 2),
        (1, "Fictional A", "2024-01-01", "2024-01-31", 30, 2, 1),
        (1, "Fictional A", "2024-01-31", "2024-02-29", 29, 1, 2),
        (2, "Fictional B", "2024-02-29", "2024-03-01", 1, 2, 1),
    ]


def test_annual_rows_split_by_year_and_account(app):
    rows = load_source("symbol-activity-years", app)
    assert all(tuple(row) == SOURCES["symbol-activity-years"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        (2023, 1, "Fictional A", "FRUIT", "2023-12-31", "2023-12-31", 1, 1, {"BUY": 1}, False),
        (2024, 1, "Fictional A", "FRUIT", "2024-01-01", "2024-02-29", 3, 4, {"BUY": 1, "SELL": 1, "TRANSFER": 2}, True),
        (2024, 2, "Fictional B", "FRUIT", "2024-02-29", "2024-02-29", 1, 2, {"DIVIDEND": 1, "TRANSFER": 1}, False),
    ]


@pytest.mark.parametrize(
    ("source", "preset", "field", "values"),
    [
        ("transaction-intervals", "consecutive-days", "date", ["2024-01-01", "2024-03-01"]),
        ("transaction-intervals", "long-break", "date", ["2024-01-31"]),
        ("transaction-intervals", "multiple-postings", "date", ["2024-01-01", "2024-02-29"]),
        ("symbol-activity-years", "bought-and-sold", "account_id", [1]),
        ("symbol-activity-years", "single-day", "first_date", ["2023-12-31", "2024-02-29"]),
        ("symbol-activity-years", "transfers", "first_date", ["2024-01-01", "2024-02-29"]),
    ],
)
def test_posting_history_presets(app, source, preset, field, values):
    runner = CliRunner()
    report = runner.invoke(main, ["report", source, "--preset", preset, "--fields", field])
    assert report.exit_code == 0, report.output
    assert json.loads(report.output) == [{field: value} for value in values]
    summary = runner.invoke(main, ["summarize", source, "--preset", preset, "--metric", "matches=count"])
    assert summary.exit_code == 0, summary.output
    assert json.loads(summary.output) == [{"matches": len(values)}]
