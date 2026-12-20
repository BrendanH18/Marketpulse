"""Shared maintenance cycle for the desktop app and unattended CLI runs."""

from __future__ import annotations

import json
import sqlite3
from contextlib import ExitStack
from dataclasses import dataclass
from datetime import datetime

from .services import SNAPSHOT_UNSAVED, Tracker
from .valuation import PortfolioView

# What started a cycle, as its report's `trigger` says: a refresh in the Mac app, or
# `marketpulse automation run` (a launchd or cron job, or a terminal).
TRIGGER_APP = "app"
TRIGGER_RUNNER = "runner"


@dataclass
class Cycle:
    view: PortfolioView
    report: dict


def run_cycle(tracker: Tracker, *, fresh: bool = False, notify: bool = True, trigger: str | None = None) -> Cycle:
    """Wait for any active cycle on this ledger and record failures before releasing it.

    `trigger` (TRIGGER_APP or TRIGGER_RUNNER) is copied into the report, so the history shows
    what started each run."""
    done: dict = {}  # steps finished before any failure, for its report
    with ExitStack() as locks:
        try:
            locks.enter_context(tracker.store.automation_lock())
            return _run_cycle(tracker, fresh=fresh, notify=notify, trigger=trigger, done=done)
        except Exception as e:
            report = {
                "last_run": datetime.now().isoformat(timespec="seconds"),
                "errors": [str(e)],
                "failed": True,
                "trigger": trigger,
                "backup_taken": done.get("backup_taken"),
            }
            try:
                with tracker.store.optional():
                    tracker.store.record_automation_run(report)
            except Exception:
                pass  # the ledger itself is unusable, so there's nowhere to keep it
            raise


def _run_cycle(tracker: Tracker, *, fresh: bool, notify: bool, trigger: str | None, done: dict) -> Cycle:
    """Refresh valuation, record eligible snapshots, check alerts, and back up.

    Failures to save (the backup, today's snapshot, alert state or the report) are visible
    but do not stop market refreshes: the prices are shown whether or not the disk is full
    or another process holds the ledger. Stale or incomplete valuations are never saved as
    a daily performance snapshot.
    `errors` means the cycle itself failed (e.g. no backup); a symbol or FX rate
    the provider couldn't quote goes in `quote_errors` and is not a failure.
    No trades, deposits, or other ledger entries are created by this cycle.
    """
    errors: list[str] = []
    taken = None
    try:
        taken = tracker.store.auto_backup()
        done["backup_taken"] = taken.name if taken else None
    except (OSError, sqlite3.Error) as e:
        errors.append(f"Backup failed: {e}")
    ledger = tracker.read_ledger()
    with tracker.market.asked_once(tracker.refresh_symbols(ledger), use_cache=not fresh):
        view = tracker.valuation(use_cache=not fresh, ledger=ledger)
        if unsaved := view.errors.pop(SNAPSHOT_UNSAVED, None):
            errors.append(unsaved)  # the cycle's failure, not a quote's
        _, watch, watch_errors = tracker.watchlist_quotes(use_cache=not fresh)
        # Include alert-only symbols, even when neither held nor watched.
        active = tracker.store.alerts(active_only=True)
        quotes = dict(view.quotes)
        # A failed watchlist refresh must not replace a fresh holding quote with stale fallback data.
        quotes.update({s: q for s, q in watch.items() if s not in quotes or not q.stale})
        missing = sorted({a.symbol for a in active} - quotes.keys())
        extra, alert_errors = tracker.market.quotes(missing, use_cache=not fresh) if missing else ({}, {})
        quotes.update(extra)
        try:
            fired = tracker.check_alerts(quotes, notify=notify)
        except sqlite3.Error as e:
            # An alert fires once, so one that can't be marked as fired waits for the next refresh.
            fired = []
            errors.append(f"Alerts weren't checked: {e}")
    quote_errors = [f"{s}: {e}" for s, e in {**view.errors, **watch_errors, **alert_errors}.items()]
    backups = tracker.store.backups()
    latest = tracker.store.latest_snapshot()
    stale = [q for q in quotes.values() if q.stale]
    oldest = min((q.fetched_at for q in stale if q.fetched_at), default=None)
    report = {
        "last_run": datetime.now().isoformat(timespec="seconds"),
        "stale": view.stale or any(q.stale for q in [*watch.values(), *quotes.values()]),
        # How many prices came from the offline cache, and when the oldest of them was fetched.
        "stale_count": len(stale),
        "stale_since": datetime.fromtimestamp(oldest).isoformat(timespec="seconds") if oldest else None,
        "snapshot_date": latest.date if latest and latest.currency == view.base else None,
        "backup": backups[0].name if backups else None,
        # The daily backup this cycle took, if it took one (`backup` is the newest of any kind).
        "backup_taken": taken.name if taken else None,
        "trigger": trigger,
        "fired": [a.describe() for a in fired],
        "errors": errors,
        "quote_errors": quote_errors,
    }
    # `automation_last_run` feeds `status` and the desktop bridge; `automation_runs` keeps the history.
    try:
        with tracker.store.optional(), tracker.store.atomic():
            tracker.store.set_meta("automation_last_run", json.dumps(report, allow_nan=False))
            tracker.store.record_automation_run(report)
    except sqlite3.Error as e:
        errors.append(f"This refresh's report wasn't saved: {e}")
    return Cycle(view, report)


def last_report(tracker: Tracker) -> dict:
    """The latest completed cycle's report, or an empty one before the first."""
    try:
        saved = json.loads(tracker.store.get_meta("automation_last_run") or "{}")
    except ValueError:
        saved = {}
    empty = {
        "last_run": "",
        "stale": False,
        "stale_count": 0,
        "stale_since": None,
        "snapshot_date": None,
        "backup": None,
        "backup_taken": None,
        "trigger": None,
        "fired": [],
        "errors": [],
        "quote_errors": [],
    }
    return {**empty, **saved} if isinstance(saved, dict) else empty


def history_summary(items: list[dict]) -> dict:
    """Totals over automation runs (newest first), each a dict with `ran_at`, `failed`,
    `quote_error_count` and `fired`: `automation history --summary` and the desktop bridge."""
    failures = [i for i in items if i["failed"]]
    return {
        "runs": len(items),
        "failed": len(failures),
        "succeeded": len(items) - len(failures),
        "quote_errors": sum(i["quote_error_count"] for i in items),
        "alerts_fired": sum(len(i["fired"]) for i in items),
        "first_run": items[-1]["ran_at"] if items else None,
        "last_run": items[0]["ran_at"] if items else None,
        "last_failure": failures[0]["ran_at"] if failures else None,
    }
