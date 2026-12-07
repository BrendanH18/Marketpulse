"""The Mac app's automation history and backup verification (#266).

The snapshot's `automation_history` and `desktop verify-backups`. Every ledger, symbol, backup
and error here is fictional.
"""

import json
import os
import shutil
import sqlite3
from datetime import datetime, timedelta
from hashlib import sha256

import pytest
from click.testing import CliRunner

from marketpulse.automation import run_cycle
from marketpulse.cli import main
from marketpulse.db import Store
from marketpulse.desktop import AUTOMATION_HISTORY_ROWS, automation_history, demo_snapshot, snapshot, verify_backups
from marketpulse.models import Account, Alert, Transaction, TxnType

EMPTY_SUMMARY = {
    "runs": 0,
    "failed": 0,
    "succeeded": 0,
    "quote_errors": 0,
    "alerts_fired": 0,
    "first_run": None,
    "last_run": None,
    "last_failure": None,
}


def holding(store) -> None:
    account = store.add_account(Account(name="Fictional Investing"))
    store.add_transaction(
        Transaction(account_id=account.saved_id, type=TxnType.BUY, symbol="AAPL", quantity=2, price=150, currency="USD")
    )


def report(when: datetime, *, errors=(), fired=(), **extra) -> dict:
    return {
        "last_run": when.isoformat(timespec="seconds"),
        "stale": False,
        "stale_count": 0,
        "stale_since": None,
        "snapshot_date": None,
        "backup": None,
        "fired": list(fired),
        "errors": list(errors),
        "quote_errors": [],
        **extra,
    }


# ── automation history in the snapshot ────────────────────────────────────────


def test_no_runs_is_an_empty_history(store):
    assert automation_history(store) == {"runs": [], "summary": EMPTY_SUMMARY}


def test_a_successful_app_refresh_is_listed_with_its_backup(tracker, fake):
    holding(tracker.store)
    fake.set_quote("MSFT", 400)
    tracker.store.add_alert(Alert("MSFT", "above", 390))
    payload = snapshot(tracker, fresh=True)
    history = payload["automation_history"]
    (run,) = history["runs"]
    taken = payload["automation"]["backup_taken"]
    assert taken and taken.startswith("marketpulse-") and taken.endswith("-daily.db")
    assert run == {
        "id": run["id"],
        "ran_at": payload["automation"]["last_run"],
        "failed": False,
        "trigger": "app",
        "backup_taken": taken,
        "fired": ["MSFT ≥ 390.00"],
        "errors": [],
        "quote_error_count": 0,
        "stale_count": 0,
    }
    assert history["summary"] == {
        **EMPTY_SUMMARY,
        "runs": 1,
        "succeeded": 1,
        "alerts_fired": 1,
        "first_run": run["ran_at"],
        "last_run": run["ran_at"],
    }
    # The next refresh finds today's backup, so it takes none.
    again = snapshot(tracker, fresh=True)["automation_history"]["runs"]
    assert [r["backup_taken"] for r in again] == [None, taken]


def test_a_failed_run_is_listed_with_its_error(tracker, monkeypatch):
    holding(tracker.store)

    def full(*args, **kwargs):
        raise OSError("fictional disk full")

    monkeypatch.setattr(tracker.store, "auto_backup", full)
    payload = snapshot(tracker, fresh=True)
    (run,) = payload["automation_history"]["runs"]
    assert run["failed"] is True and run["backup_taken"] is None
    assert run["errors"] == ["Backup failed: fictional disk full"]
    summary = payload["automation_history"]["summary"]
    assert (summary["runs"], summary["failed"], summary["succeeded"]) == (1, 1, 0)
    assert summary["last_failure"] == run["ran_at"]


def test_a_cycle_that_raises_keeps_its_trigger(tracker, monkeypatch):
    def boom(*args, **kwargs):
        raise RuntimeError("fictional provider meltdown")

    monkeypatch.setattr("marketpulse.automation._run_cycle", boom)
    with pytest.raises(RuntimeError):
        snapshot(tracker)
    (run,) = automation_history(tracker.store)["runs"]
    assert run["failed"] and run["trigger"] == "app" and run["errors"] == ["fictional provider meltdown"]


