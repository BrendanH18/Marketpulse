"""Schema versioning, migrations and backups (db.Store).

Migrations are exercised by swapping in a throwaway MIGRATIONS table (starting
from the baseline via the `baseline` fixture), so the tests keep working however
many real migrations ship later. The real migrations have their own tests at the end.
"""

import os
import sqlite3
import time
from datetime import datetime, timedelta

import pytest

from marketpulse import db
from marketpulse.csvio import import_transactions
from marketpulse.db import BASELINE_VERSION, SchemaError, Store, latest_version
from marketpulse.models import Account, Asset, AssetClass, AssetKind


def _seed(store: Store) -> Account:
    """One account with one buy: the smallest ledger worth backing up. The buy is written with
    the baseline columns only, so it can seed a ledger kept at any older schema version."""
    acct = store.add_account(Account(name="Main"))
    _add_baseline_txn(store, acct, "BUY", "2024-01-01", 10)
    return acct


def _add_baseline_txn(store: Store, acct: Account, kind: str, day: str, price: float) -> None:
    with store._write():
        store._conn.execute(
            "INSERT INTO transactions(account_id, date, type, symbol, quantity, price) VALUES (?, ?, ?, 'AAPL', 1, ?)",
            (acct.id, day, kind, price),
        )


def _baseline_rows(store: Store) -> list[tuple]:
    """Transaction rows as the baseline schema has them, readable at any schema version."""
    rows = store._query("SELECT id, account_id, date, type, symbol, quantity, price FROM transactions ORDER BY id")
    return [tuple(row) for row in rows]


@pytest.fixture
def baseline(monkeypatch):
    """No real migrations: databases are created at the baseline, as MarketPulse 2.0 left them."""
    monkeypatch.setattr(db, "MIGRATIONS", {})


def _user_version(path) -> int:
    conn = sqlite3.connect(path)
    try:
        return conn.execute("PRAGMA user_version").fetchone()[0]
    finally:
        conn.close()


# ── versioning ────────────────────────────────────────────────────────────────


def test_new_database_is_stamped_with_the_latest_version(tmp_path):
    store = Store(tmp_path / "new.db")
    assert store.schema_version == latest_version()
    assert store.get_meta("schema_version") == str(latest_version())
    assert store.backups() == []  # nothing to protect in a brand-new file


def test_acb_increase_schema_prevents_opening_with_older_build(tmp_path, monkeypatch):
    path = tmp_path / "acb.db"
    prior_migrations = {version: step for version, step in db.MIGRATIONS.items() if version <= 3}
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", prior_migrations)
        previous = Store(path)
        _seed(previous)
        original = _baseline_rows(previous)
        previous.close()

    upgraded = Store(path)
    assert _baseline_rows(upgraded) == original
    (backup,) = upgraded.backups()
    assert Store.backup_reason(backup) == f"pre-v{latest_version()}"
    assert _user_version(backup) == 3
    upgraded.close()

    monkeypatch.setattr(db, "MIGRATIONS", prior_migrations)
    with pytest.raises(db.SchemaError, match="Upgrade MarketPulse"):
        Store(path)


def test_unversioned_2_0_database_is_adopted_as_baseline(tmp_path, baseline):
    path = tmp_path / "old.db"
    store = Store(path)
    _seed(store)
    store._conn.execute("PRAGMA user_version = 0")  # what MarketPulse 2.0 left behind
    store.close()
    reopened = Store(path)
    assert reopened.schema_version == BASELINE_VERSION
    assert len(_baseline_rows(reopened)) == 1


