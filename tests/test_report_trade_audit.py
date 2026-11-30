"""Saved trading fees and broker FX coverage on a fictional ledger."""

import json

import pytest
from click.testing import CliRunner

from marketpulse.cli import main
from marketpulse.cli.base import App
from marketpulse.cli.report_trade_audit import SOURCES, load_source
from marketpulse.models import Account, Transaction, TxnType


@pytest.fixture
def app(tracker, monkeypatch, fake):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    us = store.add_account(Account("Fictional USD", currency="USD")).saved_id
    ca = store.add_account(Account("Fictional CAD")).saved_id
    archived = store.add_account(Account("Fictional Archived", archived=True)).saved_id
    store.add_transactions(
        [
            Transaction(us, TxnType.BUY, "2024-01-03", "BERRY", 5, 10, fees=0.25, currency="USD", fx_rate=1.32),
            Transaction(us, TxnType.DRIP, "2024-01-04", "BERRY", 1, 9, fees=0.50),
            # Input in EUR, but the fee on this sale was charged against the position's USD.
            Transaction(us, TxnType.SELL, "2024-01-05", "BERRY", 1, 11, fees=0.75, currency="EUR", fx_rate=1.52),
            Transaction(us, TxnType.SELL, "2024-02-01", "BERRY", 1, 12, fees=1.5, currency="USD", fx_rate=1.35),
            Transaction(us, TxnType.BUY, "2024-01-10", "FRUIT.TO", 3, 2, fees=2.0),
            Transaction(us, TxnType.BUY, "2024-03-10", "FRUIT.TO", 3, 2),  # all trades this month were fee-free
            Transaction(us, TxnType.FEE, "2024-01-05", amount=10),
            Transaction(us, TxnType.DEPOSIT, "2024-01-01", amount=10, currency="USD", fx_rate=1.35),
            Transaction(ca, TxnType.BUY, "2024-01-03", "FRUIT", 2, 3, currency="USD", fees=0.5),
            Transaction(archived, TxnType.BUY, "2024-01-03", "HIDDEN", 5, 99, currency="GBP", fees=100),
        ]
    )
    changes = store._conn.total_changes
    yield App()
    assert store._conn.total_changes == changes
    assert not fake.calls


def test_fx_coverage_resolves_input_currency_and_lists_missing_trades(app):
    app.config.base_currency = "EUR"
    rows = load_source("trade-fx-coverage", app)
    assert all(tuple(row) == SOURCES["trade-fx-coverage"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        (1, "Fictional USD", "EUR", "CAD", 1, 1, 0, "full", []),
        (1, "Fictional USD", "USD", "CAD", 3, 2, 1, "partial", [2]),
        (2, "Fictional CAD", "USD", "CAD", 1, 0, 1, "none", [9]),
    ]


def test_fee_activity_groups_only_trade_charges_in_the_charged_currency(app):
    rows = load_source("trade-fee-activity", app)
    assert all(tuple(row) == SOURCES["trade-fee-activity"] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        ("2024-01", 1, "Fictional USD", "CAD", 1, 1, 0, 0, 2.0),
        ("2024-01", 1, "Fictional USD", "USD", 3, 1, 1, 1, 1.5),
        ("2024-01", 2, "Fictional CAD", "USD", 1, 1, 0, 0, 0.5),
        ("2024-02", 1, "Fictional USD", "USD", 1, 0, 1, 0, 1.5),
    ]


@pytest.mark.parametrize(
    "source,preset,expected",
    [
        ("trade-fx-coverage", "fully-recorded", [(1, "EUR")]),
        ("trade-fx-coverage", "partly-recorded", [(1, "USD")]),
        ("trade-fx-coverage", "unrecorded", [(2, "USD")]),
        ("trade-fee-activity", "buy-fees", [(1, "CAD"), (1, "USD"), (2, "USD")]),
        ("trade-fee-activity", "sale-fees", [(1, "USD"), (1, "USD")]),
        ("trade-fee-activity", "reinvestment-fees", [(1, "USD")]),
    ],
)
def test_presets_select_groups_through_the_cli(app, source, preset, expected):
    runner = CliRunner()
    rows = runner.invoke(main, ["report", source, "--preset", preset, "--fields", "account_id,currency"])
    assert rows.exit_code == 0, rows.output
    assert [tuple(row.values()) for row in json.loads(rows.output)] == expected
    summary = runner.invoke(main, ["summarize", source, "--preset", preset, "--metric", "groups=count"])
    assert summary.exit_code == 0, summary.output
    assert json.loads(summary.output) == [{"groups": len(expected)}]


def test_overflowing_fees_have_no_representable_total(tracker):
    account = tracker.store.add_account(Account("Fictional Cash")).saved_id
    tracker.store.add_transactions([Transaction(account, TxnType.BUY, "2024-01-01", "FIC", 1, 1, fees=1e308)] * 2)
    app = App()
    app._tracker = tracker
    (row,) = load_source("trade-fee-activity", app)
    assert row["charges"] == 2
    assert row["total_fees"] is None
