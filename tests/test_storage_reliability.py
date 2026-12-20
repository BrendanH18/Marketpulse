"""The ledger file, its saved values and its backups when something is wrong with them: a damaged
row, file or disk, another process holding the ledger, or a clock that was set wrong."""

from __future__ import annotations

import json
import os
import sqlite3
import time
from contextlib import closing
from datetime import datetime, timedelta

import pytest
from conftest import add_txn

from marketpulse import db
from marketpulse.automation import run_cycle
from marketpulse.cli.report_snapshot_breakdowns import _class_breakdown
from marketpulse.config import Config
from marketpulse.db import (
    AUTOMATION_LAST_FAILURE_KEY,
    BackupError,
    LedgerOpenError,
    RestoreError,
    SchemaError,
    Snapshot,
    Store,
)
from marketpulse.desktop import cached_snapshot, snapshot
from marketpulse.market import MarketData
from marketpulse.models import Account, AccountType, Alert, Quote, Transaction, TxnType
from marketpulse.services import Tracker

NAN = float("nan")


def buy(store: Store, symbol: str = "AAPL", n: int = 1) -> Account:
    account = store.add_account(Account(name="Fictional"))
    store.add_transactions(
        [
            Transaction(account.saved_id, TxnType.BUY, "2025-01-02", symbol, 2, 150.0, currency="USD", note="n" * 60)
            for _ in range(n)
        ]
    )
    return account


# ── one damaged saved value ───────────────────────────────────────────────────


def _quote_row(**changes) -> str:
    return json.dumps({**vars(Quote("AAPL", 200.0, 190.0, currency="USD", fetched_at=time.time())), **changes})


@pytest.mark.parametrize(
    "data",
    [
        "not json",
        "",
        "[]",
        "null",
        '"text"',
        "{}",
        _quote_row(price=NAN),  # what an older version could save
        _quote_row(price=0),
        _quote_row(price=None),
        _quote_row(symbol=None),
        _quote_row(currency=5),
    ],
)
def test_a_damaged_saved_quote_is_no_quote(store, data):
    store.cache_quotes([Quote("MSFT", 400.0, 399.0, fetched_at=1.0)])
    store._exec("INSERT INTO quote_cache(symbol, data, fetched_at) VALUES ('AAPL', ?, 1)", (data,))
    assert list(store.cached_quotes(["AAPL", "MSFT"])) == ["MSFT"]
    assert list(store.all_cached_quotes()) == ["MSFT"]


@pytest.mark.parametrize("fetched_at", ["yesterday", None, NAN, float("inf"), 1e300])
def test_a_saved_price_with_an_unreadable_time_is_stale_and_of_unknown_age(store, fetched_at):
    row = _quote_row(fetched_at=fetched_at)
    store._exec("INSERT INTO quote_cache(symbol, data, fetched_at) VALUES ('AAPL', ?, 1)", (row,))
    q = store.cached_quotes(["AAPL"])["AAPL"]
    assert (q.price, q.stale, q.fetched_at) == (200, True, 0)


def test_a_saved_quote_with_fields_from_a_newer_version_still_reads(store):
    store._exec(
        "INSERT INTO quote_cache(symbol, data, fetched_at) VALUES ('AAPL', ?, 1)",
        (
            _quote_row(
                added_later=[1], prev_close=NAN, day_high="x", intraday=[1, "x", NAN, 2], market_time=NAN, stale=False
            ),
        ),
    )
    q = store.cached_quotes(["AAPL"])["AAPL"]
    assert (q.price, q.prev_close, q.day_high, q.intraday, q.market_time) == (200, 200, None, [1, 2], None)
    assert q.stale


def test_the_app_opens_and_refreshes_with_damaged_saved_values(tracker, fake):
    store = tracker.store
    buy(store)
    run_cycle(tracker, fresh=True)
    store.upsert_snapshot(Snapshot("2025-01-03", 100.0, 90.0, 90.0, "CAD", {}))
    for sql in (
        "UPDATE quote_cache SET data = '{'",
        "UPDATE snapshots SET detail = '{' WHERE date = '2025-01-03'",
        "UPDATE automation_runs SET report = '{'",
    ):
        store._exec(sql)
    for key in ("automation_last_run", AUTOMATION_LAST_FAILURE_KEY, "quote_provider_status"):
        store.set_meta(key, "{")
    shown = cached_snapshot(tracker)
    assert [h["date"] for h in shown["status"]["history"]][0] == "2025-01-03"
    tracker.market.clear_cache()
    assert snapshot(tracker, fresh=True)["status"]["net_worth"] == pytest.approx(540)