def test_a_cycle_that_raises_after_its_backup_still_names_it(tracker, monkeypatch):
    holding(tracker.store)

    def boom(*args, **kwargs):
        raise RuntimeError("fictional valuation failure")

    monkeypatch.setattr(tracker, "valuation", boom)
    with pytest.raises(RuntimeError):
        run_cycle(tracker, trigger="runner")
    (run,) = automation_history(tracker.store)["runs"]
    assert run["failed"] and run["trigger"] == "runner"
    assert run["backup_taken"] and run["backup_taken"].endswith("-daily.db")


def test_runner_cycles_say_so(tracker, monkeypatch):
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    holding(tracker.store)
    result = CliRunner().invoke(main, ["automation", "run", "--once", "--json", "--quiet"], catch_exceptions=False)
    assert result.exit_code == 0, result.output
    printed = json.loads(result.output)
    assert printed["trigger"] == "runner" and printed["backup_taken"]
    assert automation_history(tracker.store)["runs"][0]["trigger"] == "runner"
    # Called directly, as tests and scripts do, a cycle names no trigger.
    assert run_cycle(tracker, fresh=True).report["trigger"] is None


def test_history_lists_the_newest_runs_and_totals_every_kept_one(store):
    start = datetime(2026, 3, 1)
    # Runs recorded before #266 have no trigger or backup_taken.
    store.record_automation_run(report(start, errors=["Backup failed: fictional read-only"]))
    for hour in range(1, AUTOMATION_HISTORY_ROWS + 5):
        store.record_automation_run(report(start + timedelta(hours=hour), fired=["AAPL ≥ 150.00"], trigger="runner"))
    history = automation_history(store)
    assert len(history["runs"]) == AUTOMATION_HISTORY_ROWS
    assert history["runs"][0]["ran_at"] == (start + timedelta(hours=AUTOMATION_HISTORY_ROWS + 4)).isoformat()
    assert history["runs"][0]["trigger"] == "runner"
    summary = history["summary"]
    assert (summary["runs"], summary["failed"]) == (AUTOMATION_HISTORY_ROWS + 5, 1)
    assert summary["alerts_fired"] == AUTOMATION_HISTORY_ROWS + 4
    assert summary["first_run"] == summary["last_failure"] == start.isoformat()
    store.record_automation_run(report(start))
    legacy = automation_history(store)["runs"][0]
    assert legacy["trigger"] is None and legacy["backup_taken"] is None


def test_demo_history_names_no_backup():
    payload = demo_snapshot()
    assert payload["automation"]["backup_taken"] is None
    assert payload["automation_history"]["runs"]
    assert all(run["backup_taken"] is None for run in payload["automation_history"]["runs"])


# ── desktop verify-backups ────────────────────────────────────────────────────


def files_under(directory) -> dict:
    return {
        path.name: (sha256(path.read_bytes()).hexdigest(), path.stat().st_mtime_ns)
        for path in sorted(directory.rglob("*"))
        if path.is_file() and not path.is_symlink()
    }


def verify_cli() -> tuple[int, dict]:
    result = CliRunner().invoke(main, ["desktop", "verify-backups"], catch_exceptions=False)
    return result.exit_code, json.loads(result.stdout)


def test_verify_backups_with_none_is_ok_and_creates_nothing(tmp_path):
    code, payload = verify_cli()
    assert code == 0
    assert payload["version"] == 1 and payload["ok"] is True and payload["backups"] == []
    assert payload["backup_dir"] == str(tmp_path / "data" / "backups")
    datetime.fromisoformat(payload["checked_at"])
    assert not (tmp_path / "data").exists()


