import json
import multiprocessing
import os
import sqlite3
from contextlib import closing
from datetime import date
from unittest.mock import patch

import pytest
from click.testing import CliRunner

from marketpulse import alerts
from marketpulse.alerts import notify
from marketpulse.automation import run_cycle
from marketpulse.cli import main
from marketpulse.config import Config
from marketpulse.db import Store
from marketpulse.desktop import snapshot
from marketpulse.market import CurlTransport, MarketData
from marketpulse.models import Account, AccountType, Alert, Transaction, TxnType
from marketpulse.services import Tracker


def test_windows_notifications_are_a_noop(monkeypatch):
    monkeypatch.setattr("marketpulse.alerts.sys.platform", "win32")

    def unexpected(*args, **kwargs):
        pytest.fail("Windows notifications must not try to launch POSIX commands")

    monkeypatch.setattr("shutil.which", unexpected)
    monkeypatch.setattr("subprocess.run", unexpected)
    assert notify("MarketPulse", "Fictional alert") is False


def holding(store):
    account = store.add_account(Account(name="Investing"))
    store.add_transaction(
        Transaction(account_id=account.saved_id, type=TxnType.BUY, symbol="AAPL", quantity=2, price=150, currency="USD")
    )
    return account


def test_cycle_records_snapshot_backs_up_and_checks_alert_only_symbols(tracker, fake, notifications):
    holding(tracker.store)
    fake.set_quote("MSFT", 400)
    tracker.store.add_alert(Alert("MSFT", "above", 390))
    report = run_cycle(tracker, fresh=True).report
    assert report["snapshot_date"] == date.today().isoformat()
    assert report["backup"].endswith("daily.db")
    assert report["fired"] == ["MSFT ≥ 390.00"]
    assert len(notifications) == 1
    assert tracker.store.latest_snapshot().net_worth == pytest.approx(540)
    run_cycle(tracker, fresh=True)
    assert len(tracker.store.snapshots()) == 1
    assert len(tracker.store.backups()) == 1
    assert len(notifications) == 1
    assert json.loads(tracker.store.get_meta("automation_last_run"))["errors"] == []


def _desktop_refresh_paused_before_backup(fake, backup_due, release, results):
    backup = Store.backup

    def pause_before_copy(store, *args, **kwargs):
        backup_due.set()
        if not release.wait(10):
            raise TimeoutError("Test never released the desktop backup")
        return backup(store, *args, **kwargs)

    with closing(Store()) as store, patch.object(Store, "backup", pause_before_copy):
        tracker = Tracker(store, MarketData(transport=fake, store=store), Config())
        with patch.object(alerts, "notify") as sent:
            report = snapshot(tracker)["automation"]
        results.put(("desktop", report, sent.call_count))


def _scheduled_automation(fake, opened, finished, results):
    open_default = Store.open_default

    def signal_after_startup_backup(**options):
        store = open_default(**options)
        opened.set()
        return store

    with (
        patch.object(Store, "open_default", signal_after_startup_backup),
        patch.object(CurlTransport, "get_json", fake.get_json),
        patch.object(alerts, "notify") as sent,
    ):
        result = CliRunner().invoke(main, ["automation", "run", "--once", "--json"])
    assert result.exit_code == 0, result.output
    results.put(("scheduled", json.loads(result.output), sent.call_count))
    finished.set()


@pytest.mark.skipif(os.name != "posix", reason="cross-process automation locking uses POSIX file locks")
def test_overlapping_desktop_and_scheduled_cycles_share_one_daily_backup(fake, tmp_path):
    fake.set_quote("MSFT", 400)
    with closing(Store()) as store:
        holding(store)
        store.add_alert(Alert("MSFT", "above", 390))

    ctx = multiprocessing.get_context("spawn")
    due, release, opened, finished = (ctx.Event() for _ in range(4))
    results = ctx.Queue()
    desktop = ctx.Process(target=_desktop_refresh_paused_before_backup, args=(fake, due, release, results))
    scheduled = ctx.Process(target=_scheduled_automation, args=(fake, opened, finished, results))
    desktop.start()
    try:
        assert due.wait(10), "desktop did not reach the daily backup"
        scheduled.start()
        assert opened.wait(10), "scheduled command could not finish opening the same ledger"
        with closing(Store(tmp_path / "another.db")) as other:
            assert run_cycle(Tracker(other, MarketData(transport=fake), Config())).report["errors"] == []
        finished_while_desktop_waited = finished.wait(0.2)
        release.set()
        reports = {}
        for _ in range(2):
            source, report, sent = results.get(timeout=10)
            reports[source] = (report, sent)
        for process in (desktop, scheduled):
            process.join(10)
            assert process.exitcode == 0
    finally:
        release.set()
        for process in (desktop, scheduled):
            if process.pid is not None:
                if process.is_alive():
                    process.kill()
                process.join(10)
        results.close()

    with closing(Store()) as store:
        assert len(store.backups()) == 1
        assert len(store.automation_runs()) == 2
    assert not finished_while_desktop_waited
    assert reports["desktop"][0]["backup"] == reports["scheduled"][0]["backup"]
    assert reports["desktop"][0]["fired"] == ["MSFT ≥ 390.00"]
    assert reports["desktop"][1] == 1
    assert reports["scheduled"][0]["fired"] == []
    assert reports["scheduled"][1] == 0