@pytest.mark.parametrize(("detail", "read"), [("{", None), ("", None), ("null", None), ("[]", []), ("7", 7)])
def test_a_snapshot_with_damaged_details_keeps_its_value(store, detail, read):
    store.upsert_snapshot(Snapshot("2025-01-03", 100.0, 90.0, 90.0, "CAD", {"classes": {}}))
    store._exec("UPDATE snapshots SET detail = ?", (detail,))
    # The details come back as saved, so the breakdown reports can call them invalid rather than missing.
    assert store.snapshots() == [store.latest_snapshot()] == [Snapshot("2025-01-03", 100.0, 90.0, 90.0, "CAD", read)]
    assert _class_breakdown(read) == ("invalid", {})


@pytest.mark.parametrize("marker", ["{", "null", "[]", "{}", '{"id": 1, "ran_at": "x", "failed": true, "extra": 1}'])
def test_a_damaged_failure_marker_falls_back_to_the_history(store, marker):
    failed = store.record_automation_run({"last_run": "2026-12-01T09:00:00", "errors": ["fictional"]})
    store.record_automation_run({"last_run": "2026-12-02T09:00:00", "errors": []})
    store.set_meta(AUTOMATION_LAST_FAILURE_KEY, marker)
    assert store.latest_automation_failure() == failed
    store._exec("UPDATE automation_runs SET report = '['")
    runs, _ = store.automation_status()
    assert [(r.ran_at, r.failed, r.report) for r in runs] == [
        ("2026-12-02T09:00:00", False, {}),
        ("2026-12-01T09:00:00", True, {}),
    ]


# ── opening the ledger ────────────────────────────────────────────────────────


def test_opening_the_ledger_needs_no_write_lock(store):
    buy(store)
    store._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    writer = sqlite3.connect(store.path, isolation_level=None)
    writer.execute("BEGIN IMMEDIATE")  # an import or a restore in another window
    real_connect = sqlite3.connect
    try:
        with pytest.MonkeyPatch.context() as patch:
            patch.setattr(sqlite3, "connect", lambda *a, **kw: real_connect(*a, **{**kw, "timeout": 0}))
            opened = Store(store.path)
        assert len(opened.transactions()) == 1
        opened.close()
    finally:
        writer.rollback()
        writer.close()


def test_the_saved_schema_version_is_still_corrected(store):
    store.set_meta("schema_version", "1")
    Store(store.path).close()
    assert store.get_meta("schema_version") == str(db.latest_version())


def _closed(connection: sqlite3.Connection) -> bool:
    try:
        connection.execute("SELECT 1")
    except sqlite3.ProgrammingError:
        return True
    return False


@pytest.fixture
def connections(monkeypatch):
    opened = []
    real_connect = sqlite3.connect

    def connect(*args, **kwargs):
        opened.append(real_connect(*args, **{**kwargs, "timeout": 0}))
        return opened[-1]

    monkeypatch.setattr(sqlite3, "connect", connect)
    return opened


def test_a_ledger_that_cannot_be_opened_is_closed_again(tmp_path, connections):
    path = tmp_path / "ledger.db"
    Store(path).close()
    with sqlite3.connect(path) as conn:
        conn.execute("PRAGMA user_version = 999")
    with pytest.raises(SchemaError):
        Store(path)
    assert _closed(connections[-1])