def test_pending_migrations_run_in_order_after_a_backup(tmp_path, monkeypatch, baseline):
    path = tmp_path / "m.db"
    _seed(Store(path))  # an existing v1 database with data in it

    ran: list[int] = []

    def v3(conn: sqlite3.Connection) -> None:
        # Python migrations see v2's column already in place.
        ran.append(3)
        conn.execute("UPDATE transactions SET broker_ref = 'ref-' || id")

    monkeypatch.setattr(db, "MIGRATIONS", {2: "ALTER TABLE transactions ADD COLUMN broker_ref TEXT", 3: v3})
    store = Store(path)
    assert store.schema_version == 3 and ran == [3]
    assert store._query("SELECT broker_ref FROM transactions")[0]["broker_ref"] == "ref-1"
    (pre,) = store.backups()
    assert Store.backup_reason(pre) == "pre-v3"
    assert _user_version(pre) == 1  # the backup is the untouched pre-upgrade file

    # Re-opening is a no-op: nothing pending, no second backup.
    store.close()
    assert Store(path).backups() == [pre]


def test_failed_migration_rolls_back_and_keeps_old_version(tmp_path, monkeypatch, baseline):
    path = tmp_path / "f.db"
    _seed(Store(path))

    def boom(conn: sqlite3.Connection) -> None:
        conn.execute("DELETE FROM transactions")  # would be destructive...
        raise RuntimeError("bad migration")  # ...but is rolled back

    monkeypatch.setattr(db, "MIGRATIONS", {2: boom})
    with pytest.raises(RuntimeError, match="bad migration"):
        Store(path)
    assert _user_version(path) == 1
    monkeypatch.setattr(db, "MIGRATIONS", {})
    assert len(_baseline_rows(Store(path))) == 1


def test_failed_sql_migration_also_rolls_back(tmp_path, monkeypatch, baseline):
    path = tmp_path / "s.db"
    _seed(Store(path))
    monkeypatch.setattr(db, "MIGRATIONS", {2: "DELETE FROM transactions; SELECT * FROM no_such_table"})
    with pytest.raises(sqlite3.OperationalError):
        Store(path)
    monkeypatch.setattr(db, "MIGRATIONS", {})
    store = Store(path)
    assert store.schema_version == 1 and len(_baseline_rows(store)) == 1


def test_database_from_a_newer_marketpulse_is_refused(tmp_path):
    path = tmp_path / "future.db"
    Store(path)._conn.execute("PRAGMA user_version = 99")
    with pytest.raises(SchemaError, match="schema version 99"):
        Store(path)


# ── backups ───────────────────────────────────────────────────────────────────


def test_backup_is_a_complete_consistent_copy(store, tmp_path):
    _seed(store)
    path = store.backup()
    assert path.parent == store.backup_dir and Store.backup_reason(path) == "manual"
    copy = Store(path)
    assert [t.symbol for t in copy.transactions()] == ["AAPL"]
    # An explicit destination is honoured verbatim.
    assert store.backup(dest=tmp_path / "elsewhere.db") == tmp_path / "elsewhere.db"


@pytest.mark.parametrize("mask", [0o022, 0o777])
@pytest.mark.parametrize("via_symlink", [False, True])
def test_new_explicit_backup_is_private_and_overwrite_preserves_mode(store, tmp_path, mask, via_symlink):
    from contextlib import closing
    from stat import S_IMODE

    _seed(store)
    target = tmp_path / "elsewhere.db"
    destination = target
    if via_symlink:
        destination = tmp_path / "linked.db"
        destination.symlink_to(target)

    previous = os.umask(mask)
    try:
        assert store.backup(dest=destination) == destination
    finally:
        os.umask(previous)
    assert S_IMODE(target.stat().st_mode) == 0o600
    target.chmod(0o640)
    store.add_account(Account(name="Added after first backup"))
    assert store.backup(dest=destination) == destination
    assert S_IMODE(target.stat().st_mode) == 0o640
    assert destination.is_symlink() == via_symlink
    with closing(sqlite3.connect(target)) as copy:
        assert copy.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        assert copy.execute("SELECT name FROM accounts ORDER BY id DESC LIMIT 1").fetchone() == (
            "Added after first backup",
        )


def test_same_second_backups_do_not_overwrite(store):
    _seed(store)
    first, second = store.backup(reason="daily"), store.backup(reason="daily")
    assert first != second and first.exists() and second.exists()
    assert Store.backup_reason(second) == "daily"  # the -2 counter isn't part of the reason


