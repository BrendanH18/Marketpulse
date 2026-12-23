import json
import time
from contextlib import closing
from dataclasses import fields
from pathlib import Path

import pytest

from marketpulse.config import DEFAULT_WATCHLIST
from marketpulse.db import Snapshot, Store, migrate_legacy_json
from marketpulse.models import Account, AccountType, Alert, Asset, AssetClass, AssetKind, Quote, Transaction, TxnType


def test_accounts_crud_and_lookup(store):
    tfsa = store.add_account(Account(name="Questrade TFSA", type=AccountType.TFSA))
    store.add_account(Account(name="Margin", type=AccountType.MARGIN))
    assert store.get_account("questrade tfsa").id == tfsa.id
    assert store.get_account(str(tfsa.id)).name == "Questrade TFSA"
    assert store.get_account("tfsa").id == tfsa.id  # unique type match
    assert store.get_account("nope") is None
    with pytest.raises(ValueError, match="already exists"):
        store.add_account(Account(name="questrade TFSA"))
    tfsa.archived = True
    store.update_account(tfsa)
    assert [a.name for a in store.accounts()] == ["Margin"]
    assert len(store.accounts(include_archived=True)) == 2


def test_transactions_roundtrip_and_cascade(store):
    acct = store.add_account(Account(name="Main"))
    t = store.add_transaction(
        Transaction(account_id=acct.id, type=TxnType.BUY, date="yesterday", symbol="aapl", quantity=2, price=10)
    )
    assert t.id and len(t.date) == 10
    t.quantity = 3
    store.update_transaction(t)
    assert store.transactions()[0].quantity == 3
    with pytest.raises(ValueError):
        store.add_transaction(Transaction(account_id=acct.id, type=TxnType.BUY, symbol="X", quantity=-1, price=1))
    store.delete_account(acct.id)
    assert store.transactions() == []


def test_watchlist_order(store):
    assert store.add_watch(["b", "a", "B"]) == ["B", "A"]
    store.add_watch(["C"])
    store.move_watch("C", -2)
    assert store.watchlist() == ["C", "B", "A"]
    assert store.remove_watch(["B", "Z"]) == ["B"]


def test_alerts_assets_room_targets_snapshots(store):
    a = store.add_alert(Alert("AAPL", "above", 100, note="breakout"))
    a.triggered_at = "2026-01-01T00:00:00"
    store.update_alert(a)
    assert store.alerts(active_only=True)[0].triggered_at
    store.upsert_asset(
        Asset(
            "GIC", kind=AssetKind.FIXED_INCOME, rate=4.5, asset_class=AssetClass.FIXED_INCOME, start_date="2026-01-01"
        )
    )
    assert store.assets()["GIC"].rate == 4.5
    store.set_room("tfsa", 2026, 7000)
    assert store.rooms() == {"TFSA": (2026, 7000)}
    store.set_targets({"etf": 90, "cash": 10})
    assert store.targets() == {"cash": 10, "etf": 90}
    store.upsert_snapshot(Snapshot("2026-01-01", 10, 9, 9, "CAD", {"x": 1}))
    store.upsert_snapshot(Snapshot("2026-01-01", 11, 9, 9, "CAD", {}))
    assert [s.net_worth for s in store.snapshots()] == [11]
    store.upsert_snapshots([])
    store.upsert_snapshots(
        [Snapshot("2026-01-01", 12, 9, 9, "CAD", {}), Snapshot("2026-01-02", 13, 9, 9, "CAD", {"backfilled": True})]
    )
    assert [(s.date, s.net_worth) for s in store.snapshots()] == [("2026-01-01", 12), ("2026-01-02", 13)]
    assert store.latest_snapshot().date == "2026-01-02"
    assert store.latest_snapshot(before="2026-01-02").net_worth == 12
    assert store.latest_snapshot(before="2026-01-01") is None


def test_quote_cache_marks_stale(store):
    store.cache_quotes([Quote(symbol="AAPL", price=1, prev_close=1, intraday=[1.0, 2.0], fetched_at=time.time())])
    cached = store.cached_quotes(["AAPL", "MSFT"])
    assert list(cached) == ["AAPL"] and cached["AAPL"].stale and cached["AAPL"].intraday == [1.0, 2.0]


def _write(path, data):
    path.write_text(json.dumps(data))