@pytest.mark.parametrize("kind", ["not a database", "truncated"])
def test_a_damaged_ledger_says_so_and_how_to_recover(tmp_path, connections, kind):
    path = tmp_path / "ledger.db"
    store = Store(path)
    buy(store, n=300)
    store.close()
    whole = path.read_bytes()
    damaged = b"not a database" * 500 if kind == "not a database" else whole[: len(whole) // 2]
    path.write_bytes(damaged)
    with pytest.raises(LedgerOpenError, match="damaged.*backup restore") as problem:
        Store(path)
    assert str(path) in str(problem.value)
    assert _closed(connections[-1])
    assert path.read_bytes() == damaged  # left as it was, for recovery


def test_a_busy_ledger_says_so(tmp_path, connections):
    path = tmp_path / "ledger.db"
    path.touch()
    writer = sqlite3.connect(path, isolation_level=None)
    writer.execute("BEGIN EXCLUSIVE")  # a first start in another window, still creating it
    with pytest.raises(LedgerOpenError, match="busy in another MarketPulse window"):
        Store(path)
    writer.rollback()


@pytest.mark.skipif(os.name != "posix" or os.geteuid() == 0, reason="needs POSIX permissions that apply to this user")
def test_a_read_only_folder_says_so(tmp_path):
    folder = tmp_path / "ro"
    folder.mkdir()
    store = Store(folder / "ledger.db")
    buy(store)
    store.close()
    folder.chmod(0o500)
    try:
        with pytest.raises(LedgerOpenError, match="can't be written"):
            Store(folder / "ledger.db")
    finally:
        folder.chmod(0o700)


def test_two_processes_can_upgrade_one_ledger_at_once(tmp_path, monkeypatch):
    path = tmp_path / "ledger.db"
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", {})
        Store(path).close()  # as MarketPulse 2.0 left it
    backup = Store.backup

    def other_process_first(self, *args, **kwargs):
        monkeypatch.setattr(Store, "backup", backup)
        Store(path).close()  # opens, upgrades and closes between this one's check and its first step
        return backup(self, *args, **kwargs)

    monkeypatch.setattr(Store, "backup", other_process_first)
    for _ in range(2):  # it failed, and so did every open after it: the version had gone back
        store = Store(path)
        assert store.schema_version == db.latest_version()
        assert store.transactions() == []
        store.close()


def test_a_migration_script_is_split_into_whole_statements():
    script = "CREATE TABLE a (b TEXT DEFAULT ';'); -- one; two\nINSERT INTO a VALUES ('x;y');\n"
    conn = sqlite3.connect(":memory:")
    for statement in db._statements(script):
        conn.execute(statement)
    assert conn.execute("SELECT b FROM a").fetchall() == [("x;y",)]
    conn.close()


# ── importing a pre-SQLite portfolio ──────────────────────────────────────────


def test_a_legacy_import_that_fails_changes_nothing_and_can_be_retried(tmp_path, monkeypatch):
    (tmp_path / "default.json").write_text(
        json.dumps({"name": "default", "positions": {"AAPL": {"ticker": "AAPL", "shares": 1, "avg_cost": 5}}})
    )
    store = Store(tmp_path / "ledger.db")
    with monkeypatch.context() as patch:
        patch.setattr(Store, "add_transactions", lambda self, txns: (_ for _ in ()).throw(OSError("disk full")))
        with pytest.raises(OSError, match="disk full"):
            db.migrate_legacy_json(store, tmp_path)
    assert store.accounts() == []
    assert db.migrate_legacy_json(store, tmp_path) == ["default.json"]
    assert [a.name for a in store.accounts()] == ["Main"]


def test_an_unusable_legacy_position_does_not_keep_the_app_from_opening(tmp_path):
    good = {"ticker": "AAPL", "shares": 1, "avg_cost": 5}
    positions = {"AAPL": good, "A": {"ticker": "A"}, "B": None, "C": {**good, "ticker": "C", "shares": "x"}}
    (tmp_path / "default.json").write_text(json.dumps({"name": "default", "positions": positions}))
    (tmp_path / "other.json").write_text(json.dumps({"positions": [1, 2]}))  # not a portfolio
    store = Store(tmp_path / "ledger.db")
    assert db.migrate_legacy_json(store, tmp_path) == ["default.json"]
    assert [t.symbol for t in store.transactions()] == ["AAPL"]


def test_a_legacy_position_with_unreadable_shares_is_not_sold_off(tmp_path):
    bought = {"ticker": "AAPL", "action": "BUY", "shares": 3, "price": 5, "date": "2024-01-02"}
    position = {"ticker": "AAPL", "shares": "?", "avg_cost": 5}
    (tmp_path / "default.json").write_text(json.dumps({"positions": {"AAPL": position}, "transactions": [bought]}))
    store = Store(tmp_path / "ledger.db")
    db.migrate_legacy_json(store, tmp_path)
    assert [(h.symbol, h.quantity) for h in store.ledger().open_holdings()] == [("AAPL", 3)]


def test_two_processes_starting_at_once_import_a_legacy_portfolio_once(tmp_path, monkeypatch):
    row = {"ticker": "AAPL", "shares": 1, "avg_cost": 5}
    (tmp_path / "default.json").write_text(json.dumps({"name": "default", "positions": {"AAPL": row}}))
    store, other = Store(tmp_path / "ledger.db"), Store(tmp_path / "ledger.db")
    atomic = Store.atomic

    def other_process_first(self):
        monkeypatch.setattr(Store, "atomic", atomic)
        assert db.migrate_legacy_json(other, tmp_path) == ["default.json"]
        return atomic(self)

    monkeypatch.setattr(Store, "atomic", other_process_first)
    assert db.migrate_legacy_json(store, tmp_path) == []
    assert [a.name for a in store.accounts()] == ["Main"] and len(store.transactions()) == 1


# ── backups ───────────────────────────────────────────────────────────────────


def _damage_transactions(path) -> None:
    """Overwrite a page of the transactions table, as a failing disk would."""
    with sqlite3.connect(path) as conn:
        conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        size = conn.execute("PRAGMA page_size").fetchone()[0]
        (root,) = conn.execute("SELECT rootpage FROM sqlite_master WHERE name = 'transactions'").fetchone()
    conn.close()
    with open(path, "r+b") as f:
        f.seek((root - 1) * size)
        page = f.read(size)
        child = int.from_bytes(page[8:12], "big")  # an interior page's right-most child: a leaf
        f.seek((child - 1) * size)
        f.write(b"\xff" * size)


@pytest.fixture
def damaged(tmp_path):
    """A ledger damaged after its backups were taken, and those good backups."""
    store = Store(tmp_path / "ledger.db")
    buy(store, n=500)
    base = datetime(2026, 1, 1, 12)
    store._secure_backup_dir()
    for i in range(db.AUTO_BACKUP_KEEP):
        store.backup(dest=store.backup_dir / f"marketpulse-{base + timedelta(days=i):%Y%m%d-%H%M%S}-daily.db")
    good = store.backups()
    store.close()
    _damage_transactions(store.path)
    store = Store(store.path)
    yield store, good
    store.close()


def test_a_damaged_ledger_never_replaces_a_good_backup(damaged):
    store, good = damaged
    with pytest.raises(BackupError, match="damaged.*Earlier backups were kept"):
        store.auto_backup()
    assert store.backups() == good  # none pruned, and the damaged copy isn't listed as a backup
    assert all(db.backup_verification_error(p) is None for p in good[:1])


@pytest.mark.parametrize("reason", ["daily", "import"])
@pytest.mark.parametrize("missing", ["source", "destination"])
def test_a_missing_account_cannot_push_out_a_restorable_backup(store, reason, missing):
    source = buy(store)
    target = store.add_account(Account(name="Destination"))
    add_txn(store, source, "TRANSFER", "2025-01-03", "AAPL", 1, 150, ccy="USD", target_account_id=target.id)
    for _ in range(db.AUTO_BACKUP_KEEP):
        store.backup(reason=reason)
    good = store.backups()
    with closing(sqlite3.connect(store.path)) as other:
        other.execute("PRAGMA foreign_keys = OFF")
        other.execute("DELETE FROM accounts WHERE id = ?", (source.id if missing == "source" else target.id,))
        other.commit()
        assert other.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    with pytest.raises(BackupError, match="FOREIGN KEY.*Earlier backups were kept"):
        store.backup(reason=reason)
    assert store.backups() == good
    store.restore(good[-1])
    assert {a.id for a in store.accounts()} == {source.id, target.id}
    assert store.transactions()[-1].target_account_id == target.id


def test_restoring_over_a_damaged_ledger_says_to_move_it_aside_which_works(damaged, tmp_path):
    store, good = damaged
    with pytest.raises(RestoreError, match="ledger is damaged.*move .*ledger.db .*backup restore"):
        store.restore(good[0])
    assert store.backups() == good
    store.close()
    (tmp_path / "aside").mkdir()
    store.path.rename(tmp_path / "aside" / store.path.name)
    fresh = Store(store.path)
    fresh.restore(good[0])
    assert len(fresh.transactions()) == 500
    fresh.close()


def test_a_future_dated_backup_does_not_stop_daily_backups(store):
    buy(store)
    store._secure_backup_dir()
    # Taken while the computer's clock was a year ahead.
    ahead = datetime.now() + timedelta(days=365)
    store.backup(dest=store.backup_dir / f"marketpulse-{ahead:%Y%m%d-%H%M%S}-daily.db")
    taken = store.auto_backup()
    assert taken is not None and taken.exists()
    assert store.auto_backup() is None  # the one just taken counts


def test_pruning_never_removes_the_backup_just_taken(store):
    buy(store)
    store._secure_backup_dir()
    ahead = datetime.now() + timedelta(days=365)
    for i in range(db.AUTO_BACKUP_KEEP):
        (store.backup_dir / f"marketpulse-{ahead + timedelta(days=i):%Y%m%d-%H%M%S}-daily.db").touch()
    taken = store.backup(reason="daily")
    assert taken.exists()
    assert len(store.backups()) == db.AUTO_BACKUP_KEEP


def test_an_old_backup_that_cannot_be_deleted_does_not_fail_the_new_one(store, monkeypatch, caplog):
    buy(store)
    store._secure_backup_dir()
    base = datetime(2026, 1, 1, 12)
    for i in range(db.AUTO_BACKUP_KEEP + 2):
        (store.backup_dir / f"marketpulse-{base + timedelta(days=i):%Y%m%d-%H%M%S}-import.db").touch()
    locked = store.backups()[-1]  # locked in Finder, to keep it
    unlink = type(locked).unlink

    def refuse(self, missing_ok=False):
        if self == locked:
            raise PermissionError(1, "Operation not permitted", str(self))
        unlink(self, missing_ok=missing_ok)

    monkeypatch.setattr(type(locked), "unlink", refuse)
    assert store.backup(reason="import").exists()
    assert locked.exists() and len(store.backups()) == db.AUTO_BACKUP_KEEP + 1
    assert "Operation not permitted" in caplog.text


# ── a refresh whose results can't be saved ────────────────────────────────────


def test_a_refresh_still_shows_prices_when_the_disk_is_full(tracker, fake, notifications):
    buy(tracker.store)
    tracker.store.backup()  # so no daily backup is due
    tracker.store.add_alert(Alert("AAPL", "above", 100))
    tracker.store._conn.execute("PRAGMA query_only = ON")  # every write fails
    cycle = run_cycle(tracker, fresh=True)
    assert cycle.view.net_worth == pytest.approx(540) and not cycle.view.stale
    assert [e.split(":")[0] for e in cycle.report["errors"]] == [
        "Today's snapshot wasn't saved",
        "Alerts weren't checked",
        "This refresh's report wasn't saved",
    ]
    assert cycle.report["fired"] == [] and notifications == []
    tracker.store._conn.execute("PRAGMA query_only = OFF")
    # Nothing was lost: the alert fires and the snapshot is taken as soon as they can be saved.
    report = run_cycle(tracker, fresh=True).report
    assert report["errors"] == [] and report["fired"] == ["AAPL ≥ 100.00"] and report["snapshot_date"]


def test_a_refresh_asks_yahoo_once_even_when_the_snapshot_fails(tracker, fake):
    buy(tracker.store)
    tracker.store.backup()
    tracker.store._conn.execute("PRAGMA query_only = ON")
    run_cycle(tracker, fresh=True)
    assert len(fake.calls) == 1


def test_a_valuation_is_shown_when_its_snapshot_cannot_be_saved(tracker, store, monkeypatch):
    acct = store.add_account(Account(name="Maple TFSA", type=AccountType.TFSA))
    add_txn(store, acct, TxnType.BUY, "2026-01-05", "XEQT.TO", 10, 30)

    def locked(*args):
        raise sqlite3.OperationalError("database is locked")

    monkeypatch.setattr(store, "upsert_snapshot", locked)
    view = tracker.valuation()
    assert view.net_worth == pytest.approx(400)
    assert list(view.errors.values()) == ["Today's snapshot wasn't saved: database is locked"]
    assert store.snapshots() == []


@pytest.mark.parametrize(
    "damaged",
    [
        '{"start": "2025',
        "[]",
        '{"start": "2020-01-01", "closes": {}}',
        '{"start": "2020-01-01", "fetched_at": "soon", "closes": {"2025-03-03": 1.4}}',
        '{"start": "2020-01-01", "fetched_at": NOW, "closes": {"2025-03-03": null}}',
        '{"start": "2020-01-01", "fetched_at": NOW, "closes": {"2025-03-03": -1.4}}',
        '{"start": "2020-01-01", "fetched_at": NOW, "closes": {"2025-03-03": "1.2", "2025-03-04": "NaN"}}',
    ],
)
def test_damaged_saved_exchange_rates_are_fetched_again(tracker, store, fake, damaged):
    acct = store.add_account(Account(name="Birch Margin", currency="USD"))
    add_txn(store, acct, TxnType.BUY, "2025-03-03", "AAPL", 10, 100, ccy="USD")
    add_txn(store, acct, TxnType.SELL, "2025-03-04", "AAPL", 10, 110, ccy="USD")
    fake.set_history("USDCAD=X", {"2025-03-03": 1.4, "2025-03-04": 1.5}, "CAD")
    store.set_meta("fx_history:USDCAD=X", damaged.replace("NOW", str(time.time())))
    years, report = tracker.tax_years()
    assert [(y.year, y.net_gain) for y in years] == [(2025, pytest.approx(10 * 110 * 1.5 - 10 * 100 * 1.4))]
    assert not report.rate_unknown


def test_saved_exchange_rates_written_as_text_are_numbers_in_the_tax_report(tracker, store, fake):
    acct = store.add_account(Account(name="Birch Margin", currency="USD"))
    add_txn(store, acct, "BUY", "2025-03-03", "AAPL", 10, 100, ccy="USD")
    add_txn(store, acct, "SELL", "2025-03-04", "AAPL", 10, 110, ccy="USD")
    closes = {"2025-03-03": "1.4", "2025-03-04": 1.5}
    saved = {"start": "2025-02-24", "fetched_at": time.time(), "closes": closes}
    store.set_meta("fx_history:USDCAD=X", json.dumps(saved))
    years, report = tracker.tax_years()
    assert not fake.calls and not report.rate_unknown
    assert years[0].net_gain == pytest.approx(10 * 110 * 1.5 - 10 * 100 * 1.4)


def test_a_refresh_waits_for_a_locked_ledger_only_once(tmp_path, fake, monkeypatch):
    """Its saved prices, provider status, snapshot, alerts and report are each a write of their own."""
    monkeypatch.setattr(db, "BUSY_TIMEOUT", 1.0)
    with closing(Store(tmp_path / "held.db")) as store:
        tracker = Tracker(store, MarketData(transport=fake, store=store), Config())
        fake.set_quote("NVDA", 100.0)
        acct = buy(store)
        add_txn(store, acct, TxnType.BUY, "2026-01-05", "XEQT.TO", 10, 30)
        store.add_watch(["AAPL", "XEQT.TO"])
        store.add_alert(Alert(symbol="NVDA", condition="above", threshold=50))
        store.backup("manual")
        holder = sqlite3.connect(store.path, isolation_level=None)
        holder.execute("BEGIN IMMEDIATE")
        started = time.monotonic()
        cycle = run_cycle(tracker, fresh=True, notify=False)
        assert time.monotonic() - started < 4, "a dozen writes, one wait"
        assert cycle.view.net_worth > 0
        assert [e.split(":")[0] for e in cycle.report["errors"]] == [
            "Today's snapshot wasn't saved",
            "Alerts weren't checked",
            "This refresh's report wasn't saved",
        ]
        assert store._conn.execute("PRAGMA busy_timeout").fetchone()[0] == 1000, "what the user saves still waits"
        holder.rollback()
        holder.close()
        cycle = run_cycle(tracker, fresh=True, notify=False)
        assert cycle.report["errors"] == [] and len(cycle.report["fired"]) == 1
        assert len(store.snapshots()) == 1
