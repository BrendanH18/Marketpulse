"""SQLite persistence (stdlib only) plus migration from legacy JSON portfolios."""

from __future__ import annotations

import json
import os
import re
import sqlite3
import stat
import threading
import time
from collections.abc import Callable, Iterator
from contextlib import closing, contextmanager, suppress
from dataclasses import asdict, dataclass, fields
from datetime import datetime
from hashlib import file_digest, sha256
from pathlib import Path
from typing import Any
from uuid import uuid4

from .config import DEFAULT_WATCHLIST, data_dir
from .ledger import LedgerState, replay
from .market import epoch_seconds, finite, positive
from .models import (
    EPSILON,
    Account,
    AccountType,
    Alert,
    Asset,
    Quote,
    Transaction,
    TxnType,
    guess_currency,
    parse_date,
)

# ── Schema & migrations ───────────────────────────────────────────────────────
#
# The schema version lives in SQLite's own header field, `PRAGMA user_version`
# (an integer SQLite reserves for applications and never touches itself). It
# is cheap to read, can't drift from the file it describes, and is updated
# inside the same transaction as each migration, so a crash mid-upgrade leaves
# the database at the old version rather than half-migrated.
#
# `SCHEMA` below is the *baseline* (version 1): the tables MarketPulse 2.0
# shipped with. It is only ever run with CREATE ... IF NOT EXISTS, so it never
# alters an existing table. Every later change goes into MIGRATIONS instead.