def test_stale_cycle_does_not_record_snapshot_or_fire_alert(tracker, fake, notifications):
    holding(tracker.store)
    tracker.valuation(record=False)  # populate persisted quote cache
    fake.offline = True
    tracker.store.add_alert(Alert("AAPL", "above", 100))
    report = run_cycle(tracker, fresh=True).report
    assert report["stale"] is True
    assert report["snapshot_date"] is None
    assert report["fired"] == []
    assert notifications == []
    assert tracker.store.snapshots() == []


def test_backup_failure_does_not_hide_valuation(tracker, monkeypatch):
    holding(tracker.store)

    def fail_backup():
        raise sqlite3.OperationalError("disk full")

    monkeypatch.setattr(tracker.store, "auto_backup", fail_backup)
    cycle = run_cycle(tracker)
    assert cycle.view.net_worth == pytest.approx(540)
    assert cycle.report["errors"] == ["Backup failed: disk full"]


def test_desktop_bridge_reports_missing_prices(tracker):
    acct = holding(tracker.store)
    tracker.store.add_transaction(
        Transaction(account_id=acct.saved_id, type=TxnType.BUY, symbol="UNKNOWN", quantity=1, price=50, currency="CAD")
    )
    payload = snapshot(tracker)
    assert payload["version"] == 2
    assert payload["demo"] is False
    assert payload["status"]["net_worth"] == pytest.approx(540)
    assert "Excluded from totals: UNKNOWN" in payload["warnings"]
    assert next(p for p in payload["positions"] if p["symbol"] == "UNKNOWN")["value"] is None
    assert payload["activity"][0]["type"] == "BUY"
    assert payload["activity"][0]["revision"] == tracker.store.transactions()[-1].revision(tracker.store.restore_id)
    json.dumps(payload, allow_nan=False)


def test_desktop_bridge_reports_where_data_lives_and_a_new_ledger(tracker, tmp_path):
    storage = snapshot(tracker)["storage"]
    assert len(storage.pop("restore_revision")) == 64
    backups = str(tmp_path / "backups")
    assert storage == {"data_dir": str(tmp_path), "empty": True, "backup_dir": backups, "backups": []}
    account = tracker.store.add_account(Account(name="Old TFSA"))
    assert snapshot(tracker)["storage"]["empty"] is False
    # The app lists backups to restore, newest first, as `backup list` does.
    first = tracker.store.backup(dest=tracker.store.backup_dir / "marketpulse-20260101-090000-manual.db")
    tracker.store.backup(dest=tracker.store.backup_dir / "marketpulse-20260102-090000-daily-2.db")
    rows = snapshot(tracker)["storage"]["backups"]
    assert [(r["name"], r["reason"], r["taken_at"]) for r in rows] == [
        ("marketpulse-20260102-090000-daily-2.db", "daily", "2026-01-02T09:00:00"),
        (first.name, "manual", "2026-01-01T09:00:00"),
    ]
    assert rows[1]["size"] == first.stat().st_size > 0
    # Archiving hides the account, but its owner isn't new: no welcome again.
    account.archived = True
    tracker.store.update_account(account)
    payload = snapshot(tracker)
    assert payload["accounts"] == [] and payload["storage"]["empty"] is False