def test_automatic_backups_are_pruned_but_manual_ones_are_kept(store):
    _seed(store)
    store.backup_dir.mkdir()
    base = datetime(2026, 1, 1, 12)
    # 20 old daily backups and 2 manual ones, each a distinct timestamp.
    for i in range(20):
        (store.backup_dir / f"marketpulse-{base + timedelta(days=i):%Y%m%d-%H%M%S}-daily.db").touch()
    for i in range(2):
        (store.backup_dir / f"marketpulse-{base + timedelta(hours=i):%Y%m%d-%H%M%S}-manual.db").touch()
    store.backup(reason="daily")  # triggers pruning of the 'daily' set only
    reasons = [Store.backup_reason(p) for p in store.backups()]
    assert reasons.count("daily") == db.AUTO_BACKUP_KEEP
    assert reasons.count("manual") == 2
    assert store.backups()[0].name.endswith("-daily.db")  # the newest is the one just taken


def test_auto_backup_only_when_due_and_not_for_an_empty_ledger(store):
    assert store.auto_backup() is None  # empty ledger: nothing to lose
    _seed(store)
    first = store.auto_backup()
    assert first is not None and Store.backup_reason(first) == "daily"
    assert store.auto_backup() is None  # one already taken in the last 24h
    assert store.auto_backup(max_age_hours=0) is not None


def test_open_default_takes_the_daily_backup():
    _seed(Store.open_default())
    store = Store.open_default()
    assert [Store.backup_reason(p) for p in store.backups()] == ["daily"]


def test_csv_import_backs_up_first_but_dry_run_does_not(store, tmp_path):
    acct = _seed(store)
    csv_path = tmp_path / "in.csv"
    csv_path.write_text("date,type,symbol,quantity,price\n2024-02-01,buy,MSFT,1,300\n")
    preview = import_transactions(store, csv_path, default_account=acct, dry_run=True)
    assert preview.backup is None and store.backups() == []
    result = import_transactions(store, csv_path, default_account=acct)
    assert result.added == 1
    assert Store.backup_reason(result.backup) == "import"
    # The backup predates the import: restoring it undoes the whole thing.
    assert [t.symbol for t in Store(result.backup).transactions()] == ["AAPL"]


def test_backup_names_sort_by_time_not_by_reason(store):
    _seed(store)
    store.backup_dir.mkdir()
    (store.backup_dir / "marketpulse-20260101-000000-manual.db").touch()
    (store.backup_dir / "marketpulse-20250101-000000-pre-v2.db").touch()
    newest = store.backup(reason="import")
    names = [p.name for p in store.backups()]
    assert names[0] == newest.name and names[-1].startswith("marketpulse-2025")
    assert Store.backup_reason(store.backups()[-1]) == "pre-v2"
    # mtime plays no part in ordering (copies and restores reset it).
    os.utime(store.backups()[-1], (time.time() + 999, time.time() + 999))
    assert store.backups()[-1].name.startswith("marketpulse-2025")


# ── restore ───────────────────────────────────────────────────────────────────


def _names(store: Store) -> list[str]:
    return sorted(a.name for a in store.accounts(include_archived=True))


def test_restore_puts_a_backup_back_and_keeps_the_replaced_ledger(store):
    _seed(store)
    taken = store.backup()
    store.add_account(Account(name="Later"))
    # Another process (the TUI, the menu bar) with the ledger open sees the restore at once.
    other = Store(store.path)
    safety = store.restore(taken)
    assert _names(store) == ["Main"] and [t.symbol for t in store.transactions()] == ["AAPL"]
    assert _names(other) == ["Main"]
    assert Store.backup_reason(safety) == "pre-restore" and safety.parent == store.backup_dir
    assert _names(Store(safety)) == ["Later", "Main"]  # so the restore can itself be undone
    assert store._query("PRAGMA journal_mode")[0][0] == "wal"
    assert store.schema_version == latest_version()
    # Writes after a restore land in the restored ledger.
    store.add_account(Account(name="After"))
    assert _names(Store(store.path)) == ["After", "Main"]