def test_migrates_schema2_json_and_reconciles_removed_positions(tmp_path):
    folder = tmp_path / "legacy"
    folder.mkdir()
    _write(
        folder / "default.json",
        {
            "schema": 2,
            "name": "default",
            "currency": "CAD",
            "created_at": "2024-01-01T00:00:00",
            "watchlist": ["qqq"],
            "positions": {"AAPL": {"ticker": "AAPL", "shares": 10, "avg_cost": 150, "currency": ""}},
            "transactions": [
                {
                    "ticker": "AAPL",
                    "action": "BUY",
                    "shares": 10,
                    "price": 150,
                    "date": "2024-01-02",
                    "fees": 0,
                    "currency": "",
                },
                {
                    "ticker": "MSFT",
                    "action": "BUY",
                    "shares": 2,
                    "price": 300,
                    "date": "2024-01-03",
                    "fees": 0,
                    "currency": "USD",
                },
            ],
        },
    )
    store = Store(folder / "marketpulse.db")
    assert migrate_legacy_json(store, folder) == ["default.json"]
    assert store.accounts()[0].name == "Main"
    state = store.ledger()
    held = {h.symbol: h for h in state.open_holdings()}
    assert set(held) == {"AAPL"}
    assert held["AAPL"].currency == "USD"
    assert [r.gain for r in state.realized if r.symbol == "MSFT"] == [pytest.approx(0)]
    assert store.watchlist() == ["QQQ"]
    assert migrate_legacy_json(store, folder) == []  # runs once
    assert len(store.accounts()) == 1


def test_migrates_schema1_positions(tmp_path):
    _write(
        tmp_path / "rrsp.json",
        {
            "name": "rrsp",
            "currency": "CAD",
            "created_at": "2023-05-01T09:00:00",
            "positions": {"VFV.TO": {"ticker": "VFV.TO", "shares": 5, "avg_cost": 100}},
        },
    )
    store = Store(tmp_path / "db.sqlite")
    migrate_legacy_json(store, tmp_path)
    h = store.ledger().open_holdings()[0]
    assert (h.symbol, h.quantity, h.avg_cost, h.currency, h.first_date) == ("VFV.TO", 5, 100, "CAD", "2023-05-01")


def test_legacy_migration_skips_unreadable_files_and_bad_rows(tmp_path):
    (tmp_path / "broken.json").write_text("{not json")
    _write(tmp_path / "settings.json", {"theme": "dark"})  # not a portfolio
    _write(
        tmp_path / "default.json",
        {
            "name": "default",
            "positions": {"AAPL": {"ticker": "AAPL", "shares": 10, "avg_cost": 150}},
            "transactions": [
                {"ticker": "AAPL", "action": "BUY", "shares": 10, "price": 150, "date": "2024-01-02"},
                {"ticker": "AAPL", "action": "HODL", "shares": 99, "price": 1, "date": "2024-01-03"},
                {"ticker": "AAPL", "action": "BUY", "price": 1, "date": "2024-01-04"},  # no shares
            ],
        },
    )
    store = Store(tmp_path / "db.sqlite")
    store.add_account(Account(name="Main"))
    assert migrate_legacy_json(store, tmp_path) == ["default.json"]
    imported = store.get_account("Main (imported)")
    assert imported is not None  # an existing account is never merged into
    (h,) = store.ledger().open_holdings()
    assert (h.account_id, h.quantity, h.avg_cost) == (imported.id, 10, 150)
    assert len(store.transactions()) == 1  # bad rows are dropped, not reconciled with a SELL


def test_fresh_install_seeds_watchlist():
    store = Store.open_default()
    assert store.watchlist() == DEFAULT_WATCHLIST
    assert store.ensure_default_account().name == "Main"


def test_reopens_legacy_invalid_alerts_without_changing_rows(store):
    legacy = [("", 100), ("  ", 100), ("AAPL", 0), ("AAPL", -1)]
    for symbol, threshold in legacy:
        store._exec("INSERT INTO alerts(symbol, condition, threshold) VALUES (?, 'above', ?)", (symbol, threshold))
    valid = store.add_alert(Alert("AAPL", "above", 150))
    reopened = Store(store.path)
    try:
        alerts = reopened.alerts()
        assert len(alerts) == len(legacy) + 1
        assert [a.id for a in alerts if a.active] == [valid.id]
        assert [a.id for a in reopened.alerts(active_only=True)] == [valid.id]
        assert all(a.describe() for a in alerts)
        assert reopened._query("SELECT count(*) AS n FROM alerts WHERE active = 1")[0]["n"] == len(legacy) + 1
    finally:
        reopened.close()


def test_add_alert_validates_even_when_object_has_an_id(store):
    restored = Alert("AAPL", "above", 0, id=1)
    with pytest.raises(ValueError, match="finite and positive"):
        store.add_alert(restored)
    assert store.alerts() == []


def test_a_failed_commit_rolls_back_and_leaves_the_store_usable(store):
    import sqlite3

    # In WAL mode readers can't block a commit, so force rollback-journal mode for this test.
    store._conn.execute("PRAGMA journal_mode = DELETE")
    store._conn.execute("PRAGMA busy_timeout = 50")
    reader = sqlite3.connect(store.path)
    reader.execute("BEGIN")
    reader.execute("SELECT * FROM accounts").fetchall()  # holds a shared lock: the commit can't finish
    try:
        with pytest.raises(sqlite3.OperationalError), store.transaction():
            store.add_account(Account(name="Doomed"))
    finally:
        reader.rollback()
        reader.close()
    assert not store._conn.in_transaction
    store.set_meta("after", "1")  # an unrelated write must not commit the failed transaction
    assert store.accounts() == []
    with store.transaction():
        store.add_account(Account(name="Fine"))
    assert [a.name for a in store.accounts()] == ["Fine"]