def test_desktop_bridge_reports_settings_the_app_edits(tracker, monkeypatch, tmp_path):
    config = tmp_path / "config.toml"
    monkeypatch.setenv("MARKETPULSE_CONFIG", str(config))
    settings = snapshot(tracker)["settings"]
    assert settings == {
        "base_currency": "CAD",
        "privacy": False,
        "default_account": "",
        "default_account_id": None,
        "menubar_display": "day_pct",
        "menubar_symbol": "",
        "config_path": str(config),
        "quote_provider": "",
        "quote_provider_key_set": False,
        "quote_providers_available": [
            {
                "name": "alphavantage",
                "label": "Alpha Vantage",
                "signup_url": "https://www.alphavantage.co/support/#api-key",
            }
        ],
    }
    tfsa = tracker.store.add_account(Account(name="Fictional TFSA", type=AccountType.TFSA))
    tracker.config.base_currency = "usd"
    tracker.config.privacy = True
    # A default written as an account type (as the CLI accepts) still resolves for the app.
    tracker.config.default_account = "tfsa"
    settings = snapshot(tracker)["settings"]
    assert settings["base_currency"] == "USD" and settings["privacy"] is True
    assert (settings["default_account"], settings["default_account_id"]) == ("tfsa", tfsa.saved_id)
    # An archived default picks nothing in the app: archived accounts are hidden everywhere.
    tracker.config.default_account = "Fictional TFSA"
    tfsa.archived = True
    tracker.store.update_account(tfsa)
    assert snapshot(tracker)["settings"]["default_account_id"] is None
    tracker.config.default_account = "No such account"
    assert snapshot(tracker)["settings"]["default_account_id"] is None
    # The app saves names: a deleted default's id may be reused by a new, unrelated account.
    old = tracker.store.add_account(Account(name="Fictional Margin"))
    tracker.config.default_account = old.name
    assert snapshot(tracker)["settings"]["default_account_id"] == old.saved_id
    tracker.store.delete_account(old.saved_id)
    reused = tracker.store.add_account(Account(name="Fictional FHSA", type=AccountType.FHSA))
    assert reused.saved_id == old.saved_id
    assert snapshot(tracker)["settings"]["default_account_id"] is None
    # A digit-only name is an id to the CLI, so the app saves that account's id instead.
    numeric = tracker.store.add_account(Account(name="1"))
    tracker.config.default_account = str(numeric.saved_id)
    assert snapshot(tracker)["settings"]["default_account_id"] == numeric.saved_id
    for unusable in ("999999999999999999999", "²"):
        tracker.config.default_account = unusable
        assert snapshot(tracker)["settings"]["default_account_id"] is None


def test_demo_never_opens_real_tracker(monkeypatch, tmp_path, notifications):
    def fail_open(*args, **kwargs):
        raise AssertionError("Real portfolio must not be opened")

    monkeypatch.setattr("marketpulse.services.Tracker.open", fail_open)
    result = CliRunner().invoke(main, ["desktop", "snapshot", "--demo"], catch_exceptions=False)
    assert result.exit_code == 0
    payload = json.loads(result.output)
    assert payload["demo"] is True
    assert len(payload["positions"]) == 5 + 1  # five market holdings and a GIC
    assert [a["symbol"] for a in payload["assets"]] == ["GIC-DEMO"]
    assert {r["bucket"] for r in payload["rebalance"]} == {"etf", "equity", "fixed_income", "cash"}
    assert len(payload["status"]["history"]) == 181
    assert payload["storage"] == {"data_dir": None, "empty": False, "backup_dir": None, "backups": []}
    # The demo's settings are its own and never point at the user's config file.
    assert payload["settings"]["config_path"] is None and payload["settings"]["base_currency"] == "CAD"
    assert not (tmp_path / "data").exists()
    assert notifications == []


@pytest.mark.parametrize(("held", "watched"), [(True, False), (False, True), (True, True)])
def test_alert_reuses_fresh_portfolio_quote_after_redundant_request_failure(
    tracker, fake, notifications, monkeypatch, held, watched
):
    from marketpulse.market import SPARK_URL, MarketError

    if held:
        holding(tracker.store)
    tracker.store.add_alert(Alert("AAPL", "above", 150))
    if watched:
        tracker.store.add_watch(["AAPL"])
    original = fake.get_json
    requests = 0

    def fail_repeat(url, params):
        nonlocal requests
        if url == SPARK_URL and "AAPL" in params["symbols"].split(","):
            requests += 1
            if requests > 1:
                raise MarketError("transient refresh failure")
        return original(url, params)

    monkeypatch.setattr(fake, "get_json", fail_repeat)
    report = run_cycle(tracker, fresh=True).report
    assert report["fired"] == ["AAPL ≥ 150.00"]
    assert len(notifications) == 1
    assert requests == 1  # a symbol both held and watched is asked for once