def test_restore_upgrades_an_older_backup_without_changing_it(tmp_path, monkeypatch, baseline):
    old = tmp_path / "old.db"
    seeded = Store(old)
    _seed(seeded)
    # Closed first: an open store keeps the seed in its WAL file, and checkpoints it into
    # old.db whenever it's garbage-collected, which would change the bytes compared below.
    seeded.close()
    original = old.read_bytes()
    (tmp_path / "live").mkdir()
    store = Store(tmp_path / "live" / "marketpulse.db")
    monkeypatch.setattr(db, "MIGRATIONS", {2: "ALTER TABLE accounts ADD COLUMN colour TEXT"})
    store._migrate(backup_first=False)
    store.restore(old)
    assert store.schema_version == 2 and _names(store) == ["Main"]
    assert "colour" in {r["name"] for r in store._query("PRAGMA table_info(accounts)")}
    assert old.read_bytes() == original
    # The upgrade ran on a scratch copy: its pre-v2 backup didn't land among the user's.
    assert [Store.backup_reason(p) for p in store.backups()] == ["pre-restore"]


def _unchanged_after(store: Store, source, match: str) -> None:
    """Restoring `source` fails with `match`, and neither the ledger nor the backups changed."""
    before = (_names(store), len(store.transactions()), store.backups())
    with pytest.raises(db.RestoreError, match=match):
        store.restore(source)
    assert (_names(store), len(store.transactions()), store.backups()) == before


def test_restore_rejects_a_corrupt_or_foreign_file(store, tmp_path):
    _seed(store)
    garbage = tmp_path / "notes.db"
    garbage.write_bytes(b"not a database at all" * 100)
    _unchanged_after(store, garbage, "isn't a readable database")

    damaged = store.backup(dest=tmp_path / "damaged.db")
    data = bytearray(damaged.read_bytes())
    page = 4096
    data[page + 8 : 2 * page] = b"\xff" * (page - 8)  # wreck the second page, keep the header
    damaged.write_bytes(bytes(data))
    _unchanged_after(store, damaged, "damaged|isn't a readable database")

    other = tmp_path / "other.db"
    conn = sqlite3.connect(other)
    conn.execute("CREATE TABLE notes (body TEXT)")
    conn.commit()
    conn.close()
    _unchanged_after(store, other, "isn't a MarketPulse database")
    _unchanged_after(store, tmp_path / "missing.db", "doesn't exist")
    _unchanged_after(store, store.path, "the ledger itself")


def test_restore_rejects_a_backup_from_a_newer_marketpulse(store, tmp_path):
    _seed(store)
    newer = store.backup(dest=tmp_path / "newer.db")
    conn = sqlite3.connect(newer)
    conn.execute("PRAGMA user_version = 99")
    conn.commit()
    conn.close()
    _unchanged_after(store, newer, "schema version 99")


def test_restore_rejects_a_backup_whose_tables_dont_match(store, tmp_path):
    _seed(store)
    missing = store.backup(dest=tmp_path / "missing-column.db")
    conn = sqlite3.connect(missing)
    conn.execute("ALTER TABLE accounts DROP COLUMN archived")
    conn.commit()
    conn.close()
    _unchanged_after(store, missing, "doesn't match this ledger's tables: no such column")

    # An orphaned transaction must fail verification and preview, before a swap is attempted.
    orphan = store.backup(dest=tmp_path / "orphan.db")
    conn = sqlite3.connect(orphan)
    conn.execute("PRAGMA foreign_keys = OFF")
    conn.execute("DELETE FROM accounts")
    conn.commit()
    conn.close()
    assert "FOREIGN KEY constraint failed" in db.backup_verification_error(orphan)
    with pytest.raises(db.RestoreError, match="FOREIGN KEY constraint failed"):
        db.preview_restore(store.path, orphan)
    _unchanged_after(store, orphan, "FOREIGN KEY constraint failed")