def test_verify_backups_reports_valid_and_invalid_without_changing_anything(tmp_path):
    live = tmp_path / "data" / "marketpulse.db"
    live.parent.mkdir()
    ledger = Store(live)
    account = ledger.add_account(Account(name="Fictional Maple"))
    ledger.add_transaction(Transaction(account_id=account.saved_id, type=TxnType.DEPOSIT, amount=100))
    directory = live.parent / "backups"
    valid = ledger.backup(dest=directory / "marketpulse-20260101-120000-daily.db")
    ledger.close()
    corrupt = directory / "marketpulse-20260102-120000-manual.db"
    corrupt.write_bytes(b"fictional invalid backup")
    linked = directory / "marketpulse-20260103-120000-pre-restore.db"
    linked.symlink_to(live)
    before = files_under(live.parent)

    code, payload = verify_cli()

    assert code == 0  # the results say what failed; the command itself succeeded
    assert payload["ok"] is False
    newest, bad, good = payload["backups"]
    assert newest["name"] == linked.name and newest["ok"] is False and "live ledger" in newest["error"]
    assert newest["reason"] == "pre-restore"
    assert bad["name"] == corrupt.name and bad["ok"] is False and bad["error"]
    assert bad["size"] == len(b"fictional invalid backup") and bad["taken_at"] == "2026-01-02T12:00:00"
    assert good == {
        "name": valid.name,
        "path": str(valid),
        "reason": "daily",
        "taken_at": "2026-01-01T12:00:00",
        "size": valid.stat().st_size,
        "ok": True,
        "error": None,
    }
    # Neither the ledger nor any backup was written, and nothing was added beside them.
    assert files_under(live.parent) == before
    assert os.path.islink(linked)


def test_verify_backups_all_valid(store, tmp_path):
    ledger = tmp_path / "data" / "marketpulse.db"
    for day in ("20260101", "20260102"):
        store.backup(dest=ledger.parent / "backups" / f"marketpulse-{day}-120000-manual.db")
    payload = verify_backups(ledger)
    assert payload["ok"] is True
    assert [row["ok"] for row in payload["backups"]] == [True, True]
    assert [row["taken_at"][:10] for row in payload["backups"]] == ["2026-01-02", "2026-01-01"]


@pytest.mark.skipif(os.name != "posix" or os.geteuid() == 0, reason="needs folder permissions to apply")
def test_verify_backups_fails_when_the_folder_cannot_be_read(store, tmp_path):
    ledger = tmp_path / "data" / "marketpulse.db"
    directory = ledger.parent / "backups"
    store.backup(dest=directory / "marketpulse-20260101-120000-manual.db")
    directory.chmod(0o300)  # listable as a path, not readable
    try:
        result = CliRunner().invoke(main, ["desktop", "verify-backups"])
        with pytest.raises(PermissionError):
            verify_backups(ledger)
    finally:
        directory.chmod(0o700)
    assert result.exit_code == 1 and "Permission denied" in result.output  # not "ok" with an empty list


def test_verify_backups_fails_when_the_backups_folder_is_a_dangling_link(tmp_path):
    ledger = tmp_path / "data" / "marketpulse.db"
    ledger.parent.mkdir()
    (ledger.parent / "backups").symlink_to(tmp_path / "fictional-unmounted-disk")
    result = CliRunner().invoke(main, ["desktop", "verify-backups"])
    with pytest.raises(FileNotFoundError):
        verify_backups(ledger)
    assert result.exit_code == 1  # not "ok" with an empty list


def test_a_backup_copied_mid_write_is_checked_with_its_journal(store, tmp_path):
    """A hot rollback journal goes into the verification copy: without it the half-written
    file passed, though restoring it fails the same way the check now does."""
    work = store.backup(dest=tmp_path / "work" / "marketpulse-20260101-120000-manual.db")
    directory = tmp_path / "data" / "backups"
    directory.mkdir(parents=True)
    backup = directory / work.name
    conn = sqlite3.connect(work, isolation_level=None)
    try:
        conn.execute("PRAGMA journal_mode=DELETE")
        conn.execute("PRAGMA cache_size=1")  # spill the open transaction's pages into the file
        conn.execute("BEGIN")
        conn.execute("CREATE TABLE fictional_filler(x)")
        conn.executemany("INSERT INTO fictional_filler VALUES (?)", [("x" * 500,)] * 2000)
        for suffix in ("", "-journal"):
            shutil.copyfile(f"{work}{suffix}", f"{backup}{suffix}")
        conn.execute("ROLLBACK")
    finally:
        conn.close()
    before = files_under(directory)

    payload = verify_backups(tmp_path / "data" / "marketpulse.db")

    (row,) = payload["backups"]
    assert payload["ok"] is False and row["ok"] is False
    assert "readonly" in row["error"]  # the restore preflight can't roll the journal back either
    assert files_under(directory) == before