def test_backup_inside_a_transaction_must_come_before_writes(store):
    with store.transaction():
        assert store.backup(reason="import").exists()  # before any write: fine
        store.add_account(Account(name="A"))
        with pytest.raises(RuntimeError, match="before writing"):
            store.backup(reason="import")


def every_kind_of_entry(store):
    """One saved entry of each type, with every field filled in for one of them."""
    first, second = (store.add_account(Account(name=f"Fictional {n}")).saved_id for n in (1, 2))
    for n, kind in enumerate(TxnType):
        store.add_transaction(
            Transaction(
                first,
                kind,
                f"2024-02-{n + 1:02d}",
                symbol="xeqt.to" if kind.needs_symbol or kind.uses_quantity else "",
                quantity=5 if kind.uses_quantity else 0,
                price=30.125,
                amount=12.5 if kind.uses_amount else 0,
                fees=0.25,
                currency="usd",
                note="Fictional épargne 🪴",
                ratio=2 if kind is TxnType.SPLIT else 1,
                target_account_id=second if kind is TxnType.TRANSFER else None,
                fx_rate=1.3 if kind is TxnType.BUY else None,
            )
        )


def test_reading_transactions_gives_what_their_constructor_would(store):
    # Reading skips the constructor. A field it left out or misplaced would differ here.
    every_kind_of_entry(store)
    assert [t.id for t in store.transactions(symbol="xeqt.to")] == [t.id for t in store.transactions() if t.symbol]
    # A ledger edited by hand can hold lower case, which the constructor puts right.
    store._exec("UPDATE transactions SET symbol = 'xeqt.to', currency = 'usd' WHERE id = 1")
    assert [t.id for t in store.transactions(symbol="XEQT.TO")] == [t.id for t in store.transactions() if t.symbol]
    names = [f.name for f in fields(Transaction)]
    rows = store._query("SELECT * FROM transactions ORDER BY date, id")
    assert store.transactions() == [Transaction(**{name: row[name] for name in names}) for row in rows]
    assert {t.type for t in store.transactions()} == set(TxnType)
    for t in store.transactions():
        assert vars(t).keys() == set(names)  # `==` would also pass over a default the class supplies
        assert type(t.type) is TxnType and t.symbol == t.symbol.upper() and t.currency == "USD"
        assert store.get_transaction(t.saved_id) == t


def test_an_entry_of_an_unknown_type_is_refused_when_read(store):
    every_kind_of_entry(store)
    store._exec("UPDATE transactions SET type = 'BARTER' WHERE id = 1")
    with pytest.raises(ValueError, match="'BARTER' is not a valid TxnType"):
        store.transactions()


def test_an_id_no_entry_can_have_finds_nothing(store):
    assert store.get_transaction(1) is None
    assert store.get_transaction(10**30) is None  # larger than SQLite's integers


def test_data_version_sees_another_connection_and_not_its_own(store):
    before = store.data_version
    store.add_account(Account(name="Fictional"))
    store.set_meta("fictional", "1")
    assert store.data_version == before
    with closing(Store(store.path)) as other:
        assert store.data_version == before  # opening writes nothing
        other.add_watch(["XEQT.TO"])
    assert store.data_version != before


def test_net_worth_history_is_the_snapshots_of_one_currency(store):
    for day, currency in (("2025-01-01", "CAD"), ("2025-01-02", "USD"), ("2025-01-03", "CAD"), ("2025-01-04", "CAD")):
        store.upsert_snapshot(Snapshot(day, int(day[-1]) * 1000.0, 500, 500, currency, {}))
    saved = [(s.date, s.net_worth) for s in store.snapshots() if s.currency == "CAD"]
    assert store.net_worth_history("CAD") == saved and len(saved) == 3
    assert store.net_worth_history("CAD", "2025-01-03") == saved[1:]
    assert store.net_worth_history("EUR") == []


@pytest.mark.parametrize(
    ("name", "taken"),
    [
        ("marketpulse-20250203-040506.db", "2025-02-03T04:05:06"),
        ("marketpulse-20250203-040506-daily.db", "2025-02-03T04:05:06"),
        ("marketpulse-20250203-240000.db", None),
        ("marketpulse-20250203-040560.db", None),
        ("marketpulse-20250230-040506.db", None),
        ("marketpulse-2025-02-03-0405.db", None),
        ("marketpulse-20250203-0405.db", None),
        ("marketpulse-２０２５0203-040506.db", None),
        ("notes.db", None),
    ],
)
def test_a_backup_is_dated_only_from_a_whole_timestamp(name, taken):
    found = Store.backup_time(Path(name))
    assert (found and found.isoformat()) == taken