def test_no_other_process_can_write_between_the_safety_backup_and_the_swap(store, monkeypatch):
    _seed(store)
    taken = store.backup()
    real_backup = Store.backup
    blocked = []

    def backup_then_try_to_write(self, reason="manual", dest=None):
        path = real_backup(self, reason=reason, dest=dest)
        if reason == "pre-restore":
            other = sqlite3.connect(store.path, timeout=0)
            with pytest.raises(sqlite3.OperationalError, match="locked"):
                other.execute(
                    "INSERT INTO accounts(name, type, currency, created_at) VALUES ('Sneaky', 'TFSA', 'CAD', '')"
                )
            other.close()
            blocked.append(True)
        return path

    monkeypatch.setattr(Store, "backup", backup_then_try_to_write)
    store.restore(taken)
    assert blocked == [True] and _names(store) == ["Main"]


def test_restore_reports_a_failed_safety_backup_and_leaves_no_partial_file(store, monkeypatch):
    _seed(store)
    taken = store.backup()
    real_backup = Store.backup

    def disk_full_for_the_safety_copy(self, reason="manual", dest=None):
        if reason == "pre-restore":
            raise OSError(28, "No space left on device")
        return real_backup(self, reason=reason, dest=dest)

    monkeypatch.setattr(Store, "backup", disk_full_for_the_safety_copy)
    _unchanged_after(store, taken, "Couldn't back up the current ledger first.*No space left")


@pytest.mark.parametrize("explicit", [False, True], ids=["managed", "explicit-symlink"])
def test_a_failed_backup_leaves_no_partial_copy_behind(store, tmp_path, explicit):
    _seed(store)
    target = tmp_path / "failed.db"
    destination = tmp_path / "failed-link.db" if explicit else None
    if destination is not None:
        destination.symlink_to(target)
    with pytest.raises(RuntimeError, match="Back up before writing"):
        with store.transaction():
            store.add_account(Account(name="Pending"))
            store.backup(dest=destination)  # the copy file is opened before this is refused
    assert store.backups() == []
    if destination is not None:
        assert destination.is_symlink() and not target.exists()


# ── real migrations ───────────────────────────────────────────────────────────


def test_v2_adds_an_empty_automation_history_to_an_existing_ledger(tmp_path, monkeypatch):
    path = tmp_path / "existing.db"
    last_run = '{"last_run": "2026-01-02T03:04:05", "errors": []}'
    monkeypatch.setattr(db, "MIGRATIONS", {})
    seeded = Store(path)
    _seed(seeded)
    seeded.set_meta("automation_last_run", last_run)
    seeded.close()
    assert _user_version(path) == BASELINE_VERSION
    monkeypatch.undo()

    store = Store(path)
    assert store.schema_version == latest_version()
    assert store.automation_runs() == []
    assert [t.symbol for t in store.transactions()] == ["AAPL"]
    # The latest-run meta key the desktop bridge and `status` read is left alone.
    assert store.get_meta("automation_last_run") == last_run
    (pre,) = store.backups()
    assert Store.backup_reason(pre) == f"pre-v{latest_version()}" and _user_version(pre) == BASELINE_VERSION
    store.record_automation_run({"last_run": "2026-01-03T03:04:05", "errors": ["Backup failed: fictional"]})
    store.close()
    (run,) = Store(path).automation_runs()
    assert (run.ran_at, run.failed) == ("2026-01-03T03:04:05", True)