BASELINE_VERSION = 1

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS accounts (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE COLLATE NOCASE,
    type TEXT NOT NULL,
    currency TEXT NOT NULL,
    institution TEXT NOT NULL DEFAULT '',
    track_cash INTEGER NOT NULL DEFAULT 0,
    archived INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS transactions (
    id INTEGER PRIMARY KEY,
    account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    date TEXT NOT NULL,
    type TEXT NOT NULL,
    symbol TEXT NOT NULL DEFAULT '',
    quantity REAL NOT NULL DEFAULT 0,
    price REAL NOT NULL DEFAULT 0,
    amount REAL NOT NULL DEFAULT 0,
    fees REAL NOT NULL DEFAULT 0,
    currency TEXT NOT NULL DEFAULT '',
    note TEXT NOT NULL DEFAULT '',
    ratio REAL NOT NULL DEFAULT 0,
    target_account_id INTEGER REFERENCES accounts(id) ON DELETE SET NULL
);
CREATE INDEX IF NOT EXISTS idx_txn_account ON transactions(account_id, date);
CREATE INDEX IF NOT EXISTS idx_txn_symbol ON transactions(symbol);
CREATE TABLE IF NOT EXISTS assets (
    symbol TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    name TEXT NOT NULL DEFAULT '',
    asset_class TEXT,
    currency TEXT NOT NULL DEFAULT '',
    rate REAL NOT NULL DEFAULT 0,
    compounding TEXT NOT NULL DEFAULT 'annual',
    start_date TEXT NOT NULL DEFAULT '',
    maturity_date TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS watchlist (symbol TEXT PRIMARY KEY, position INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS alerts (
    id INTEGER PRIMARY KEY,
    symbol TEXT NOT NULL,
    condition TEXT NOT NULL,
    threshold REAL NOT NULL,
    note TEXT NOT NULL DEFAULT '',
    active INTEGER NOT NULL DEFAULT 1,
    triggered_at TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS snapshots (
    date TEXT PRIMARY KEY,
    net_worth REAL NOT NULL,
    book REAL NOT NULL,
    contributions REAL NOT NULL,
    currency TEXT NOT NULL,
    detail TEXT NOT NULL DEFAULT '{}'
);
CREATE TABLE IF NOT EXISTS room (account_type TEXT PRIMARY KEY, as_of_year INTEGER NOT NULL, amount REAL NOT NULL);
CREATE TABLE IF NOT EXISTS targets (bucket TEXT PRIMARY KEY, weight REAL NOT NULL);
CREATE TABLE IF NOT EXISTS quote_cache (symbol TEXT PRIMARY KEY, data TEXT NOT NULL, fetched_at REAL NOT NULL);
"""

# A migration is either a SQL script or a Python function that receives the
# open connection (for data rewrites that plain SQL can't express).
Migration = str | Callable[[sqlite3.Connection], None]

# Upgrade steps keyed by the version they migrate the database *to*. To change
# the schema: add the next integer here (e.g. 2: "ALTER TABLE ... ADD COLUMN
# ..."), never edit a step that has already shipped, and never edit SCHEMA to
# alter an existing table: databases created before your change won't see it.
# Keep the keys contiguous (2, 3, 4, ...) so every database walks the same path.
MIGRATIONS: dict[int, Migration] = {
    # Every automation cycle's report, so an overnight failure isn't lost to the next success (#180).
    2: """
CREATE TABLE IF NOT EXISTS automation_runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ran_at TEXT NOT NULL,
    failed INTEGER NOT NULL,
    report TEXT NOT NULL
);
""",
    # 3: per-asset T1135 setting. NULL decides by listing, 1 counts as foreign property, 0 doesn't.
    3: "ALTER TABLE assets ADD COLUMN foreign_property INTEGER",
    # Older versions cannot read ACB_INCREASE transactions, even though the tables are unchanged.
    4: "SELECT 1;",
    # 5: symbols linked as identical property share one ACB pool, named by `pool` (#238).
    5: """
CREATE TABLE IF NOT EXISTS identical_property (
    symbol TEXT PRIMARY KEY,
    pool TEXT NOT NULL
);
""",
    # 6: the FX rate the broker charged on an entry (CAD per unit of its currency), NULL when none (#241).
    6: "ALTER TABLE transactions ADD COLUMN fx_rate REAL",
}

# Where automatic backups go and how many to keep (see Store.backup).
BACKUP_DIRNAME = "backups"
AUTO_BACKUP_KEEP = 14  # automatic backups kept per reason (daily, import, ...)
AUTO_BACKUP_MAX_AGE_HOURS = 24.0  # take a fresh daily backup when the newest is older than this
AUTOMATION_LAST_FAILURE_KEY = "automation_last_failure"
AUTOMATION_RUNS_KEEP = 50  # automation cycle reports kept in `automation_runs` (see Store.record_automation_run)
_BACKUP_STAMP = re.compile("([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})([0-9]{2})")

# `logging`, `shutil` and `tempfile` are imported where they're used: only a restore, a backup check or a
# problem with a backup needs them, and they take longer to load than the ledger takes to open.


def _warn(message: str, *args: object) -> None:
    import logging

    logging.getLogger(__name__).warning(message, *args)


def _copyfile(source: Path, dest: Path) -> None:
    import shutil

    shutil.copyfile(source, dest)


@contextmanager
def _scratch(purpose: str) -> Iterator[str]:
    from tempfile import TemporaryDirectory

    with TemporaryDirectory(prefix=f"marketpulse-{purpose}-") as folder:
        yield folder


class SchemaError(RuntimeError):
    """The database can't be opened safely by this version of MarketPulse."""


BUSY_TIMEOUT = 10.0  # seconds a write waits for another process to finish writing
BUSY_PAUSE = 60.0  # how long `Store.optional` writes stop waiting after one has waited in vain


class LedgerOpenError(OSError):
    """The ledger can't be opened now: the file is damaged, busy or can't be written. Left as it is."""


class BackupError(OSError):
    """The ledger is damaged, so a copy of it isn't a backup."""


class RestoreError(RuntimeError):
    """A backup can't be restored. The ledger is left exactly as it was."""


# `meta` key that changes on every restore. Work that read the ledger before a restore must not
# write what it derived from it into the restored one (see Store.restored_since).
RESTORE_ID_KEY = "restore_id"
LEGACY_JSON_MIGRATED_KEY = "legacy_json_migrated"

# Tables every MarketPulse database has had since the baseline; a file without them isn't one.
_CORE_TABLES = frozenset({"meta", "accounts", "transactions"})


def latest_version(migrations: dict[int, Migration] | None = None) -> int:
    """The schema version this build of MarketPulse writes."""
    migrations = MIGRATIONS if migrations is None else migrations
    return max(migrations, default=BASELINE_VERSION)


def _statements(script: str) -> Iterator[str]:
    statement = ""
    for part in script.split(";"):
        statement += part + ";"
        if sqlite3.complete_statement(statement):
            yield statement
            statement = ""


def _apply_migration(conn: sqlite3.Connection, version: int, step: Migration) -> None:
    """Run one migration step and stamp the new version, atomically.

    Both the step and the `PRAGMA user_version` bump happen inside a single
    explicit transaction; if anything raises, it is rolled back and the
    database stays exactly as it was. (SQLite supports transactional DDL, so
    this covers CREATE/ALTER/DROP too. The one exception is PRAGMA
    foreign_keys, which is a no-op inside a transaction: don't toggle it in a
    migration.)

    The version is read again once the transaction holds the write lock, and a
    step another process has run since is skipped: running it twice fails, and
    stamping its version would undo the later steps' and fail every open after.
    """
    try:
        conn.execute("BEGIN IMMEDIATE")
        if conn.execute("PRAGMA user_version").fetchone()[0] < version:
            if isinstance(step, str):
                # Not executescript(), which would COMMIT this transaction first.
                for statement in _statements(step):
                    conn.execute(statement)
            else:
                step(conn)
            conn.execute(f"PRAGMA user_version = {int(version)}")
        conn.execute("COMMIT")
    except Exception:
        if conn.in_transaction:
            conn.rollback()
        raise


def _error_code(error: BaseException) -> int:
    """SQLite's primary result code for `error`, or 0."""
    return (getattr(error, "sqlite_errorcode", None) or 0) & 0xFF


def _is_damage(error: BaseException) -> bool:
    return _error_code(error) in (sqlite3.SQLITE_CORRUPT, sqlite3.SQLITE_NOTADB)


def _recovery(path: Path) -> str:
    """How to get a damaged ledger back. SQLite can't empty a damaged table, so not by restoring over it."""
    return (
        "To recover, quit the MarketPulse app and any other MarketPulse window, "
        f"move {path} (and any {path.name}-wal beside it) to another folder, then run "
        "`marketpulse backup restore --latest`."
    )


def open_error(path: Path, error: sqlite3.Error) -> LedgerOpenError | None:
    """What stopped the ledger from opening and what to do about it, when that's the file rather than a bug."""
    code = _error_code(error)
    if _is_damage(error):
        return LedgerOpenError(f"The ledger is damaged and can't be opened ({error}). {_recovery(path)}")
    if code in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
        return LedgerOpenError(f"{path} is busy in another MarketPulse window ({error}). Try again in a moment.")
    if code in (sqlite3.SQLITE_READONLY, sqlite3.SQLITE_CANTOPEN, sqlite3.SQLITE_FULL, sqlite3.SQLITE_IOERR):
        return LedgerOpenError(
            f"{path} can't be written ({error}). Check the folder's permissions and that the disk isn't full."
        )
    return None


def _integrity_problem(conn: sqlite3.Connection) -> str | None:
    try:
        problems = [row[0] for row in conn.execute("PRAGMA integrity_check")]
        if problems != ["ok"]:
            return "; ".join(problems[:3])
        # integrity_check skips foreign keys. A missing account would make the restore fail at commit.
        if conn.execute("PRAGMA foreign_key_check").fetchone() is not None:
            return "a transaction refers to a missing account (FOREIGN KEY constraint failed)"
    except sqlite3.DatabaseError as e:
        return str(e)
    return None


def _stage_restore(source: Path, staged: Path) -> None:
    """Check that `source` is a MarketPulse database this build can open, and copy it to `staged`.

    The source is opened read-only, so checking a backup can't change it.
    """
    name = source.name
    try:
        conn = sqlite3.connect(f"{source.resolve().as_uri()}?mode=ro", uri=True)
    except sqlite3.Error as e:
        raise RestoreError(f"{name} can't be opened: {e}") from e
    try:
        try:
            tables = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
            version = int(conn.execute("PRAGMA user_version").fetchone()[0])
        except sqlite3.DatabaseError as e:
            raise RestoreError(f"{name} isn't a readable database: {e}") from e
        if not _CORE_TABLES <= tables:
            raise RestoreError(f"{name} isn't a MarketPulse database.")
        if version > latest_version():
            raise RestoreError(
                f"{name} uses schema version {version}, but this MarketPulse only understands up to "
                f"{latest_version()}. Upgrade MarketPulse to restore it."
            )
        if problem := _integrity_problem(conn):
            raise RestoreError(f"{name} is damaged and can't be restored: {problem}")
        copy = sqlite3.connect(staged)
        try:
            conn.backup(copy)
        finally:
            copy.close()
    finally:
        conn.close()


def list_backups(directory: Path) -> list[Path]:
    """List backup files newest first without opening the live database."""
    if not directory.is_dir():
        return []

    groups: dict[tuple[str, str], list[tuple[int, Path]]] = {}
    for path in directory.glob("marketpulse-*.db"):
        reason = path.stem[28:]
        prefix, _, suffix = reason.rpartition("-")
        counter = 1
        if prefix and suffix.isdecimal():
            reason, counter = prefix, int(suffix)
        groups.setdefault((path.name[12:27], reason), []).append((counter, path))

    ranked = []
    for (stamp, reason), files in groups.items():
        newer_mtime = None
        for counter, path in sorted(files, reverse=True):
            try:
                modified = path.stat().st_mtime_ns
            except OSError:
                modified = 0
            # A touched older copy cannot be newer than its successor in this collision series.
            newer_mtime = modified if newer_mtime is None else min(modified, newer_mtime)
            ranked.append((stamp, newer_mtime, reason, counter, path))
    return [item[-1] for item in sorted(ranked, reverse=True)]


def backup_verification_error(source: Path) -> str | None:
    """Run the restore preflight on a temporary copy and report any failure.

    The preflight reads a copy of the file too: SQLite leaves -wal and -shm files beside a
    WAL-mode database it opened, even read-only, and checking a backup must leave its folder
    as it was. A -wal or rollback -journal file the source already has is copied with it, so
    it's read the same: without its hot journal, a half-written file could pass as whole.
    """
    try:
        source = source.resolve()  # a link's -wal file is beside its target
        with _scratch("verify") as scratch:
            original = Path(scratch) / "original"
            original.mkdir()
            copy = original / source.name  # keeps the name the preflight's messages use
            _copyfile(source, copy)
            for suffix in ("-wal", "-journal"):
                companion = source.with_name(source.name + suffix)
                if companion.is_file():
                    _copyfile(companion, copy.with_name(copy.name + suffix))
            _stage_restore(copy, Path(scratch) / "checked.db")
    except (RestoreError, OSError, RuntimeError, sqlite3.Error) as problem:
        return str(problem)
    return None


def managed_backup_error(source: Path, ledger: Path) -> str | None:
    """`backup_verification_error` for a file in `ledger`'s backups folder, which may be a link:
    its target is checked, and one pointing at the live ledger is refused. Read-only."""
    try:
        target = source.resolve(strict=True)
    except (OSError, RuntimeError) as problem:
        return str(problem)
    is_live = False
    with suppress(OSError):
        is_live = target.samefile(ledger)
    return "Backup points to the live ledger." if is_live else backup_verification_error(target)


@dataclass(frozen=True)
class LedgerSummary:
    accounts: int
    transactions: int
    latest_date: str | None


@dataclass(frozen=True)
class RestorePreview:
    current: LedgerSummary
    backup: LedgerSummary
    fingerprint: str


def _restore_fingerprint(path: Path, live_revision: str) -> str:
    with path.open("rb") as database:
        digest = file_digest(database, "sha256")
    digest.update(live_revision.encode())
    return digest.hexdigest()


@contextmanager
def _prepared_restore(current: Path, source: Path) -> Iterator[Path]:
    if not source.is_file():
        raise RestoreError(f"{source} doesn't exist or isn't a file.")
    if source.resolve() == current.resolve():
        raise RestoreError(f"{source} is the ledger itself.")
    with _scratch("restore") as scratch:
        staged = Path(scratch) / "marketpulse.db"
        try:
            _stage_restore(source, staged)
        except (OSError, sqlite3.Error) as e:
            raise RestoreError(f"{source.name} couldn't be prepared for restore: {e}") from e
        yield staged


def _ledger_summary(conn: sqlite3.Connection) -> LedgerSummary:
    row = conn.execute("SELECT (SELECT COUNT(*) FROM accounts), COUNT(*), MAX(date) FROM transactions").fetchone()
    return LedgerSummary(*row)


def _has_table(conn: sqlite3.Connection, table: str) -> bool:
    return (
        conn.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (table,)).fetchone() is not None
    )


def _restore_revision(conn: sqlite3.Connection | None) -> str:
    """Hash the saved portfolio and alert state, ignoring caches and routine run logs."""
    digest = sha256()
    if conn is None:
        return digest.hexdigest()
    for table, query in (
        ("meta", "SELECT value FROM meta WHERE key = ?"),
        ("accounts", "SELECT * FROM accounts ORDER BY id"),
        ("transactions", "SELECT * FROM transactions ORDER BY id"),
        ("assets", "SELECT * FROM assets ORDER BY symbol"),
        ("watchlist", "SELECT * FROM watchlist ORDER BY symbol"),
        ("alerts", "SELECT * FROM alerts ORDER BY id"),
        ("snapshots", "SELECT * FROM snapshots ORDER BY date"),
        ("room", "SELECT * FROM room ORDER BY account_type"),
        ("targets", "SELECT * FROM targets ORDER BY bucket"),
        ("identical_property", "SELECT * FROM identical_property ORDER BY symbol"),
    ):
        if table == "identical_property" and not _has_table(conn, table):
            continue  # a ledger not yet migrated to schema 5 has no links, as an empty table does
        rows = conn.execute(query, (RESTORE_ID_KEY,) if table == "meta" else ())
        columns = [column[0] for column in rows.description]
        for row in rows:
            # Adding an unset nullable column (such as assets.foreign_property) during
            # startup migration leaves the user's data unchanged.
            values = {column: value for column, value in zip(columns, row, strict=True) if value is not None}
            digest.update(json.dumps([table, values], sort_keys=True).encode())
            digest.update(b"\n")
    return digest.hexdigest()


def _preview_copy(source: Path, directory: Path) -> Path:
    """Keep SQLite sidecars in scratch, including when it recovers a WAL."""
    source = source.resolve(strict=True)
    directory.mkdir()
    files = [source, Path(f"{source}-wal"), Path(f"{source}-journal")]

    def revisions() -> dict[Path, tuple[int, int, int, int]]:
        result = {}
        for path in files:
            try:
                st = path.stat()
            except FileNotFoundError:
                continue
            if not stat.S_ISREG(st.st_mode):
                raise RestoreError(f"{path} is not a regular file.")
            result[path] = (st.st_dev, st.st_ino, st.st_size, st.st_ctime_ns)
        return result

    # Copy a stable set of files. A concurrent write/checkpoint invalidates the copy.
    for attempt in range(3):
        snapshot = directory / str(attempt)
        snapshot.mkdir()
        before = revisions()
        try:
            for path in before:
                _copyfile(path, snapshot / path.name)
        except FileNotFoundError:
            continue  # SQLite can remove a sidecar after a checkpoint.
        if source in before and before == revisions():
            return snapshot / source.name
    raise RestoreError(f"Couldn't get a consistent copy of {source.name}. Please try again.")


def _check_restore_ready(conn: sqlite3.Connection | None, directory: Path) -> None:
    # Finish startup migrations before confirming so a restore never has to run them.
    if conn is not None:
        if conn.execute("PRAGMA user_version").fetchone()[0] != latest_version():
            raise RestoreError("Open the ledger with this version of MarketPulse, then preview again.")
        if conn.execute("SELECT 1 FROM meta WHERE key = ?", (LEGACY_JSON_MIGRATED_KEY,)).fetchone():
            return
    if next(_legacy_portfolios(directory), None) is not None:
        raise RestoreError("Open MarketPulse to import the legacy portfolio, then preview again.")


def _current_restore_state(current: Path, scratch: Path, *, confirming: bool = False) -> tuple[LedgerSummary, str]:
    if not current.exists():
        if confirming:
            _check_restore_ready(None, current.parent)
        return LedgerSummary(0, 0, None), _restore_revision(None)
    copy = _preview_copy(current, scratch / "current")
    with closing(sqlite3.connect(f"{copy.as_uri()}?mode=ro", uri=True)) as conn:
        if confirming:
            _check_restore_ready(conn, current.parent)
        return _ledger_summary(conn), _restore_revision(conn)


def _check_restore_preview(current: Path, staged: Path, fingerprint: str) -> str:
    try:
        with _scratch("preview") as scratch:
            _, live_revision = _current_restore_state(current, Path(scratch), confirming=True)
        if _restore_fingerprint(staged, live_revision) != fingerprint:
            raise RestoreError("The backup or ledger changed since the preview. Preview again before restoring.")
        return live_revision
    except (OSError, sqlite3.Error) as error:
        raise RestoreError(str(error)) from error


def preview_restore(current: Path, source: Path, *, require_ready: bool = False) -> RestorePreview:
    """Read both summaries without running startup maintenance on the live database."""
    try:
        if current.exists() and source.is_file() and current.samefile(source):
            raise RestoreError(f"{source} is the ledger itself.")
        with _scratch("preview") as scratch:
            staged = Path(scratch) / "checked.db"
            _stage_restore(_preview_copy(source, Path(scratch) / "backup"), staged)
            before, live_revision = _current_restore_state(current, Path(scratch), confirming=require_ready)
            with closing(sqlite3.connect(f"{staged.as_uri()}?mode=ro", uri=True)) as conn:
                saved = _ledger_summary(conn)
            return RestorePreview(before, saved, _restore_fingerprint(staged, live_revision))
    except (OSError, sqlite3.Error) as error:
        raise RestoreError(str(error)) from error


_TXN_COLS = (
    "account_id, date, type, symbol, quantity, price, amount, fees, currency, note, ratio, target_account_id, fx_rate"
)
_SNAPSHOT_UPSERT = (
    "INSERT INTO snapshots(date, net_worth, book, contributions, currency, detail) VALUES (?,?,?,?,?,?)"
    " ON CONFLICT(date) DO UPDATE SET net_worth=excluded.net_worth, book=excluded.book,"
    " contributions=excluded.contributions, currency=excluded.currency, detail=excluded.detail"
)


def _saved_json(text: str) -> Any:
    """A saved JSON value, or None when it's damaged: the row it belongs to is still worth showing."""
    try:
        return json.loads(text)
    except ValueError:
        return None


def _json_object(text: str) -> dict:
    """A saved JSON object, or an empty one when it's damaged or something else."""
    saved = _saved_json(text)
    return saved if isinstance(saved, dict) else {}


_QUOTE_FIELDS = frozenset(f.name for f in fields(Quote))


def _saved_quote(data: str) -> Quote | None:
    """A `quote_cache` row marked stale, or None for one without a usable price: damaged, or saved
    by an older version that didn't check. Fields a newer version added are ignored, and a fetch time
    that can't be read is unknown (0)."""
    saved = {k: v for k, v in _json_object(data).items() if k in _QUOTE_FIELDS}
    price = positive(saved.get("price"))
    if price is None or not saved.get("symbol"):
        return None
    for key in ("symbol", "name", "currency", "exchange", "instrument_type", "market_state", "source"):
        if not isinstance(saved.get(key, ""), str):
            return None
    for key in ("day_high", "day_low", "volume", "week52_high", "week52_low"):
        if isinstance(saved.get(key), str) or finite(saved.get(key)) is None:
            saved[key] = None
    intraday = saved.get("intraday")
    return Quote(
        **{
            **saved,
            "price": price,
            "prev_close": positive(saved.get("prev_close")) or price,
            "fetched_at": epoch_seconds(saved.get("fetched_at")) or 0.0,
            "market_time": epoch_seconds(saved.get("market_time")),
            "intraday": [n for v in intraday if (n := finite(v)) is not None] if isinstance(intraday, list) else [],
            "stale": True,
        }
    )


@dataclass
class AutomationRun:
    """One recorded automation cycle. `report` is what `automation run --json` printed for it."""

    id: int
    ran_at: str
    failed: bool
    report: dict


@dataclass
class Snapshot:
    date: str
    net_worth: float
    book: float
    contributions: float
    currency: str
    detail: dict


def _tighten_file(path: Path) -> None:
    """Sidecars and pruned backups can disappear while another client opens."""
    try:
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise OSError(f"Expected a regular file with one link at {path}")
        if stat.S_IMODE(info.st_mode) != 0o600:
            path.chmod(0o600)
    except FileNotFoundError:
        pass


def _tighten_database(path: Path) -> None:
    for suffix in ("", "-wal", "-shm", "-journal"):
        _tighten_file(Path(f"{path}{suffix}"))


TXN_COLUMNS = ", ".join(f.name for f in fields(Transaction))  # in the model's own order
_TXN_TYPES = {t.value: t for t in TxnType}


def transactions_from(rows: list[tuple]) -> list[Transaction]:
    """`Store.transaction_rows` as transactions. A long ledger is read on every refresh, so this skips
    the constructor and repeats its normalizing: the type, and capitals for the symbol and currency."""
    new, types = object.__new__, _TXN_TYPES
    out = []
    for account, kind, day, symbol, quantity, price, amount, fees, currency, note, ratio, target, id_, fx in rows:
        t = new(Transaction)
        t.account_id = account
        t.type = types[kind] if kind in types else TxnType(kind)  # an unknown type raises as ever
        t.date = day
        t.symbol = symbol.upper()
        t.quantity = quantity
        t.price = price
        t.amount = amount
        t.fees = fees
        t.currency = currency.upper()
        t.note = note
        t.ratio = ratio
        t.target_account_id = target
        t.id = id_
        t.fx_rate = fx
        out.append(t)
    return out


class Store:
    """Thread-safe SQLite store. One connection guarded by a lock; WAL lets the
    menu bar's CLI calls read while the TUI writes."""

    def __init__(self, path: Path | str | None = None):
        self.path = Path(path) if path else data_dir() / "marketpulse.db"
        # Remember whether there was a real database here before we connect
        # (connecting creates an empty file). A brand-new database has nothing
        # worth backing up before it is migrated.
        existed = self.path.exists() and self.path.stat().st_size > 0
        if str(self.path) != ":memory:":
            if not self.path.exists():
                try:
                    self.path.touch(mode=0o600, exist_ok=False)
                except FileExistsError:
                    pass  # Another client created it first.
            _tighten_database(self.path)
            if path is None:
                self._tighten_existing_backups()
        self._lock = threading.RLock()
        self._in_transaction = False
        self._changes_at_begin = 0
        self._busy_until = 0.0  # see `optional`
        try:
            self._conn = sqlite3.connect(self.path, check_same_thread=False, timeout=BUSY_TIMEOUT)
            try:
                self._conn.row_factory = sqlite3.Row
                with self._lock:
                    self._conn.execute("PRAGMA foreign_keys = ON")
                    self._conn.execute("PRAGMA journal_mode = WAL")
                    self._conn.executescript(SCHEMA)
                    self._migrate(backup_first=existed)
            except BaseException:
                self._conn.close()
                raise
        except sqlite3.Error as e:
            if problem := open_error(self.path, e):
                raise problem from e
            raise

    @classmethod
    def open_default(cls, *, backup: bool = True) -> Store:
        """Open ~/.marketpulse/marketpulse.db the way the app does: import any
        legacy JSON portfolios, then take the daily safety backup if one is due.
        `backup=False` leaves the backup to the next opener, for a quick read."""
        store = cls()
        try:
            migrate_legacy_json(store, store.path.parent)
        except BaseException:
            store.close()
            raise
        if not backup:
            return store
        try:
            with store.automation_lock(wait=False) as acquired:
                if acquired:
                    store.auto_backup()
        except (OSError, sqlite3.Error):
            # A failed backup (full disk, read-only dir) must never stop the
            # app from opening; `marketpulse doctor` reports the backup age.
            pass
        return store

    @contextmanager
    def automation_lock(self, *, wait: bool = True) -> Iterator[bool]:
        """Serialize automation and startup backups without holding a SQLite write lock."""
        if os.name != "posix" or str(self.path) == ":memory:":
            yield True
            return

        import fcntl

        # Keep the file in place so every opener locks the same inode, even after a process exits.
        path = self.path.with_name(f".{self.path.name}.automation.lock")
        fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                raise OSError(f"Expected a regular automation lock file at {path}")
            try:
                fcntl.flock(fd, fcntl.LOCK_EX if wait else fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                if wait:
                    raise
                yield False
            else:
                yield True
        finally:
            os.close(fd)

    # ── schema version & migrations ───────────────────────────────────────────

    @property
    def schema_version(self) -> int:
        with self._lock:
            return int(self._conn.execute("PRAGMA user_version").fetchone()[0])

    def _migrate(self, *, backup_first: bool) -> None:
        """Bring the database up to `latest_version()`, one step at a time.

        Version 0 is what SQLite reports for a file that has never been
        stamped: either a database we just created or one written by
        MarketPulse 2.0 before versioning existed. Both hold exactly the
        baseline tables (SCHEMA just ran), so they are stamped as version 1.
        """
        current = self.schema_version
        if current == 0:
            _apply_migration(self._conn, BASELINE_VERSION, "SELECT 1;")
            current = BASELINE_VERSION
        target = latest_version()
        if current > target:
            # Opening a newer file with an older app could silently drop data
            # the new columns carry, so refuse instead.
            raise SchemaError(
                f"{self.path} uses schema version {current}, but this MarketPulse only understands up to "
                f"{target}. Upgrade MarketPulse to open it."
            )
        pending = [v for v in sorted(MIGRATIONS) if current < v <= target]
        if pending and backup_first:
            # Snapshot the pre-upgrade file so a bad migration is always recoverable.
            self.backup(reason=f"pre-v{target}")
        for version in pending:
            _apply_migration(self._conn, version, MIGRATIONS[version])
        # Mirror the version into `meta` for humans poking at the file with the sqlite3 shell. Only
        # when it changed: a write here would make every open wait for whoever is writing.
        stamped = str(self.schema_version)
        if self.get_meta("schema_version") != stamped:
            self.set_meta("schema_version", stamped)

    # ── backups ───────────────────────────────────────────────────────────────
    #
    # Backups are full copies of the database made with SQLite's online backup
    # API, which produces a consistent snapshot even while the TUI or menu bar
    # has the file open (a plain file copy could catch a half-written page or
    # miss data still sitting in the -wal file).
    #
    # Files are named  marketpulse-YYYYMMDD-HHMMSS-<reason>.db  so they sort by
    # time and say why they exist. Reasons:
    #   manual      `marketpulse backup` — never deleted automatically
    #   pre-vN      taken before a schema upgrade — never deleted automatically
    #   daily       taken on startup when the newest backup is >24h old
    #   import      taken right before a CSV import writes to the ledger
    #   pre-restore taken right before `restore` replaces the ledger — never deleted automatically
    # Automatic reasons (daily, import) are pruned to the newest
    # AUTO_BACKUP_KEEP each; the others are yours to manage. SQLite copies a
    # damaged page as it is, so each automatic copy is checked first: one that
    # fails is refused and nothing is pruned, or the last good backups would go.

    _AUTO_REASONS = ("daily", "import")

    @property
    def backup_dir(self) -> Path:
        return self.path.parent / BACKUP_DIRNAME

    def _tighten_existing_backups(self) -> None:
        try:
            if not self.backup_dir.exists():
                return
            self._secure_backup_dir()
            for path in self.backup_dir.iterdir():
                if path.name.startswith("marketpulse-") and path.name.endswith(
                    (".db", ".db-wal", ".db-shm", ".db-journal")
                ):
                    try:
                        _tighten_file(path)
                    except OSError as e:
                        _warn("Could not secure backup %s: %s", path, e)
        except OSError as e:
            _warn("Could not secure backup directory %s: %s", self.backup_dir, e)

    def _secure_backup_dir(self) -> None:
        directory = self.backup_dir
        directory.mkdir(mode=0o700, exist_ok=True)
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode):
            raise OSError(f"Expected a backup directory at {directory}")
        if stat.S_IMODE(info.st_mode) != 0o700:
            directory.chmod(0o700)

    def backup(self, reason: str = "manual", dest: Path | str | None = None) -> Path:
        """Write a consistent copy of the database and return its path.

        With `dest`, the copy goes exactly there (and is never pruned);
        otherwise it goes into the backups directory under a timestamped name.
        """
        existed = False
        if dest is None:
            self._secure_backup_dir()
            stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
            target = self.backup_dir / f"marketpulse-{stamp}-{reason}.db"
            # Two backups in the same second (e.g. import right after startup):
            # add a counter rather than overwrite the first one.
            n = 2
            while True:
                try:
                    target.touch(mode=0o600, exist_ok=False)
                    break
                except FileExistsError:
                    target = self.backup_dir / f"marketpulse-{stamp}-{reason}-{n}.db"
                    n += 1
            copy_path = target
        else:
            target = Path(dest).expanduser()
            target.parent.mkdir(parents=True, exist_ok=True)
            # SQLite follows destination symlinks. Reserve the same file with
            # private permissions before SQLite opens it, even for a new referent.
            copy_path = target.resolve()
            try:
                copy_path.touch(mode=0o600, exist_ok=False)
            except FileExistsError:
                existed = True
        try:
            if not existed:
                _tighten_file(copy_path)
            copy = sqlite3.connect(copy_path)
            try:
                with self._lock:
                    if self._in_transaction:
                        # The backup API can't read through a connection with its own transaction
                        # open (it waits forever); a second connection reads the committed state
                        # alongside it (WAL). That's only the right state, and only safe from a
                        # lock wait, before this transaction has written anything.
                        if self._conn.total_changes != self._changes_at_begin:
                            raise RuntimeError("Back up before writing inside a transaction.")
                        source = sqlite3.connect(self.path)
                        try:
                            source.backup(copy)
                        finally:
                            source.close()
                    else:
                        self._conn.backup(copy)
                automatic = dest is None and reason in self._AUTO_REASONS
                if automatic and (problem := _integrity_problem(copy)):
                    raise BackupError(
                        f"The ledger is damaged, so it wasn't backed up ({problem}). Earlier backups were kept. "
                        f"{_recovery(self.path)}"
                    )
            finally:
                copy.close()
        except BaseException:
            # A partial copy (full disk, say) would be listed, and offered for restore, as a good backup.
            if not existed:
                copy_path.unlink(missing_ok=True)
            raise
        if automatic:
            self.prune_backups(reason, taken=target)
        return target

    def backups(self) -> list[Path]:
        """Backups in the backups directory, newest first."""
        return list_backups(self.backup_dir)

    @staticmethod
    def backup_reason(path: Path) -> str:
        """'daily' from marketpulse-20260101-120000-daily.db (or ...-daily-2.db)."""
        reason = path.stem[28:]
        head, _, tail = reason.rpartition("-")
        return head if tail.isdigit() and head else reason

    def prune_backups(self, reason: str, keep: int = AUTO_BACKUP_KEEP, *, taken: Path | None = None) -> list[Path]:
        """Delete all but the newest `keep` backups taken for `reason`; returns what was removed.
        `taken`, the one just written, is always among those kept, even if a clock that was
        ahead has left others with later names. One that can't be deleted is left."""
        same = [p for p in self.backups() if self.backup_reason(p) == reason]
        if taken in same:
            same.remove(taken)
            same.insert(0, taken)
        removed = []
        for p in same[keep:]:
            try:
                p.unlink(missing_ok=True)
            except OSError as e:
                _warn("Could not delete old backup %s: %s", p, e)
            else:
                removed.append(p)
        return removed

    def auto_backup(self, max_age_hours: float = AUTO_BACKUP_MAX_AGE_HOURS) -> Path | None:
        """Take the daily backup if the newest backup of any kind is older than
        `max_age_hours`. Skipped for an empty ledger (nothing to lose yet). A backup dated
        in the future was taken with a wrong clock, so it doesn't count as a recent one."""
        if not self._query("SELECT 1 FROM transactions LIMIT 1"):
            return None
        for newest in self.backups():
            taken = self.backup_time(newest)
            age = (datetime.now() - taken).total_seconds() if taken else -1
            if age < 0:
                continue
            if age < max_age_hours * 3600:
                return None
            break
        return self.backup(reason="daily")

    @staticmethod
    def backup_time(path: Path) -> datetime | None:
        """When a backup in the backups directory was taken, from its name."""
        # Not `strptime`, whose first call loads the locale and the calendar: every refresh dates the backups.
        stamp = _BACKUP_STAMP.fullmatch(path.name[12:27])
        if stamp is None:
            return None
        year, month, day, hour, minute, second = map(int, stamp.groups())
        try:
            return datetime(year, month, day, hour, minute, second)
        except ValueError:
            return None

    def restore(self, source: Path | str) -> Path:
        """Replace the ledger with the database at `source`; returns the pre-restore backup.

        The file must be an intact MarketPulse database this build can read: it passes
        SQLite's integrity and foreign key checks, has the core tables, and its schema version is not newer
        than `latest_version()`. It is copied to a scratch directory and upgraded there, so
        the backup itself is never modified and a failed upgrade never reaches the ledger.

        The swap is one write transaction on the ledger. It takes the write lock first, so
        no other process (the TUI, the menu bar) can write between the `pre-restore` backup
        and the swap, and readers see either the old ledger or the restored one. Each table
        is emptied and refilled from the checked copy using this ledger's own columns, so a
        copy missing a column, or breaking a constraint or foreign key, fails and rolls back.
        Any failure raises RestoreError and leaves the ledger as it was.
        """
        source = Path(source).expanduser()
        with _prepared_restore(self.path, source) as staged:
            return self._restore_staged(source, staged)

    @classmethod
    def restore_previewed(cls, source: Path, fingerprint: str) -> tuple[Path, LedgerSummary]:
        """Check both inputs before opening the ledger, then check the ledger again under the write lock."""
        current = data_dir(create=False) / "marketpulse.db"
        with _prepared_restore(current, source) as staged:
            live_revision = _check_restore_preview(current, staged, fingerprint)
            with closing(cls()) as store:
                safety = store._restore_staged(source, staged, live_revision)
                return safety, _ledger_summary(store._conn)

    def _restore_staged(self, source: Path, staged: Path, live_revision: str | None = None) -> Path:
        try:
            Store(staged).close()  # brings the copy up to this build's schema
        except (SchemaError, LedgerOpenError, sqlite3.Error) as e:
            raise RestoreError(f"{source.name} couldn't be upgraded for this version of MarketPulse: {e}") from e
        with self._lock:
            if self._in_transaction:
                raise RuntimeError("Restore can't run inside a transaction.")
            # ATTACH isn't allowed inside a transaction, so it comes first.
            self._conn.execute("ATTACH DATABASE ? AS restored", (str(staged),))
            safety: Path | None = None
            step = "lock"
            try:
                with self.transaction():
                    if live_revision is not None and _restore_revision(self._conn) != live_revision:
                        raise RestoreError("The ledger changed since the preview. Preview again before restoring.")
                    step = "safety"
                    safety = self.backup(reason="pre-restore")
                    step = "swap"
                    self._replace_from("restored")
                    self.set_meta(RESTORE_ID_KEY, uuid4().hex)
            except (OSError, sqlite3.Error) as e:
                # Rolled back: the safety copy is of a ledger that didn't change.
                if safety is not None:
                    safety.unlink(missing_ok=True)
                if _is_damage(e):  # the ledger: the copy passed its own check
                    raise RestoreError(
                        f"The ledger is damaged, so {source.name} can't replace it in place ({e}). "
                        f"{_recovery(self.path)}"
                    ) from e
                raise RestoreError(
                    {
                        "lock": f"The ledger is busy in another MarketPulse window, so {source.name} "
                        f"wasn't restored: {e}",
                        "safety": f"Couldn't back up the current ledger first, so {source.name} wasn't restored: {e}",
                        "swap": f"{source.name} doesn't match this ledger's tables: {e}",
                    }[step]
                ) from e
            finally:
                self._conn.execute("DETACH DATABASE restored")
        assert safety is not None
        return safety

    @property
    def data_version(self) -> int:
        """Changes when another process (or connection) commits a write, but not with this store's own:
        SQLite's way to ask whether something read earlier is still current. Read it first."""
        return int(self._query("PRAGMA data_version")[0][0])

    @property
    def restore_id(self) -> str:
        """Read before deriving something from the ledger; pass to `restored_since` before writing it.
        Empty for a ledger that has never been restored."""
        return self.get_meta(RESTORE_ID_KEY) or ""

    def restored_since(self, restore_id: str) -> bool:
        """Whether a restore replaced the ledger after `restore_id` was read. Check it inside
        `transaction()`, which keeps a restore from starting before the write commits."""
        return self.restore_id != restore_id

    def _replace_from(self, schema: str) -> None:
        """Inside a transaction, replace every table's rows with those of the attached `schema`."""
        tables = [
            r[0]
            for r in self._conn.execute("SELECT name FROM main.sqlite_master WHERE type = 'table'")
            if not r[0].startswith("sqlite_")
        ]
        # Rows are deleted and reinserted in any order; references are checked at commit.
        self._conn.execute("PRAGMA defer_foreign_keys = ON")
        # Every table is emptied before any is refilled, so ON DELETE CASCADE can't remove restored rows.
        for table in tables:
            self._conn.execute(f'DELETE FROM main."{table}"')
        for table in tables:
            names = [r[1] for r in self._conn.execute(f'PRAGMA main.table_info("{table}")')]
            # Qualified, because SQLite reads an unknown bare "name" as a string literal rather
            # than failing: a copy missing a column would be filled with its name.
            cols, picked = ", ".join(f'"{n}"' for n in names), ", ".join(f'src."{n}"' for n in names)
            self._conn.execute(f'INSERT INTO main."{table}" ({cols}) SELECT {picked} FROM {schema}."{table}" AS src')

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    @contextmanager
    def transaction(self) -> Iterator[None]:
        """Run several writes as one: other processes can't write in between (BEGIN IMMEDIATE
        takes the write lock up front), and everything commits together or not at all."""
        with self._lock:
            if self._in_transaction:
                raise RuntimeError("Transactions don't nest.")
            self._conn.execute("BEGIN IMMEDIATE")
            self._in_transaction = True
            self._changes_at_begin = self._conn.total_changes
            try:
                yield
                self._conn.commit()
            except BaseException:
                # Includes a failed commit, which would otherwise leave SQLite mid-transaction
                # and let the next unrelated write commit these changes.
                if self._conn.in_transaction:
                    self._conn.rollback()
                raise
            finally:
                self._in_transaction = False

    @contextmanager
    def atomic(self) -> Iterator[None]:
        """`transaction()`, or the one already open on this store (a caller's reads and writes join it)."""
        with self._lock:
            if self._in_transaction:
                yield
            else:
                with self.transaction():
                    yield

    @contextmanager
    def optional(self) -> Iterator[None]:
        """Around a write a refresh can go without, such as the prices it keeps for later. A refresh
        makes a dozen of them, and nothing else here can use the ledger while one waits. So once one
        has waited in full for another process to finish writing, the next ones only try."""
        with self._lock:
            waits = time.monotonic() >= self._busy_until
            if not waits:
                self._conn.execute("PRAGMA busy_timeout = 0")
            try:
                yield
                self._busy_until = 0.0
            except sqlite3.Error as e:
                if _error_code(e) in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
                    self._busy_until = time.monotonic() + BUSY_PAUSE
                raise
            finally:
                if not waits:
                    self._conn.execute(f"PRAGMA busy_timeout = {int(BUSY_TIMEOUT * 1000)}")

    @contextmanager
    def _read_snapshot(self) -> Iterator[None]:
        """Keep related reads on the same SQLite snapshot without taking a write lock."""
        with self._lock:
            if self._conn.in_transaction:
                raise RuntimeError("Transactions don't nest.")
            self._conn.execute("BEGIN")
            try:
                yield
            finally:
                self._conn.commit()

    @contextmanager
    def _write(self) -> Iterator[None]:
        """Each write commits on its own, unless it's part of an open `transaction()`."""
        with self._lock:
            if self._in_transaction:
                yield
            else:
                with self._conn:
                    yield

    def _exec(self, sql: str, params: tuple = ()) -> sqlite3.Cursor:
        with self._write():
            return self._conn.execute(sql, params)

    def _query(self, sql: str, params: tuple = ()) -> list[sqlite3.Row]:
        with self._lock:
            return self._conn.execute(sql, params).fetchall()

    # ── meta ──────────────────────────────────────────────────────────────────

    def get_meta(self, key: str) -> str | None:
        rows = self._query("SELECT value FROM meta WHERE key = ?", (key,))
        return rows[0]["value"] if rows else None

    def set_meta(self, key: str, value: str) -> None:
        self._exec(
            "INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            (key, value),
        )

    # ── automation history ────────────────────────────────────────────────────

    def record_automation_run(self, report: dict, *, keep: int = AUTOMATION_RUNS_KEEP) -> AutomationRun:
        """Append one automation cycle's report and keep only the newest `keep` runs.

        A run failed when its report lists `errors` (or says `failed`); quote errors alone are not failures.
        """
        ran_at = str(report.get("last_run") or datetime.now().isoformat(timespec="seconds"))
        failed = bool(report.get("failed") or report.get("errors"))
        with self.atomic():
            cursor = self._exec(
                "INSERT INTO automation_runs(ran_at, failed, report) VALUES (?, ?, ?)",
                (ran_at, int(failed), json.dumps(report, allow_nan=False)),
            )
            self._exec(
                "DELETE FROM automation_runs WHERE id NOT IN (SELECT id FROM automation_runs ORDER BY id DESC LIMIT ?)",
                (keep,),
            )
            run = AutomationRun(int(cursor.lastrowid or 0), ran_at, failed, report)
            if failed:
                # Kept apart from the capped history: a frequent timer can prune a recent failure from it.
                self.set_meta(AUTOMATION_LAST_FAILURE_KEY, json.dumps(asdict(run), allow_nan=False))
        return run

    def automation_status(self) -> tuple[list[AutomationRun], AutomationRun | None]:
        """The kept runs and, if it has been pruned from them, the latest failure: read from one
        snapshot, so a run recorded or a backup restored in between can't pair two ledgers' rows."""
        with self._read_snapshot():
            failure = self.latest_automation_failure()
            runs = self.automation_runs()
        pruned = failure if failure and all(r.id != failure.id for r in runs) else None
        return runs, pruned

    def latest_automation_failure(self) -> AutomationRun | None:
        """The newest failed automation run, even after it has been pruned from `automation_runs`."""
        raw = self.get_meta(AUTOMATION_LAST_FAILURE_KEY)
        if not raw:
            return None
        match _json_object(raw):
            case {"id": int(run_id), "ran_at": str(ran_at), "report": dict(report)}:
                return AutomationRun(run_id, ran_at, True, report)
        return next(iter(self.automation_runs(failures_only=True, limit=1)), None)  # damaged: the kept ones

    def automation_runs(self, *, failures_only: bool = False, limit: int | None = None) -> list[AutomationRun]:
        """Recorded automation runs, newest first."""
        sql = "SELECT * FROM automation_runs" + (" WHERE failed = 1" if failures_only else "") + " ORDER BY id DESC"
        params: tuple = ()
        if limit is not None:
            sql += " LIMIT ?"
            params = (limit,)
        return [
            AutomationRun(r["id"], r["ran_at"], bool(r["failed"]), _json_object(r["report"]))
            for r in self._query(sql, params)
        ]

    # ── accounts ──────────────────────────────────────────────────────────────

    @staticmethod
    def _account(row: sqlite3.Row) -> Account:
        return Account(
            id=row["id"],
            name=row["name"],
            type=AccountType(row["type"]),
            currency=row["currency"],
            institution=row["institution"],
            track_cash=bool(row["track_cash"]),
            archived=bool(row["archived"]),
            created_at=row["created_at"],
        )

    def accounts(self, include_archived: bool = False) -> list[Account]:
        sql = "SELECT * FROM accounts" + ("" if include_archived else " WHERE archived = 0") + " ORDER BY id"
        return [self._account(r) for r in self._query(sql)]

    def account_map(self) -> dict[int, Account]:
        return {a.saved_id: a for a in self.accounts(include_archived=True)}

    def get_account(self, ref: int | str) -> Account | None:
        """Find an account by id, name (case-insensitive) or unique type (e.g. 'tfsa')."""
        if isinstance(ref, int) or (isinstance(ref, str) and ref.isdigit()):
            rows = self._query("SELECT * FROM accounts WHERE id = ?", (int(ref),))
            return self._account(rows[0]) if rows else None
        rows = self._query("SELECT * FROM accounts WHERE name = ? COLLATE NOCASE", (ref,))
        if rows:
            return self._account(rows[0])
        rows = self._query("SELECT * FROM accounts WHERE type = ? AND archived = 0", (ref.upper(),))
        return self._account(rows[0]) if len(rows) == 1 else None

    def add_account(self, account: Account) -> Account:
        if not account.name.strip():
            raise ValueError("Account name is required.")
        try:
            cur = self._exec(
                "INSERT INTO accounts(name, type, currency, institution, track_cash, archived, created_at)"
                " VALUES (?, ?, ?, ?, ?, ?, ?)",
                (
                    account.name.strip(),
                    AccountType(account.type).value,
                    account.currency.upper(),
                    account.institution,
                    int(account.track_cash),
                    int(account.archived),
                    account.created_at,
                ),
            )
        except sqlite3.IntegrityError:
            raise ValueError(f"An account named '{account.name}' already exists.") from None
        account.id = cur.lastrowid
        return account

    def update_account(self, account: Account) -> None:
        account.name = account.name.strip()
        if not account.name:
            raise ValueError("Account name is required.")
        try:
            self._exec(
                "UPDATE accounts SET name=?, type=?, currency=?, institution=?, track_cash=?, archived=? WHERE id=?",
                (
                    account.name,
                    AccountType(account.type).value,
                    account.currency.upper(),
                    account.institution,
                    int(account.track_cash),
                    int(account.archived),
                    account.id,
                ),
            )
        except sqlite3.IntegrityError:
            raise ValueError(f"An account named '{account.name}' already exists.") from None

    def delete_account(self, account_id: int) -> None:
        self._exec("DELETE FROM accounts WHERE id = ?", (account_id,))

    def ensure_default_account(self, currency: str = "CAD") -> Account:
        accounts = self.accounts()
        if accounts:
            return accounts[0]
        return self.add_account(Account(name="Main", type=AccountType.NONREG, currency=currency))

    # ── transactions ──────────────────────────────────────────────────────────

    def transaction_rows(self, where: str = "", params: tuple = ()) -> list[tuple]:
        """Stored transactions as plain tuples of `TXN_COLUMNS`, oldest first."""
        with self._lock:
            cursor = self._conn.cursor()
            cursor.row_factory = None  # not `sqlite3.Row`, which is slower to unpack
            where = f" WHERE {where}" if where else ""
            return cursor.execute(f"SELECT {TXN_COLUMNS} FROM transactions{where} ORDER BY date, id", params).fetchall()

    def get_transaction(self, txn_id: int) -> Transaction | None:
        try:
            rows = self.transaction_rows("id = ?", (txn_id,))
        except OverflowError:  # too large for SQLite, so no entry has it
            return None
        return transactions_from(rows)[0] if rows else None

    def transactions(self, account_id: int | None = None, symbol: str | None = None) -> list[Transaction]:
        where: list[str] = []
        params: list[int | str] = []
        if account_id is not None:
            where.append("(account_id = ? OR target_account_id = ?)")
            params += [account_id, account_id]
        if symbol:
            where.append("symbol = ? COLLATE NOCASE")  # a ledger edited by hand can hold lower case
            params.append(symbol.upper())
        return transactions_from(self.transaction_rows(" AND ".join(where), tuple(params)))

    def activity_snapshot(self) -> tuple[list[Account], list[Transaction]]:
        """Read active accounts and their originating transactions from one ledger snapshot."""
        with self._read_snapshot():
            accounts = self.accounts()
            rows = self.transaction_rows("account_id IN (SELECT id FROM accounts WHERE archived = 0)")
        return accounts, transactions_from(rows)

    def _txn_params(self, txn: Transaction) -> tuple:
        txn.date = parse_date(txn.date)
        txn.validate()
        return (
            txn.account_id,
            txn.date,
            txn.type.value,
            txn.symbol,
            txn.quantity,
            txn.price,
            txn.amount,
            txn.fees,
            txn.currency,
            txn.note,
            txn.ratio,
            txn.target_account_id,
            txn.fx_rate,
        )

    def add_transaction(self, txn: Transaction) -> Transaction:
        cur = self._exec(
            f"INSERT INTO transactions({_TXN_COLS}) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)", self._txn_params(txn)
        )
        txn.id = cur.lastrowid
        return txn

    def add_transactions(self, txns: list[Transaction]) -> int:
        params = [self._txn_params(t) for t in txns]
        with self._write():
            self._conn.executemany(f"INSERT INTO transactions({_TXN_COLS}) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)", params)
        return len(params)

    def update_transaction(self, txn: Transaction) -> None:
        if txn.id is None:
            raise ValueError("Transaction has no id.")
        sets = ", ".join(f"{c.strip()} = ?" for c in _TXN_COLS.split(","))
        self._exec(f"UPDATE transactions SET {sets} WHERE id = ?", (*self._txn_params(txn), txn.id))

    def delete_transaction(self, txn_id: int) -> None:
        self._exec("DELETE FROM transactions WHERE id = ?", (txn_id,))

    def ledger(self) -> LedgerState:
        return replay(self.transactions(), self.account_map())

    # ── assets ────────────────────────────────────────────────────────────────

    def assets(self) -> dict[str, Asset]:
        return {
            r["symbol"]: Asset(
                symbol=r["symbol"],
                kind=r["kind"],
                name=r["name"],
                asset_class=r["asset_class"],
                currency=r["currency"],
                rate=r["rate"],
                compounding=r["compounding"],
                start_date=r["start_date"],
                maturity_date=r["maturity_date"],
                foreign_property=None if r["foreign_property"] is None else bool(r["foreign_property"]),
            )
            for r in self._query("SELECT * FROM assets")
        }

    def upsert_asset(self, asset: Asset) -> None:
        self._exec(
            "INSERT INTO assets(symbol, kind, name, asset_class, currency, rate, compounding, start_date,"
            " maturity_date, foreign_property) VALUES (?,?,?,?,?,?,?,?,?,?)"
            " ON CONFLICT(symbol) DO UPDATE SET kind=excluded.kind, name=excluded.name,"
            " asset_class=excluded.asset_class, currency=excluded.currency, rate=excluded.rate,"
            " compounding=excluded.compounding, start_date=excluded.start_date, maturity_date=excluded.maturity_date,"
            # Forms and purchase paths don't carry the T1135 setting: keep a saved one unless
            # the new row sets it. `set_foreign_property` is how it is cleared.
            " foreign_property=COALESCE(excluded.foreign_property, assets.foreign_property)",
            (
                asset.symbol,
                asset.kind.value,
                asset.name,
                asset.asset_class.value if asset.asset_class else None,
                asset.currency.upper(),
                asset.rate,
                asset.compounding,
                asset.start_date,
                asset.maturity_date,
                None if asset.foreign_property is None else int(asset.foreign_property),
            ),
        )

    def set_foreign_property(self, asset: Asset) -> None:
        """Save `asset` with exactly its foreign property setting (None: decide by listing)."""
        with self.atomic():
            self.upsert_asset(asset)
            self._exec(
                "UPDATE assets SET foreign_property = ? WHERE symbol = ?",
                (None if asset.foreign_property is None else int(asset.foreign_property), asset.symbol),
            )

    def delete_asset(self, symbol: str) -> None:
        self._exec("DELETE FROM assets WHERE symbol = ?", (symbol.upper(),))

    # ── identical property ────────────────────────────────────────────────────

    def identical_property(self) -> dict[str, str]:
        """Linked symbols: {symbol: the pool symbol whose ACB pool it shares} (see tax.compute)."""
        return {r["symbol"]: r["pool"] for r in self._query("SELECT symbol, pool FROM identical_property")}

    def link_identical(self, symbol: str, pool: str, *, dry_run: bool = False) -> None:
        """Pool `symbol` with `pool` for ACB. Links are one level deep: `pool` can't itself be
        linked to another symbol, and a symbol others are linked to can't be linked elsewhere.
        Both must be in the ledger or its assets, so a typo isn't saved as a pool.
        `dry_run` checks the link without saving it."""
        symbol, pool = symbol.strip().upper(), pool.strip().upper()
        if not symbol or not pool:
            raise ValueError("Both symbols are needed.")
        if symbol == pool:
            raise ValueError(f"{symbol} is already in its own pool.")
        with self.atomic():
            links = self.identical_property()
            if pool in links:
                raise ValueError(f"{pool} is linked to {links[pool]}. Link {symbol} to {links[pool]} instead.")
            members = sorted(s for s, p in links.items() if p == symbol)
            if members:
                raise ValueError(
                    f"{', '.join(members)} {'is' if len(members) == 1 else 'are'} linked to {symbol}. "
                    f"Link {'it' if len(members) == 1 else 'them'} to {pool} first, or unlink."
                )
            for sym in (symbol, pool):
                if not self._query(
                    "SELECT 1 FROM transactions WHERE symbol = ?"
                    " UNION ALL SELECT 1 FROM assets WHERE symbol = ? LIMIT 1",
                    (sym, sym),
                ):
                    raise ValueError(f"{sym} has no transactions or asset entry. Check the symbol.")
            if dry_run:
                return
            self._exec(
                "INSERT INTO identical_property(symbol, pool) VALUES (?, ?)"
                " ON CONFLICT(symbol) DO UPDATE SET pool = excluded.pool",
                (symbol, pool),
            )

    def unlink_identical(self, symbol: str, *, dry_run: bool = False) -> str | None:
        """Give `symbol` its own pool again. Returns the pool it left, or None if it wasn't linked."""
        symbol = symbol.strip().upper()
        with self.atomic():
            pool = self.identical_property().get(symbol)
            if pool is not None and not dry_run:
                self._exec("DELETE FROM identical_property WHERE symbol = ?", (symbol,))
            return pool

    # ── watchlist ─────────────────────────────────────────────────────────────

    def watchlist(self) -> list[str]:
        return [r["symbol"] for r in self._query("SELECT symbol FROM watchlist ORDER BY position, symbol")]

    def add_watch(self, symbols: list[str]) -> list[str]:
        current = self.watchlist()
        added = [s.upper() for s in symbols if s.upper() not in current]
        with self._write():
            for i, sym in enumerate(dict.fromkeys(added)):
                self._conn.execute(
                    "INSERT OR IGNORE INTO watchlist(symbol, position) VALUES (?, ?)", (sym, len(current) + i)
                )
        return list(dict.fromkeys(added))

    def remove_watch(self, symbols: list[str]) -> list[str]:
        current = set(self.watchlist())
        removed = [s.upper() for s in symbols if s.upper() in current]
        with self._write():
            self._conn.executemany("DELETE FROM watchlist WHERE symbol = ?", [(s,) for s in removed])
        return removed

    def move_watch(self, symbol: str, delta: int) -> None:
        items = self.watchlist()
        if symbol not in items:
            return
        i = items.index(symbol)
        j = max(0, min(len(items) - 1, i + delta))
        items.insert(j, items.pop(i))
        with self._write():
            self._conn.executemany("UPDATE watchlist SET position = ? WHERE symbol = ?", list(enumerate(items)))

    # ── alerts ────────────────────────────────────────────────────────────────

    def alerts(self, active_only: bool = False) -> list[Alert]:
        sql = "SELECT * FROM alerts" + (" WHERE active = 1" if active_only else "") + " ORDER BY symbol, id"
        alerts = [
            Alert(
                id=r["id"],
                symbol=r["symbol"],
                condition=r["condition"],
                threshold=r["threshold"],
                note=r["note"],
                active=bool(r["active"]),
                triggered_at=r["triggered_at"],
            )
            for r in self._query(sql)
        ]
        for alert in alerts:
            try:
                alert.validate()
            except ValueError:
                # Preserve legacy rows for inspection/removal, but never evaluate
                # or notify on a blank symbol or invalid threshold. No data rewrite.
                alert.active = False
        return [a for a in alerts if a.active] if active_only else alerts

    def add_alert(self, alert: Alert) -> Alert:
        alert.validate()
        cur = self._exec(
            "INSERT INTO alerts(symbol, condition, threshold, note, active, triggered_at) VALUES (?,?,?,?,?,?)",
            (alert.symbol, alert.condition, alert.threshold, alert.note, int(alert.active), alert.triggered_at),
        )
        alert.id = cur.lastrowid
        return alert

    def update_alert(self, alert: Alert) -> None:
        self._exec(
            "UPDATE alerts SET symbol=?, condition=?, threshold=?, note=?, active=?, triggered_at=? WHERE id=?",
            (
                alert.symbol,
                alert.condition,
                alert.threshold,
                alert.note,
                int(alert.active),
                alert.triggered_at,
                alert.id,
            ),
        )

    def delete_alert(self, alert_id: int) -> None:
        self._exec("DELETE FROM alerts WHERE id = ?", (alert_id,))

    # ── snapshots ─────────────────────────────────────────────────────────────

    @staticmethod
    def _snapshot_params(snap: Snapshot) -> tuple:
        return (snap.date, snap.net_worth, snap.book, snap.contributions, snap.currency, json.dumps(snap.detail))

    @staticmethod
    def _snapshot(r: sqlite3.Row) -> Snapshot:
        return Snapshot(
            r["date"], r["net_worth"], r["book"], r["contributions"], r["currency"], _saved_json(r["detail"])
        )

    def upsert_snapshot(self, snap: Snapshot) -> None:
        self._exec(_SNAPSHOT_UPSERT, self._snapshot_params(snap))

    def upsert_snapshots(self, snaps: list[Snapshot]) -> None:
        """Write many snapshots in one transaction (backfill writes years of days)."""
        if not snaps:
            return
        with self._write():
            self._conn.executemany(_SNAPSHOT_UPSERT, [self._snapshot_params(s) for s in snaps])

    def saved_values(self) -> list[Snapshot]:
        """Every daily snapshot, oldest first, without decoding their breakdowns: `detail` is empty."""
        rows = self._query("SELECT date, net_worth, book, contributions, currency FROM snapshots ORDER BY date")
        return [Snapshot(r[0], r[1], r[2], r[3], r[4], {}) for r in rows]

    def snapshots(self, since: str | None = None) -> list[Snapshot]:
        rows = self._query(
            "SELECT * FROM snapshots" + (" WHERE date >= ?" if since else "") + " ORDER BY date",
            (since,) if since else (),
        )
        return [self._snapshot(r) for r in rows]

    def net_worth_history(self, currency: str, since: str | None = None) -> list[tuple[str, float]]:
        """The date and net worth of each daily snapshot in `currency`, without decoding their breakdowns."""
        rows = self._query(
            "SELECT date, net_worth FROM snapshots WHERE currency = ? AND date >= ? ORDER BY date",
            (currency, since or ""),
        )
        return [(r["date"], r["net_worth"]) for r in rows]

    def latest_snapshot(self, before: str | None = None) -> Snapshot | None:
        """Most recent snapshot, optionally strictly before an ISO date."""
        rows = self._query(
            "SELECT * FROM snapshots" + (" WHERE date < ?" if before else "") + " ORDER BY date DESC LIMIT 1",
            (before,) if before else (),
        )
        return self._snapshot(rows[0]) if rows else None

    # ── contribution room & targets ───────────────────────────────────────────

    def rooms(self) -> dict[str, tuple[int, float]]:
        return {r["account_type"]: (r["as_of_year"], r["amount"]) for r in self._query("SELECT * FROM room")}

    def set_room(self, account_type: str, as_of_year: int, amount: float) -> None:
        self._exec(
            "INSERT INTO room(account_type, as_of_year, amount) VALUES (?,?,?) ON CONFLICT(account_type)"
            " DO UPDATE SET as_of_year=excluded.as_of_year, amount=excluded.amount",
            (account_type.upper(), as_of_year, amount),
        )

    def targets(self) -> dict[str, float]:
        return {r["bucket"]: r["weight"] for r in self._query("SELECT * FROM targets ORDER BY bucket")}

    def set_targets(self, targets: dict[str, float]) -> None:
        with self._write():
            self._conn.execute("DELETE FROM targets")
            self._conn.executemany("INSERT INTO targets(bucket, weight) VALUES (?, ?)", list(targets.items()))

    # ── quote cache (offline fallback) ────────────────────────────────────────

    def cache_quotes(self, quotes: list[Quote]) -> None:
        rows = []
        for q in quotes:
            data = asdict(q)
            data.pop("stale", None)
            rows.append((q.symbol, json.dumps(data), q.fetched_at))
        with self._write():
            self._conn.executemany(
                "INSERT INTO quote_cache(symbol, data, fetched_at) VALUES (?,?,?) ON CONFLICT(symbol)"
                " DO UPDATE SET data=excluded.data, fetched_at=excluded.fetched_at",
                rows,
            )

    def cached_quotes(self, symbols: list[str]) -> dict[str, Quote]:
        if not symbols:
            return {}
        marks = ",".join("?" * len(symbols))
        rows = self._query(f"SELECT data FROM quote_cache WHERE symbol IN ({marks})", tuple(s.upper() for s in symbols))
        return {q.symbol: q for r in rows if (q := _saved_quote(r["data"]))}

    def all_cached_quotes(self) -> dict[str, Quote]:
        """Every cached quote by symbol (A–Z), marked stale; read-only."""
        rows = self._query("SELECT data FROM quote_cache ORDER BY symbol")
        return {q.symbol: q for r in rows if (q := _saved_quote(r["data"]))}


# ── Legacy JSON migration ─────────────────────────────────────────────────────


def _legacy_portfolios(directory: Path) -> Iterator[tuple[Path, dict]]:
    for path in sorted(directory.glob("*.json")):
        try:
            data = json.loads(path.read_text())
        except (OSError, UnicodeError, json.JSONDecodeError):
            continue
        if isinstance(data, dict) and isinstance(data.get("positions"), dict):
            yield path, data


def _legacy_txn(
    row: dict, account_id: int, kind: str, day: str, quantity: str, price: str, note: str
) -> Transaction | None:
    """A saved transaction or position as a ledger entry, or None for one that can't be read."""
    try:
        sym = str(row["ticker"]).upper()
        txn = Transaction(
            account_id=account_id,
            type=TxnType(kind),
            date=parse_date(day[:10]),
            symbol=sym,
            quantity=float(row[quantity]),
            price=float(row[price]),
            fees=float(row.get("fees") or 0.0),
            currency=(row.get("currency") or "").upper() or guess_currency(sym),
            note=note,
        )
        txn.validate()  # as saving it will: one bad row mustn't keep the app from opening
    except (AttributeError, KeyError, TypeError, ValueError):
        return None
    return txn


def migrate_legacy_json(store: Store, directory: Path) -> list[str]:
    """Import pre-SQLite portfolio files (schema 1 and 2) as accounts, once.

    The JSON files are left untouched. Positions the old app removed without a
    matching sell are closed with a zero-gain SELL at average cost, so the
    replayed ledger matches what the old app showed. It's one transaction: a
    failure leaves nothing half-imported to trip over on the next start, and two
    processes starting at once don't both import.
    """
    if store.get_meta(LEGACY_JSON_MIGRATED_KEY) is not None:
        return []
    with store.atomic():
        return _import_legacy(store, directory)


def _import_legacy(store: Store, directory: Path) -> list[str]:
    if store.get_meta(LEGACY_JSON_MIGRATED_KEY) is not None:
        return []  # another process got here first
    imported = []
    watch: list[str] = []
    for path, data in _legacy_portfolios(directory):
        name = str(data.get("name") or path.stem)
        name = "Main" if name == "default" else name
        currency = str(data.get("currency") or "CAD").upper()
        if store.get_account(name) is not None:
            name = f"{name} (imported)"
        acct = store.add_account(Account(name=name, type=AccountType.NONREG, currency=currency))
        created = str(data.get("created_at") or "")[:10] or datetime.now().date().isoformat()
        positions = data["positions"]
        txns: list[Transaction] = []
        for raw in data.get("transactions") or []:
            row = raw if isinstance(raw, dict) else {}
            kind, day, note = str(row.get("action")), str(row.get("date") or created), str(row.get("note") or "")
            if txn := _legacy_txn(row, acct.saved_id, kind, day, "shares", "price", note):
                txns.append(txn)
        if not txns:
            for pos in positions.values():
                row = {**pos, "fees": 0} if isinstance(pos, dict) else {}
                note = "opening balance (migrated)"
                if txn := _legacy_txn(row, acct.saved_id, TxnType.BUY.value, created, "shares", "avg_cost", note):
                    txns.append(txn)
        state = replay(txns, {acct.saved_id: acct})
        for h in state.open_holdings():
            pos = positions.get(h.symbol)
            try:
                target = float(pos["shares"]) if pos else 0.0
            except (KeyError, TypeError, ValueError):
                continue  # how much is left isn't known, so keep what its transactions add up to
            if h.quantity - target > EPSILON:
                txns.append(
                    Transaction(
                        account_id=acct.saved_id,
                        type=TxnType.SELL,
                        date=datetime.now().date().isoformat(),
                        symbol=h.symbol,
                        quantity=h.quantity - target,
                        price=h.avg_cost,
                        currency=h.currency,
                        note="position removed in MarketPulse 0.1 (migrated, zero gain)",
                    )
                )
        store.add_transactions(txns)
        watch += [str(s).upper() for s in data.get("watchlist") or []]
        imported.append(path.name)
    if imported:
        store.add_watch(watch)
    elif not store.watchlist() and not store.accounts():
        store.add_watch(DEFAULT_WATCHLIST)
    store.set_meta(LEGACY_JSON_MIGRATED_KEY, json.dumps(imported))
    return imported