def test_a_refresh_asks_for_everything_in_one_request(tracker, fake):
    from marketpulse.market import SPARK_URL

    account = holding(tracker.store)
    tracker.store.add_transaction(
        Transaction(account.saved_id, TxnType.DEPOSIT, "2025-01-02", amount=10, currency="EUR")
    )
    fake.set_quote("EURCAD=X", 1.5, currency="CAD", instrument="CURRENCY")
    fake.set_quote("NVDA", 138)
    fake.set_quote("MSFT", 400)
    tracker.store.add_watch(["NVDA", "AAPL"])
    tracker.store.add_alert(Alert("MSFT", "above", 390))
    fake.calls.clear()
    payload = snapshot(tracker, fresh=True)
    asked = [params["symbols"].split(",") for url, params in fake.calls if url == SPARK_URL]
    assert asked == [["AAPL", "EURCAD=X", "USDCAD=X", "NVDA", "MSFT"]]
    assert payload["automation"]["fired"] == ["MSFT ≥ 390.00"]
    assert [w["symbol"] for w in payload["status"]["watchlist"]] == ["NVDA", "AAPL"]
    # Nothing is kept for the next refresh: it asks again.
    snapshot(tracker, fresh=True)
    assert len(fake.calls) == 2


def test_an_offline_refresh_tries_once_rather_than_once_per_list(tracker, fake, notifications):
    holding(tracker.store)
    tracker.store.add_watch(["NVDA"])
    tracker.store.add_alert(Alert("MSFT", "above", 390))
    tracker.valuation(record=False)
    fake.offline = True
    fake.calls.clear()
    report = run_cycle(tracker, fresh=True).report
    assert len(fake.calls) == 1
    assert report["stale"] is True and report["snapshot_date"] is None
    assert report["quote_errors"] == ["NVDA: network error: offline", "MSFT: network error: offline"]


def test_a_price_in_a_currency_new_to_the_ledger_still_gets_its_rate(tracker, fake):
    account = tracker.store.add_account(Account(name="Fictional"))
    tracker.store.add_transaction(
        Transaction(account.saved_id, TxnType.BUY, "2025-01-02", "ODD", quantity=1, price=10, currency="CAD")
    )
    fake.set_quote("ODD", 10, currency="EUR")
    fake.set_quote("EURCAD=X", 1.5, currency="CAD", instrument="CURRENCY")
    assert run_cycle(tracker, fresh=True).view.net_worth == pytest.approx(15)


def test_desktop_bridge_includes_all_snapshot_history(tracker):
    from marketpulse.db import Snapshot

    for day, currency in [
        ("1900-01-01", "CAD"),
        ("2010-01-01", "CAD"),
        (date.today().isoformat(), "CAD"),
        ("2000-01-01", "USD"),
    ]:
        tracker.store.upsert_snapshot(Snapshot(day, 100, 90, 90, currency, {}))
    payload = snapshot(tracker)
    assert [s["date"] for s in payload["status"]["history"]] == ["1900-01-01", "2010-01-01", date.today().isoformat()]
    # The existing menu-bar status contract still defaults to thirty days.
    assert [s["date"] for s in tracker.status_payload()["history"]] == [date.today().isoformat()]


def test_legacy_invalid_alerts_do_not_stop_desktop_refresh(tracker, notifications):
    tracker.store._exec("INSERT INTO alerts(symbol, condition, threshold) VALUES ('AAPL', 'above', 0)")
    tracker.store._exec("INSERT INTO alerts(symbol, condition, threshold) VALUES ('', 'above', 100)")
    tracker.store.add_alert(Alert("AAPL", "above", 150))
    payload = snapshot(tracker)
    assert payload["automation"]["fired"] == ["AAPL ≥ 150.00"]
    assert len(notifications) == 1
    assert sum(a["active"] for a in payload["alerts"]) == 1
    json.dumps(payload, allow_nan=False)


def test_unquotable_symbol_is_reported_but_does_not_fail_one_shot_run(tracker, monkeypatch):
    holding(tracker.store)
    tracker.store.add_watch(["DELISTED"])
    report = run_cycle(tracker, fresh=True).report
    assert report["errors"] == []
    assert report["quote_errors"] == ["DELISTED: symbol not found"]
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    result = CliRunner().invoke(main, ["automation", "run", "--once", "--json", "--quiet"], catch_exceptions=False)
    assert result.exit_code == 0
    assert json.loads(result.output)["quote_errors"] == ["DELISTED: symbol not found"]