def test_v3_adds_the_foreign_property_setting_to_existing_assets(tmp_path, monkeypatch):
    path = tmp_path / "existing.db"
    monkeypatch.setattr(db, "MIGRATIONS", {})
    seeded = Store(path)
    _seed(seeded)
    seeded._conn.execute("INSERT INTO assets(symbol, kind, asset_class) VALUES ('FICT', 'market', 'etf')")
    seeded._conn.commit()
    seeded.close()
    monkeypatch.undo()

    upgraded = Store(path)
    assert upgraded.schema_version == latest_version() >= 3
    # Existing rows keep their details and decide by listing until set.
    assert upgraded.assets()["FICT"] == Asset("FICT", AssetKind.MARKET, asset_class=AssetClass.ETF)
    for setting in (True, False, None):
        upgraded.set_foreign_property(Asset("FICT", asset_class=AssetClass.ETF, foreign_property=setting))
        assert upgraded.assets()["FICT"].foreign_property is setting


def test_v6_adds_an_unset_fx_rate_to_existing_transactions(tmp_path, monkeypatch):
    path = tmp_path / "existing.db"
    prior_migrations = {version: step for version, step in db.MIGRATIONS.items() if version <= 5}
    with monkeypatch.context() as patch:
        patch.setattr(db, "MIGRATIONS", prior_migrations)
        seeded = Store(path)
        acct = _seed(seeded)
        _add_baseline_txn(seeded, acct, "SELL", "2024-02-01", 12)
        original = _baseline_rows(seeded)
        seeded.close()

    upgraded = Store(path)
    assert upgraded.schema_version == latest_version() >= 6
    # Every row is kept, with no rate recorded, and the pre-upgrade file is backed up first.
    assert _baseline_rows(upgraded) == original
    assert [t.fx_rate for t in upgraded.transactions()] == [None, None]
    (backup,) = upgraded.backups()
    assert Store.backup_reason(backup) == f"pre-v{latest_version()}"
    assert _user_version(backup) == 5
    sale = upgraded.transactions()[1]
    sale.fx_rate = 1.35
    upgraded.update_transaction(sale)
    assert [t.fx_rate for t in upgraded.transactions()] == [None, 1.35]
    upgraded.close()

    # An older MarketPulse would drop the recorded rates, so it refuses the upgraded ledger.
    monkeypatch.setattr(db, "MIGRATIONS", prior_migrations)
    with pytest.raises(db.SchemaError, match="Upgrade MarketPulse"):
        Store(path)


def test_private_permissions_survive_reopen_backup_and_restore():
    from contextlib import closing
    from pathlib import Path
    from stat import S_IMODE

    old_mask = os.umask(0)
    try:
        with closing(Store.open_default()) as first:
            _seed(first)
            backup = first.backup()
            dirs = [first.path.parent, first.backup_dir]
            files = [first.path, Path(f"{first.path}-wal"), Path(f"{first.path}-shm"), backup]
            assert [S_IMODE(p.stat().st_mode) for p in dirs] == [0o700] * len(dirs)
            assert [S_IMODE(p.stat().st_mode) for p in files] == [0o600] * len(files)
            for path in dirs:
                path.chmod(0o777)
            for path in files:
                path.chmod(0o666)
            orphan = first.backup_dir / "marketpulse-20260101-000000-manual.db-journal"
            orphan.touch(mode=0o666)
            with closing(Store.open_default()) as reopened:
                assert S_IMODE(orphan.stat().st_mode) == 0o600
                assert all(S_IMODE(p.stat().st_mode) == 0o700 for p in dirs)
                assert all(S_IMODE(p.stat().st_mode) == 0o600 for p in files)
                os.umask(0o777)
                restricted = reopened.backup()
                assert S_IMODE(restricted.stat().st_mode) == 0o600
                os.umask(0)
                safety = reopened.restore(backup)
                assert all(S_IMODE(p.stat().st_mode) == 0o600 for p in [*files, safety])
    finally:
        os.umask(old_mask)


def test_backup_permission_error_still_opens_live_ledger(monkeypatch, caplog):
    store = Store()
    _seed(store)
    store.backup()
    store.close()

    def denied(self):
        raise PermissionError("read-only backup mount")

    monkeypatch.setattr(Store, "_secure_backup_dir", denied)
    reopened = Store.open_default()
    try:
        assert reopened.get_account("Main")
        assert "Could not secure backup directory" in caplog.text
    finally:
        reopened.close()
