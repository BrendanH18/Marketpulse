"""Offline audits of saved asset-class breakdowns and their changes."""

from __future__ import annotations

from itertools import pairwise
from math import isfinite
from typing import TYPE_CHECKING, Any

from .report_snapshot_coverage import _backfilled, _valid_snapshots

if TYPE_CHECKING:
    from datetime import date

    from ..db import Snapshot
    from .base import App

GROUP = "ledger"
SOURCES = {
    "snapshot-breakdown-coverage": (
        "date",
        "currency",
        "backfilled",
        "breakdown_status",
        "class_count",
        "asset_classes",
        "invalid_classes",
    ),
    "snapshot-class-changes": (
        "date",
        "previous_date",
        "gap_days",
        "asset_class",
        "currency",
        "previous_currency",
        "breakdown_status",
        "previous_breakdown_status",
        "value",
        "previous_value",
        "change",
        "change_pct",
    ),
}
DESCRIPTIONS = {
    "snapshot-breakdown-coverage": "Availability of saved asset-class values for each net-worth snapshot.",
    "snapshot-class-changes": "Changes in saved asset-class values between successive net-worth snapshots.",
}
PRESETS = {
    "snapshot-breakdown-coverage": {
        "available": ("in_values", 'breakdown_status=["available"]'),
        "missing": ("in_values", 'breakdown_status=["missing"]'),
        "invalid": ("in_values", 'breakdown_status=["invalid"]'),
    },
    "snapshot-class-changes": {
        "increased": ("gt", "change=0"),
        "decreased": ("lt", "change=0"),
        "not-comparable": ("empty", "change"),
    },
}


def _finite_number(value: object) -> int | float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    try:
        return value if isfinite(value) else None
    except OverflowError:
        # A legacy JSON integer can exceed the range the report's numeric operations support.
        return None


def _class_breakdown(detail: object) -> tuple[str, dict[str, int | float | None]]:
    if not isinstance(detail, dict):
        return "invalid", {}
    if "classes" not in detail:
        return "missing", {}
    saved = detail["classes"]
    if not isinstance(saved, dict):
        return "invalid", {}
    classes = {name: _finite_number(value) for name, value in saved.items()}
    return ("invalid" if None in classes.values() else "available"), classes


def _coverage(snapshots: list[tuple[date, Snapshot]]) -> list[dict[str, Any]]:
    rows = []
    for _, snapshot in snapshots:
        status, classes = _class_breakdown(snapshot.detail)
        rows.append(
            {
                "date": snapshot.date,
                "currency": snapshot.currency,
                "backfilled": _backfilled(snapshot),
                "breakdown_status": status,
                "class_count": len(classes),
                "asset_classes": sorted(classes),
                "invalid_classes": sorted(name for name, amount in classes.items() if amount is None),
            }
        )
    return rows


def _changes(snapshots: list[tuple[date, Snapshot]]) -> list[dict[str, Any]]:
    rows = []
    entries = ((day, snapshot, _class_breakdown(snapshot.detail)) for day, snapshot in snapshots)
    for (previous_day, previous, (previous_status, previous_classes)), (day, snapshot, (status, classes)) in pairwise(
        entries
    ):
        same_currency = bool(snapshot.currency.strip()) and snapshot.currency == previous.currency
        gap_days = (day - previous_day).days
        # A complete snapshot only saves classes that have a balance or a position.
        default_value = 0 if status == "available" else None
        previous_default = 0 if previous_status == "available" else None
        for asset_class in sorted(classes.keys() | previous_classes.keys()):
            value = classes.get(asset_class, default_value)
            previous_value = previous_classes.get(asset_class, previous_default)
            change = change_pct = None
            if same_currency and value is not None and previous_value is not None:
                raw_change = _finite_number(value - previous_value)
                if raw_change is not None:
                    change = round(raw_change, 6)
                    if previous_value:
                        pct = _finite_number(raw_change / abs(previous_value) * 100)
                        change_pct = round(pct, 6) if pct is not None else None
            rows.append(
                {
                    "date": snapshot.date,
                    "previous_date": previous.date,
                    "gap_days": gap_days,
                    "asset_class": asset_class,
                    "currency": snapshot.currency,
                    "previous_currency": previous.currency,
                    "breakdown_status": status,
                    "previous_breakdown_status": previous_status,
                    "value": value,
                    "previous_value": previous_value,
                    "change": change,
                    "change_pct": change_pct,
                }
            )
    return rows


def load_source(name: str, app: App) -> list[dict[str, Any]]:
    if name not in SOURCES:
        raise KeyError(name)
    snapshots = _valid_snapshots(app)
    if name == "snapshot-breakdown-coverage":
        return _coverage(snapshots)
    return _changes(snapshots)
