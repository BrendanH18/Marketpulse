"""Audit saved asset-class evidence without accessing accounts or market data."""

import json

from click.testing import CliRunner

from marketpulse.cli import main
from marketpulse.cli.base import App
from marketpulse.cli.report_snapshot_breakdowns import SOURCES, load_source
from marketpulse.db import Snapshot

COVERAGE = "snapshot-breakdown-coverage"
CHANGES = "snapshot-class-changes"


def test_coverage_distinguishes_available_missing_and_invalid_breakdowns(tracker, fake):
    app = App()
    app._tracker = tracker
    store = tracker.store
    store.upsert_snapshots(
        [
            Snapshot("2024-01-03", 10, 5, 5, "CAD", {"backfilled": True}),
            Snapshot("2024-01-01", 10, 5, 5, "CAD", {"classes": {"etf": 0, "cash": 10}}),
            Snapshot("2024-01-02", 0, 0, 0, "CAD", {"classes": {}}),
            Snapshot("2024-01-04", 10, 5, 5, "CAD", {"accounts": {"Fictional Archived": 10}}),
            Snapshot("2024-01-05", 10, 5, 5, "USD", {"classes": None}),
            Snapshot("2024-01-06", 10, 5, 5, "USD", ["legacy detail"]),
            Snapshot(
                "2024-01-07",
                10,
                5,
                5,
                "USD",
                {"classes": {"equity": 10, "etf": float("nan"), "cash": True, "fund": "10", "other": 10**400}},
            ),
            Snapshot("20240108", 0, 0, 0, "CAD", {"classes": {}}),
        ]
    )
    writes = store._conn.total_changes

    rows = load_source(COVERAGE, app)

    assert all(tuple(row) == SOURCES[COVERAGE] for row in rows)
    assert [tuple(row.values()) for row in rows] == [
        ("2024-01-01", "CAD", False, "available", 2, ["cash", "etf"], []),
        ("2024-01-02", "CAD", False, "available", 0, [], []),
        ("2024-01-03", "CAD", True, "missing", 0, [], []),
        ("2024-01-04", "CAD", False, "missing", 0, [], []),
        ("2024-01-05", "USD", False, "invalid", 0, [], []),
        ("2024-01-06", "USD", False, "invalid", 0, [], []),
        (
            "2024-01-07",
            "USD",
            False,
            "invalid",
            5,
            ["cash", "equity", "etf", "fund", "other"],
            ["cash", "etf", "fund", "other"],
        ),
    ]
    assert store._conn.total_changes == writes
    assert not fake.calls


def test_class_changes_preserve_recorded_zero_and_do_not_bridge_missing_dates(tracker, fake, monkeypatch):
    monkeypatch.setattr(App, "tracker", property(lambda self: tracker))
    store = tracker.store
    store.upsert_snapshots(
        [
            Snapshot("2024-01-01", 100, 50, 50, "CAD", {"classes": {"cash": -5, "etf": 0, "equity": 10}}),
            Snapshot("2024-01-02", 100, 50, 50, "CAD", {"classes": {"cash": -2, "etf": 10, "fund": 10}}),
            Snapshot("2024-01-02x", 100, 50, 50, "CAD", {"classes": {"cash": 10}}),
            Snapshot("2024-01-05", 100, 50, 50, "CAD", {"backfilled": True}),
            Snapshot("2024-01-06", 100, 50, 50, "CAD", {"classes": {"cash": 10}}),
            Snapshot("2024-01-07", 100, 50, 50, "USD", {"classes": {"cash": 100}}),
            Snapshot("2024-01-08", 100, 50, 50, "USD", {"classes": {"cash": 0, "equity": float("inf")}}),
        ]
    )
    writes = store._conn.total_changes
    result = CliRunner().invoke(main, ["report", CHANGES])

    assert result.exit_code == 0, result.output
    rows = json.loads(result.output)
    assert all(tuple(row) == SOURCES[CHANGES] for row in rows)
    by_key = {(row["date"], row["asset_class"]): row for row in rows}
    expected = {
        ("2024-01-02", "cash"): (-5, -2, 3, 60),
        ("2024-01-02", "equity"): (10, 0, -10, -100),
        ("2024-01-02", "etf"): (0, 10, 10, None),
        ("2024-01-02", "fund"): (0, 10, 10, None),
        ("2024-01-05", "cash"): (-2, None, None, None),
        ("2024-01-05", "etf"): (10, None, None, None),
        ("2024-01-05", "fund"): (10, None, None, None),
        ("2024-01-06", "cash"): (None, 10, None, None),
        ("2024-01-07", "cash"): (10, 100, None, None),
        ("2024-01-08", "cash"): (100, 0, -100, -100),
        ("2024-01-08", "equity"): (0, None, None, None),
    }
    fields = ("previous_value", "value", "change", "change_pct")
    assert list(by_key) == list(expected)
    assert {key: tuple(row[field] for field in fields) for key, row in by_key.items()} == expected
    gap = by_key["2024-01-05", "cash"]
    assert (gap["previous_date"], gap["gap_days"], gap["breakdown_status"]) == ("2024-01-02", 3, "missing")
    changed_currency = by_key["2024-01-07", "cash"]
    assert (changed_currency["previous_currency"], changed_currency["currency"]) == ("CAD", "USD")
    assert by_key["2024-01-08", "equity"]["breakdown_status"] == "invalid"
    decreased = CliRunner().invoke(main, ["report", CHANGES, "--preset", "decreased"])
    assert decreased.exit_code == 0, decreased.output
    assert [(row["date"], row["asset_class"]) for row in json.loads(decreased.output)] == [
        ("2024-01-02", "equity"),
        ("2024-01-08", "cash"),
    ]
    assert store._conn.total_changes == writes
    assert not fake.calls


def test_class_changes_leave_unavailable_amounts_and_overflow_null(tracker):
    app = App()
    app._tracker = tracker
    tracker.store.upsert_snapshots(
        [
            Snapshot("2024-01-01", 0, 0, 0, "", {"classes": {"cash": 1}}),
            Snapshot("2024-01-02", 0, 0, 0, "", {"classes": {"cash": 2}}),
            Snapshot("2024-01-03", 0, 0, 0, "CAD", {"classes": {"cash": 1e308, "etf": 1e-308}}),
            Snapshot("2024-01-04", 0, 0, 0, "CAD", {"classes": {"cash": -1e308, "etf": 1e308}}),
        ]
    )

    assert [
        (row["date"], row["asset_class"], row["change"], row["change_pct"]) for row in load_source(CHANGES, app)
    ] == [
        ("2024-01-02", "cash", None, None),
        ("2024-01-03", "cash", None, None),
        ("2024-01-03", "etf", None, None),
        ("2024-01-04", "cash", None, None),
        ("2024-01-04", "etf", 1e308, None),
    ]