def test_failed_backup_still_fails_one_shot_run(tracker, monkeypatch):
    holding(tracker.store)

    def fail_backup():
        raise OSError("disk full")

    monkeypatch.setattr(tracker.store, "auto_backup", fail_backup)
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    result = CliRunner().invoke(main, ["automation", "run", "--once", "--json", "--quiet"], catch_exceptions=False)
    assert result.exit_code == 1
    assert json.loads(result.output)["errors"] == ["Backup failed: disk full"]


def test_desktop_bridge_hides_archived_accounts(tracker):
    store = tracker.store
    active = holding(store)
    old = store.add_account(Account(name="Old RRSP"))
    store.add_transaction(
        Transaction(account_id=old.saved_id, type=TxnType.BUY, symbol="AAPL", quantity=1, price=150, currency="USD")
    )
    store.add_transaction(
        Transaction(
            account_id=active.saved_id,
            type=TxnType.TRANSFER,
            symbol="AAPL",
            quantity=1,
            price=150,
            currency="USD",
            target_account_id=old.saved_id,
        )
    )
    old.archived = True
    store.update_account(old)
    payload = snapshot(tracker)
    assert [a["name"] for a in payload["accounts"]] == ["Investing"]
    assert {p["account_id"] for p in payload["positions"]} == {active.saved_id}
    assert {t["account_id"] for t in payload["activity"]} == {active.saved_id}
    assert [a["name"] for a in payload["status"]["accounts"]] == ["Investing"]
    # The active account's own transfer stays, without the archived account's name; its id says there is one.
    transfer = next(t for t in payload["activity"] if t["type"] == "TRANSFER")
    assert (transfer["target_account"], transfer["target_account_id"]) == ("", old.saved_id)
    # Value left in the archived account is flagged.
    assert payload["status"]["net_worth"] == pytest.approx(270)  # only the active account's 1 AAPL @ 270
    assert any("Archived account Old RRSP still holds" in w for w in payload["warnings"])
    assert payload["automation"]["snapshot_date"] is None
    # Listed on their own, with nothing but what Settings needs to offer to unarchive them.
    revision = old.revision(store.restore_id)
    assert payload["archived_accounts"] == [
        {"id": old.saved_id, "name": "Old RRSP", "type": "NONREG", "revision": revision}
    ]
    assert payload["accounts"][0]["revision"] == active.revision(store.restore_id)
    assert payload["accounts"][0]["registered"] is False  # NONREG: transfers into a TFSA need a price
    old.archived = False
    store.update_account(old)
    assert snapshot(tracker)["archived_accounts"] == []


def test_desktop_activity_amounts_are_signed_by_cash_direction(tracker):
    acct = holding(tracker.store)
    for kind, amount in [(TxnType.DEPOSIT, 1000), (TxnType.WITHDRAWAL, 50), (TxnType.FEE, 5), (TxnType.INTEREST, 2)]:
        tracker.store.add_transaction(Transaction(account_id=acct.saved_id, type=kind, amount=amount, currency="USD"))
    tracker.store.add_transaction(
        Transaction(account_id=acct.saved_id, type=TxnType.SPLIT, symbol="AAPL", ratio=2, currency="USD")
    )
    rows = {t["type"]: t for t in snapshot(tracker)["activity"]}
    signed = {k: (r["direction"], r["value"]) for k, r in rows.items()}
    assert signed == {
        "BUY": (-1, 300),
        "DEPOSIT": (1, 1000),
        "WITHDRAWAL": (-1, 50),
        "FEE": (-1, 5),
        "INTEREST": (1, 2),
        "SPLIT": (0, 0),
    }
    assert rows["SPLIT"]["ratio"] == 2


def test_a_restore_during_a_snapshot_makes_its_activity_stale(tracker, monkeypatch):
    store = tracker.store
    acct = store.add_account(Account(name="Fictional RRSP", type=AccountType.RRSP))
    fee = store.add_transaction(Transaction(account_id=acct.saved_id, type=TxnType.FEE, date="2024-01-02", amount=5))
    taken = store.backup()

    def cycle_then_restore(tracker, **kwargs):
        report = run_cycle(tracker, **kwargs)
        store.restore(taken)  # `backup restore` in another window, while accounts are being read
        return report

    monkeypatch.setattr("marketpulse.desktop.run_cycle", cycle_then_restore)
    row = snapshot(tracker)["activity"][0]
    assert row["id"] == fee.id  # the same entry, but shown alongside the replaced ledger
    with pytest.raises(ValueError, match="has changed since it was loaded"):
        tracker.delete_transaction(fee.saved_id, revision=row["revision"])
