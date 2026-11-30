"""A transfer relationship includes both account perspectives and both directions."""

import json

import pytest
from click.testing import CliRunner

from marketpulse.cli import main
from marketpulse.cli.base import App
from marketpulse.cli.report_transfer_counterparties import SOURCES, load_source
from marketpulse.models import Account, Transaction, TxnType

SOURCE = "transfer-counterparties"


@pytest.fixture
def app(tracker, monkeypatch, fake):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    a, b, c, hidden = (
        store.add_account(Account(name, archived=name == "Hidden")).saved_id
        for name in ("Fictional A", "Fictional B", "Fictional C", "Hidden")
    )
    store.add_transactions(
        [
            Transaction(a, TxnType.TRANSFER, "2025-09-18", "FRUIT", 2, target_account_id=b),
            Transaction(b, TxnType.TRANSFER, "2025-04-11", "SEED", 1, target_account_id=a),
            Transaction(a, TxnType.TRANSFER, "2024-12-12", "FRUIT", 4, target_account_id=b),
            Transaction(a, TxnType.TRANSFER, "2025-01-05", "BERRY", 1, target_account_id=c),
            Transaction(hidden, TxnType.TRANSFER, "2025-01-06", "SECRET", 4, target_account_id=c),
            Transaction(c, TxnType.TRANSFER, "2025-01-06", "SECRET", 2, target_account_id=hidden),
            Transaction(a, TxnType.BUY, "2026-01-09", "OTHER", 5, 7),
        ]
    )
    changes = store._conn.total_changes
    yield App()
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_transfer_counterparties_are_visible_and_directional(app):
    rows = load_source(SOURCE, app)
    assert all(tuple(row) == SOURCES[SOURCE] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        (1, "Fictional A", 2, "Fictional B", "two-way", 2, 1, 3, "2024-12-12", "2025-09-18", ["FRUIT", "SEED"]),
        (1, "Fictional A", 3, "Fictional C", "sent-only", 1, 0, 1, "2025-01-05", "2025-01-05", ["BERRY"]),
        (2, "Fictional B", 1, "Fictional A", "two-way", 1, 2, 3, "2024-12-12", "2025-09-18", ["FRUIT", "SEED"]),
        (3, "Fictional C", 1, "Fictional A", "received-only", 0, 1, 1, "2025-01-05", "2025-01-05", ["BERRY"]),
    ]


@pytest.mark.parametrize(
    ("preset", "pairs"), [("sent-only", [(1, 3)]), ("received-only", [(3, 1)]), ("two-way", [(1, 2), (2, 1)])]
)
def test_transfer_counterparty_presets(app, preset, pairs):
    runner = CliRunner()
    report = runner.invoke(main, ["report", SOURCE, "--preset", preset, "--fields", "account_id,counterparty_id"])
    assert report.exit_code == 0, report.output
    assert [tuple(row.values()) for row in json.loads(report.output)] == pairs
    summary = runner.invoke(main, ["summarize", SOURCE, "--preset", preset, "--metric", "rows=count"])
    assert summary.exit_code == 0, summary.output
    assert json.loads(summary.output) == [{"rows": len(pairs)}]


def test_malformed_dates_do_not_distort_transfer_ranges(tracker, monkeypatch):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    a, b, c = (store.add_account(Account(name)).saved_id for name in ("Maple", "Cedar", "Birch"))
    for target, day in [(b, "2024-01-01"), (b, "2024-01-02"), (c, "2024-01-01")]:
        store.add_transaction(Transaction(a, TxnType.TRANSFER, day, "FIG", 1, target_account_id=target))
    with store._conn:
        store._conn.execute("UPDATE transactions SET date = 'invalid' WHERE date = '2024-01-01'")
    rows = load_source(SOURCE, App())
    assert [(r["transfers"], r["first_date"], r["last_date"]) for r in rows] == [
        (2, "2024-01-02", "2024-01-02"),
        (1, None, None),
        (2, "2024-01-02", "2024-01-02"),
        (1, None, None),
    ]
